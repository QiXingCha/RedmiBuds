import XCTest
@testable import BudsCore

final class BatteryWatchTests: XCTestCase {
    private let low = Levels([18, 72, 5])!
    private let full = Levels([100, 99, 0])!
    private let aggregate = Levels(systemReport: Data(#"{"SPBluetoothDataType":[{"device_connected":[{"REDMI Buds 8 Pro":{"device_batteryLevelMain":"15%","device_address":"01:02:03:04:05:06"}}]}]}"#.utf8),
                                   address: "01-02-03-04-05-06")!

    func testLowerEarOrAggregateNeverCase() {
        XCTAssertEqual(low.earPercent, 18)
        XCTAssertEqual(full.earPercent, 99)
        XCTAssertEqual(Levels([255, 0, 100])?.earPercent, 0)
        XCTAssertEqual(aggregate.earPercent, 15)
        XCTAssertNil(Levels([255, 255, 0])?.earPercent)
        XCTAssertNil(Levels([255, 255, 0])?.warning(at: .thirty))
    }

    func testPanelTimeIsOnlyTheLastValidReading() {
        var watch = BatteryWatch()
        XCTAssertNil(watch.readingTime(at: 0))
        watch.receive(full, at: 10)
        watch.miss(at: 30)
        XCTAssertTrue(watch.lastReadFailed)
        XCTAssertEqual(watch.readingTime(at: 31), 10)
        _ = watch.configure(showPercentage: true, threshold: .twenty, at: 32)
        XCTAssertEqual(watch.readingTime(at: 33), 10)
        XCTAssertNil(watch.readingTime(at: 250))
        watch.receive(low, at: 260)
        XCTAssertFalse(watch.lastReadFailed)
        XCTAssertEqual(watch.readingTime(at: 261), 260)
        watch.clear()
        XCTAssertNil(watch.readingTime(at: 262))
    }

    func testProvisionalCaseAndSystemReadingsArriveInEitherOrder() throws {
        let box = try XCTUnwrap(Levels([255, 255, 128 + 72]))
        for systemFirst in [true, false] {
            var readings = BatteryReadings()
            if systemFirst { readings.system = aggregate }
            else { readings.direct = box }
            XCTAssertEqual(readings.display(whileKeeping: nil), systemFirst ? aggregate : box)
            readings.direct = box
            readings.system = aggregate
            XCTAssertEqual(readings.result?.combined, aggregate.combined)
            XCTAssertEqual(readings.result?.caseLevel, box.caseLevel)
            XCTAssertEqual(readings.display(whileKeeping: box)?.earPercent, 15)
            XCTAssertEqual(readings.display(whileKeeping: full), full)
            readings.direct = Levels([255, 128 + 9, 255])?.includingCase(from: readings.direct)
            XCTAssertEqual(readings.result?.caseLevel, box.caseLevel)
            XCTAssertNil(readings.result?.combined)
            XCTAssertNil(readings.result?.warning(at: .twenty))
        }
        XCTAssertNil(BatteryReadings().result)
    }

    func testDirectCasePreservesChargingWhenSystemAlsoReportsCase() throws {
        let report = """
        {"SPBluetoothDataType":[{"device_connected":[{"REDMI Buds 8 Pro":{
          "device_address":"01:02:03:04:05:06","device_batteryLevelMain":"60%",
          "device_batteryLevelCase":"41%"
        }}]}]}
        """
        var readings = BatteryReadings()
        readings.system = try XCTUnwrap(Levels(systemReport: Data(report.utf8), address: "01-02-03-04-05-06"))
        readings.direct = Levels([255, 255, 128 + 42])
        XCTAssertEqual(readings.result?.caseLevel, readings.direct?.caseLevel)
        XCTAssertEqual(readings.result?.earPercent, 60)
        XCTAssertEqual(readings.result?.fromSystem, true)
    }

    func testThresholdChargingAndZero() {
        XCTAssertNil(low.warning(at: .off))
        XCTAssertNil(low.warning(at: .ten))
        XCTAssertEqual(low.warning(at: .twenty)?.part, .left)
        XCTAssertEqual(aggregate.warning(at: .twenty)?.part, .headset)
        XCTAssertEqual(Levels([20, 0, 0])?.warning(at: .twenty)?.part, .both)
        XCTAssertEqual(Levels([20, 0, 0])?.warning(at: .twenty)?.percent, 0)
        XCTAssertEqual(Levels([128 + 1, 30, 15])?.warning(at: .thirty)?.part, .right)
        XCTAssertNil(Levels([128 + 10, 128, 10])?.warning(at: .thirty))
        XCTAssertNil(Levels([31, 127, 20])?.warning(at: .thirty))
    }

    func testSystemEarsCanKeepCaseReadingWithoutInventingLeftAndRight() {
        let box = Levels([255, 255, 128 + 76])
        let result = aggregate.includingCase(from: box)
        XCTAssertEqual(result.caseLevel?.percent, 76)
        XCTAssertEqual(result.caseLevel?.charging, true)
        XCTAssertEqual(result.combined?.percent, 15)
        XCTAssertNil(result.left)
        XCTAssertNil(result.right)
        XCTAssertNil(aggregate.caseLevel)
        var watch = BatteryWatch()
        watch.threshold = .twenty
        XCTAssertEqual(watch.receive(result, at: 0)?.part, .headset)
        XCTAssertEqual(watch.nextInterval, 300)
    }

    func testCaseFallbackNeverOverwritesOrSuppliesEarReadings() {
        XCTAssertEqual(full.includingCase(from: low), full)
        let oneEar = Levels([255, 128 + 18, 255])!
        let result = oneEar.includingCase(from: low)
        XCTAssertNil(result.left)
        XCTAssertNil(result.combined)
        XCTAssertEqual(result.right, oneEar.right)
        XCTAssertEqual(result.caseLevel, low.caseLevel)
        XCTAssertNil(result.warning(at: .twenty))
        XCTAssertEqual(oneEar.includingCase(from: nil), oneEar)
    }

    func testOneAlertUntilTheAffectedEarHasRecovered() {
        var watch = BatteryWatch()
        watch.threshold = .twenty
        XCTAssertEqual(watch.receive(low, at: 1)?.part, .left)
        for (index, bytes) in [[18,70,5], [24,90,50], [255,95,30], [128 + 20,99,4], [19,88,40]].enumerated() {
            XCTAssertNil(watch.receive(Levels(bytes.map(UInt8.init))!, at: Double(index + 2)))
        }
        XCTAssertNil(watch.receive(aggregate, at: 7))
        XCTAssertNil(watch.receive(Levels([25, 88, 10])!, at: 8))
        XCTAssertEqual(watch.receive(low, at: 9)?.percent, 18)
        watch.clear(keepWarning: true)
        XCTAssertNil(watch.levels(at: 10))
        XCTAssertNil(watch.receive(low, at: 11))
        watch.clear()
        XCTAssertEqual(watch.receive(low, at: 12)?.percent, 18)
    }

    func testBothEarsAndSystemFallbackRearm() {
        var watch = BatteryWatch()
        watch.threshold = .twenty
        XCTAssertEqual(watch.receive(Levels([15, 18, 20])!, at: 0)?.part, .both)
        XCTAssertNil(watch.receive(Levels([100, 255, 20])!, at: 1))
        XCTAssertNil(watch.receive(low, at: 2))
        XCTAssertNil(watch.receive(full, at: 3))
        XCTAssertEqual(watch.receive(aggregate, at: 4)?.part, .headset)
        XCTAssertNil(watch.receive(low, at: 5))
        XCTAssertNil(watch.receive(full, at: 6))
        XCTAssertNotNil(watch.receive(aggregate, at: 7))
        watch.threshold = .off
        XCTAssertNil(watch.receive(low, at: 8))
        watch.threshold = .thirty
        XCTAssertNotNil(watch.receive(low, at: 9))
    }

    func testOptInPacingAndCacheExpiry() {
        var watch = BatteryWatch()
        XCTAssertFalse(watch.enabled)
        XCTAssertNil(watch.receive(low, at: 10))
        XCTAssertNil(watch.nextInterval)
        XCTAssertEqual(watch.levels(at: 99), low)
        XCTAssertNil(watch.levels(at: 100))
        watch.showPercentage = true
        watch.receive(low, at: 101)
        XCTAssertEqual(watch.nextInterval, 60)
        XCTAssertNil(watch.levels(at: 221))
        watch.receive(full, at: 222)
        XCTAssertEqual(watch.nextInterval, 180)
        watch.receive(aggregate, at: 223)
        XCTAssertEqual(watch.nextInterval, 300)
        XCTAssertEqual(watch.expiry, 583)
        watch.showPercentage = false
        XCTAssertNil(watch.nextInterval)
        watch.threshold = .ten
        XCTAssertTrue(watch.enabled)
    }

    func testEnablingAlertsUsesFreshReadOnceAndPreservesDeadline() {
        var watch = BatteryWatch()
        watch.receive(low, at: 10)
        XCTAssertEqual(watch.configure(showPercentage: false, threshold: .twenty, at: 65)?.part, .left)
        XCTAssertEqual(watch.refreshDelay(at: 65), 5)
        XCTAssertNil(watch.configure(showPercentage: true, threshold: .twenty, at: 68))
        XCTAssertEqual(watch.refreshDelay(at: 68), 2)
        XCTAssertEqual(watch.refreshDelay(at: 72), 0)
        XCTAssertEqual(watch.expiry, 130)
        XCTAssertNil(watch.receive(low, at: 73))
    }

    func testChangingThresholdOnlyAlertsForNewlyLowReadings() {
        var watch = BatteryWatch()
        watch.receive(low, at: 0)
        XCTAssertNil(watch.configure(showPercentage: false, threshold: .ten, at: 1))
        XCTAssertNotNil(watch.configure(showPercentage: false, threshold: .twenty, at: 2))
        XCTAssertNil(watch.configure(showPercentage: false, threshold: .thirty, at: 3))
        XCTAssertNil(watch.configure(showPercentage: false, threshold: .twenty, at: 4))
        XCTAssertNil(watch.configure(showPercentage: false, threshold: .ten, at: 5))
        XCTAssertEqual(watch.receive(Levels([8, 60, 40])!, at: 6)?.percent, 8)
    }

    func testConfigurationCannotReviveExpiredLevelsOrWarnForChargingOrCase() {
        var watch = BatteryWatch()
        watch.receive(low, at: 10)
        XCTAssertNil(watch.configure(showPercentage: true, threshold: .twenty, at: 100))
        XCTAssertNil(watch.levels(at: 100))
        for sample in [Levels([128 + 8, 60, 5])!, Levels([255, 255, 7])!] {
            _ = watch.configure(showPercentage: false, threshold: .off, at: 100)
            watch.receive(sample, at: 100)
            XCTAssertNil(watch.configure(showPercentage: true, threshold: .thirty, at: 101))
        }
    }

    func testPreferencesKeepFailureBackoffAndClearOnDeviceSwitch() {
        var watch = BatteryWatch()
        watch.showPercentage = true
        watch.receive(low, at: 0)
        watch.miss(at: 60)
        XCTAssertEqual(watch.configure(showPercentage: true, threshold: .twenty, at: 61)?.percent, 18)
        XCTAssertEqual(watch.refreshDelay(at: 61), 299)
        watch.miss(at: 360)
        XCTAssertNil(watch.configure(showPercentage: false, threshold: .ten, at: 420))
        XCTAssertEqual(watch.refreshDelay(at: 420), 540)
        watch.clear()
        XCTAssertEqual(watch.refreshDelay(at: 421), 0)
        XCTAssertNil(watch.configure(showPercentage: false, threshold: .off, at: 421))
        XCTAssertNil(watch.refreshDelay(at: 421))
    }

    func testQuickMenuReopensDoNotRestartDirectOrSystemReads() {
        var pacing = BatteryReadPacing()
        XCTAssertEqual(pacing.begin(.foreground, direct: true, at: 0), 0.32)
        XCTAssertTrue(pacing.startSystemRead(.foreground, at: 1))
        for time in 1...10 {
            XCTAssertNil(pacing.begin(.foreground, direct: true, at: Double(time)))
        }
        XCTAssertNotNil(pacing.begin(.foreground, direct: true, at: 11))
        XCTAssertFalse(pacing.startSystemRead(.foreground, at: 12))
        XCTAssertFalse(pacing.startSystemRead(.background, at: 300))
        XCTAssertTrue(pacing.startSystemRead(.background, at: 301))
    }

    func testProfilerOnlyModelRespectsCooldownBeforeStartingCycle() {
        var pacing = BatteryReadPacing()
        XCTAssertNotNil(pacing.begin(.foreground, direct: false, at: 0))
        XCTAssertTrue(pacing.startSystemRead(.foreground, at: 1))
        XCTAssertNil(pacing.begin(.foreground, direct: false, at: 30.99))
        XCTAssertNotNil(pacing.begin(.foreground, direct: false, at: 31))
        XCTAssertTrue(pacing.startSystemRead(.foreground, at: 32))
        XCTAssertNil(pacing.begin(.background, direct: false, at: 331.99))
        XCTAssertNotNil(pacing.begin(.background, direct: false, at: 332))
    }

    func testRetryCanRecoverImmediatelyWithoutSpammingProfiler() throws {
        var pacing = BatteryReadPacing()
        let initial = try XCTUnwrap(pacing.begin(.foreground, direct: false, at: 0))
        XCTAssertTrue(pacing.startSystemRead(.foreground, at: initial))
        var last = initial
        for _ in 1...4 {
            let tap = last + 0.3
            let delay = try XCTUnwrap(pacing.begin(.retry, direct: false, at: tap))
            XCTAssertEqual(tap + delay - last, 3, accuracy: 0.001)
            last = tap + delay
            XCTAssertTrue(pacing.startSystemRead(.retry, at: last))
        }
        XCTAssertNil(pacing.begin(.foreground, direct: false, at: last + 1))
        XCTAssertEqual(pacing.begin(.retry, direct: true, at: last + 7), 0.32)
    }

    func testRepeatedMissesBackOffAndNeverExtendOldLevels() {
        var watch = BatteryWatch()
        watch.showPercentage = true
        watch.receive(low, at: 10)
        for interval in [300.0, 600, 900, 900] {
            watch.miss(at: 120)
            XCTAssertEqual(watch.nextInterval, interval)
            XCTAssertNil(watch.levels(at: 131))
        }
        watch.receive(low, at: 10_000)
        XCTAssertEqual(watch.nextInterval, 60)
        watch.clear()
        XCTAssertNil(watch.levels(at: 10_001))
        XCTAssertNil(watch.expiry)
    }

    func testReportedComponentsTakePrecedenceOverMainWithoutIncreasingProfilerFrequency() throws {
        let report = """
        {"SPBluetoothDataType":[{"device_connected":[{"Xiaomi Buds 5":{
          "device_address":"01:02:03:04:05:06", "device_batteryLevelMain":"90%",
          "device_batteryLevelCase":"88%", "device_batteryLevelLeft":"  8 %",
          "device_batteryLevelRight":"14%"
        }}]}]}
        """
        let address = "01-02-03-04-05-06"
        let levels = try XCTUnwrap(Levels(systemReport: Data(report.utf8), address: address))
        XCTAssertEqual(levels.earPercent, 8)
        XCTAssertEqual(levels.caseLevel?.percent, 88)
        XCTAssertNil(levels.combined)
        var watch = BatteryWatch()
        watch.threshold = .ten
        XCTAssertEqual(watch.receive(levels, at: 0)?.part, .left)
        XCTAssertEqual(watch.nextInterval, 300)
        let invalid = report.replacingOccurrences(of: "  8 %", with: "255%")
            .replacingOccurrences(of: "14%", with: "1%%")
        let fallback = try XCTUnwrap(Levels(systemReport: Data(invalid.utf8), address: address))
        XCTAssertNil(fallback.left)
        XCTAssertNil(fallback.right)
        XCTAssertEqual(fallback.combined?.percent, 90)
        XCTAssertEqual(fallback.caseLevel?.percent, 88)
    }
}
