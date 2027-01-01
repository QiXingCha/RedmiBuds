import Foundation

public struct Cell: Equatable {
    public let percent: Int
    public let charging: Bool

    public init?(_ byte: UInt8) {
        let level = Int(byte & 0x7f)
        guard level <= 100 else { return nil }
        percent = level
        charging = byte & 0x80 != 0
    }
}

public struct Levels: Equatable {
    public let left: Cell?
    public let right: Cell?
    public private(set) var caseLevel: Cell?
    public let combined: Cell?
    let fromSystem: Bool

    public init?<Bytes: RandomAccessCollection>(_ bytes: Bytes) where Bytes.Element == UInt8, Bytes.Index == Int {
        guard bytes.count == 3 else { return nil }
        let start = bytes.startIndex
        left = Cell(bytes[start])
        right = Cell(bytes[start + 1])
        caseLevel = Cell(bytes[start + 2])
        combined = nil
        fromSystem = false
        if left == nil && right == nil && caseLevel == nil { return nil }
    }

    /// Accept only the connected record for this model and address. Some
    /// reports contain just a single main level. Never invent L/R from it.
    public init?(systemReport: Data, address: String, model: BudsModel? = nil) {
        guard let expected = Target.bytes(of: address),
              let root = try? JSONSerialization.jsonObject(with: systemReport) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [Any] else { return nil }
        // An unrelated record with a different shape must not invalidate
        // the entire report. Validate each headset's fields independently.
        for case let controller as [String: Any] in controllers {
            guard let connected = controller["device_connected"] as? [Any] else { continue }
            for case let entry as [String: Any] in connected {
                for (name, raw) in entry {
                    guard let values = raw as? [String: Any],
                          let found = BudsModel.identify(name), model?.agrees(with: found) != false,
                          Target.bytes(of: values["device_address"] as? String) == expected else { continue }
                    func cell(_ component: String) -> Cell? {
                        guard let text = values["device_batteryLevel" + component] as? String else { return nil }
                        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if value.hasSuffix("%") { value.removeLast() }
                        value = value.trimmingCharacters(in: .whitespaces)
                        guard value.allSatisfy(\.isNumber), let percent = UInt8(value), percent <= 100 else {
                            return nil
                        }
                        return Cell(percent)
                    }
                    let l = cell("Left"), r = cell("Right"), box = cell("Case")
                    let main = (l == nil && r == nil) ? cell("Main") : nil
                    guard l != nil || r != nil || box != nil || main != nil else { continue }
                    left = l
                    right = r
                    caseLevel = box
                    combined = main
                    fromSystem = true
                    return
                }
            }
        }
        return nil
    }

    public var summary: String {
        [("左", left), ("右", right), ("盒", caseLevel), ("耳机", combined)].compactMap { label, value in
            value.map { "\(label) \($0.percent)%\($0.charging ? " ⚡" : "")" }
        }.joined(separator: "    ")
    }

    /// Only combine responses for the same device in one read cycle. Keep
    /// the ear data and refresh cadence of the primary source unchanged.
    public func includingCase(from other: Levels?) -> Levels {
        var result = self
        if let other, let box = other.caseLevel,
           caseLevel == nil || (fromSystem && !other.fromSystem) {
            result.caseLevel = box
        }
        return result
    }
}

/// Google Fast Pair service data (FE2C). Walk the fields, never search for a
/// magic byte inside a variable-length account filter or a three-byte model ID.
public struct PairHint: Equatable {
    public let show: Bool
    public let levels: Levels?

    public init?<Bytes: RandomAccessCollection>(_ data: Bytes) where Bytes.Element == UInt8, Bytes.Index == Int {
        guard data.count > 3, data.first == 0 else { return nil }
        var index = data.startIndex + 1
        var hasFilter = false
        var hasSalt = false
        var battery: (Bool, Bytes.SubSequence)?
        while index < data.endIndex {
            let header = Int(data[index])
            let count = header >> 4, type = header & 15
            index += 1
            guard count > 0, index + count <= data.endIndex else { return nil }
            switch type {
            case 0, 2:
                if hasFilter || index != data.startIndex + 2 { return nil }
                hasFilter = true
            case 1:
                guard !hasSalt, count == 1 || count == 2 else { return nil }
                hasSalt = true
            case 3, 4:
                guard count == 3, battery == nil else { return nil }
                battery = (type == 3, data[index..<(index + count)])
            default: break
            }
            index += count
        }
        guard hasFilter, hasSalt, let (visible, values) = battery,
              values.allSatisfy({ $0 & 0x7f <= 100 || $0 & 0x7f == 127 }) else { return nil }
        show = visible
        levels = Levels(values)
    }
}

/// Read-only device info request for the already-paired MIWEAR service.
/// Do not assume a channel number or modify any device settings.
public struct InfoReader {
    private var reader: MiWearReader
    public init(sequence: UInt8) { reader = MiWearReader(.battery, sequence: sequence) }
    public var request: [UInt8] { reader.request }
    public mutating func consume(_ bytes: [UInt8]) -> Levels? {
        guard case .battery(let levels) = reader.consume(bytes) else { return nil }
        return levels
    }

    static func decode(_ fields: ArraySlice<UInt8>) -> Levels? {
        var start = fields.startIndex
        var battery: ArraySlice<UInt8>?
        while start < fields.endIndex {
            let size = Int(fields[start])
            let next = start + 1 + size
            guard size >= 1, next <= fields.endIndex else { return nil }
            if fields[start + 1] == 7 {
                guard size == 4, battery == nil else { return nil }
                battery = fields[(start+2)..<next]
            }
            start = next
        }
        return battery.flatMap { Levels($0) }
    }
}
