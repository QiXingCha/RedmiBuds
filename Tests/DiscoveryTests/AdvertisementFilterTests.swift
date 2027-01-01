import XCTest
import CoreBluetooth
import BudsCore
@testable import RedmiBuds

final class AdvertisementFilterTests: XCTestCase {
    let a = Headset(.redmi8Pro, address: "01-02-03-AA-BB-CC")
    let b = Headset(.redmi8Pro, address: "04-05-06-AA-BB-CC")
    let id = UUID()
    let filter = AdvertisementFilter()
    let fastPair = CBUUID(string: "FE2C")

    func advertisement(_ target: Headset) -> [String: Any] {
        [CBAdvertisementDataManufacturerDataKey: Data(Target.bytes(of: target.address)!)]
    }

    func testInterleavedTwinsHaveSeparateCooldowns() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a, b])
        let other = UUID()
        for i in 0..<100 {
            let time = Double(i) / 200
            for (target, uuid) in [(a, id), (b, other)] {
                let event = filter.process(advertisement(target), id: uuid, strength: -81, at: time, systemName: nil)
                XCTAssertEqual(event, i == 0 ? .signal(target, nil) : nil)
            }
        }
        XCTAssertEqual(filter.process(advertisement(a), id: id, strength: -81, at: 0.8, systemName: nil),
                       .signal(a, nil))
        filter.resetScan()
        XCTAssertNotNil(filter.process(advertisement(a), id: id, strength: -81, at: 0.81, systemName: nil))
    }

    func testLidAndLevelChangesBypassCooldownEvenForWeakClose() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        func send(_ flag: UInt8, _ battery: UInt8, _ strength: Int, _ time: Double) -> PairHint? {
            var ad = advertisement(a)
            ad[CBAdvertisementDataServiceDataKey] = [fastPair: Data([0,0x40,1,2,3,4,0x11,1,flag,battery,80,90])]
            guard case .signal(let target, let hint) = filter.process(ad, id: id, strength: strength,
                                                                      at: time, systemName: nil) else { return nil }
            XCTAssertEqual(target, a)
            return hint
        }
        XCTAssertNil(send(0x33, 60, -82, 0))
        XCTAssertEqual(send(0x33, 60, -81, 0.1)?.show, true)
        XCTAssertNil(send(0x33, 60, -70, 0.2))
        XCTAssertEqual(send(0x33, 59, -65, 0.3)?.levels?.left?.percent, 59)
        XCTAssertEqual(send(0x34, 59, -99, 0.4)?.show, false)
        XCTAssertEqual(send(0x33, 59, -80, 0.5)?.show, true)
    }

    func testPlainPacketsCannotUndoFastPairDeduplication() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        let plain = advertisement(a)
        let data = Data([0, 0x40, 1, 2, 3, 4, 0x11, 1, 0x33, 60, 80, 90])
        var open = plain
        open[CBAdvertisementDataServiceDataKey] = [fastPair: data]
        var close = plain
        let closedData = Data([0, 0x40, 1, 2, 3, 4, 0x11, 1, 0x34, 60, 80, 90])
        close[CBAdvertisementDataServiceDataKey] = [fastPair: closedData]
        func send(_ ad: [String: Any], _ time: Double) -> AdvertisementFilter.Event? {
            filter.process(ad, id: id, strength: -65, at: time, systemName: nil)
        }
        XCTAssertEqual(send(plain, 0), .signal(a, nil))
        XCTAssertEqual(send(open, 0.01), .signal(a, PairHint(data)))
        let repeated = (2..<70).compactMap { send($0.isMultiple(of: 2) ? plain : open, Double($0) / 100) }
        XCTAssertTrue(repeated.isEmpty)
        XCTAssertEqual(send(close, 0.70), .signal(a, PairHint(closedData)))
        XCTAssertNil(send(plain, 0.71))
        XCTAssertEqual(send(open, 0.72), .signal(a, PairHint(data)))
        XCTAssertEqual(send(plain, 1.53), .signal(a, nil))
        XCTAssertEqual(send(open, 1.54), .signal(a, PairHint(data)))
    }

    func testWeakCloseStillResolvesFullAddressWithMultiplePeers() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a, b])
        var ad = advertisement(b)
        XCTAssertNil(filter.process(ad, id: id, strength: -90, at: 0, systemName: nil))
        let close = Data([0,0x40,1,2,3,4,0x11,1,0x34,60,80,90])
        ad[CBAdvertisementDataServiceDataKey] = [fastPair: close]
        XCTAssertEqual(filter.process(ad, id: id, strength: -90, at: 0.1, systemName: nil),
                       .signal(b, PairHint(close)))
    }

    func testServiceUUIDWithoutServiceDataEnablesManufacturerSuffix() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        var ad: [String: Any] = [CBAdvertisementDataManufacturerDataKey: Data([0xaa,0xbb,0xcc])]
        XCTAssertNil(filter.process(ad, id: id, strength: -50, at: 0, systemName: nil))
        ad[CBAdvertisementDataServiceUUIDsKey] = [CBUUID(string: "FD2D")]
        XCTAssertEqual(filter.process(ad, id: id, strength: -50, at: 0.1, systemName: nil),
                       .signal(a, nil))
    }

    func testLearningOnlySendsOneQualifiedSamplePerWindow() {
        func sample(_ strength: Int) -> AdvertisementFilter.Event? {
            filter.process(advertisement(a), id: id, strength: strength, at: 0, systemName: nil)
        }
        for window in [Learning.Window.exclude, .firstOpen, .settling, .exclude, .secondOpen] {
            filter.configure(active: false, window: window, learned: nil, selected: a, paired: [a])
            XCTAssertTrue(filter.scanning)
            if window != .exclude { XCTAssertNil(sample(-69)) }
            if window == .settling { XCTAssertNil(sample(-40)); continue }
            XCTAssertEqual(sample(window == .exclude ? -98 : -68), .sample(a, window))
            XCTAssertNil(sample(-35))
        }
        filter.configure(active: false, window: nil, learned: nil, selected: a, paired: [a])
        XCTAssertFalse(filter.scanning)
        XCTAssertNil(sample(-50))
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        XCTAssertEqual(sample(-50), .signal(a, nil))
    }

    func testAnonymousBurstsSurviveScanPausesButForgetResetsAssociation() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        let ad = [CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "FD2D")]]
        for time in [0.0, 10.0] {
            XCTAssertNil(filter.process(ad, id: id, strength: -60, at: time, systemName: nil))
            XCTAssertNil(filter.process(ad, id: id, strength: -94, at: time + 3, systemName: nil))
            XCTAssertEqual(filter.linked(at: time + 5), time == 10)
            filter.resetScan()
        }
        XCTAssertEqual(filter.process([:], id: id, strength: -70, at: 17, systemName: nil), .signal(a, nil))
        filter.forget()
        XCTAssertNil(filter.process([:], id: id, strength: -70, at: 18, systemName: nil))
    }

    func testServiceOnlyAddressAndConfigurationChanges() {
        let data = Data([0x55, 0xcc, 0xbb, 0xaa]).dropFirst()
        let ad = [CBAdvertisementDataServiceDataKey: [CBUUID(string: "FE95"): data]]
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a, b])
        XCTAssertNil(filter.process(ad, id: id, strength: -50, at: 0, systemName: nil))
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        XCTAssertEqual(filter.process(ad, id: id, strength: -50, at: 0.1, systemName: nil), .signal(a, nil))
        filter.configure(active: true, window: nil, learned: nil, selected: b, paired: [b])
        XCTAssertEqual(filter.process(ad, id: id, strength: -50, at: 0.2, systemName: nil), .signal(b, nil))
        let unbranded = [CBAdvertisementDataManufacturerDataKey: data]
        XCTAssertNil(filter.process(unbranded, id: id, strength: -50, at: 2, systemName: nil))
    }

    func testChangedNameIsNotLostAfterWeakOrUnrelatedPackets() {
        filter.configure(active: true, window: nil, learned: nil, selected: nil, paired: [])
        XCTAssertNil(filter.process([:], id: id, strength: -60, at: 0, systemName: "Speaker"))
        let ad = [CBAdvertisementDataLocalNameKey: Target.name]
        XCTAssertNil(filter.process(ad, id: id, strength: -89, at: 0.1, systemName: nil))
        XCTAssertEqual(filter.process([:], id: id, strength: -60, at: 0.2, systemName: nil),
                       .signal(Headset(.redmi8Pro), nil))
    }
}

extension AdvertisementFilterTests {
    func testFastPairDoesNotMaskOtherBrandIdentifiers() {
        filter.configure(active: true, window: nil, learned: nil, selected: a, paired: [a])
        let bytes = Data([0, 0x40, 1, 2, 3, 4, 0x11, 1, 0x33, 60, 80, 90])
        var packet: [String: Any] = [
            CBAdvertisementDataManufacturerDataKey: Data([0xaa, 0xbb, 0xcc]),
            CBAdvertisementDataServiceDataKey: [fastPair: bytes]
        ]
        func send(_ time: Double) -> AdvertisementFilter.Event? {
            filter.process(packet, id: id, strength: -50, at: time, systemName: nil)
        }
        XCTAssertNil(send(0))
        packet[CBAdvertisementDataServiceUUIDsKey] = [CBUUID(string: "FD2D")]
        XCTAssertEqual(send(1), .signal(a, PairHint(bytes)))
        packet[CBAdvertisementDataServiceUUIDsKey] = nil
        for (i, service) in ["FE95", "AF00"].enumerated() {
            packet[CBAdvertisementDataServiceDataKey] = [fastPair: bytes, CBUUID(string: service): Data()]
            XCTAssertEqual(send(Double(i + 2)), .signal(a, PairHint(bytes)))
        }
    }
}
