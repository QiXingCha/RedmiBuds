import Foundation
import IOBluetooth
import BudsCore

enum MiWearEvent {
    case opened, data([UInt8]), failed(MiWearFailure)
}

enum MiWearFailure: Error, Equatable {
    case disconnected, service, opening, closed, write, timeout, rejected, busy
}

@MainActor
protocol MiWearTransport: AnyObject {
    var event: ((MiWearEvent) -> Void)? { get set }
    var isOpen: Bool { get }
    func open(refreshServices: Bool)
    func send(_ bytes: [UInt8]) -> Bool
    func close()
}

/// Each attempt owns its own delegate. A delayed SDP result from the same
/// device must not open a second channel after a retry or a device switch.
@MainActor
final class MiWearChannel: MiWearTransport {
    private let currentDevice: () -> IOBluetoothDevice?
    private let address: String
    private var attempt: RFCOMMAttempt?
    var event: ((MiWearEvent) -> Void)?
    var isOpen: Bool { attempt?.isOpen == true }

    init(address: String, currentDevice: @escaping () -> IOBluetoothDevice?) {
        self.address = address
        self.currentDevice = currentDevice
    }

    func open(refreshServices: Bool) {
        close()
        // Each new attempt uses the latest wrapper for the original target.
        // An existing attempt keeps its own delegate and identity checks.
        guard let device = currentDevice(), device.addressString == address else {
            event?(.failed(.disconnected))
            return
        }
        let next = RFCOMMAttempt(device: device, address: address)
        attempt = next
        next.event = event
        next.open(refreshServices: refreshServices)
    }

    func send(_ bytes: [UInt8]) -> Bool { attempt?.send(bytes) == true }

    func close() {
        attempt?.event = nil
        attempt?.close()
        attempt = nil
    }
}

@MainActor
private final class RFCOMMAttempt: NSObject, IOBluetoothRFCOMMChannelDelegate {
    private let device: IOBluetoothDevice
    private let address: String
    private var channel: IOBluetoothRFCOMMChannel?
    private var discovering = false
    var event: ((MiWearEvent) -> Void)?
    var isOpen: Bool { channel?.isOpen() == true }

    init(device: IOBluetoothDevice, address: String) {
        self.device = device
        self.address = address
    }

    private var valid: Bool {
        Target.matches(device.name) && address == device.addressString && device.isPaired() && device.isConnected()
    }

    func open(refreshServices: Bool) {
        guard valid else { event?(.failed(.disconnected)); return }
        if !refreshServices, let id = resolve() {
            open(id)
        } else {
            discovering = true
            if device.performSDPQuery(self) != kIOReturnSuccess {
                discovering = false
                event?(.failed(.service))
            }
        }
    }

    private func resolve() -> BluetoothRFCOMMChannelID? {
        guard let service = IOBluetoothSDPUUID(uuid16: 0xfd2d),
              let record = device.getServiceRecord(for: service) else { return nil }
        var id: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&id) == kIOReturnSuccess, (1...30).contains(id) else { return nil }
        return id
    }

    @objc nonisolated func sdpQueryComplete(_ dev: IOBluetoothDevice!, status: IOReturn) {
        guard let dev else { return }
        let source = ObjectIdentifier(dev)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.discovering, ObjectIdentifier(self.device) == source else { return }
            self.discovering = false
            guard status == kIOReturnSuccess, let id = self.resolve() else {
                self.event?(.failed(.service))
                return
            }
            self.open(id)
        }
    }

    private func open(_ id: BluetoothRFCOMMChannelID) {
        guard valid else { event?(.failed(.disconnected)); return }
        var result: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&result, withChannelID: id, delegate: self)
        guard status == kIOReturnSuccess, let result else { event?(.failed(.opening)); return }
        channel = result
        // A previously opened channel can be returned without a new callback.
        if result.isOpen() { event?(.opened) }
    }

    nonisolated func rfcommChannelOpenComplete(_ sender: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        guard let sender else { return }
        let source = ObjectIdentifier(sender)
        DispatchQueue.main.async { [weak self] in
            guard let self, let channel = self.channel, ObjectIdentifier(channel) == source else { return }
            self.event?(status == kIOReturnSuccess ? .opened : .failed(.opening))
        }
    }

    func send(_ bytes: [UInt8]) -> Bool {
        guard valid, let channel, channel.isOpen() else { return false }
        var data = bytes
        return data.withUnsafeMutableBytes { buffer in
            channel.writeAsync(buffer.baseAddress, length: UInt16(buffer.count), refcon: nil)
        } == kIOReturnSuccess
    }

    nonisolated func rfcommChannelData(_ sender: IOBluetoothRFCOMMChannel!, data ptr: UnsafeMutableRawPointer!,
                                       length count: Int) {
        guard let ptr, count > 0, count < 16_384 else { return }
        let bytes = Array(UnsafeRawBufferPointer(start: ptr, count: count))
        guard let sender else { return }
        let source = ObjectIdentifier(sender)
        DispatchQueue.main.async { [weak self] in
            guard let self, let channel = self.channel, ObjectIdentifier(channel) == source else { return }
            self.event?(.data(bytes))
        }
    }

    nonisolated func rfcommChannelClosed(_ sender: IOBluetoothRFCOMMChannel!) {
        guard let sender else { return }
        let source = ObjectIdentifier(sender)
        DispatchQueue.main.async { [weak self] in
            guard let self, let channel = self.channel, ObjectIdentifier(channel) == source else { return }
            self.channel = nil
            self.event?(.failed(.closed))
        }
    }

    func close() {
        discovering = false
        let previous = channel
        channel = nil
        _ = previous?.setDelegate(nil)
        _ = previous?.close()
    }
}
