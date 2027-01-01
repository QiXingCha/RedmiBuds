import XCTest
@testable import BudsCore

final class LatencyTests: XCTestCase {
    func testNameCacheChecksChangedBroadcastImmediately() {
        var names = NameCache()
        let id = UUID(), other = UUID()
        var reads = 0
        func systemName() -> String? {
            reads += 1
            return nil
        }
        XCTAssertFalse(names.matches(id, local: "其他设备", at: 0, systemName: systemName()))
        for i in 1...30 {
            XCTAssertFalse(names.matches(id, local: "其他设备", at: Double(i) / 10, systemName: systemName()))
        }
        XCTAssertTrue(names.matches(id, local: Target.name, at: 3.1, systemName: systemName()))
        XCTAssertTrue(names.matches(id, local: nil, at: 12, systemName: systemName()))
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(names.matches(other, local: nil, at: 12, systemName: systemName()))
        XCTAssertFalse(names.matches(other, local: nil, at: 15.99, systemName: Target.name))
        XCTAssertTrue(names.matches(other, local: nil, at: 16, systemName: Target.name))
        XCTAssertEqual(reads, 2)
    }

    func testRestartOnlyClearsNegativeNameLookups() {
        var names = NameCache()
        let known = UUID(), unknown = UUID()
        XCTAssertTrue(names.matches(known, local: "M2535E1", at: 0, systemName: nil))
        XCTAssertFalse(names.matches(unknown, local: nil, at: 0, systemName: nil))
        names.clearMisses()
        XCTAssertTrue(names.matches(known, local: nil, at: 0.1, systemName: nil))
        XCTAssertTrue(names.matches(unknown, local: nil, at: 0.1, systemName: Target.name))
    }

    func testFirstReportImmediateAndQuickReopening() {
        var gate = Presence()
        XCTAssertEqual(gate.observe(at: 1.0, showFlag: nil), .nearby)
        XCTAssertEqual(gate.setConnected(true, at: 1.01), .connected)
        XCTAssertEqual(gate.setConnected(false, at: 6.0), .closed)
        XCTAssertEqual(gate.observe(at: 7.0, showFlag: nil), .nearby)
        XCTAssertEqual(gate.observe(at: 7.01, showFlag: true), .none)
    }

    func testResidualSignalAndDismissal() {
        var gate = Presence()
        XCTAssertEqual(gate.setConnected(true, at: 1.5), .connected)
        XCTAssertEqual(gate.setConnected(false, at: 6), .closed)
        XCTAssertEqual(gate.observe(at: 6.02, showFlag: nil), .none)
        XCTAssertEqual(gate.observe(at: 6.76, showFlag: nil), .none)
        XCTAssertEqual(gate.observe(at: 11, showFlag: nil), .nearby)
        gate.dismiss(at: 11.2)
        XCTAssertEqual(gate.setConnected(true, at: 11.3), .none)
        XCTAssertTrue(gate.connected)
    }

    func testDeviceSuffixRequiresVendorAndIsNotAPrefix() {
        let address: [UInt8] = [0x02, 0xfd, 0x3a, 0xe8, 0x41, 0xc7]
        let payload: [[UInt8]] = [[0x2, 0xc7, 0x41, 0xe8, 0x17]]
        XCTAssertFalse(Target.matches(address: address, data: payload))
        XCTAssertTrue(Target.matches(address: address, data: payload, branded: true))
        XCTAssertFalse(Target.matches(address: address, data: [[0x02, 0xfd, 0x3a]], branded: true))
        XCTAssertTrue(Target.matches("REDMI Buds 8 Pro_BLE"))
        XCTAssertTrue(Target.matches("M2535E1"))
    }

    func testTwoSeparateUnambiguousBursts() {
        let buds = UUID()
        var pair = Association()
        pair.sample(buds, strength: -45, at: 1)
        XCTAssertFalse(pair.linked(at: 3))
        XCTAssertFalse(pair.linked(at: 3.1))
        pair.sample(buds, strength: -50, at: 10)
        XCTAssertTrue(pair.linked(at: 13))
        XCTAssertEqual(pair.confirmed, buds)
    }

    func testNoAutomaticAssociationInCrowdOrWithPersistentBeacon() {
        var pair = Association()
        let id = UUID(), other = UUID()
        for time in stride(from: 0.0, to: 120, by: 10) {
            pair.sample(id, strength: -50, at: time)
            pair.sample(other, strength: -60, at: time + 0.1)
            XCTAssertFalse(pair.linked(at: time + 1))
        }
        for time in 130...190 {
            pair.sample(id, strength: -35, at: Double(time))
            if time.isMultiple(of: 6) { XCTAssertFalse(pair.linked(at: Double(time) + 0.5)) }
        }
        XCTAssertNil(pair.confirmed)
    }

    func testSystemBatteryRequiresConnectedMatchingAddress() {
        let address = "01-02-03-04-05-06"
        let value = #"{"SPBluetoothDataType":[{"device_connected":[{"REDMI Buds 8 Pro":{"device_batteryLevelMain":"100%","device_address":"01:02:03:04:05:06"}}]}]}"#
        let reading = Levels(systemReport: Data(value.utf8), address: address)
        XCTAssertEqual(reading?.combined?.percent, 100)
        XCTAssertEqual(reading?.summary, "耳机 100%")
        XCTAssertNil(reading?.left)
        XCTAssertNil(reading?.caseLevel)
        XCTAssertNil(Levels(systemReport: Data(value.utf8), address: "11-12-13-14-15-16"))
        for modified in [value.replacingOccurrences(of: "100%", with: "255%"),
                         value.replacingOccurrences(of: "device_connected", with: "device_not_connected")] {
            XCTAssertNil(Levels(systemReport: Data(modified.utf8), address: address))
        }
    }
}
