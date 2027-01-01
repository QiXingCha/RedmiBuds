import XCTest
import BudsCore
@testable import RedmiBuds

final class ConnectionPromptsTests: XCTestCase {
    @MainActor func testPauseOnlySuppressesAutomaticConnectionCards() async {
        let prompts = ConnectionPrompts()
        XCTAssertTrue(prompts.shouldPresentConnection(.connected, completingRequest: false))
        XCTAssertFalse(prompts.shouldPresentConnection(.none, completingRequest: false))
        prompts.setPause(until: Date(timeIntervalSinceNow: 120))
        XCTAssertTrue(prompts.paused)
        XCTAssertFalse(prompts.shouldPresentConnection(.connected, completingRequest: false))
        XCTAssertTrue(prompts.shouldPresentConnection(.connected, completingRequest: true))
        XCTAssertTrue(prompts.shouldPresentConnection(.none, completingRequest: true))
        prompts.checkClock()
        XCTAssertTrue(prompts.paused)
        prompts.setPause(until: nil)
        XCTAssertFalse(prompts.paused)
        XCTAssertNil(prompts.deadline)
        XCTAssertTrue(prompts.shouldPresentConnection(.connected, completingRequest: false))
        prompts.setPause(until: .distantPast)
        XCTAssertNil(prompts.deadline)
    }

    @MainActor func testReplacedTimerCannotCancelNextPauseAndExpiryRestoresPrompts() async throws {
        let prompts = ConnectionPrompts()
        var changes = [Bool]()
        prompts.onChange = { [weak prompts] in changes.append(prompts?.paused == true) }
        prompts.setPause(until: Date(timeIntervalSinceNow: 0.02))
        prompts.setPause(until: Date(timeIntervalSinceNow: 60))
        try await Task.sleep(for: .milliseconds(75))
        XCTAssertTrue(prompts.paused)
        XCTAssertEqual(changes, [true, true])
        let expired = expectation(description: "自动恢复提示")
        prompts.onChange = { [weak prompts] in if prompts?.deadline == nil { expired.fulfill() } }
        prompts.setPause(until: Date(timeIntervalSinceNow: 0.03))
        await fulfillment(of: [expired], timeout: 1)
        XCTAssertFalse(prompts.paused)
        XCTAssertNil(prompts.deadline)
    }

    @MainActor func testPreviewHasNoAccessToLiveHistory() async {
        var watch = BatteryWatch()
        watch.receive(Levels([24, 27, 50])!, at: 10)
        let example = BatteryHistory.example
        XCTAssertGreaterThan(example.samples.count, 1)
        XCTAssertEqual(example.duration, 5400)
        XCTAssertEqual(watch.history.samples.count, 1)
        XCTAssertEqual(watch.levels(at: 10)?.earPercent, 24)
    }
}
