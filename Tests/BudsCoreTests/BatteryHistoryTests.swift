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

extension BatteryHistoryTests {
    func testWindowIncludesExactBoundaryAndUsesOriginalIndicesForEveryInteraction() throws {
        var watch = BatteryWatch()
        for time in [0.0, 599.5, 600, 840, 1560, 2400] {
            let levels = time < 600 ? normal : Levels([UInt8(time / 30), 99, 255])!
            // Simulate the wall clock being corrected in mid-session.
            watch.receive(levels, at: time, date: Date(timeIntervalSince1970: 8400 - time))
        }
        let history = watch.history
        let window = history.window(last: 1800)
        XCTAssertEqual(window.duration, 1800)
        XCTAssertEqual(window.parts, [.left, .right])
        XCTAssertEqual(window.samples.indices, 2..<6)
        XCTAssertNil(window.index(at: 599.5))
        XCTAssertNil(window.extremes(for: .box))
        XCTAssertEqual(window.extremes(for: .left)?.low.index, 2)
        XCTAssertEqual(window.extremes(for: .left)?.high.index, 5)
        XCTAssertEqual(window.extremes(for: .right)?.low.index, 5)
        XCTAssertEqual(window.nearestIndex(to: -1), 2)
        XCTAssertEqual(window.nearestIndex(to: 1), 5)
        XCTAssertEqual(window.nearestIndex(to: 0.5), 4)
        XCTAssertEqual(window.nearestIndex(to: 120.0 / 1800), 3)
        for i in window.samples.indices {
            let sample = history.samples[i]
            XCTAssertEqual(window.index(at: sample.time), i)
            XCTAssertEqual(window.nearestIndex(to: window.position(of: sample)), i)
        }
        XCTAssertEqual(history.window(last: 3600).samples, history.samples[...])
        XCTAssertEqual(history.parts, [.left, .right, .box])
        XCTAssertEqual(history.samples.count, 6)
    }

    func testWindowWithOneReadingDoesNotBridgeALongGap() {
        var watch = BatteryWatch()
        XCTAssertNil(watch.history.window(last: 3600).nearestIndex(to: 0))
        watch.receive(normal, at: 1)
        watch.miss(at: 300)
        watch.receive(charging, at: 3602)
        let window = watch.history.window(last: 3600)
        XCTAssertEqual(window.samples.indices, 1..<2)
        XCTAssertFalse(window.samples[1].joinsPrevious)
        XCTAssertEqual(window.position(of: window.samples[1]), 0.5)
        XCTAssertEqual(window.nearestIndex(to: 0), 1)
        XCTAssertEqual(window.nearestIndex(to: 1), 1)
        XCTAssertNil(window.index(at: 1))
        XCTAssertEqual(window.extremes(for: .right)?.high.index, 1)
        XCTAssertEqual(window.parts, [.left, .right])
        for interval: Double in [.nan, .infinity, -1] {
            XCTAssertEqual(watch.history.window(last: interval).samples.count, 2)
        }
    }

    func testRollingWindowsFollowTheLastReadingAndKeepSnapshotsStableAcrossEviction() {
        var watch = BatteryWatch()
        for i in 0..<240 { watch.receive(normal, at: Double(i * 60)) }
        let snapshot = watch.history.window(last: 1800)
        let oldStart = snapshot.samples.first!.time
        watch.receive(charging, at: 240 * 60)
        let next = watch.history.window(last: 1800)
        XCTAssertEqual(next.samples.count, 31)
        XCTAssertNil(next.index(at: oldStart))
        XCTAssertEqual(next.index(at: oldStart + 60), next.samples.startIndex)
        XCTAssertEqual(snapshot.index(at: oldStart), snapshot.samples.startIndex)
        XCTAssertEqual(snapshot.extremes(for: .left)?.low.percent, 86)
        XCTAssertEqual(next.extremes(for: .left)?.low.percent, 0)
        XCTAssertEqual(next.extremes(for: .box)?.high.index, next.samples.endIndex - 2)
        XCTAssertEqual(watch.history.window(last: 0).samples.count, 1)
    }
}

extension BatteryHistoryTests {
    func testDenseTraceKeepsTurnsAndEndpointsAndDoesNotInventConnections() {
        var watch = BatteryWatch()
        let values: [UInt8] = [90, 90, 90, 80, 90, 255, 61, 255, 55, 55, 55, 55, 55]
        for (i, value) in values.enumerated() {
            if i == 10 { watch.miss(at: 9.5) }
            watch.receive(Levels([value, 50, 255])!, at: Double(i))
        }
        let window = watch.history.window()
        var points: [Int] = [], starts: [Int] = [], dots: [Int] = []
        window.forEachPoint(for: .left, markerSpacing: 0.2) { x, percent, joined, marked in
            let i = Int((x * 12).rounded())
            XCTAssertEqual(Int(values[i]), percent)
            points.append(i)
            if !joined { starts.append(i) }
            if marked { dots.append(i) }
        }
        XCTAssertEqual(points, [0, 2, 3, 4, 6, 8, 9, 10, 12])
        XCTAssertEqual(starts, [0, 6, 8, 10])
        XCTAssertEqual(dots, [0, 4, 6, 8, 9, 10, 12])
        XCTAssertEqual(window.nearestIndex(to: 1.0 / 12), 1)
        XCTAssertEqual(window.nearestIndex(to: 11.0 / 12), 11)
        var sparse = 0
        window.forEachPoint(for: .left, markerSpacing: 0.01) { _, _, _, marked in
            XCTAssertTrue(marked)
            sparse += 1
        }
        XCTAssertEqual(sparse, 11)
        let clipped = watch.history.window(last: 2)
        var count = 0
        clipped.forEachPoint(for: .left, markerSpacing: 1) { _, _, joined, marked in
            XCTAssertEqual(joined, count > 0)
            XCTAssertTrue(marked)
            count += 1
        }
        XCTAssertEqual(count, 2)
    }
}
