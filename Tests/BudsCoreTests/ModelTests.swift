import XCTest
@testable import BudsCore

final class ModelTests: XCTestCase {
    private let pro = Headset(.redmi8Pro, address: "01-02-03-AA-BB-CC")
    private let other = Headset(BudsModel.identify("Redmi Buds 6")!, address: "01-02-04-22-33-44")
    private let twin = Headset(.redmi8Pro, address: "01-02-05-AA-BB-CC")

    func testCatalogRoundTripsAndOnly8ProUsesMIWEAR() {
        XCTAssertEqual(Set(BudsModel.catalog.map(\.name)).count, BudsModel.catalog.count)
        for item in BudsModel.catalog {
            for label in [item.name, item.name.uppercased(), "LE-" + item.name, item.name + "_BLE",
                          item.name.lowercased().replacingOccurrences(of: " ", with: "-")] {
                XCTAssertEqual(BudsModel.identify(label), item, label)
                XCTAssertEqual(Target.matches(label), item == .redmi8Pro, label)
            }
            if let code = item.code, code != "M2349E1" {
                XCTAssertEqual(BudsModel.identify(code), item)
                XCTAssertEqual(BudsModel.identify("BLE-" + code.lowercased()), item)
                XCTAssertEqual(Target.matches(code), item == .redmi8Pro)
            }
        }
    }

    func testNeverGuessesFromPartialNamesOrUnrelatedNumbers() {
        for label in ["", "Redmi", "Redmi Buds", "M2535E", "M2535E1 2", "Xiaomi Buds 8 Pro",
                      "Game Buds 8", "REDMI Buds 8 Pro Max", "我的 REDMI Buds 8 Pro", "小米 15",
                      "Redmi Buds 80", "REDMI Buds 8 Pro Speaker", "Buds 6", "AirPods Pro"] {
            XCTAssertNil(BudsModel.identify(label), label)
        }
        XCTAssertNil(BudsModel.identify(nil))
        XCTAssertNotEqual(BudsModel.identify("Redmi Buds 8"), .redmi8Pro)
        XCTAssertNotEqual(BudsModel.identify("Redmi Buds 5 Pro"), BudsModel.identify("Xiaomi Buds 5 Pro"))
        XCTAssertEqual(BudsModel.identify("红米 Buds 8 Pro"), .redmi8Pro)
        XCTAssertEqual(BudsModel.identify("小米 Buds 5 Pro"), BudsModel.identify("Xiaomi Buds 5 Pro"))
    }

    func testSharedSKUIsNotInventedOrConfusedWithExactNames() throws {
        let shared = try XCTUnwrap(BudsModel.identify("M2349E1"))
        let lite = try XCTUnwrap(BudsModel.identify("Redmi Buds 6 Lite"))
        let five = try XCTUnwrap(BudsModel.identify("Redmi Buds 5C"))
        XCTAssertEqual(shared.name, "REDMI Buds 6 Lite / 5C")
        XCTAssertTrue(shared.agrees(with: lite))
        XCTAssertTrue(five.agrees(with: shared))
        XCTAssertFalse(five.agrees(with: lite))
        XCTAssertFalse(shared.agrees(with: .redmi8Pro))
    }

    func testPositiveNameCacheReturnsTheModelAndCanFollowANewLocalName() {
        let id = UUID()
        var cache = NameCache()
        XCTAssertEqual(cache.model(id, local: nil, at: 1, systemName: "M2535E1"), .redmi8Pro)
        XCTAssertEqual(cache.model(id, local: "Redmi Buds 6", at: 2, systemName: nil), other.model)
        XCTAssertEqual(cache.model(id, local: nil, at: 3, systemName: nil), other.model)
    }

    func testConnectionWinsOverIdleAndCurrentWinsTies() {
        func pick(_ linked: Set<String>, _ audio: Set<BudsModel> = [], pin: Headset? = nil) -> Headset? {
            Headset.select(paired: [pro, other], linked: linked, audio: audio, current: other, pinned: pin)
        }
        XCTAssertEqual(pick([]), other)
        XCTAssertEqual(pick([pro.address!]), pro)
        XCTAssertEqual(pick([pro.address!], [other.model]), pro)
        XCTAssertEqual(pick([pro.address!, other.address!]), other)
        XCTAssertEqual(pick([], [pro.model]), pro)
        XCTAssertEqual(pick([pro.address!], pin: other), other)
        XCTAssertEqual(pick([], pin: twin), other, "已移除的设备不应继续被选中")
        XCTAssertNil(Headset.select(paired: [], linked: [], audio: [], current: pro, pinned: nil))
        XCTAssertEqual(Headset.select(paired: [], linked: [], audio: [other.model], current: nil, pinned: nil),
                       Headset(other.model))
    }

    func testCannotAssignAudioOnlyConnectionToTwin() {
        let item = Headset.select(paired: [pro, twin], linked: [], audio: [pro.model], current: pro, pinned: nil)
        XCTAssertEqual(item, Headset(.redmi8Pro))
        XCTAssertNil(item?.address)
    }

    func testSharedAudioCodeCannotChooseBetweenDistinctProductNames() throws {
        let shared = try XCTUnwrap(BudsModel.identify("M2349E1"))
        let lite = Headset(try XCTUnwrap(BudsModel.identify("Redmi Buds 6 Lite")), address: pro.address)
        let five = Headset(try XCTUnwrap(BudsModel.identify("Redmi Buds 5C")), address: twin.address)
        for paired in [[lite, five], [five, lite]] {
            let choice = Headset.select(paired: paired, linked: [], audio: [shared], current: five, pinned: nil)
            XCTAssertEqual(choice, Headset(shared))
            XCTAssertEqual(Headset.select(paired: paired, linked: [], audio: [lite.model], current: five, pinned: nil), lite)
            XCTAssertEqual(Headset.select(paired: paired, linked: [five.address!], audio: [shared],
                                          current: lite, pinned: nil), five)
        }
    }

    func testSystemReportSkipsUnrelatedMalformedRecords() throws {
        let report = """
        {"SPBluetoothDataType":[null,{"device_connected":[{"Other":"unknown"},false,
            {"REDMI Buds 8 Pro":{"device_address":"01:02:03:AA:BB:CC","device_batteryLevelMain":"42%"}}]}]}
        """
        XCTAssertEqual(Levels(systemReport: Data(report.utf8), address: pro.address!, model: pro.model)?.earPercent, 42)
        let badAddress = report.replacingOccurrences(of: "01:02:03:AA:BB:CC", with: "01::02:03:AA:BB:CC")
        XCTAssertNil(Levels(systemReport: Data(badAddress.utf8), address: pro.address!, model: pro.model))
    }

    func testColdStartWithIdleTwinsRequiresAnAddressOrChoice() {
        let list = [pro, twin]
        let idle = Headset.select(paired: list, linked: [], audio: [], current: nil, pinned: nil)
        XCTAssertEqual(idle, Headset(.redmi8Pro))
        XCTAssertNil(Headset.select(paired: list, linked: [], audio: [], current: idle, pinned: nil)?.address)
        XCTAssertEqual(Headset.select(paired: list, linked: [], audio: [], current: idle, pinned: twin), twin)
        XCTAssertEqual(Headset.select(paired: list, linked: [pro.address!], audio: [], current: idle, pinned: nil), pro)
        XCTAssertEqual(pro.distinguishingSuffix(in: list), "03AABBCC")
        XCTAssertEqual(twin.distinguishingSuffix(in: list), "05AABBCC")
        XCTAssertNil(pro.distinguishingSuffix(in: [pro, other]))
    }

    func testPacketRequiresUnambiguousNameOrAddress() {
        let fields = [Data]()
        let matcher = BeaconMatcher([pro, other, twin])
        func match(_ model: BudsModel?, _ bytes: [UInt8], branded: Bool = true) -> BeaconMatcher.Match {
            matcher.identify(name: model, maker: Data(bytes), services: fields, branded: branded)
        }
        XCTAssertEqual(match(nil, []), .anonymous)
        XCTAssertEqual(match(other.model, []), .found(other))
        XCTAssertEqual(match(.redmi8Pro, []), .conflict)
        XCTAssertEqual(match(nil, [0xaa, 0xbb, 0xcc]), .conflict)
        XCTAssertEqual(match(nil, [0x22, 0x33, 0x44]), .found(other))
        XCTAssertEqual(match(nil, [0x22, 0x33, 0x44], branded: false), .anonymous)
        XCTAssertEqual(match(nil, [0xcc,0xbb,0xaa,5,2,1]), .found(twin))
        XCTAssertEqual(match(other.model, [1,2,3,0xaa,0xbb,0xcc]), .conflict)
        let full = Data(Target.bytes(of: pro.address)!)
        XCTAssertEqual(matcher.identify(name: nil, maker: Data(), services: [full], branded: true), .found(pro))
        XCTAssertEqual(matcher.identify(name: nil, maker: full, services: [Data(Target.bytes(of: other.address)!)],
                                        branded: false), .conflict)
        XCTAssertEqual(BeaconMatcher([]).identify(name: other.model, maker: Data(), services: fields, branded: false),
                       .found(Headset(other.model)))
    }

    func testSystemReportChecksModelAndPairedAddressTogether() {
        let data = Data(#"{"SPBluetoothDataType":[{"device_connected":[{"REDMI Buds 6":{"device_batteryLevelMain":"40%","device_address":"01:02:04:22:33:44"}}]}]}"#.utf8)
        XCTAssertEqual(Levels(systemReport: data, address: other.address!, model: other.model)?.earPercent, 40)
        XCTAssertNil(Levels(systemReport: data, address: other.address!, model: pro.model))
        XCTAssertNil(Levels(systemReport: data, address: pro.address!, model: other.model))
    }
}
