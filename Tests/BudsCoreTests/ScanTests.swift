import XCTest
@testable import BudsCore

final class ScanTests: XCTestCase {
    func testCrowdedNameCacheEvictsOnlyOldestAndStillRecognizesRenames() {
        var cache = NameCache()
        let ids = (0..<513).map { _ in UUID() }
        var reads = 0
        func read() -> String? { reads += 1; return "Speaker" }
        for id in ids {
            XCTAssertNil(cache.model(id, local: "Speaker", at: 0, systemName: read()))
        }
        for id in ids.dropFirst() {
            XCTAssertNil(cache.model(id, local: nil, at: 1, systemName: read()))
        }
        XCTAssertEqual(reads, 513)
        XCTAssertNil(cache.model(ids[0], local: nil, at: 2, systemName: read()))
        XCTAssertEqual(reads, 514)
        XCTAssertEqual(cache.model(ids[100], local: Target.name, at: 2, systemName: read()), .redmi8Pro)
        XCTAssertEqual(reads, 514)
        cache.clearMisses()
        XCTAssertEqual(cache.model(ids[100], local: nil, at: 3, systemName: read()), .redmi8Pro)
        XCTAssertNil(cache.model(ids[101], local: nil, at: 3, systemName: read()))
        XCTAssertEqual(reads, 515)
    }

    func testIndexedMatcherAgreesWithIndependentSearch() {
        let records = ["00-00-00-12-34-56", "56-34-12-00-00-00", "11-22-33-12-34-56",
                       "44-55-66-77-77-77", "12-34-56-56-34-12", "5A-0B-CC-DD-EE-FF"]
        let paired = records.enumerated().map { Headset(BudsModel.catalog[$0.offset], address: $0.element) }
        let addresses = records.map { Target.bytes(of: $0)! }
        let matcher = BeaconMatcher(paired)
        func expected(_ fields: [Data], _ branded: Bool, _ name: BudsModel?) -> BeaconMatcher.Match {
            for size in (branded ? [6, 3] : [6]) {
                let hits = addresses.indices.filter { i in
                    let tail = addresses[i].suffix(size)
                    guard Set(tail).count > 1 else { return false }
                    return fields.contains { field in
                        field.range(of: Data(tail)) != nil || field.range(of: Data(tail.reversed())) != nil
                    }
                }
                if let i = hits.first {
                    guard hits.count == 1 && (name == nil || name == paired[i].model) else { return .conflict }
                    return .found(paired[i])
                }
            }
            guard let name else { return .anonymous }
            return paired.first { $0.model == name }.map(BeaconMatcher.Match.found) ?? .conflict
        }
        var fields = [Data(), Data([0x12, 0x34]), Data([0x56]), Data([0x77, 0x77, 0x77])]
        for address in addresses {
            for length in [3, 6] {
                let tail = address.suffix(length)
                fields.append(Data([0, 9] + tail + [0]).dropFirst())
                fields.append(Data(tail.reversed()))
            }
        }
        for (i, maker) in fields.enumerated() {
            for service in fields {
                for branded in [true, false] {
                    let name = i.isMultiple(of: 3) ? paired[i % paired.count].model : nil
                    let result = matcher.identify(name: name, maker: maker, services: [service], branded: branded)
                    XCTAssertEqual(result, expected([maker, service], branded, name))
                }
            }
        }
    }
}
