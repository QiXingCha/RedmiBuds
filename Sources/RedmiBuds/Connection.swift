import Foundation
import CoreAudio
import IOBluetooth
import BudsCore

/// Audio devices remain visible even when macOS denies Bluetooth access.
private enum AudioOutputs {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let queue = DispatchQueue(label: "local.redmibuds.audio", qos: .userInitiated)
    private static var devices: AudioObjectPropertyAddress {
        .init(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }

    static func listen(_ block: @escaping (Set<BudsModel>) -> Void) {
        var key = devices
        AudioObjectAddPropertyListenerBlock(system, &key, queue) { _,_ in
            let found = hasBuds()
            DispatchQueue.main.async { block(found) }
        }
    }

    static func check(_ block: @escaping (Set<BudsModel>) -> Void) {
        queue.async {
            let found = hasBuds()
            DispatchQueue.main.async { block(found) }
        }
    }

    private static func hasBuds() -> Set<BudsModel> {
        let audio = MacAudio()
        return Set(audio.deviceIDs().compactMap { BudsModel.identify(audio.name($0)) })
    }
}

final class Connection: NSObject {
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNote: IOBluetoothUserNotification?
    private var timer: Timer?
    private var checks = ConnectionChecks()
    private var audio = Set<BudsModel>()
    private var detached: (BudsModel, TimeInterval)?
    private var allowed = false
    private var audioAllowed = true
    private var paused = false
    private var records = [Headset: IOBluetoothDevice]()
    private var pending: Headset?
    private(set) var paired: [Headset] = []
    private(set) var pinned: Headset?
    private(set) var selected: Headset?
    private(set) var connected = false
    private(set) var device: IOBluetoothDevice?
    #if DEBUG
    func simulatePaired(_ targets: [Headset]) {
        precondition(!allowed && records.isEmpty)
        paired = targets
    }
    #endif
    var onChange: (String) -> Void = { _ in }
    var onFailure: () -> Void = {}

    func start() {
        AudioOutputs.listen { [weak self] in self?.audioChanged($0) }
        refreshAudio()
    }

    func pause() {
        paused = true
        pending = nil
        scheduleCheck()
    }

    func resume() {
        paused = false
        refreshAudio()
        if allowed { updateDevice() }
        else { refresh("恢复会话", force: true) }
        expectConnection()
    }

    func allowBluetooth(_ allow: Bool, allowAudio: Bool) {
        if allow && !allowed { checks.expectConnection(at: ProcessInfo.processInfo.systemUptime) }
        allowed = allow
        // A device can linger in Core Audio after the radio is switched off.
        // Permission denial alone still allows audio-only detection.
        audioAllowed = allowAudio
        if !allowAudio { audio.removeAll() }
        if allow {
            if connectNote == nil {
                connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                    selector: #selector(didConnect(_:device:)))
            }
            updateDevice()
        } else {
            connectNote?.unregister()
            connectNote = nil
            pending = nil
            records.removeAll()
            paired = []
            refresh("蓝牙暂不可用", force: true)
        }
        scheduleCheck()
        refreshAudio()
    }

    func expectConnection() {
        checks.expectConnection(at: ProcessInfo.processInfo.systemUptime)
        scheduleCheck()
    }

    // Keep the old fallback rate when the system didn't install a listener.
    private func scheduleCheck() {
        guard allowed, !paused else {
            timer?.invalidate()
            timer = nil
            return
        }
        let period = checks.interval(at: ProcessInfo.processInfo.systemUptime,
            paired: !paired.isEmpty, connected: connected, connecting: pending != nil,
            hasNotifications: connected ? disconnectNote != nil : connectNote != nil)
        if timer?.timeInterval == period { return }
        timer?.invalidate()
        let backup = Timer(timeInterval: period, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.paired.isEmpty { self.updateDevice() }
            else { self.refresh("蓝牙状态检查") }
        }
        backup.tolerance = period * 0.12
        RunLoop.main.add(backup, forMode: .common)
        timer = backup
    }

    func updateDevice() {
        guard allowed, !paused else { return }
        let list = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        var devices = [Headset: IOBluetoothDevice]()
        for item in list {
            guard let model = BudsModel.identify(item.name), let address = item.addressString,
                  Target.bytes(of: address) != nil else { continue }
            devices[Headset(model, address: address)] = item
        }
        let old = paired
        records = devices
        paired = devices.keys.sorted {
            let a = devices[$0]?.recentAccessDate() ?? .distantPast
            let b = devices[$1]?.recentAccessDate() ?? .distantPast
            return a == b ? ($0.address ?? "") < ($1.address ?? "") : a > b
        }
        if let pinned, records[pinned] == nil { self.pinned = nil }
        if let pending, records[pending] == nil { self.pending = nil }
        refresh("更新配对设备", force: paired != old)
    }

    func pin(_ item: Headset?) {
        guard pending == nil, item == nil || item.flatMap({ records[$0] }) != nil else { return }
        pinned = item
        refresh("切换耳机", force: true)
    }

    /// A strong, unambiguous packet may change the idle target. It can never
    /// interrupt a connection, override a pin or create a pairing.
    func follow(_ item: Headset) -> Bool {
        guard !connected, pinned == nil || pinned == item, pending == nil || pending == item else { return false }
        if item.address == nil { return paired.isEmpty }
        guard records[item] != nil else { return false }
        if item != selected { refresh("识别到附近的耳机", preferred: item) }
        return !connected && selected == item
    }

    @objc private func didConnect(_ token: IOBluetoothUserNotification, device dev: IOBluetoothDevice) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.allowed, !self.paused, BudsModel.identify(dev.name) != nil,
                  dev.isPaired() else { return }
            self.checks.expectConnection(at: ProcessInfo.processInfo.systemUptime)
            self.updateDevice()
        }
    }

    @objc private func didDisconnect(_ token: IOBluetoothUserNotification, device dev: IOBluetoothDevice) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.device?.addressString == dev.addressString,
                  let model = self.selected?.model, !dev.isConnected() else { return }
            self.disconnectNote?.unregister()
            self.disconnectNote = nil
            self.detached = (model, ProcessInfo.processInfo.systemUptime)
            self.audio.remove(model)
            self.refresh("蓝牙断开事件")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.refreshAudio()
            }
        }
    }

    private func refreshAudio() {
        guard !paused, audioAllowed else { return }
        AudioOutputs.check { [weak self] in self?.audioChanged($0) }
    }

    private func audioChanged(_ value: Set<BudsModel>) {
        guard !paused, audioAllowed else { return }
        audio = value
        if let (model, time) = detached, allowed, ProcessInfo.processInfo.systemUptime - time < 1.4 {
            audio.remove(model)
        }
        refresh("音频设备事件")
    }

    private func refresh(_ source: String, preferred: Headset? = nil, force: Bool = false) {
        guard !paused else { return }
        let linked = Set(paired.compactMap { records[$0]?.isConnected() == true ? $0.address : nil })
        let next = Headset.select(paired: paired, linked: linked, audio: audio,
                                  current: preferred ?? selected, pinned: pending ?? pinned)
        let linkedNow = next?.address.map(linked.contains) == true
        let audible = next?.matchesAudio(audio, paired: paired) == true
        let live = linkedNow || audible
        let newDevice = next.flatMap { records[$0] }
        let changed = next != selected || live != connected || device !== newDevice
        if !linkedNow || newDevice !== device {
            disconnectNote?.unregister()
            disconnectNote = nil
        }
        selected = next
        device = newDevice
        if connected && !live { checks.expectConnection(at: ProcessInfo.processInfo.systemUptime) }
        connected = live
        if live { pending = nil }
        if linkedNow, disconnectNote == nil {
            disconnectNote = device?.register(forDisconnectNotification: self,
                                              selector: #selector(didDisconnect(_:device:)))
        }
        if changed || force { onChange(source) }
        // The burst expires even when the connection state never changes.
        scheduleCheck()
    }

    func connect(to target: Headset) {
        guard pending == nil else { return }
        refresh("检查目标耳机")
        if connected { return }
        guard allowed, selected == target, let device, device.isPaired(),
              BudsModel.identify(device.name) == target.model,
              device.addressString == target.address else { onFailure(); return }
        pending = target
        expectConnection()
        let status = device.openConnection(self, withPageTimeout: 0x3000, authenticationRequired: true)
        if status != kIOReturnSuccess { finishAttempt() }
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let device, self.pending?.address == device.addressString else { return }
            self.refresh("手动连接完成")
            if status != kIOReturnSuccess { self.finishAttempt() }
        }
    }

    func finishAttempt() {
        guard pending != nil else { return }
        pending = nil
        refresh("检查连接结果")
        if !connected { onFailure() }
    }
}
