import Foundation

public enum Target {
    /// The model with a verified read-only MIWEAR frame and 3D artwork.
    public static let name = BudsModel.redmi8Pro.name

    public static func matches(_ name: String?) -> Bool {
        BudsModel.identify(name) == .redmi8Pro
    }

    public static func bytes(of address: String?) -> [UInt8]? {
        guard let address, address.utf8.count == 17,
              let separator = address.dropFirst(2).first, separator == "-" || separator == ":" else { return nil }
        let parts = address.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(6)
        for part in parts {
            guard part.utf8.count == 2, part.allSatisfy(\.isHexDigit),
                  let byte = UInt8(part, radix: 16) else { return nil }
            bytes.append(byte)
        }
        guard bytes.contains(where: { $0 != bytes[0] }) else { return nil }
        return bytes
    }

    /// Some earbuds include their classic address in service or manufacturer data.
    public static func matches(address: [UInt8]?, data: [[UInt8]], branded: Bool = false) -> Bool {
        guard let matcher = AddressMatcher(address) else { return false }
        return data.contains { matcher.matches(Data($0), branded: branded) }
    }
}

/// A new local name can identify a peripheral even during the cooldown
/// between reads of its system name. Some packets omit the name entirely.
public struct NameCache {
    private var named = [UUID: BudsModel]()
    private var checked = [UUID: (time: TimeInterval, local: String?)]()
    private var order = [UUID]()
    private var oldest = 0
    private static let capacity = 512

    public init() {}

    public mutating func matches(_ id: UUID, local: String?, at now: TimeInterval,
                                 systemName: @autoclosure () -> String?) -> Bool {
        model(id, local: local, at: now, systemName: systemName()) != nil
    }

    public mutating func model(_ id: UUID, local: String?, at now: TimeInterval,
                               systemName: @autoclosure () -> String?) -> BudsModel? {
        let previous = checked[id]
        if let local, local != previous?.local, let model = BudsModel.identify(local) {
            cacheModel(model, id: id)
            remember(id, at: now, local: local)
            return model
        }
        if let cached = named[id] { return cached }
        if let previous, now - previous.time < 4 {
            if let local, local != previous.local { checked[id] = (previous.time, local) }
            return nil
        }
        remember(id, at: now, local: local ?? previous?.local)
        let system = systemName()
        guard system != local, let model = BudsModel.identify(system) else { return nil }
        cacheModel(model, id: id)
        return model
    }

    private mutating func cacheModel(_ model: BudsModel, id: UUID) {
        if named.count >= 128 && named[id] == nil {
            // A discarded positive must never be mistaken for a recent miss.
            named.removeAll(keepingCapacity: true)
            clearMisses()
        }
        named[id] = model
    }

    /// Evict one old identifier at a time. Clearing everything when a crowd
    /// fills the cache causes a burst of name reads for unrelated devices.
    private mutating func remember(_ id: UUID, at time: TimeInterval, local: String?) {
        if checked.updateValue((time, local), forKey: id) != nil { return }
        if order.count < Self.capacity {
            order.append(id)
        } else {
            checked.removeValue(forKey: order[oldest])
            order[oldest] = id
            oldest = (oldest + 1) % Self.capacity
        }
    }

    public mutating func clearMisses() {
        checked.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        oldest = 0
    }
}

/// Scan each field once, regardless of the number of paired devices.
/// Keys retain the complete 48 or 24 bits. A separate last-byte table
/// skips dictionary lookups for bytes that cannot end a known pattern.
struct AddressIndex {
    private var full = [UInt64: Int]()
    private var suffix = [UInt64: Int]()
    private var endings = [UInt8](repeating: 0, count: 256)

    struct Hits {
        var full: Int?
        var suffix: Int?
    }

    // A shared pattern or two distinct matches are ambiguous. Repeated
    // instances of the same device (including reversed bytes) count once.
    private static func combine(_ old: Int?, _ index: Int) -> Int {
        old == nil || old == index ? index : -1
    }

    mutating func insert(_ bytes: [UInt8], index: Int) {
        for order in [bytes, Array(bytes.reversed())] {
            let key = order.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            full[key] = Self.combine(full[key], index)
            endings[Int(order[5])] |= 1
        }
        let tail = Array(bytes.suffix(3))
        guard Set(tail).count > 1 else { return }
        for order in [tail, Array(tail.reversed())] {
            let key = order.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            suffix[key] = Self.combine(suffix[key], index)
            endings[Int(order[2])] |= 2
        }
    }

    func scan(_ field: Data, branded: Bool, hits: inout Hits) {
        guard field.count >= (branded ? 3 : 6) else { return }
        field.withUnsafeBytes { bytes in
            // Assemble keys only for plausible endings. A full address is
            // two bounded, unaligned loads, including on sliced Data.
            for i in (branded ? 2 : 5)..<bytes.count {
                let flags = endings[Int(bytes[i])]
                if flags & 1 != 0, i >= 5 {
                    let head = bytes.loadUnaligned(fromByteOffset: i - 5, as: UInt32.self).bigEndian
                    let tail = bytes.loadUnaligned(fromByteOffset: i - 1, as: UInt16.self).bigEndian
                    if let index = full[(UInt64(head) << 16) | UInt64(tail)] {
                        hits.full = Self.combine(hits.full, index)
                    }
                }
                if branded, flags & 2 != 0, hits.full == nil {
                    let key = UInt64(bytes[i - 2]) << 16 | UInt64(bytes[i - 1]) << 8 | UInt64(bytes[i])
                    if let index = suffix[key] { hits.suffix = Self.combine(hits.suffix, index) }
                }
            }
        }
    }
}

public struct AddressMatcher {
    private var index = AddressIndex()

    public init?(_ address: [UInt8]?) {
        guard let address, address.count == 6 else { return nil }
        index.insert(address, index: 0)
    }

    public func matches(_ packet: Data, branded: Bool) -> Bool {
        var hits = AddressIndex.Hits()
        index.scan(packet, branded: branded, hits: &hits)
        return hits.full != nil || hits.suffix != nil
    }
}

/// Correlate a short-range, otherwise anonymous headset beacon with two
/// separate paired audio connections. All records live only in memory.
public struct Association {
    private struct Burst {
        var since: TimeInterval
        var last: TimeInterval
        var peak: Int
    }
    private var seen = [UUID: Burst]()
    private var previous: UUID?
    private var lastLink: TimeInterval?
    public private(set) var confirmed: UUID?
    public init() {}

    public mutating func sample(_ id: UUID, strength: Int, at now: TimeInterval) {
        guard (-100 ... -1).contains(strength) else { return }
        if let entry = seen[id], now - entry.last < 3.5 {
            seen[id] = Burst(since: entry.since, last: now, peak: max(entry.peak, strength))
        } else {
            if seen.count >= 64 { seen = seen.filter { now - $0.value.last < 10 } }
            guard seen.count < 64 else { return }
            seen[id] = Burst(since: now, last: now, peak: strength)
        }
    }

    @discardableResult
    public mutating func linked(at now: TimeInterval) -> Bool {
        guard confirmed == nil, lastLink.map({ now - $0 > 5 }) ?? true else { return false }
        let earliest = lastLink ?? -.infinity
        lastLink = now
        let eligible = seen.filter { _, burst in
            burst.peak >= -65 && burst.since > earliest && now - burst.since <= 8 && now - burst.last < 4
        }
        guard eligible.count == 1, let id = eligible.keys.first else {
            previous = nil
            return false
        }
        if previous == id { confirmed = id }
        previous = id
        return confirmed != nil
    }
}

/// Coalesce advertisements, IOBluetooth callbacks and Core Audio events.
/// All times are monotonic seconds. A single nearby appearance cannot
/// repeatedly summon a dismissed card while earbuds keep broadcasting.
public struct Presence {
    public enum Action: Equatable { case nearby, connected, closed, none }
    public private(set) var connected = false
    private var lastSeen: TimeInterval?
    private var lastShowFlag = false
    private var closedAt: TimeInterval?
    private var lastConnection: TimeInterval?
    private var lastPopup: TimeInterval?
    private var dismissed: TimeInterval?

    public init() {}

    public mutating func resetSignals() {
        lastSeen = nil
        lastShowFlag = false
        closedAt = nil
    }

    public mutating func dismiss(at now: TimeInterval) {
        dismissed = now
    }

    public mutating func observe(at now: TimeInterval, showFlag: Bool?) -> Action {
        if showFlag == false {
            let shouldHide = closedAt == nil && !connected
            closedAt = now
            lastShowFlag = false
            lastSeen = now
            return shouldHide ? .closed : .none
        }
        // With continuous reports, a short quiet period after a genuine
        // disconnection is enough. A still-advertising case stays suppressed.
        let freshAfterDisconnect = !connected && lastConnection != nil &&
            (lastSeen.map { now - $0 >= 3.5 } ?? true)
        let reappeared = freshAfterDisconnect || (lastSeen.map { now - $0 >= 10 } ?? true)
        let opened = showFlag == true && !lastShowFlag
        if reappeared { lastShowFlag = false }
        lastSeen = now
        if showFlag == true { lastShowFlag = true }
        if let closedAt, !opened && !reappeared && now - closedAt < 12 { return .none }
        let explicitReopen = opened && closedAt != nil
        closedAt = nil
        guard (opened || reappeared), !connected else { return .none }
        if !explicitReopen {
            if let lastPopup, now - lastPopup < 10 { return .none }
            if let lastConnection, now - lastConnection < 0.8 { return .none }
        }
        if let dismissed, now - dismissed < 8 && !explicitReopen { return .none }
        dismissed = nil
        lastPopup = now
        lastConnection = nil
        return .nearby
    }

    public mutating func setConnected(_ value: Bool, at now: TimeInterval) -> Action {
        guard value != connected else { return .none }
        connected = value
        if value {
            lastConnection = now
            if let dismissed, now - dismissed < 10 { return .none }
            return .connected
        }
        // Do not re-arm the proximity trigger merely because audio disconnected.
        // The case may keep broadcasting after the link drops.
        lastConnection = now
        lastPopup = nil
        dismissed = nil
        return .closed
    }
}

/// Learn an anonymous BLE identity only after two isolated, close-range
/// appearances separated by two silent baseline windows. Never guess by RSSI.
public struct Learning {
    public enum Stage: CaseIterable {
        case baseline, firstOpen, close, secondOpen
        public var duration: Int {
            switch self {
            case .baseline: return 7
            case .close: return 12
            default: return 9
            }
        }
    }

    public private(set) var stage: Stage = .baseline
    private var excluded = Set<UUID>()
    private var first = Set<UUID>()
    private var second = Set<UUID>()
    public init() {}

    /// Each identifier can contribute at most once per sampling window.
    public enum Window: Sendable {
        case exclude, firstOpen, settling, secondOpen

        public func accepts(_ strength: Int) -> Bool {
            guard (-110 ... -1).contains(strength) else { return false }
            switch self {
            case .exclude: return true
            case .settling: return false
            case .firstOpen, .secondOpen: return strength >= -68
            }
        }
    }

    public func window(elapsed: Int) -> Window {
        switch stage {
        case .baseline: return .exclude
        case .close: return elapsed >= 7 ? .exclude : .settling
        case .firstOpen: return .firstOpen
        case .secondOpen: return .secondOpen
        }
    }

    public mutating func sample(_ id: UUID, rssi: Int, elapsed: Int, compatible: Bool) {
        let current = window(elapsed: elapsed)
        guard compatible, current.accepts(rssi) else { return }
        switch current {
        case .exclude: excluded.insert(id)
        case .settling: break
        case .firstOpen: first.insert(id)
        case .secondOpen: second.insert(id)
        }
    }

    public mutating func advance() -> Bool {
        switch stage {
        case .baseline: stage = .firstOpen
        case .firstOpen: stage = .close
        case .close: stage = .secondOpen
        case .secondOpen: return false
        }
        return true
    }

    public var result: UUID? {
        let matches = first.intersection(second).subtracting(excluded)
        return matches.count == 1 ? matches.first : nil
    }
}
