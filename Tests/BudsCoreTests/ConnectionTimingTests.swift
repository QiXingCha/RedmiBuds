import XCTest
import BudsCore

final class ConnectionTimingTests: XCTestCase {
    func testFastChecksExpireWithoutAConnectionEvent() {
        var checks = ConnectionChecks()
        func idle(_ now: Double) -> Double {
            checks.interval(at: now, paired: true, connected: false, connecting: false, hasNotifications: true)
        }
        XCTAssertEqual(idle(0), 8)
        checks.expectConnection(at: 1)
        XCTAssertEqual(idle(1), 0.65)
        XCTAssertEqual(idle(12.99), 0.65)
        XCTAssertEqual(idle(13), 8)
        checks.expectConnection(at: 20)
        checks.expectConnection(at: 30)
        XCTAssertEqual(idle(33), 0.65)
        XCTAssertEqual(idle(42), 8)
    }

    func testManualAttemptAndNotificationFallbacks() {
        let checks = ConnectionChecks()
        func interval(paired: Bool = true, live: Bool = false, connecting: Bool = false,
                      notifications: Bool = true) -> Double {
            checks.interval(at: 50, paired: paired, connected: live,
                            connecting: connecting, hasNotifications: notifications)
        }
        XCTAssertEqual(interval(paired: false), 8)
        XCTAssertEqual(interval(connecting: true), 0.65)
        XCTAssertEqual(interval(notifications: false), 0.65)
        XCTAssertEqual(interval(live: true), 12)
        XCTAssertEqual(interval(live: true, notifications: false), 3)
    }

    func testOverlappingSleepAndSessionChangesResumeOnlyOnce() {
        var state = Suspension()
        XCTAssertFalse(state.set(.session, inactive: false))
        XCTAssertTrue(state.set(.display, inactive: true))
        XCTAssertFalse(state.set(.display, inactive: true))
        XCTAssertFalse(state.set(.computer, inactive: true))
        XCTAssertFalse(state.set(.session, inactive: true))
        XCTAssertFalse(state.set(.computer, inactive: false))
        XCTAssertFalse(state.set(.display, inactive: false))
        XCTAssertTrue(state.paused)
        XCTAssertTrue(state.set(.session, inactive: false))
        XCTAssertFalse(state.paused)
        XCTAssertFalse(state.set(.session, inactive: false))
    }
}
