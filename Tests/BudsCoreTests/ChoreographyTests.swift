import XCTest
@testable import BudsCore

final class ChoreographyTests: XCTestCase {
    func testOpenDoesNotImplyLink() {
        var tour = Choreography()
        tour.show(.waiting, at: 0, new: true)
        XCTAssertEqual(tour.pose(at: 0).lid, 0)
        XCTAssertGreaterThan(tour.pose(at: 0.90).lid, 1.7)
        XCTAssertGreaterThan(tour.pose(at: 1.03).right.y, tour.pose(at: 1.03).left.y)
        XCTAssertFalse(tour.playing(at: 2.3))
        XCTAssertNil(tour.turn)
        XCTAssertEqual(tour.pose(at: 10).light, 0)
    }

    func testLateConnectContinuesFromRestAndDoesNotReplay() {
        var tour = Choreography()
        tour.show(.waiting, at: 0, new: true)
        let atRest = tour.pose(at: 8).uniforms(width: 540, height: 408, samples: 2)
        tour.show(.connecting, at: 8, new: false)
        XCTAssertEqual(atRest, tour.pose(at: 8).uniforms(width: 540, height: 408, samples: 2))
        XCTAssertTrue(tour.playing(at: 8))
        XCTAssertFalse(tour.playing(at: 10.2))
        XCTAssertEqual(tour.pose(at: 12).light, 0)
        tour.show(.connected, at: 12, new: false)
        XCTAssertTrue(tour.playing(at: 12.2))
        XCTAssertEqual(tour.pose(at: 12.4).light, 1)
        tour.show(.connected, at: 14, new: false)
        XCTAssertEqual(tour.turn, 8)
        XCTAssertEqual(tour.linked, 12)
        XCTAssertFalse(tour.playing(at: 14))
    }

    func testFastLinkAndDirectLinkGiveSameAnimation() {
        var first = Choreography(), direct = Choreography()
        first.show(.waiting, at: 3, new: true)
        first.show(.connected, at: 3.14, new: false)
        direct.show(.connected, at: 3, new: true)
        XCTAssertEqual(first, direct)
        XCTAssertEqual(direct.pose(at: 3.2).light, 0)
        XCTAssertEqual(direct.pose(at: 6.3).light, 1)
        XCTAssertFalse(direct.playing(at: 6.3))
    }

    func testStemsExitBeforeSwivelAndFiniteUniforms() {
        var tour = Choreography()
        tour.show(.preview, at: 0, new: true)
        for frame in 0..<420 {
            let pose = tour.pose(at: Double(frame) / 120)
            for pod in [pose.left, pose.right] where pod.y <= 19.6 {
                XCTAssertLessThan(abs(pod.x - 15.55), 0.15)
                XCTAssertLessThan(abs(pod.w), 0.06)
                XCTAssertLessThan(abs(pod.z - 0.8), 0.25)
            }
            let data = pose.uniforms(width: 540, height: 408, samples: 2)
            XCTAssertEqual(data.count, 8)
            for item in data {
                XCTAssertTrue(item.x.isFinite && item.y.isFinite && item.z.isFinite && item.w.isFinite)
            }
        }
        tour.stop()
        XCTAssertNil(tour.began)
        XCTAssertFalse(tour.playing(at: 2))
        tour.show(.preview, at: 6, new: true)
        XCTAssertEqual(tour.pose(at: 6).lid, 0)
    }
}
