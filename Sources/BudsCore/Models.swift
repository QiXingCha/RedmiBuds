import Foundation

/// Exact advertised product names and regulatory numbers. A model number is
/// not a Bluetooth address, a peripheral UUID or a Fast Pair model ID.
public struct BudsModel: Hashable, Sendable {
    public let name: String
    public let code: String?
    private init(_ name: String, _ code: String? = nil) {
        self.name = name
        self.code = code
    }

    public static let redmi8Pro = Self("REDMI Buds 8 Pro", "M2535E1")
    public static let catalog: [Self] = [
        .redmi8Pro, Self("REDMI Buds 8", "M2544E1"),
        Self("REDMI Buds 8 Lite", "M2539E1"), Self("REDMI Buds 8 Active", "M2537E1"),
        Self("REDMI Buds 6 Pro", "M2430E1"), Self("REDMI Buds 6", "M2429E1"),
        Self("REDMI Buds 6 Lite", "M2349E1"), Self("REDMI Buds 6 Play", "M2420E1"),
        Self("REDMI Buds 6 Active", "M2344E1"), Self("REDMI Buds 5 Pro", "M2317E1"),
        Self("REDMI Buds 5", "M2316E1"), Self("REDMI Buds 5C", "M2349E1"), Self("REDMI Buds 5A"),
        Self("REDMI Buds 4 Pro", "M2132E1"), Self("REDMI Buds 4", "M2137E1"),
        Self("REDMI Buds 4 Lite", "M2231E1"), Self("REDMI Buds 4 Active", "M2232E1"),
        Self("REDMI Buds 3 Pro", "TWSEJ01ZM"), Self("REDMI Buds 3"), Self("REDMI Buds 3 Lite"),
        Self("Xiaomi Buds 6", "M2540E1"), Self("Xiaomi Buds 5 Pro Wi-Fi", "M2438E1"),
        Self("Xiaomi Buds 5 Pro", "M2437E1"), Self("Xiaomi Buds 5", "M2341E1"),
        Self("Xiaomi Buds 4 Pro", "M2126E1"), Self("Xiaomi Buds 4"),
        Self("Xiaomi Buds 3T Pro", "M2115E1"), Self("Xiaomi Buds 3", "M2111E1")
    ]

    private static let shared = Self("REDMI Buds 6 Lite / 5C", "M2349E1")
    private static let labels: [String: Self] = {
        var map = [String: Self]()
        for model in catalog {
            let name = key(model.name)
            map[name] = model
            if name.hasPrefix("redmibuds") { map["红米" + name.dropFirst(5)] = model }
            if name.hasPrefix("xiaomibuds") { map["小米" + name.dropFirst(6)] = model }
            if let code = model.code {
                map[key(code)] = code == shared.code ? shared : model
            }
        }
        return map
    }()

    private static func key(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    public static func identify(_ name: String?) -> Self? {
        guard let name, !name.isEmpty, name.utf8.count <= 96 else { return nil }
        if name == redmi8Pro.name { return .redmi8Pro }
        let value = key(name)
        if let exact = labels[value] { return exact }
        // Only the common radio transport markers are optional. Do not use
        // substring matching: "8", "8 Pro" and unrelated accessories differ.
        for marker in ["ble", "le"] {
            if value.hasPrefix(marker), let m = labels[String(value.dropFirst(marker.count))] { return m }
            if value.hasSuffix(marker), let m = labels[String(value.dropLast(marker.count))] { return m }
        }
        return nil
    }

    public func agrees(with other: Self) -> Bool {
        self == other || ((self == Self.shared || other == Self.shared) && code == other.code)
    }
}

/// The address is used only in memory. A Core Audio or unpaired advertisement
/// can identify a model without identifying a particular paired device.
public struct Headset: Hashable, Sendable {
    public let model: BudsModel
    public let address: String?
    public init(_ model: BudsModel, address: String? = nil) {
        self.model = model
        self.address = address
    }

    public func distinguishingSuffix(in devices: [Self]) -> String? {
        guard let bytes = Target.bytes(of: address) else { return nil }
        let others = devices.compactMap { $0 != self && $0.model == model ? Target.bytes(of: $0.address) : nil }
        guard !others.isEmpty else { return nil }
        for count in 2...bytes.count {
            let suffix = bytes.suffix(count)
            if !others.contains(where: { $0.suffix(count) == suffix }) {
                return suffix.map { String(format: "%02X", $0) }.joined()
            }
        }
        return nil
    }

    /// An audio label may be a shared model number. Check which paired
    /// records match that label, even if their full product names differ.
    public func matchesAudio(_ audio: Set<BudsModel>, paired: [Self]) -> Bool {
        audio.contains { label in
            guard label.agrees(with: model) else { return false }
            if address == nil { return true }
            return !paired.contains { $0 != self && label.agrees(with: $0.model) }
        }
    }

    /// Paired devices arrive in descending order of last use. Preserve the
    /// current choice on a tie, but let a live connection win over idle buds.
    public static func select(paired: [Self], linked: Set<String>, audio: Set<BudsModel>,
                              current: Self?, pinned: Self?) -> Self? {
        if let pinned, paired.contains(pinned) { return pinned }
        func choose(_ list: [Self]) -> Self? {
            if let current, list.contains(current) { return current }
            return list.first
        }
        if let live = choose(paired.filter { $0.address.map(linked.contains) == true }) { return live }
        if let match = choose(paired.filter { $0.matchesAudio(audio, paired: paired) }) { return match }
        // Audio alone can still identify a model without identifying its address.
        if let sound = audio.min(by: { $0.name < $1.name }) { return Self(sound) }
        guard let idle = choose(paired) else { return nil }
        // On a cold start, two idle records with the same model are not a
        // reliable choice for "Connect". Wait for a packet with an address,
        // a connection event, or an explicit selection in the menu.
        if idle != current, paired.contains(where: { $0 != idle && $0.model.agrees(with: idle.model) }) {
            return Self(idle.model)
        }
        return idle
    }
}

/// Match a packet against the whole paired list before applying any manual
/// selection. A duplicate name or a shared vendor suffix must not pick a peer.
public struct BeaconMatcher {
    public enum Match: Equatable { case found(Headset), anonymous, conflict }
    private let paired: [Headset]
    private var addresses = AddressIndex()

    public init(_ paired: [Headset]) {
        self.paired = paired
        for (index, item) in paired.enumerated() {
            if let bytes = Target.bytes(of: item.address) {
                addresses.insert(bytes, index: index)
            }
        }
    }

    public func identify<Fields: Collection>(name: BudsModel?, maker: Data, services: Fields,
                                             branded: Bool) -> Match where Fields.Element == Data {
        if paired.isEmpty { return name.map { .found(Headset($0)) } ?? .anonymous }
        var hits = AddressIndex.Hits()
        addresses.scan(maker, branded: branded, hits: &hits)
        for field in services {
            addresses.scan(field, branded: branded, hits: &hits)
        }
        if let index = hits.full ?? hits.suffix {
            guard index >= 0, name?.agrees(with: paired[index].model) != false else { return .conflict }
            return .found(paired[index])
        }
        guard let name else { return .anonymous }
        var match: Headset?
        for item in paired where item.model.agrees(with: name) {
            guard match == nil else { return .conflict }
            match = item
        }
        return match.map(Match.found) ?? .conflict
    }
}
