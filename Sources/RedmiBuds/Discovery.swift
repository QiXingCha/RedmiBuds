import Foundation
import CoreBluetooth
import BudsCore

/// The scanner, manager and caches all live on a private serial queue. Only
/// matching signals or samples for an active calibration go to the UI thread.
private final class BeaconScanner: NSObject, CBCentralManagerDelegate {
    private let worker = DispatchQueue(label: "local.redmibuds.radio", qos: .userInitiated)
    private var central: CBCentralManager!
    private let filter = AdvertisementFilter()
    private weak var receiver: Discovery?

    func start(_ receiver: Discovery) {
        self.receiver = receiver
        worker.async {
            self.central = CBCentralManager(delegate: self, queue: self.worker,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    func update(active: Bool, window: Learning.Window?, learned: UUID?, selected: Headset?, paired: [Headset]) {
        worker.async {
            self.filter.configure(active: active, window: window, learned: learned,
                                  selected: selected, paired: paired)
            self.applyMode()
        }
    }

    func linked() {
        worker.async { [self] in
            if self.filter.linked(at: ProcessInfo.processInfo.systemUptime) {
                DispatchQueue.main.async { [weak self] in self?.receiver?.onAssociation() }
            }
        }
    }

    func forget() {
        worker.async {
            self.filter.forget()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        if state != .poweredOn { filter.resetScan() }
        applyMode()
        DispatchQueue.main.async { [weak self] in self?.receiver?.stateChanged(state) }
    }

    private func applyMode() {
        guard let central, central.state == .poweredOn else { return }
        if filter.scanning {
            // Do not schedule periodic stop/start gaps. The first packet after
            // a short close/reopen is useful even for an already known peer.
            if !central.isScanning {
                central.scanForPeripherals(withServices: nil,
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            }
        } else if central.isScanning {
            central.stopScan()
            filter.resetScan()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData ad: [String: Any], rssi RSSI: NSNumber) {
        let strength = RSSI.intValue
        guard filter.scanning, (-100 ... -1).contains(strength) else { return }
        let id = peripheral.identifier
        guard let event = filter.process(ad, id: id, strength: strength, at: ProcessInfo.processInfo.systemUptime,
                                         systemName: peripheral.name) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let receiver = self?.receiver else { return }
            switch event {
            case .sample(let target, let window):
                receiver.sample(id, strength, for: target, window: window)
            case .signal(let target, let hint):
                guard receiver.enabled && !receiver.isLearning else { return }
                receiver.onSignal(target, hint)
            }
        }
    }
}

final class Discovery {
    private let scanner = BeaconScanner()
    private var ready = false
    private var linked = false
    private var selected: Headset?
    private var paired: [Headset] = []
    // The original 8 Pro keeps its existing preference on upgrade. Do not put
    // a Bluetooth address in preferences, or reuse a signal across models.
    private var learnedKey: String {
        guard let model = selected?.model, model != .redmi8Pro else { return "learnedID" }
        return "learnedID." + model.name
    }
    var canLearn: Bool {
        guard let selected, selected.address != nil else { return false }
        return paired.filter { $0.model.agrees(with: selected.model) }.count == 1
    }
    private var learnedID: UUID? {
        guard canLearn else { return nil }
        return UserDefaults.standard.string(forKey: learnedKey).flatMap(UUID.init(uuidString:))
    }
    var hasLearned: Bool { learnedID != nil }
    var enabled = true { didSet { configure() } }
    var onState: (CBManagerState) -> Void = { _ in }
    var onSignal: (Headset, PairHint?) -> Void = { _, _ in }
    var onStep: (Learning.Stage, Int) -> Void = { _,_ in }
    var onFinished: (Bool) -> Void = { _ in }
    var onAssociation: () -> Void = {}
    private var learning: Learning?
    private var elapsed = 0
    private var clock: Timer?
    var isLearning: Bool { learning != nil }

    func start() {
        configure()
        scanner.start(self)
    }

    func update(selected: Headset?, paired: [Headset], connected: Bool) {
        if connected && !linked && selected == self.selected { scanner.linked() }
        let changed = selected != self.selected
        linked = connected
        self.selected = selected
        self.paired = paired
        if changed || !canLearn { stopLearning() }
        configure()
    }

    private func configure() {
        scanner.update(active: enabled && !linked, window: learning?.window(elapsed: elapsed), learned: learnedID,
                       selected: selected, paired: paired)
    }

    fileprivate func stateChanged(_ state: CBManagerState) {
        ready = state == .poweredOn
        if !ready { stopLearning() }
        onState(state)
    }

    fileprivate func sample(_ id: UUID, _ strength: Int, for target: Headset, window: Learning.Window) {
        guard target == selected, learning?.window(elapsed: elapsed) == window else { return }
        learning?.sample(id, rssi: strength, elapsed: elapsed, compatible: true)
    }

    func beginLearning() {
        guard ready, !isLearning, canLearn else { return }
        learning = Learning()
        elapsed = 0
        configure()
        onStep(.baseline, Learning.Stage.baseline.duration)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func tick() {
        guard var current = learning else { return }
        let previous = current.window(elapsed: elapsed)
        elapsed += 1
        if elapsed >= current.stage.duration {
            if !current.advance() {
                let result = current.result
                if let result {
                    UserDefaults.standard.set(result.uuidString, forKey: learnedKey)
                }
                stopLearning()
                onFinished(result != nil)
                return
            }
            elapsed = 0
            learning = current
        }
        if current.window(elapsed: elapsed) != previous { configure() }
        onStep(current.stage, current.stage.duration - elapsed)
    }

    func stopLearning() {
        guard isLearning else { return }
        clock?.invalidate()
        clock = nil
        learning = nil
        configure()
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: learnedKey)
        scanner.forget()
        configure()
    }
}
