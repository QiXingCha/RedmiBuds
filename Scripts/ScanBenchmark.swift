import CoreBluetooth
import BudsCore
import Foundation

/// Offline replay. No Bluetooth access, saved identifiers or real packets.
@main
struct ScanBenchmark {
    struct Packet {
        let maker: Data
        let services: [Data]
        let branded: Bool
        let name: BudsModel?
    }

    static func main() {
        let devices = (1...8).map { i in
            Headset(BudsModel.catalog[i - 1], address: String(format: "02-11-22-33-44-%02X", i))
        }
        let packets = (0..<512).map { i -> Packet in
            var bytes = (0..<(8 + i % 20)).map { UInt8(truncatingIfNeeded: $0 * 53 + i) }
            var services = i % 3 == 0 ? [Data(bytes.suffix(8))] : []
            if i % 37 == 0 { bytes += [2, 17, 34, 51, 68, 1] }
            if i % 41 == 0 { services.append(Data([1, 68, 51])) }
            return Packet(maker: Data(bytes), services: services, branded: i % 4 == 0,
                          name: i % 67 == 0 ? .redmi8Pro : nil)
        }
        for count in [1, 4, 8] {
            let matcher = BeaconMatcher(Array(devices.prefix(count)))
            var times = [Double]()
            var hits = 0
            for run in 0...5 {
                hits = 0
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<100 {
                    for packet in packets {
                        switch matcher.identify(name: packet.name, maker: packet.maker,
                                                services: packet.services, branded: packet.branded) {
                        case .found: hits += 1
                        case .conflict: hits -= 1
                        case .anonymous: break
                        }
                    }
                }
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if run > 0 { times.append(Double(elapsed) / Double(100 * packets.count)) }
            }
            print("配对数", count, "每包匹配耗时中位数（纳秒）", Int(times.sorted()[2]), "校验值", hits)
        }
        let crowd = (0..<320).map { _ in UUID() }
        var cache = NameCache()
        var reads = 0
        func lookup() -> String? {
            reads += 1
            return "Speaker"
        }
        for i in 0..<1600 {
            _ = cache.model(crowd[i % crowd.count], local: "Speaker", at: Double(i) / 500, systemName: lookup())
        }
        print("320 个外设、1600 包，系统名称读取次数", reads)
        // Alternate a plain manufacturer packet and an unchanged Fast Pair
        // packet from one peripheral. Real changes must bypass the cooldown.
        let mixed = AdvertisementFilter()
        mixed.configure(active: true, window: nil, learned: nil, selected: devices[0], paired: [devices[0]])
        let source = UUID()
        let plain: [String: Any] = [CBAdvertisementDataManufacturerDataKey: Data([2, 17, 34, 51, 68, 1])]
        var battery = plain
        battery[CBAdvertisementDataServiceDataKey] = [CBUUID(string: "FE2C"): Data([0, 0x40, 1, 2, 3, 4, 0x11, 1, 0x33, 60, 80, 90])]
        var events = 0
        for i in 0..<1_000 {
            let packet = i.isMultiple(of: 2) ? battery : plain
            if mixed.process(packet, id: source, strength: -55, at: Double(i) / 100, systemName: nil) != nil {
                events += 1
            }
        }
        print("同一外设连续 10 秒交替发送 1000 个普通包与电量包，主线程事件", events)
        let ids = (0..<128).map { _ in UUID() }
        let service = CBUUID(string: "FE2C")
        let fields: [[String: Any]] = packets.enumerated().map { i, packet in
            var ad = [String: Any]()
            ad[CBAdvertisementDataManufacturerDataKey] = packet.maker
            if i % 3 == 0 { ad[CBAdvertisementDataLocalNameKey] = "Speaker-\(i % ids.count)" }
            if i % 5 == 0 { ad[CBAdvertisementDataServiceDataKey] = [service: Data([0x12, 0x34, 0x56])] }
            if i % 32 == 0 {
                ad[CBAdvertisementDataManufacturerDataKey] = Data([2, 17, 34, 51, 68, UInt8(1 + (i / 32) % 2)])
            }
            return ad
        }
        for count in [1, 4, 8] {
            var times = [Double]()
            var deliveries = 0
            for run in 0...5 {
                let filter = AdvertisementFilter()
                filter.configure(active: true, window: nil, learned: nil, selected: devices[0],
                                 paired: Array(devices.prefix(count)))
                deliveries = 0
                let start = DispatchTime.now().uptimeNanoseconds
                for round in 0..<100 {
                    for (i, ad) in fields.enumerated() {
                        let now = Double(round * fields.count + i) / 500
                        if filter.process(ad, id: ids[i % ids.count], strength: -50 - (i % 45),
                                          at: now, systemName: nil) != nil { deliveries += 1 }
                    }
                }
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if run > 0 { times.append(Double(elapsed) / Double(100 * fields.count)) }
            }
            print("配对数", count, "每包过滤耗时中位数（纳秒）", Int(times.sorted()[2]), "主线程事件", deliveries)
        }
    }
}
