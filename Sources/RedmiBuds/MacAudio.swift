import AudioToolbox
import BudsCore
import CoreAudio
import Foundation

/// One route change can notify the device list, default output and both
/// volume properties together. Coalesce only reads, never user commands.
@MainActor
final class OutputNotifications {
    private var pending: Bool?
    private var deliver: ((Bool) -> Void)?

    init(_ deliver: @escaping (Bool) -> Void) { self.deliver = deliver }

    func receive(discover: Bool) {
        guard deliver != nil else { return }
        if let pending {
            self.pending = pending || discover
            return
        }
        pending = discover
        DispatchQueue.main.async { [weak self] in
            guard let self, let pending = self.pending else { return }
            self.pending = nil
            self.deliver?(pending)
        }
    }

    func cancel() { deliver = nil; pending = nil }
}

/// Only the default *output* and the matched device's main output controls
/// are used. No input, alert-device, per-channel or playback changes.
struct MacAudio: OutputHardware {
    private typealias Key = AudioObjectPropertyAddress
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private static func key(_ selector: AudioObjectPropertySelector, output: Bool = false) -> Key {
        Key(mSelector: selector, mScope: output ? kAudioDevicePropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }
    private let devices = key(kAudioHardwarePropertyDevices)
    private let current = key(kAudioHardwarePropertyDefaultOutputDevice)
    private let mute = key(kAudioDevicePropertyMute, output: true)
    private let volumes = [key(kAudioDevicePropertyVolumeScalar, output: true),
                           key(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true)]

    private func number<T: Numeric>(_ id: AudioObjectID, _ property: Key, as: T.Type) -> T? {
        var key = property, value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(id, &key, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    private func number(_ id: AudioObjectID, _ property: Key) -> UInt32? {
        number(id, property, as: UInt32.self)
    }

    private func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var key = Self.key(selector), result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: result))
        guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    private func writable(_ id: AudioObjectID, _ property: Key) -> Bool {
        var key = property, flag = DarwinBoolean(false)
        return AudioObjectHasProperty(id, &key) &&
            AudioObjectIsPropertySettable(id, &key, &flag) == noErr && flag.boolValue
    }

    private func set<T: Numeric>(_ value: T, on id: AudioObjectID, _ property: Key) -> Bool {
        guard writable(id, property) else { return false }
        var key = property
        return withUnsafeBytes(of: value) { bytes in
            AudioObjectSetPropertyData(id, &key, 0, nil, UInt32(bytes.count), bytes.baseAddress!) == noErr
        }
    }

    func deviceIDs() -> [AudioObjectID] {
        var key = devices, size: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.stride
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr,
              size > 0, Int(size) % stride == 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / stride))
    }

    func name(_ id: AudioObjectID) -> String? { string(id, kAudioObjectPropertyName) }

    private func headphone(_ id: AudioObjectID) -> HeadphoneOutput? {
        guard let transport: UInt32 = number(id, Self.key(kAudioDevicePropertyTransportType)),
              transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
              number(id, Self.key(kAudioDevicePropertyDeviceIsAlive)) == 1,
              number(id, Self.key(kAudioDevicePropertyDeviceCanBeDefaultDevice, output: true)) == 1,
              let model = BudsModel.identify(name(id)),
              let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
        return HeadphoneOutput(id: id, uid: uid, model: model)
    }

    func headphones() -> [HeadphoneOutput] { deviceIDs().compactMap(headphone) }

    private func volumeControl(_ id: AudioObjectID) -> (Key, Float)? {
        for key in volumes where writable(id, key) {
            if let value = number(id, key, as: Float.self), (0...1).contains(value) { return (key, value) }
        }
        return nil
    }

    func read(_ device: HeadphoneOutput?) -> OutputState {
        guard let id: UInt32 = number(system, current), id != kAudioObjectUnknown else {
            return OutputState(device: device)
        }
        var state = OutputState(currentID: id)
        guard let device, headphone(device.id) == device else {
            state.currentName = name(id)
            return state
        }
        state.device = device
        if id == device.id {
            state.volume = volumeControl(id)?.1
            if writable(id, mute), let value: UInt32 = number(id, mute) { state.muted = value != 0 }
        } else {
            state.canSwitch = writable(system, current)
            state.currentName = name(id)
        }
        return state
    }

    func write(_ change: OutputChange, to device: HeadphoneOutput) -> Bool {
        switch change {
        case .volume(let value):
            guard let (key, _) = volumeControl(device.id) else { return false }
            return set(value, on: device.id, key)
        case .mute(let enabled): return set(UInt32(enabled ? 1 : 0), on: device.id, mute)
        case .useHeadphones: return set(device.id, on: system, current)
        }
    }

    @MainActor func observe(_ device: HeadphoneOutput?, change: @escaping @MainActor (Bool) -> Void) -> () -> Void {
        let updates = OutputNotifications(change)
        var removals: [() -> Void] = []
        func listen(_ id: AudioObjectID, _ property: Key, discover: Bool = false) {
            var key = property
            let listener: AudioObjectPropertyListenerBlock = { _, _ in
                // Every listener below is explicitly installed on .main.
                MainActor.assumeIsolated { updates.receive(discover: discover) }
            }
            guard AudioObjectHasProperty(id, &key),
                  AudioObjectAddPropertyListenerBlock(id, &key, .main, listener) == noErr else { return }
            removals.append { AudioObjectRemovePropertyListenerBlock(id, &key, .main, listener) }
        }
        listen(system, devices, discover: true)
        listen(system, current, discover: true)
        if let device {
            listen(device.id, mute)
            for property in volumes { listen(device.id, property) }
        }
        return {
            updates.cancel()
            removals.forEach { $0() }
        }
    }
}
