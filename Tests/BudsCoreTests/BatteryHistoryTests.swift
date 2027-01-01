import XCTest
@testable import BudsCore

final class BatteryHistoryTests: XCTestCase {
    private let normal = Levels([86, 92, 74])!
    private let charging = Levels([0, 228, 255])!

    func testOnlyConfirmedSamplesAreLoggedWithoutChangingPacing() {
        var watch = BatteryWatch()
        XCTAssertNil(watch.history.nearestIndex(to: 0.5))
        let date = Date(timeIntervalSince1970: 1000)
        watch.receive(normal, at: 0, date: date)
        XCTAssertNil(watch.nextInterval)
        XCTAssertEqual(watch.history.samples.first?.date, date)
        XCTAssertEqual(watch.history.position(of: watch.history.samples[0]), 0.5)
        XCTAssertNil(watch.levels(at: 90))
        XCTAssertNil(watch.configure(showPercentage: true, threshold: .twenty, at: 91))
        watch.miss(at: 92)
        XCTAssertEqual(watch.history.samples.map(\.levels), [normal])
        XCTAssertEqual(watch.nextInterval, 300)
        XCTAssertEqual(watch.receive(charging, at: 97)?.part, .left)
        XCTAssertEqual(watch.history.samples.map(\.joinsPrevious), [false, false])
        XCTAssertEqual(watch.nextInterval, 60)
        for keep in [true, false] {
            watch.clear(keepWarning: keep)
            XCTAssertTrue(watch.history.samples.isEmpty)
            watch.receive(normal, at: 100)
        }
    }

    func testNearestUsesTimeNotSampleNumberAndHandlesAPausedClock() {
        var watch = BatteryWatch()
        for t in [0.0, 10, 20, 120, 480, 841] {
            watch.receive(normal, at: t, date: Date(timeIntervalSince1970: 900 - t))
        }
        let history = watch.history
        XCTAssertEqual(history.duration, 841)
        XCTAssertEqual(history.samples.map(\.joinsPrevious), [false, true, true, true, true, false])
        XCTAssertNil(history.nearestIndex(to: .nan))
        XCTAssertEqual(history.nearestIndex(to: -1), 0)
        XCTAssertEqual(history.nearestIndex(to: 2), 5)
        XCTAssertEqual(history.nearestIndex(to: 0.5), 4)
        XCTAssertEqual(history.nearestIndex(to: 70 / 841), 3)
        for (i, sample) in history.samples.enumerated() {
            XCTAssertEqual(history.nearestIndex(to: history.position(of: sample)), i)
        }
        watch.receive(charging, at: 841)
        XCTAssertEqual(watch.history.samples.count, 6)
        XCTAssertEqual(watch.history.samples.last?.levels, charging)
        watch.receive(normal, at: 4)
        XCTAssertEqual(watch.history.samples.count, 1)
    }

    func testMissingAndCombinedLevelsNeverCreateIndividualSamples() throws {
        let data = Data(#"{"SPBluetoothDataType":[{"device_connected":[{"REDMI Buds 8 Pro":{"device_address":"01-02-03-04-05-06","device_batteryLevelMain":"67%"}}]}]}"#.utf8)
        let combined = try XCTUnwrap(Levels(systemReport: data, address: "01-02-03-04-05-06"))
        var watch = BatteryWatch()
        watch.receive(combined, at: 0)
        XCTAssertEqual(watch.history.parts, [.combined])
        watch.receive(charging, at: 60)
        XCTAssertEqual(watch.history.parts, [.left, .right, .combined])
        watch.receive(normal, at: 120)
        XCTAssertEqual(watch.history.parts, [.left, .right, .combined, .box])
        let main = try XCTUnwrap(watch.history.extremes(for: .combined))
        XCTAssertEqual(main.low.index, 0)
        XCTAssertEqual(main.high.index, 0)
        XCTAssertEqual(main.high.percent, 67)
        XCTAssertEqual(watch.history.extremes(for: .left)?.low.index, 1)
        XCTAssertNil(BatteryHistory.Part.left.cell(in: combined))
        XCTAssertNil(BatteryHistory.Part.combined.cell(in: charging))
        XCTAssertEqual(BatteryHistory.Part.right.cell(in: charging)?.percent, 100)
        XCTAssertEqual(BatteryHistory.Part.right.cell(in: charging)?.charging, true)
        XCTAssertEqual(BatteryHistory.Part.left.cell(in: charging)?.percent, 0)
    }

    func testExtremesUseLatestTiesAndSkipGapsAndMissingParts() throws {
        var watch = BatteryWatch()
        XCTAssertNil(watch.history.extremes(for: .box))
        watch.receive(charging, at: 0)
        watch.receive(normal, at: 60)
        watch.miss(at: 120)
        watch.receive(charging, at: 180)
        watch.receive(normal, at: 600)
        watch.receive(Levels([255, 255, 128 + 87])!, at: 660)

        let left = try XCTUnwrap(watch.history.extremes(for: .left))
        XCTAssertEqual(left.part, .left)
        XCTAssertEqual(left.low.index, 2)
        XCTAssertEqual(left.low.percent, 0)
        XCTAssertEqual(left.high.index, 3)
        XCTAssertEqual(left.high.percent, 86)
        XCTAssertEqual(watch.history.extremes(for: .right)?.high.percent, 100)
        XCTAssertEqual(watch.history.extremes(for: .box)?.high.percent, 87)
        XCTAssertEqual(watch.history.extremes(for: .box)?.low.index, 3)
        XCTAssertNil(watch.history.extremes(for: .combined))
    }

    func testPartsAndExtremesMatchRetainedSamplesAfterReplacementEvictionAndReset() {
        var watch = BatteryWatch()
        let single = Levels([255, 10, 255])!
        for i in 0..<600 {
            let time = Double(i * 2)
            watch.receive(i % 275 == 0 ? normal : single, at: time)
            if i % 9 == 0 { watch.receive(charging, at: time) }
            let history = watch.history
            let expected = BatteryHistory.Part.allCases.filter { part in
                history.samples.contains { part.cell(in: $0.levels) != nil }
            }
            XCTAssertEqual(history.parts, expected)
            XCTAssertEqual(history.extremes(for: .box) != nil, expected.contains(.box))
        }
        let snapshot = watch.history
        watch.receive(single, at: 0)
        XCTAssertEqual(watch.history.parts, [.right])
        XCTAssertNil(watch.history.extremes(for: .left))
        XCTAssertEqual(snapshot.parts, [.left, .right, .box])
        XCTAssertEqual(snapshot.extremes(for: .box)?.low.index, 550 - 360)
    }

    func testHistoryIsBoundedAndDropsObsoleteComponents() {
        var watch = BatteryWatch()
        watch.receive(normal, at: 0)
        for i in 1...1000 { watch.receive(charging, at: Double(i)) }
        XCTAssertEqual(watch.history.samples.count, 240)
        XCTAssertEqual(watch.history.samples.first?.time, 761)
        XCTAssertEqual(watch.history.samples.last?.time, 1000)
        XCTAssertEqual(watch.history.parts, [.left, .right])
    }
}

extension BatteryHistoryTests {
    func testChangeUsesOnlyMatchingEndpointsEvenAcrossAGap() {
        var watch = BatteryWatch()
        watch.receive(normal, at: 0)
        watch.miss(at: 60)
        watch.receive(charging, at: 120)
        let first = watch.history.samples[0], last = watch.history.samples[1]
        XCTAssertFalse(last.joinsPrevious)
        XCTAssertEqual(last.change(for: .left, relativeTo: first), -86)
        XCTAssertEqual(last.change(for: .right, relativeTo: first), 8)
        XCTAssertEqual(first.change(for: .right, relativeTo: last), -8)
        XCTAssertEqual(first.change(for: .box, relativeTo: first), 0)
        XCTAssertNil(last.change(for: .box, relativeTo: first))
        XCTAssertNil(first.change(for: .box, relativeTo: last))
        XCTAssertNil(last.change(for: .combined, relativeTo: first))
    }

    func testPinnedReadingSurvivesIndexShiftsButNeverSnapsToAnotherTime() {
        var watch = BatteryWatch()
        XCTAssertNil(watch.history.index(at: 0))
        for i in 0..<240 { watch.receive(normal, at: Double(i * 2)) }
        XCTAssertEqual(watch.history.index(at: 2), 1)
        watch.receive(charging, at: 480)
        XCTAssertNil(watch.history.index(at: 0))
        XCTAssertNil(watch.history.index(at: 3))
        XCTAssertNil(watch.history.index(at: .nan))
        XCTAssertNil(watch.history.index(at: 481))
        for (i, sample) in watch.history.samples.enumerated() {
            XCTAssertEqual(watch.history.index(at: sample.time), i)
        }
        watch.receive(normal, at: 1)
        XCTAssertNil(watch.history.index(at: 2))
        watch.receive(charging, at: 1)
        XCTAssertEqual(watch.history.parts, [.left, .right])
    }
}
