import Combine
import XCTest
import BudsCore
@testable import RedmiBuds

private let first = Headset(.redmi8Pro, address: "02-01-02-03-04-05")
private let second = Headset(.redmi8Pro, address: "02-01-02-03-04-06")
private let buds = HeadphoneOutput(id: 11, uid: "02:01:02:03:04:05:output", model: .redmi8Pro)
private let twin = HeadphoneOutput(id: 22, uid: "02-01-02-03-04-06:output", model: .redmi8Pro)

/// No Core Audio writes or system preferences, even on a machine with a
/// matching headset. Notifications are explicitly driven by each test.
private final class SimulatedAudio: OutputHardware {
    var outputs = [buds]
    var current: UInt32 = buds.id
    var level: Float? = 0.42
    var muted: Bool? = false
    var writable = true
    var delayRoute = false
    var fail = false
    var commands = [OutputChange]()
    var observed = 0
    var changed: (@MainActor (Bool) -> Void)?
    var reads = 0

    func headphones() -> [HeadphoneOutput] { outputs }

    func read(_ device: HeadphoneOutput?) -> OutputState {
        reads += 1
        let available = device.flatMap { outputs.contains($0) ? $0 : nil }
        if let available, available.id == current {
            return OutputState(device: available, currentID: current, volume: level, muted: muted)
        }
        return OutputState(device: available, currentID: current, currentName: "扬声器", canSwitch: writable)
    }

    func write(_ change: OutputChange, to device: HeadphoneOutput) -> Bool {
        commands.append(change)
        if fail { return false }
        switch change {
        case .useHeadphones: if !delayRoute { current = device.id }
        case .volume(let next): level = next
        case .mute(let next): muted = next
        }
        return true
    }

    func observe(_ device: HeadphoneOutput?, change: @escaping @MainActor (Bool) -> Void) -> () -> Void {
        observed += 1
        changed = change
        return {
            self.observed -= 1
            self.changed = nil
        }
    }
}

final class HeadphoneAudioTests: XCTestCase {
    func testOnlyThePairedTargetAndItsUniqueOutputCanBeControlled() {
        let pair = [first, second]
        XCTAssertEqual(HeadphoneOutput.resolve(first, paired: pair, outputs: [twin, buds]), buds)
        XCTAssertEqual(HeadphoneOutput.resolve(second, paired: pair, outputs: [buds, twin]), twin)
        XCTAssertNil(HeadphoneOutput.resolve(first, paired: pair, outputs: [twin]))
        XCTAssertNil(HeadphoneOutput.resolve(first, paired: [second], outputs: [buds]))
        XCTAssertNil(HeadphoneOutput.resolve(first, paired: pair, outputs: [buds, buds]))
        let wrong = HeadphoneOutput(id: 40, uid: buds.uid, model: BudsModel.identify("REDMI Buds 8")!)
        XCTAssertNil(HeadphoneOutput.resolve(first, paired: [first], outputs: [wrong]))
        let anonymous = Headset(.redmi8Pro)
        XCTAssertNil(HeadphoneOutput.resolve(anonymous, paired: [anonymous], outputs: [buds]))
    }

    func testOpaqueUIDRequiresUniqueNameOnBothSides() {
        let opaque = HeadphoneOutput(id: 7, uid: "bt-opaque", model: .redmi8Pro)
        XCTAssertEqual(HeadphoneOutput.resolve(first, paired: [first], outputs: [opaque]), opaque)
        XCTAssertNil(HeadphoneOutput.resolve(first, paired: [first, second], outputs: [opaque]))
        XCTAssertNil(HeadphoneOutput.resolve(first, paired: [first], outputs: [twin, opaque]))
        XCTAssertEqual(HeadphoneOutput.resolve(first, paired: [first, second], outputs: [opaque, buds]), buds)
    }

    func testSharedModelCodeDoesNotResolveAnAmbiguousOpaqueUID() {
        let shared = Headset(BudsModel.identify("M2349E1")!, address: first.address)
        let specific = Headset(BudsModel.identify("REDMI Buds 6 Lite")!, address: second.address)
        let unknown = HeadphoneOutput(id: 32, uid: "opaque", model: BudsModel.identify("REDMI Buds 5C")!)
        XCTAssertNil(HeadphoneOutput.resolve(shared, paired: [shared, specific], outputs: [unknown]))
    }

    @MainActor func testOpeningAndClosingOnlyObserveAndRemoveListeners() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        audio.show(first, paired: [first])
        XCTAssertEqual(driver.observed, 1)
        XCTAssertEqual(audio.state.volume, 0.42)
        driver.level = 0.33
        driver.changed?(false)
        XCTAssertEqual(audio.state.volume, 0.33)
        let delayed = driver.changed
        let last = audio.state
        audio.stop()
        let reads = driver.reads
        delayed?(true)
        audio.apply(.volume(1), from: last)
        XCTAssertEqual(driver.reads, reads)
        XCTAssertEqual(driver.observed, 0)
        XCTAssertTrue(driver.commands.isEmpty)
        XCTAssertEqual(audio.state, OutputState())
    }

    @MainActor func testLeavingDashboardStopsReadsAndWritesUntilRouteIsRevalidated() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        let frame = audio.state
        let late = driver.changed
        let reads = driver.reads
        audio.suspend()
        XCTAssertEqual(driver.observed, 0)
        XCTAssertEqual(audio.state, frame) // Preserve the outgoing transition.
        driver.current = 99
        for _ in 0..<100 {
            late?(true)
            audio.reload()
            audio.apply(.volume(0.2), from: frame)
            audio.rememberVolume(from: frame)
        }
        XCTAssertNil(audio.favoriteVolume)
        XCTAssertEqual(driver.reads, reads)
        XCTAssertTrue(driver.commands.isEmpty)
        audio.show(first, paired: [first])
        XCTAssertEqual(driver.observed, 1)
        XCTAssertEqual(audio.state.currentID, 99)
        audio.apply(.mute(true), from: frame)
        XCTAssertTrue(driver.commands.isEmpty)
        audio.stop()
        XCTAssertEqual(driver.observed, 0)
    }

    @MainActor func testReopeningRevalidatesAudioWithoutPublishingAnEmptyFrame() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        defer { audio.stop() }
        let reads = driver.reads
        var frames = [OutputState]()
        let subscription = audio.$state.dropFirst().sink { frames.append($0) }
        defer { subscription.cancel() }
        for _ in 0..<12 {
            audio.suspend()
            XCTAssertEqual(driver.observed, 0)
            audio.show(first, paired: [first])
            XCTAssertEqual(driver.observed, 1)
        }
        XCTAssertEqual(driver.reads, reads + 12)
        XCTAssertTrue(frames.isEmpty)
        audio.suspend()
        driver.level = 0.18
        audio.show(first, paired: [first])
        XCTAssertEqual(frames.map(\.volume), [0.18])
    }

    @MainActor func testMuteAndVolumeReflectTheDeviceAndNeverImplicitlyUnmute() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        audio.apply(.mute(true), from: audio.state)
        audio.apply(.volume(0.24), from: audio.state)
        XCTAssertEqual(audio.state.muted, true)
        XCTAssertEqual(audio.state.volume, 0.24)
        audio.apply(.mute(false), from: audio.state)
        XCTAssertEqual(audio.state.muted, false)
        XCTAssertEqual(driver.commands, [.mute(true), .volume(0.24), .mute(false)])
        audio.stop()
    }

    @MainActor func testAudioOnlyConnectionShowsTheOutputNameWithoutControls() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(Headset(.redmi8Pro), paired: [])
        XCTAssertEqual(audio.state.currentName, "扬声器")
        XCTAssertNil(audio.state.device)
        for change: OutputChange in [.useHeadphones, .mute(true), .volume(0.3)] {
            audio.apply(change, from: audio.state)
        }
        XCTAssertTrue(driver.commands.isEmpty)
        audio.stop()
        XCTAssertEqual(driver.observed, 0)
    }

    @MainActor func testInvalidAndReadOnlyControlsNeverIssueCommands() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        for value: Float in [-1, 1.1, .nan, .infinity] {
            audio.apply(.volume(value), from: audio.state)
        }
        audio.apply(.useHeadphones, from: audio.state)
        driver.level = nil
        driver.muted = nil
        driver.changed?(false)
        audio.apply(.volume(0.5), from: audio.state)
        audio.apply(.mute(true), from: audio.state)
        driver.current = 99
        driver.writable = false
        driver.changed?(true)
        audio.apply(.useHeadphones, from: audio.state)
        XCTAssertTrue(driver.commands.isEmpty)
        audio.stop()
    }

    @MainActor func testStaleSliderCannotAffectAnotherOutputOrAReusedDeviceID() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        let prior = audio.state
        driver.current = 99 // speaker changed before the notification arrived
        audio.apply(.volume(0.80), from: prior)
        XCTAssertFalse(audio.state.isCurrent)
        driver.current = buds.id
        driver.changed?(true)
        driver.outputs = [HeadphoneOutput(id: buds.id, uid: twin.uid, model: .redmi8Pro)]
        audio.apply(.mute(true), from: prior)
        XCTAssertNil(audio.state.device)
        XCTAssertTrue(driver.commands.isEmpty)
        audio.stop()
    }

    @MainActor func testChangingTheSelectedHeadsetInvalidatesOldButtons() async {
        let driver = SimulatedAudio()
        driver.outputs = [buds, twin]
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first, second])
        let old = audio.state
        audio.show(second, paired: [first, second])
        audio.apply(.volume(1), from: old)
        XCTAssertEqual(audio.state.device, twin)
        XCTAssertEqual(driver.observed, 1)
        audio.apply(.useHeadphones, from: audio.state)
        XCTAssertTrue(audio.state.isCurrent)
        XCTAssertEqual(driver.current, twin.id)
        XCTAssertEqual(driver.commands, [.useHeadphones])
        audio.show(nil, paired: [])
        XCTAssertEqual(driver.observed, 0)
    }

    @MainActor func testSwitchWaitsForConfirmationAndNeverReplaysTheRequest() async {
        let driver = SimulatedAudio()
        driver.current = 99
        driver.delayRoute = true
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        let old = audio.state
        audio.apply(.volume(0.6), from: old)
        audio.apply(.mute(true), from: old)
        XCTAssertTrue(driver.commands.isEmpty)
        audio.apply(.useHeadphones, from: old)
        audio.apply(.useHeadphones, from: old)
        XCTAssertTrue(audio.switching)
        XCTAssertFalse(audio.state.isCurrent)
        driver.current = buds.id
        driver.changed?(true)
        XCTAssertFalse(audio.switching)
        XCTAssertTrue(audio.state.isCurrent)
        XCTAssertEqual(driver.commands, [.useHeadphones])
        audio.stop()
    }

    @MainActor func testSwitchTimeoutDoesNotRetryOrImplySuccess() async {
        let driver = SimulatedAudio()
        driver.current = 99
        driver.delayRoute = true
        let audio = HeadphoneAudio(hardware: driver, confirmationDelay: .milliseconds(35))
        audio.show(first, paired: [first])
        // The confirmation task may not start immediately on a busy runner.
        // Wait for its published result instead of racing it with a second sleep.
        let timedOut = expectation(description: "等待输出切换超时")
        let subscription = audio.$error.compactMap { $0 }.sink { _ in timedOut.fulfill() }
        defer { subscription.cancel(); audio.stop() }
        audio.apply(.useHeadphones, from: audio.state)
        XCTAssertTrue(audio.switching)
        XCTAssertNil(audio.error)
        await fulfillment(of: [timedOut], timeout: 3)
        XCTAssertFalse(audio.switching)
        XCTAssertFalse(audio.state.isCurrent)
        XCTAssertEqual(audio.error, "未能切换输出")
        XCTAssertEqual(driver.commands, [.useHeadphones])
    }

    @MainActor func testLateDuplicateOutputPreventsSwitchEvenBeforeNotification() async {
        let driver = SimulatedAudio()
        driver.outputs = [HeadphoneOutput(id: 11, uid: "opaque", model: .redmi8Pro)]
        driver.current = 99
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        let button = audio.state
        XCTAssertTrue(button.allows(.useHeadphones))
        driver.outputs.append(twin)
        audio.apply(.useHeadphones, from: button)
        XCTAssertNil(audio.state.device)
        XCTAssertTrue(driver.commands.isEmpty)
        audio.stop()
    }

    @MainActor func testLateAmbiguityStopsAnOpaqueVolumeDragAndMute() async {
        let opaque = HeadphoneOutput(id: buds.id, uid: "opaque", model: .redmi8Pro)
        for change: OutputChange in [.volume(0.7), .mute(true)] {
            let driver = SimulatedAudio()
            driver.outputs = [opaque]
            let audio = HeadphoneAudio(hardware: driver)
            audio.show(first, paired: [first])
            let prior = audio.state
            XCTAssertTrue(prior.allows(change))
            driver.outputs.append(twin)
            audio.apply(change, from: prior)
            XCTAssertNil(audio.state.device)
            XCTAssertTrue(driver.commands.isEmpty)
            driver.outputs = [opaque]
            driver.changed?(true)
            audio.apply(change, from: audio.state)
            XCTAssertEqual(driver.commands, [change])
            XCTAssertEqual(driver.observed, 1)
            audio.stop()
        }
    }

    @MainActor func testWriteFailureShowsTheActualLevelAndCanRecover() async {
        let driver = SimulatedAudio()
        driver.fail = true
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        audio.apply(.volume(0.75), from: audio.state)
        XCTAssertEqual(audio.state.volume, 0.42)
        XCTAssertNotNil(audio.error)
        driver.fail = false
        audio.apply(.volume(0.4), from: audio.state)
        XCTAssertEqual(audio.state.volume, 0.4)
        XCTAssertNil(audio.error)
        audio.stop()
    }
}

extension HeadphoneAudioTests {
    @MainActor func testPropertyBurstsCoalesceAndDeviceDiscoveryWins() async {
        var events = [Bool]()
        let changes = OutputNotifications { events.append($0) }
        for i in 0..<1000 { changes.receive(discover: i == 321) }
        XCTAssertTrue(events.isEmpty)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(events, [true])
        changes.receive(discover: false)
        changes.receive(discover: false)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(events, [true, false])
        changes.receive(discover: true)
        changes.cancel()
        changes.receive(discover: true)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(events, [true, false])
    }

    @MainActor func testIdenticalVolumeStepsDoNotWriteOrRepublish() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        var notifications = 0
        let subscription = audio.objectWillChange.sink { notifications += 1 }
        for _ in 0..<50 { audio.apply(.volume(0.42), from: audio.state) }
        XCTAssertTrue(driver.commands.isEmpty)
        XCTAssertEqual(notifications, 0)
        driver.level = 0.25 // A hardware key changed it before the property callback.
        audio.apply(.volume(0.42), from: audio.state)
        XCTAssertEqual(driver.commands, [.volume(0.42)])
        audio.apply(.volume(0.5), from: audio.state)
        XCTAssertEqual(notifications, 1)
        subscription.cancel()
        audio.stop()
    }
}

extension HeadphoneAudioTests {
    @MainActor func testRememberAndForgetVolumeAreLocalAndRestoreIsExplicit() async throws {
        let suite = "RedmiBudsTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver, preferences: defaults)
        audio.show(first, paired: [first])
        XCTAssertNil(audio.favoriteVolume)
        audio.rememberVolume(from: audio.state)
        XCTAssertEqual(audio.favoriteVolume, 0.42)
        audio.stop()

        driver.muted = true
        driver.level = 0.1
        let reopened = HeadphoneAudio(hardware: driver, preferences: defaults)
        reopened.show(first, paired: [first])
        XCTAssertEqual(reopened.favoriteVolume, 0.42)
        XCTAssertTrue(driver.commands.isEmpty)
        reopened.restoreVolume(from: reopened.state)
        reopened.restoreVolume(from: reopened.state)
        XCTAssertEqual(driver.commands, [.volume(0.42)])
        XCTAssertEqual(reopened.state.muted, true)
        driver.level = 0
        driver.changed?(false)
        reopened.rememberVolume(from: reopened.state)
        XCTAssertEqual(HeadphoneAudio(hardware: driver, preferences: defaults).favoriteVolume, 0)
        reopened.forgetVolume()
        reopened.restoreVolume(from: reopened.state)
        XCTAssertNil(HeadphoneAudio(hardware: driver, preferences: defaults).favoriteVolume)
        XCTAssertEqual(driver.commands, [.volume(0.42)])
        reopened.stop()
    }

    @MainActor func testFavoriteVolumeRejectsStaleUIAndRechecksTheOutput() async {
        let driver = SimulatedAudio()
        let audio = HeadphoneAudio(hardware: driver)
        audio.show(first, paired: [first])
        let previous = audio.state
        driver.level = 0.2
        driver.changed?(false)
        audio.rememberVolume(from: previous)
        XCTAssertNil(audio.favoriteVolume)
        audio.rememberVolume(from: audio.state)
        driver.level = 0.5
        driver.changed?(false)
        let displayed = audio.state
        driver.current = 99
        audio.restoreVolume(from: displayed)
        XCTAssertFalse(audio.state.isCurrent)
        audio.rememberVolume(from: displayed)
        XCTAssertEqual(audio.favoriteVolume, 0.2)
        audio.stop()
        audio.restoreVolume(from: displayed)
        XCTAssertTrue(driver.commands.isEmpty)
    }
}
