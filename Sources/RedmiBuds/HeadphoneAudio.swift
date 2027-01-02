import BudsCore
import Combine
import Foundation

/// An audio object ID can be reused after reconnecting. Keep the UID for the
/// lifetime of the panel and check the pair again before every user action.
struct HeadphoneOutput: Equatable {
    let id: UInt32
    let uid: String
    let model: BudsModel

    fileprivate var address: [UInt8]? { Target.bytes(of: String(uid.prefix(17))) }

    static func resolve(_ headset: Headset, paired: [Headset], outputs: [Self]) -> Self? {
        guard let address = Target.bytes(of: headset.address), paired.contains(headset) else { return nil }
        let candidates = outputs.filter { $0.model.agrees(with: headset.model) }
        let exact = candidates.filter { $0.address == address }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        // Some transports have opaque UIDs. Only use a name when both the
        // paired record and the Bluetooth output are unambiguous.
        guard candidates.count == 1, let only = candidates.first, only.address == nil else { return nil }
        let ambiguous = paired.contains { other in
            other != headset && (other.model.agrees(with: headset.model) || other.model.agrees(with: only.model))
        }
        return ambiguous ? nil : only
    }
}

enum OutputChange: Equatable {
    case useHeadphones, volume(Float), mute(Bool)
}

struct OutputState: Equatable {
    var device: HeadphoneOutput?
    var currentID: UInt32?
    var currentName: String?
    var canSwitch = false
    // nil means that the device does not expose a writable control.
    var volume: Float?
    var muted: Bool?

    var isCurrent: Bool { device != nil && device?.id == currentID }

    func allows(_ change: OutputChange) -> Bool {
        guard device != nil, currentID != nil else { return false }
        switch change {
        case .useHeadphones: return !isCurrent && canSwitch
        case .volume(let value): return isCurrent && volume != nil && (0...1).contains(value)
        case .mute: return isCurrent && muted != nil
        }
    }
}

protocol OutputHardware {
    func headphones() -> [HeadphoneOutput]
    func read(_ device: HeadphoneOutput?) -> OutputState
    func write(_ change: OutputChange, to device: HeadphoneOutput) -> Bool
    @MainActor func observe(_ device: HeadphoneOutput?, change: @escaping @MainActor (Bool) -> Void) -> () -> Void
}

/// The normal connection watcher stays read-only. Only a visible control
/// panel needs volume/mute listeners, and only a button/slider calls apply.
@MainActor
final class HeadphoneAudio: ObservableObject {
    @Published private(set) var state = OutputState()
    @Published private(set) var switching = false
    @Published private(set) var error: String?
    @Published private(set) var presets: VolumePresets
    private let preferences: UserDefaults?
    private let hardware: OutputHardware
    private let confirmationDelay: Duration
    private var headset: Headset?
    private var paired = [Headset]()
    private var removeListeners: (() -> Void)?
    private var confirmation: Task<Void, Never>?
    private weak var activeDrag: VolumeDrag?

    init(hardware: OutputHardware = MacAudio(), confirmationDelay: Duration = .milliseconds(1500),
         preferences: UserDefaults? = nil) {
        self.hardware = hardware
        self.confirmationDelay = confirmationDelay
        self.preferences = preferences
        presets = VolumePresets(preferences: preferences)
    }

    deinit {
        removeListeners?()
        confirmation?.cancel()
    }

    func show(_ target: Headset?, paired: [Headset]) {
        guard let target, target.address == nil || paired.contains(target) else { stop(); return }
        guard headset != target || self.paired != paired else { return }
        // Revalidate the route synchronously before accepting input. Avoid
        // replacing an unchanged dashboard snapshot with an empty frame first.
        suspend()
        headset = target
        self.paired = paired
        reload()
    }

    func reload() { refresh(discover: true) }

    // Only explicit edits persist. Never store device identifiers or send
    // commands on save/reconnect. An open menu can outlive a device change.
    func rememberVolume(from displayed: OutputState, replacing old: Float? = nil) {
        guard headset != nil, displayed == state, let volume = displayed.volume,
              displayed.allows(.volume(volume)) else { return }
        updatePresets(presets.adding(volume, replacing: old))
    }

    func forgetVolume(_ level: Float) {
        updatePresets(presets.removing(level))
    }

    private func updatePresets(_ next: VolumePresets) {
        guard next != presets else { return }
        next.save(to: preferences)
        presets = next
    }

    func restoreVolume(_ level: Float, from displayed: OutputState) {
        guard presets.values.contains(level) else { return }
        activeDrag?.finish(commit: false)
        apply(.volume(level), from: displayed)
    }

    // The first event of a drag is synchronous. Cancel its trailing value
    // on suspension even if the same device returns before mouse-up.
    func adjustVolume(_ level: Float, from displayed: OutputState, during drag: VolumeDrag?) -> Float? {
        if activeDrag !== drag {
            activeDrag?.finish(commit: false)
            activeDrag = drag
        }
        guard headset != nil, state.device == displayed.device, state.isCurrent else {
            drag?.finish(commit: false)
            return nil
        }
        apply(.volume(level), from: displayed)
        if error != nil { drag?.finish(commit: false) }
        return state.device == displayed.device ? state.volume : nil
    }

    // Keep the last frame intact as the dashboard slides away. No listeners,
    // callbacks or writes remain active, and show() will revalidate the route.
    func suspend() {
        activeDrag?.finish(commit: false)
        activeDrag = nil
        removeListeners?()
        removeListeners = nil
        confirmation?.cancel()
        confirmation = nil
        headset = nil
        paired = []
        if switching { switching = false }
        if error != nil { error = nil }
    }

    func stop() {
        suspend()
        if state != OutputState() { state = OutputState() }
    }

    private func refresh(discover: Bool) {
        guard let headset else { return }
        var device = state.device
        if discover {
            // Without a paired address only show the Mac's default output.
            device = headset.address == nil ? nil :
                HeadphoneOutput.resolve(headset, paired: paired, outputs: hardware.headphones())
            removeListeners?()
            removeListeners = hardware.observe(device) { [weak self] devicesChanged in
                self?.refresh(discover: devicesChanged)
            }
        }
        let next = hardware.read(device)
        guard next != state else { return }
        if next.device != state.device || next.currentID != state.currentID || next.volume == nil {
            activeDrag?.finish(commit: false)
        }
        if next.isCurrent || next.device != state.device {
            confirmation?.cancel()
            confirmation = nil
            if switching { switching = false }
        }
        if error != nil { error = nil }
        state = next
    }

    func apply(_ change: OutputChange, from displayed: OutputState) {
        guard let headset, headset.address != nil, !switching, let device = displayed.device,
              state.device == device, state.currentID == displayed.currentID,
              displayed.allows(change) else { return }
        // Until a device-list notification arrives an opaque UID can silently
        // become ambiguous, including midway through a volume drag. Keep the
        // fast path for address-matched sliders and avoid reinstalling listeners.
        if change == .useHeadphones || device.address == nil {
            guard HeadphoneOutput.resolve(headset, paired: paired, outputs: hardware.headphones()) == device else {
                reload()
                return
            }
        }
        // A queued notification can lag behind a route change. Never apply
        // the last part of a drag to speakers or to a different pair of buds.
        let current = hardware.read(device)
        guard current.device == device, current.currentID == displayed.currentID,
              current.allows(change) else {
            refresh(discover: true)
            return
        }
        if error != nil { error = nil }
        // The slider and the device may report the same step repeatedly.
        // Use the just-validated value, never a potentially stale UI value.
        if case .volume(let volume) = change, current.volume == volume, current == state { return }
        guard hardware.write(change, to: device) else {
            refresh(discover: true)
            error = change == .useHeadphones ? "未能切换输出" : "未能调整声音"
            return
        }
        refresh(discover: false)
        guard change == .useHeadphones, !state.isCurrent else { return }
        // Core Audio may acknowledge the request before its default changes.
        // Wait for the property notification, then read once, never replay.
        switching = true
        confirmation = Task { [weak self, confirmationDelay] in
            try? await Task.sleep(for: confirmationDelay)
            guard !Task.isCancelled, let self else { return }
            self.refresh(discover: true)
            if self.switching {
                self.switching = false
                self.error = "未能切换输出"
            }
        }
    }

    #if DEBUG
    func simulate(_ snapshot: OutputState, presets: [Float] = []) {
        state = snapshot
        self.presets = VolumePresets(presets)
    }
    #endif
}
