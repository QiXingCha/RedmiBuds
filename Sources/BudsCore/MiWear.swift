public enum NoiseMode: UInt8 {
    case off, cancellation, transparency
}

/// F3 replies and F4 notifications use the same list of length-prefixed
/// settings. Reject a partial list or conflicting values, even after 000B.
private func noiseSetting(_ fields: ArraySlice<UInt8>) -> (NoiseMode, UInt8)? {
    var remaining = fields
    var value: (NoiseMode, UInt8)?
    while let length = remaining.first {
        let size = Int(length)
        guard size >= 2, remaining.count > size else { return nil }
        let record = remaining.dropFirst().prefix(size)
        if record.prefix(2).elementsEqual([0, 11]) {
            guard value == nil, size == 4,
                  let mode = NoiseMode(rawValue: record[record.startIndex + 2]) else { return nil }
            value = (mode, record[record.startIndex + 3])
        }
        remaining = remaining.dropFirst(size + 1)
    }
    return value
}

/// Keep the stream buffer for the life of the channel. A notification may be
/// split across two reads, even when there is no command in flight.
public struct MiWearStream {
    public struct Frame {
        fileprivate let type: UInt8
        fileprivate let opcode: UInt8
        fileprivate let body: [UInt8]

        /// Acknowledge MIWEAR device notifications only, never configuration
        /// replies. Notifications can be older than a pending user action.
        public var acknowledgement: [UInt8]? {
            guard type == 0xc7, let sequence = body.first else { return nil }
            return [0xfe, 0xdc, 0xba, 0, opcode, 0, 2, 0, sequence, 0xef]
        }

        /// Only a hint to re-read F3. A delayed notification is not proof
        /// that the most recent user request succeeded.
        public var noiseHint: (mode: NoiseMode, strength: UInt8)? {
            guard type == 0xc7, opcode == 0xf4 else { return nil }
            return noiseSetting(body.dropFirst())
        }
    }

    private var buffer: [UInt8] = []
    public init() {}

    public mutating func consume(_ bytes: [UInt8]) -> [Frame] {
        guard bytes.count < 16_384 else { buffer.removeAll(); return [] }
        buffer.append(contentsOf: bytes)
        var offset = 0
        var frames: [Frame] = []
        while offset + 7 <= buffer.count {
            guard buffer[offset] == 0xfe, buffer[offset+1] == 0xdc, buffer[offset+2] == 0xba
            else { offset += 1; continue }
            let length = Int(buffer[offset+5]) * 256 + Int(buffer[offset+6])
            guard (1...4096).contains(length) else { offset += 1; continue }
            let end = offset + 7 + length
            guard end < buffer.count else { break }
            guard buffer[end] == 0xef else { offset += 1; continue }
            frames.append(Frame(type: buffer[offset+3], opcode: buffer[offset+4],
                                body: Array(buffer[(offset+7)..<end])))
            offset = end + 1
        }
        buffer.removeFirst(offset)
        return frames
    }
}

public struct MiWearReader {
    public enum Command {
        case battery, noise, setNoise(NoiseMode, strength: UInt8)

        fileprivate var opcode: UInt8 {
            switch self {
            case .battery: return 2
            case .noise: return 0xf3
            case .setNoise: return 0xf2
            }
        }

        fileprivate var payload: [UInt8] {
            switch self {
            case .battery: return [255, 255, 255, 255]
            case .noise: return [0, 11]
            case .setNoise(let mode, let strength):
                let limit: UInt8 = mode == .cancellation ? 19 : mode == .transparency ? 2 : 0
                return [4, 0, 11, mode.rawValue, min(strength, limit)]
            }
        }
    }

    public enum Reply {
        case battery(Levels), noise(NoiseMode, strength: UInt8), acknowledged, rejected
    }

    private var stream = MiWearStream()
    private let sequence: UInt8
    private let command: Command

    public init(_ command: Command, sequence: UInt8) {
        self.command = command
        self.sequence = sequence
    }

    public var request: [UInt8] {
        let payload = command.payload
        return [0xfe, 0xdc, 0xba, 0xc0, command.opcode, 0, UInt8(payload.count + 1), sequence]
            + payload + [0xef]
    }

    public func reply(to frame: MiWearStream.Frame) -> Reply? {
        guard frame.type == 0 || frame.type == 4, frame.opcode == command.opcode,
              frame.body.count >= 2, frame.body[1] == sequence else { return nil }
        if frame.body[0] != 0 {
            if case .battery = command { return nil }
            return .rejected
        }
        let fields = frame.body.dropFirst(2)
        switch command {
        case .battery: return InfoReader.decode(fields).map(Reply.battery)
        case .setNoise: return fields.isEmpty ? .acknowledged : nil
        case .noise:
            guard let (mode, strength) = noiseSetting(fields) else { return nil }
            return .noise(mode, strength: strength)
        }
    }

    public mutating func consume(_ bytes: [UInt8]) -> Reply? {
        let frames = stream.consume(bytes)
        return frames.compactMap { reply(to: $0) }.last
    }
}
