import XCTest
import BudsCore

final class MiWearTests: XCTestCase {
    private let read: [UInt8] = [254,220,186,0,243,0,7,0,2,4,0,11,1,19,239]

    func testNoiseFragmentation() {
        for split in read.indices {
            var reader = MiWearReader(.noise, sequence: 2)
            XCTAssertEqual(reader.request, [254,220,186,192,243,0,3,2,0,11,239])
            XCTAssertNil(reader.consume(Array(read[..<split])))
            guard case .noise(.cancellation, 19) = reader.consume(Array(read[split...])) else {
                return XCTFail("模式读回失败")
            }
        }
    }

    func testSetAndAcknowledgement() {
        for (mode, limit) in [(NoiseMode.off, UInt8(0)), (.cancellation, 19), (.transparency, 2)] {
            var reader = MiWearReader(.setNoise(mode, strength: 255), sequence: 8)
            XCTAssertEqual(reader.request, [254,220,186,192,242,0,6,8,4,0,11,mode.rawValue,limit,239])
            guard case .acknowledged = reader.consume(read + [254,220,186,0,242,0,2,0,8,239])
            else { return XCTFail("写入确认失败") }
        }
    }

    func testRejectWrongCommandSequenceFieldAndMode() {
        for index in [3,4,8,9,10,11,12,14] {
            var reader = MiWearReader(.noise, sequence: 2)
            var bad = read
            bad[index] = 255
            XCTAssertNil(reader.consume(bad))
        }
        var reader = MiWearReader(.noise, sequence: 2)
        var failure = read
        failure[7] = 1
        guard case .rejected = reader.consume(failure) else { return XCTFail() }
    }
}

extension MiWearTests {
    func testFindsNoiseAmongSeveralConfigurationRecords() {
        var reader = MiWearReader(.noise, sequence: 2)
        let combined: [UInt8] = [254,220,186,4,243,0,15,0,2, 3,0,37,1, 4,0,11,2,1, 3,0,6,0,239]
        guard case .noise(.transparency, 1) = reader.consume(combined) else {
            return XCTFail("多字段回包应提取噪声配置")
        }
        var truncated = combined
        truncated[18] = 6
        XCTAssertNil(reader.consume(truncated))
        var duplicate = combined
        duplicate[11] = 11
        XCTAssertNil(reader.consume(duplicate))
    }

    func testNoiseNotificationIsAHintAndNotAReadReply() throws {
        // A device F4 follows a successful change. It can arrive in the same
        // callback as unrelated settings, or be split across callbacks.
        let note: [UInt8] = [254,220,186,199,244,0,6,3,4,0,11,2,0,239]
        let other: [UInt8] = [254,220,186,199,244,0,5,0,3,0,12,0,239]
        for split in note.indices {
            var stream = MiWearStream()
            let first = stream.consume(other + note.prefix(split))
            XCTAssertEqual(first.count, 1)
            XCTAssertNil(first.first?.noiseHint)
            let frame = try XCTUnwrap(stream.consume(Array(note.dropFirst(split))).first)
            XCTAssertEqual(frame.acknowledgement, [254,220,186,0,244,0,2,0,3,239])
            XCTAssertEqual(frame.noiseHint?.mode, .transparency)
            XCTAssertEqual(frame.noiseHint?.strength, 0)
            XCTAssertNil(MiWearReader(.noise, sequence: 3).reply(to: frame))
        }
    }

    func testIgnoresWrongOrCorruptNoiseNotifications() {
        let note: [UInt8] = [254,220,186,199,244,0,6,6,4,0,11,1,19,239]
        for index in [3,4,8,9,10,11] {
            var stream = MiWearStream()
            var corrupt = note
            corrupt[index] = 255
            XCTAssertNil(stream.consume(corrupt).first?.noiseHint)
            let valid = stream.consume(note).first
            XCTAssertEqual(valid?.noiseHint?.mode, .cancellation)
            XCTAssertEqual(valid?.noiseHint?.strength, 19)
        }
    }
}
