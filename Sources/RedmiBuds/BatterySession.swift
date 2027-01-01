import Foundation
import IOBluetooth
import BudsCore

/// All reads for one paired headset share a single cancellable cycle. Only the
/// foreground cycle retries. Automatic checks are opt-in, one-shot and paced
/// from completion so a stalled peripheral cannot accumulate more work.
@MainActor
final class BatterySession {
    private var query: MiWearClient?
    private var device: IOBluetoothDevice?
    private var headset: Headset?
    private var paused = false
    private var cycle: Task<Void, Never>?
    private var noiseTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private var checkingHint = false
    private var releaseTimer: Timer?
    private let idleDelay: TimeInterval
    var controlsVisible = false {
        didSet {
            if !controlsVisible { cancelHint() }
            scheduleRelease()
        }
    }
    private var strengths: [NoiseMode: UInt8] = [:]
    private(set) var noise: NoiseMode?
    private(set) var requested: NoiseMode?
    private(set) var noiseError: String?
    var noiseBusy: Bool { noiseTask != nil }
    var supportsNoise: Bool { headset?.model == .redmi8Pro && (query != nil || noise != nil) }
    #if DEBUG
    func simulateMode(_ mode: NoiseMode?, using client: MiWearClient? = nil,
                      levels: Levels? = Levels([86, 92, 74]), error: String? = nil,
                      alert: AlertThreshold = .off) {
        attach(client)
        headset = Headset(.redmi8Pro)
        watch.clear()
        watch.threshold = alert
        if let levels { watch.receive(levels, at: now) }
        noiseError = error
        noise = mode
        onNoiseChange()
    }

    func simulateHistory(mixed: Bool = false) {
        let end = now, date = Date()
        watch.clear()
        for i in 0...30 {
            let offset = TimeInterval((i - 30) * 180)
            let time = end + offset
            if mixed && i == 14 { watch.miss(at: time); continue }
            let sample: Levels?
            if mixed && (8...12).contains(i) {
                let report = """
                {"SPBluetoothDataType":[{"device_connected":[{"REDMI Buds 8 Pro":{
                  "device_address":"02-01-02-03-04-05","device_batteryLevelMain":"\(94 - i)%"}}]}]}
                """
                sample = Levels(systemReport: Data(report.utf8), address: "02-01-02-03-04-05")
            } else {
                sample = Levels([UInt8(96 - i * 3 / 2), UInt8(100 - i - i / 8),
                                 mixed && i > 21 ? 255 : UInt8(128 + 20 + i * 2)])
            }
            if let sample { watch.receive(sample, at: time, date: date.addingTimeInterval(offset)) }
        }
        onNoiseChange()
    }
    #endif
    var onNoiseChange: () -> Void = {}
    var trace: (String) -> Void = { _ in }
    private var fallback: Task<Levels?, Never>?
    private var next: Timer?
    private var expiry: Timer?
    private var pacing = BatteryReadPacing()
    private var provisional = BatteryReadings()
    private(set) var watch = BatteryWatch()
    var onChange: (LowBattery?) -> Void = { _ in }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var reading: Bool { cycle != nil }
    var levels: Levels? { provisional.display(whileKeeping: watch.levels(at: now)) }

    init(idleDelay: TimeInterval = 1.5) {
        self.idleDelay = idleDelay
        let defaults = UserDefaults.standard
        watch.showPercentage = defaults.bool(forKey: "showBatteryPercentage")
        watch.threshold = AlertThreshold(rawValue: defaults.integer(forKey: "batteryAlert")) ?? .off
    }

    func configure(showPercentage: Bool, threshold: AlertThreshold) {
        guard watch.showPercentage != showPercentage || watch.threshold != threshold else { return }
        let wasEnabled = watch.enabled
        let defaults = UserDefaults.standard
        defaults.set(showPercentage, forKey: "showBatteryPercentage")
        defaults.set(threshold.rawValue, forKey: "batteryAlert")
        let warning = watch.configure(showPercentage: showPercentage, threshold: threshold, at: now)
        schedule()
        onChange(warning)
        if !wasEnabled && watch.enabled && watch.levels(at: now)?.earPercent == nil { refresh() }
    }

    func bind(_ target: Headset?, device newDevice: IOBluetoothDevice?) {
        guard let target, let newDevice, let address = target.address,
              address == newDevice.addressString else {
            stop()
            return
        }
        // A new IOBluetoothDevice wrapper for the same paired address does
        // not invalidate a working RFCOMM channel.
        if headset == target, device === newDevice || query?.isReady == true {
            device = newDevice
            if paused {
                paused = false
                refresh()
            }
            return
        }
        stop(keepWarning: headset == target)
        headset = target
        device = newDevice
        if target.model == .redmi8Pro {
            let link = MiWearChannel(device: newDevice, address: address)
            attach(MiWearClient(link))
        }
        refresh()
    }

    private func attach(_ client: MiWearClient?) {
        query = client
        client?.trace = { [weak self] in self?.trace($0) }
        client?.onLateOpen = { [weak self] in
            guard let self, self.controlsVisible, self.noiseError != nil else { return }
            self.updateNoise()
        }
        client?.onNoiseHint = { [weak self] mode, strength in
            self?.checkHint(mode, strength: strength)
        }
    }

    private func cancelHint() {
        hintTask?.cancel()
        hintTask = nil
    }

    // The buds can report a wearing/gesture change or echo our own write.
    // Let the independent readback finish first and coalesce repeated hints.
    private func checkHint(_ mode: NoiseMode, strength: UInt8) {
        guard controlsVisible, !paused, !checkingHint else { return }
        cancelHint()
        let preceding = noiseTask
        hintTask = Task { [weak self] in
            await preceding?.value
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled else { return }
            self.hintTask = nil
            guard self.controlsVisible, !self.noiseBusy, self.query?.isReady == true,
                  self.noise != mode || self.strengths[mode] != strength else { return }
            self.trace("收到模式变化通知，重新读取")
            // A notification included with a normal F3 still needs checking.
            // Never let the resulting check recursively schedule itself.
            self.checkingHint = true
            self.updateNoise()
        }
    }

    // Keep the link for the entire panel interaction and any pending readback.
    // Once hidden, allow the phone to regain control without dropping audio.
    private func scheduleRelease() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        guard !controlsVisible, !reading, !noiseBusy, let query else { return }
        releaseTimer = once(after: idleDelay) { [weak query] in query?.releaseIfIdle() }
    }

    func pause() {
        paused = true
        cancelWork(keepWarning: true)
        query?.pause()
        scheduleRelease()
    }

    func stop(keepWarning: Bool = false) {
        paused = false
        cancelWork(keepWarning: keepWarning)
        query?.stop()
        query = nil
        device = nil
        if !keepWarning { headset = nil }
        strengths.removeAll()
    }

    private func cancelWork(keepWarning: Bool) {
        cancelHint()
        checkingHint = false
        releaseTimer?.invalidate()
        releaseTimer = nil
        cycle?.cancel()
        cycle = nil
        fallback?.cancel()
        fallback = nil
        noiseTask?.cancel()
        noiseTask = nil
        noise = nil
        requested = nil
        noiseError = nil
        next?.invalidate()
        next = nil
        expiry?.invalidate()
        expiry = nil
        provisional = BatteryReadings()
        pacing = BatteryReadPacing()
        watch.clear(keepWarning: keepWarning)
    }

    private func readOrSelect(_ mode: NoiseMode?, using query: MiWearClient,
                              retryOpen: Bool) async throws -> (NoiseMode, UInt8) {
        guard let mode else { return try await query.noise(retryOpen: retryOpen) }
        if noise == mode {
            // A gesture or a change on insertion may have overtaken the UI.
            // Do not write if the buds still agree with the highlighted item.
            let current = try await query.noise()
            try Task.checkCancellation()
            if current.0 == mode { return current }
            strengths[current.0] = current.1
        }
        let strength = strengths[mode] ?? (mode == .cancellation ? 19 : 0)
        return try await query.noise(mode, strength: strength)
    }

    // Capture only the preceding operation so the two tasks never await each other.
    func updateNoise(_ mode: NoiseMode? = nil, manual: Bool = false) {
        guard !paused, supportsNoise, let query, !noiseBusy else { return }
        requested = mode
        noiseError = nil
        cancelHint()
        let preceding = cycle
        noiseTask = Task { [weak self] in
            await preceding?.value
            guard let self, !Task.isCancelled else { return }
            if manual { query.retryStalledOpen() }
            do {
                let (actual, value) = try await self.readOrSelect(mode, using: query, retryOpen: preceding == nil)
                guard !Task.isCancelled else { return }
                self.noise = actual
                self.strengths[actual] = value
                if let mode, mode != actual {
                    self.trace("耳机回读与目标模式不一致")
                    self.noiseError = "模式未变，请戴好两只耳机再试"
                } else {
                    self.trace(mode == nil ? "模式读取成功" : "切换已由耳机回读确认")
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.noise = nil
                switch error as? MiWearFailure {
                case .opening: self.noiseError = "控制未连接，请点刷新"
                case .service: self.noiseError = "找不到控制服务"
                case .disconnected: self.noiseError = "请重新连接耳机"
                case .closed, .write: self.noiseError = "控制通道已断开，请重试"
                case .rejected: self.noiseError = mode == nil ? "耳机未提供模式" : "耳机拒绝切换，请戴好两只耳机"
                default: self.noiseError = mode == nil ? "读取超时，可直接选择模式" : "未确认结果，请刷新"
                }
            }
            self.noiseTask = nil
            self.checkingHint = false
            self.requested = nil
            self.scheduleRelease()
            self.onNoiseChange()
            // The first reading can be from the moment the case opens. Check
            // charging flags again on the same link once the user opens controls.
            if query.isReady, self.levels?.left?.charging == true || self.levels?.right?.charging == true {
                self.refresh(.foreground)
            }
        }
        scheduleRelease()
        onNoiseChange()
    }

    func refresh(_ request: BatteryReadPacing.Request = .foreground) {
        guard !paused, cycle == nil, let device, let headset, let address = headset.address,
              request != .background || watch.enabled,
              let delay = pacing.begin(request, direct: headset.model == .redmi8Pro, at: now) else { return }
        next?.invalidate()
        let preceding = noiseTask
        cycle = Task { [weak self] in
            await preceding?.value
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            let result = await self.fetch(device, model: headset.model, address: address, request: request)
            guard !Task.isCancelled else { return }
            self.cycle = nil
            self.fallback = nil
            self.provisional = BatteryReadings()
            var warning: LowBattery?
            if let result {
                warning = self.watch.receive(result, at: self.now)
            } else {
                self.watch.miss(at: self.now)
            }
            self.schedule()
            self.scheduleRelease()
            self.onChange(warning)
        }
        scheduleRelease()
        onChange(nil)
    }

    private func fetch(_ device: IOBluetoothDevice, model: BudsModel, address: String,
                       request: BatteryReadPacing.Request) async -> Levels? {
        let direct = model == .redmi8Pro
        let system = Task<Levels?, Never> { [weak self] in
            if direct { try? await Task.sleep(for: .milliseconds(850)) }
            guard let self, !Task.isCancelled,
                  self.pacing.startSystemRead(request, at: self.now) else { return nil }
            let result = await SystemBattery.read(address, model: model)
            guard !Task.isCancelled else { return nil }
            if direct, let result {
                // Show the aggregate while waiting for the individual readings.
                // Do not warn until we know whether the buds are charging.
                self.provisional.system = result
                self.onChange(nil)
            }
            return result
        }
        fallback = system
        guard direct else { return await system.value }
        let started = now
        let first = await query?.readBattery()
        guard !Task.isCancelled else { return nil }
        if let first {
            provisional.direct = first
            if first.earPercent != nil {
                system.cancel()
                return provisional.result
            }
            onChange(nil)
        }
        if request != .background {
            let delay = max(0, 4.1 - (now - started))
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return nil }
            let second = await query?.readBattery(retryOpen: true)
            guard !Task.isCancelled else { return nil }
            if let second {
                provisional.direct = second.includingCase(from: first)
                if second.earPercent != nil {
                    system.cancel()
                    return provisional.result
                }
            }
        }
        _ = await system.value
        guard !Task.isCancelled else { return nil }
        return provisional.result
    }

    private func schedule() {
        next?.invalidate()
        expiry?.invalidate()
        guard device != nil else { return }
        if let deadline = watch.expiry, deadline > now {
            expiry = once(after: deadline - now) { [weak self] in self?.onChange(nil) }
        }
        if !reading, let interval = watch.refreshDelay(at: now) {
            next = once(after: interval) { [weak self] in self?.refresh(.background) }
        }
    }

    private func once(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: max(0.1, delay), repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        timer.tolerance = min(5, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
