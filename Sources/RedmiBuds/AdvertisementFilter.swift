import Foundation
import CoreBluetooth
import BudsCore

/// Queue-confined filtering. No CBPeripheral retention or UI dispatch.
final class AdvertisementFilter {
    enum Event: Equatable {
        case signal(Headset, PairHint?)
        case sample(Headset, Learning.Window)
    }
    // Bridge CoreBluetooth keys to Swift strings once per scanner.
    private let localNameKey = CBAdvertisementDataLocalNameKey
    private let serviceDataKey = CBAdvertisementDataServiceDataKey
    private let manufacturerDataKey = CBAdvertisementDataManufacturerDataKey
    private let serviceUUIDsKey = CBAdvertisementDataServiceUUIDsKey
    private let fastPairID = CBUUID(string: "FE2C")
    private let headsetServices = [CBUUID(string: "FD2D"), CBUUID(string: "AF00")]
    private let miServiceID = CBUUID(string: "FE95")
    private var selected: Headset?
    private var paired: [Headset] = []
    private var matcher = BeaconMatcher([])
    private var canAssociate: Bool { paired.count == 1 && learned == nil && association.confirmed == nil }
    private var learned: UUID?
    private var association = Association()
    private var enabled = true
    private var window: Learning.Window?
    private var learning: Bool { window != nil }
    private var sampled = Set<UUID>()
    private var delivered = [Headset: (time: TimeInterval, hint: PairHint?)]()
    private var names = NameCache()
    var scanning: Bool { enabled || learning }

    func resetScan() {
        sampled.removeAll(keepingCapacity: true)
        delivered.removeAll(keepingCapacity: true)
        names.clearMisses()
    }

    func forget() {
        sampled.removeAll(keepingCapacity: true)
        association = Association()
        delivered.removeAll(keepingCapacity: true)
    }

    func linked(at now: TimeInterval) -> Bool {
        enabled && !learning && learned == nil && paired.count == 1 && association.linked(at: now)
    }

    func configure(active: Bool, window: Learning.Window?, learned: UUID?, selected: Headset?, paired: [Headset]) {
        if self.selected != selected || self.paired != paired || self.learned != learned {
            forget()
            if self.paired != paired { matcher = BeaconMatcher(paired) }
        }
        if active != enabled || window != self.window {
            delivered.removeAll(keepingCapacity: true)
            sampled.removeAll(keepingCapacity: true)
        }
        self.enabled = active
        self.window = window
        self.learned = learned
        self.selected = selected
        self.paired = paired
    }

    func process(_ ad: [String: Any], id: UUID, strength: Int, at now: TimeInterval,
                 systemName: @autoclosure () -> String?) -> Event? {
        guard scanning, (-100 ... -1).contains(strength) else { return nil }
        let local = ad[localNameKey] as? String
        let name = names.model(id, local: local, at: now, systemName: systemName())
        if let window, !window.accepts(strength) || sampled.contains(id) { return nil }
        let known = learned == id || association.confirmed == id
        guard known || name != nil || !paired.isEmpty else { return nil }
        let data = ad[serviceDataKey] as? [CBUUID:Data] ?? [:]
        let fastPair = data.isEmpty ? nil : data[fastPairID]
        // Keep weak Fast Pair closes and learning samples. Other weak packets
        // only matter when an anonymous device can still be associated.
        let associationOnly = strength < -81 && !learning && fastPair == nil
        if associationOnly && !canAssociate { return nil }
        let maker = ad[manufacturerDataKey] as? Data ?? Data()
        let services = ad[serviceUUIDsKey] as? [CBUUID] ?? []
        guard known || name != nil || !maker.isEmpty || !data.isEmpty || !services.isEmpty else { return nil }
        // A sole FE2C entry cannot also carry an FD2D, AF00 or FE95 key.
        // Keep the independent service UUID list and manufacturer checks.
        let otherData = data.count > (fastPair == nil ? 0 : 1)
        let budsService = (otherData || !services.isEmpty) &&
            headsetServices.contains { (otherData && data[$0] != nil) || services.contains($0) }
        let xiaomi = maker.withUnsafeBytes { bytes in
            bytes.count >= 2 && ((bytes[0] == 0x8f && bytes[1] == 0x03) ||
                                 (bytes[0] == 0x17 && bytes[1] == 0x27))
        }
        let branded = budsService || xiaomi || (otherData && data[miServiceID] != nil)
        let candidate = budsService || (xiaomi && maker.count >= 12)
        if associationOnly && !candidate { return nil }
        let target: Headset
        switch matcher.identify(name: name, maker: maker, services: data.values, branded: branded) {
        case .conflict: return nil
        case .found(let item): target = item
        case .anonymous:
            guard let selected else { return nil }
            if !known && !learning {
                guard canAssociate else { return nil }
                if candidate || fastPair.flatMap({ PairHint($0) })?.show == true {
                    association.sample(id, strength: strength, at: now)
                }
                return nil
            }
            guard known || branded || fastPair != nil else { return nil }
            target = selected
        }
        if let window {
            guard target == selected else { return nil }
            sampled.insert(id)
            return .sample(target, window)
        }
        let hint = fastPair.flatMap { PairHint($0) }
        guard hint?.show == false || strength >= -81 else { return nil }
        // A plain packet carries no new lid or charge information. Do not
        // let it erase a recent hint and defeat coalescing on the next packet.
        if let last = delivered[target], now - last.time < 0.8,
           hint == nil || hint == last.hint { return nil }
        delivered[target] = (now, hint)
        return .signal(target, hint)
    }
}
