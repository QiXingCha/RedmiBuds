import XCTest
@testable import BudsCore

final class BudsCoreTests: XCTestCase {
    let packet: [UInt8] = [0xfe, 0xdc, 0xba, 0, 2, 0, 10, 0, 9, 2, 1, 0x20, 4, 7, 100, 0xdf, 0xff, 0xef]
    let fields: [UInt8] = [0,0x40,0x33,1,2,3,0x21,1,2]

    func testTargetNamesAndAddresses() {
        XCTAssertTrue(Target.matches("REDMI Buds 8 Pro"))
        XCTAssertTrue(Target.matches("LE-Redmi buds 8 Pro"))
        XCTAssertFalse(Target.matches("Redmi Buds 8 Pro Max"))
        XCTAssertFalse(Target.matches("REDMI Buds 8"))
        XCTAssertFalse(Target.matches(nil))
        let mac = Target.bytes(of: "02-01-02-AA-BB-CC")
        XCTAssertTrue(Target.matches(address: mac, data: [[0x44, 0xcc, 0xbb, 0xaa, 0x02, 0x01, 0x02]]))
        XCTAssertFalse(Target.matches(address: mac, data: [[1,2,3,4,5,6]]))
        XCTAssertNil(Target.bytes(of: "00:00:00:00:00:00"))
        XCTAssertNil(Target.bytes(of: "AA:bb:cc:00"))
    }

    func testAddressRequiresSixHexPairsWithOneConsistentSeparator() {
        let bytes: [UInt8] = [2, 1, 2, 170, 187, 204]
        XCTAssertEqual(Target.bytes(of: "02:01:02:aa:Bb:cC"), bytes)
        XCTAssertEqual(Target.bytes(of: "02-01-02-AA-BB-CC"), bytes)
        for malformed in ["02:01:02-AA-BB-CC", "02:01:02::AA:BB:CC", "02-01-02-AA-BB-CC-",
                          ":02:01:02:AA:BB:CC", "+2:01:02:AA:BB:CC", "02:01:02:AA:BB:XX",
                          "02:01:02:AA:BB:CC:output", "FF:FF:FF:FF:FF:FF"] {
            XCTAssertNil(Target.bytes(of: malformed), malformed)
        }
    }

    func testBatteryRequiresOneCompleteRecordAndAValidRemainder() {
        let record: [UInt8] = [4, 7, 60, 55, 0xff]
        func read(_ fields: [UInt8]) -> Levels? {
            var reader = InfoReader(sequence: 9)
            return reader.consume([0xfe, 0xdc, 0xba, 0, 2, 0, UInt8(fields.count + 2), 0, 9] + fields + [0xef])
        }
        XCTAssertEqual(read([2, 1, 42] + record + [2, 88, 5]), Levels([60, 55, 255]))
        XCTAssertNil(read(record + [0]))
        XCTAssertNil(read(record + [4, 1, 2]))
        XCTAssertNil(read(record + [4, 7, 10, 20, 30]))
        XCTAssertNil(read([2, 7, 50] + record))
    }

    func testCachedAddressMatchesOnlyWithinOneField() throws {
        let mac: [UInt8] = [0, 0, 0, 0xe8, 0x41, 0xc7]
        let matcher = try XCTUnwrap(AddressMatcher(mac))
        XCTAssertNil(AddressMatcher(nil))
        XCTAssertNil(AddressMatcher(Array(mac.dropLast())))
        for order in [mac, Array(mac.reversed())] {
            let field = Data([0x10, 0x11] + order + [0x12]).dropFirst()
            XCTAssertTrue(matcher.matches(field, branded: false))
            XCTAssertTrue(matcher.matches(field, branded: true))
            XCTAssertFalse(matcher.matches(Data(order.prefix(4)), branded: false))
            XCTAssertFalse(matcher.matches(Data(order.suffix(2)), branded: false))
        }
        for suffix in [Data(mac.suffix(3)), Data(mac.suffix(3).reversed())] {
            XCTAssertFalse(matcher.matches(suffix, branded: false))
            XCTAssertTrue(matcher.matches(suffix, branded: true))
        }
        let repeated = try XCTUnwrap(AddressMatcher([1, 2, 3, 7, 7, 7]))
        XCTAssertFalse(repeated.matches(Data([7, 7, 7]), branded: true))
        XCTAssertTrue(repeated.matches(Data([7, 7, 7, 3, 2, 1]), branded: true))
    }

    func testFragmentationAtEveryByte() {
        for split in packet.indices {
            var reader = InfoReader(sequence: 9)
            XCTAssertNil(reader.consume(Array(packet[..<split])))
            let levels = reader.consume(Array(packet[split...]))
            XCTAssertEqual(levels?.left?.percent, 100)
            XCTAssertEqual(levels?.right?.percent, 95)
            XCTAssertEqual(levels?.right?.charging, true)
            XCTAssertNil(levels?.caseLevel)
        }
    }

    func testRejectsMalformedAndOldFrames() {
        for position in [0,3,4,5,7,8,9,12,13,17] {
            var reader = InfoReader(sequence: 9)
            var invalid = packet
            invalid[position] = 0x9f
            XCTAssertNil(reader.consume(invalid))
            XCTAssertNotNil(reader.consume(packet))
        }
        var reader = InfoReader(sequence: 9)
        XCTAssertNotNil(reader.consume([0xfe,0,1,2] + packet + packet))
        XCTAssertEqual(reader.request, [0xfe,0xdc,0xba,0xc0,2,0,5,9,255,255,255,255,0xef])
    }

    func testFastPairFlagsAndSentinels() {
        let hint = PairHint(fields + [0x33,0x80,100,255])
        XCTAssertEqual(hint?.show, true)
        XCTAssertEqual(hint?.levels?.left?.percent, 0)
        XCTAssertEqual(hint?.levels?.left?.charging, true)
        XCTAssertNil(hint?.levels?.caseLevel)
        XCTAssertEqual(PairHint(fields + [0x34,90,91,92])?.show, false)
        XCTAssertNil(PairHint(fields + [0x33,102,100,255]))
        XCTAssertNil(PairHint(fields + [0x33,1,2]))
        XCTAssertNil(PairHint([0,0x33,80]))
        XCTAssertNil(PairHint(fields))
        XCTAssertNil(Levels([255,127,255]))
    }

    func testFastPairSlicesAndTruncatedFields() throws {
        let bytes = fields + [0x34, 0xff, 0x80, 72]
        let field = Data([0x17, 0x27] + bytes).dropFirst(2)
        let hint = try XCTUnwrap(PairHint(field))
        XCTAssertEqual(hint, PairHint(bytes))
        XCTAssertFalse(hint.show)
        XCTAssertEqual(hint.levels, Levels(bytes.suffix(3)))
        XCTAssertNil(hint.levels?.left)
        XCTAssertEqual(hint.levels?.right?.charging, true)
        for size in 0..<field.count { XCTAssertNil(PairHint(field.prefix(size))) }
        XCTAssertNil(PairHint(Data(bytes + [0x33, 10, 20, 30])))
        XCTAssertNil(PairHint(Data(bytes + [0x11])))
        XCTAssertNil(PairHint(Data(bytes + [0x11, 7])), "重复的 salt 字段不能作为开盖信号")
    }

    func testBurstAndConnectionTransition() {
        var gate = Presence()
        XCTAssertEqual(gate.observe(at: 0, showFlag: nil), .nearby)
        XCTAssertEqual(gate.observe(at: 1, showFlag: true), .none)
        XCTAssertEqual(gate.setConnected(true, at: 2), .connected)
        XCTAssertEqual(gate.setConnected(true, at: 3), .none)
        XCTAssertEqual(gate.observe(at: 22, showFlag: true), .none)
        XCTAssertEqual(gate.setConnected(false, at: 24), .closed)
        XCTAssertEqual(gate.observe(at: 25, showFlag: nil), .none)
        XCTAssertEqual(gate.observe(at: 38, showFlag: nil), .nearby)
        for t in 39...100 { XCTAssertEqual(gate.observe(at: Double(t), showFlag: nil), .none) }
    }

    func testDismissAndExplicitReopen() {
        var gate = Presence()
        XCTAssertEqual(gate.observe(at: 1, showFlag: true), .nearby)
        gate.dismiss(at: 2)
        XCTAssertEqual(gate.setConnected(true, at: 3), .none)
        XCTAssertTrue(gate.connected)
        XCTAssertEqual(gate.setConnected(false, at: 4), .closed)
        XCTAssertEqual(gate.observe(at: 5, showFlag: false), .closed)
        XCTAssertEqual(gate.observe(at: 6, showFlag: nil), .none)
        XCTAssertEqual(gate.observe(at: 8, showFlag: true), .nearby)
    }

    func testLearningRejectsAmbiguityAndBackgroundDevices() {
        let noise = UUID(), buds = UUID(), second = UUID()
        for ambiguous in [true,false] {
            var learn = Learning()
            for stage in Learning.Stage.allCases {
                XCTAssertEqual(learn.stage, stage)
                learn.sample(noise, rssi: -28, elapsed: 2, compatible: true)
                if stage == .firstOpen || stage == .secondOpen {
                    learn.sample(buds, rssi: -44, elapsed: 1, compatible: true)
                    learn.sample(second, rssi: ambiguous ? -33 : -80, elapsed: 1, compatible: true)
                }
                _ = learn.advance()
            }
            XCTAssertEqual(learn.result, ambiguous ? nil : buds)
        }
    }
}
