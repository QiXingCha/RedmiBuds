import XCTest
import BudsCore
@testable import RedmiBuds

@MainActor
private final class SimulatedChannel: MiWearTransport {
    var event: ((MiWearEvent) -> Void)?
    var isOpen = false
    var slow = false
    var stallsUntilDiscovery = false
    var openFailure: MiWearFailure?
    var openRequests = [Bool]()
    var opens: Int { openRequests.count }
    var closes = 0
    var onClose: (() -> Void)?
    var writes: [[UInt8]] = []
    var answer: (([UInt8]) -> [UInt8]?)?

    func open(refreshServices: Bool) {
        openRequests.append(refreshServices)
        if let openFailure { event?(.failed(openFailure)); return }
        if !slow && (!stallsUntilDiscovery || refreshServices) { complete() }
    }

    func complete() {
        isOpen = true
        event?(.opened)
    }

    func send(_ bytes: [UInt8]) -> Bool {
        writes.append(bytes)
        if let response = answer?(bytes) { event?(.data(response)) }
        return true
    }

    func close() {
        closes += 1
        isOpen = false
        onClose?()
    }
}

private func response(_ command: [UInt8], payload: [UInt8] = [], status: UInt8 = 0) -> [UInt8] {
    [254, 220, 186, 0, command[4], 0, UInt8(payload.count + 2), status, command[7]] + payload + [239]
}

private func hint(_ mode: NoiseMode, strength: UInt8 = 0, sequence: UInt8 = 3) -> [UInt8] {
    [254,220,186,199,244,0,6,sequence,4,0,11,mode.rawValue,strength,239]
}

final class MiWearClientTests: XCTestCase {
    @MainActor func testBatteryAndModeUseOneChannelUntilStop() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        link.answer = { command in
            switch command[4] {
            case 2: return response(command, payload: [4,7,228,228,50])
            case 242: return response(command)
            default: return response(command, payload: [4,0,11,1,19])
            }
        }
        let levels = await client.readBattery()
        XCTAssertEqual(levels?.left?.charging, true)
        XCTAssertEqual(levels?.caseLevel?.percent, 50)
        let result = try await client.noise(.cancellation, strength: 19)
        XCTAssertEqual(result.0, .cancellation)
        XCTAssertEqual(result.1, 19)
        XCTAssertEqual(link.opens, 1)
        XCTAssertEqual(link.closes, 0)
        XCTAssertEqual(link.writes.map { $0[4] }, [2, 242, 243])
        XCTAssertEqual(link.writes.map { $0[7] }, [1, 2, 3])
        link.complete()
        XCTAssertEqual(link.writes.count, 3)
        client.stop()
        XCTAssertEqual(link.closes, 1)
    }

    @MainActor func testLateOpenNeverReplaysExpiredWrite() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link, timeout: 0.025)
        link.slow = true
        var recovered = 0
        client.onLateOpen = { recovered += 1 }
        do {
            _ = try await client.noise(.transparency)
            XCTFail("打开超时不应报告切换成功")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .opening)
        }
        let levels = await client.readBattery()
        XCTAssertNil(levels)
        XCTAssertEqual(link.opens, 1)
        XCTAssertEqual(link.closes, 0)
        link.complete()
        XCTAssertEqual(recovered, 1)
        XCTAssertTrue(link.writes.isEmpty)
        link.answer = { response($0, payload: [4,0,11,0,0]) }
        let state = try await client.noise()
        XCTAssertEqual(state.0, .off)
        XCTAssertEqual(link.writes.map { $0[4] }, [243])
        XCTAssertEqual(link.opens, 1)
    }

    @MainActor func testMissingAckOnlyRetriesRead() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link, timeout: 0.025)
        link.answer = { $0[4] == 242 ? nil : response($0, payload: [4,0,11,2,1]) }
        let result = try await client.noise(.transparency, strength: 1)
        XCTAssertEqual(result.0, .transparency)
        XCTAssertEqual(link.writes.map { $0[4] }, [242,243])
    }

    @MainActor func testLostModeReplyRecoversAndIgnoresLateSequenceWithoutReplayingWrite() async throws {
        for target: NoiseMode? in [nil, .transparency] {
            let link = SimulatedChannel()
            let client = MiWearClient(link, timeout: 0.03)
            defer { client.stop() }
            var missing: [UInt8]?
            link.answer = { command in
                if command[4] == 242 { return response(command) }
                guard let stale = missing else {
                    missing = response(command, payload: [4,0,11,0,0])
                    return nil
                }
                return stale + response(command, payload: [4,0,11,2,1])
            }
            let mode = try await client.noise(target, retryOpen: true)
            XCTAssertEqual(mode.0, .transparency)
            XCTAssertEqual(mode.1, 1)
            XCTAssertEqual(link.openRequests, [false, true])
            XCTAssertEqual(link.writes.map { $0[4] }, target == nil ? [243,243] : [242,243,243])
            XCTAssertEqual(Set(link.writes.map { $0[7] }).count, link.writes.count)
        }
    }

    @MainActor func testChannelClosesDuringReadAndReopensOnce() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link, timeout: 0.05)
        defer { client.stop() }
        link.answer = { [weak link] command in
            if link?.opens == 1 {
                link?.event?(.failed(.closed))
                return nil
            }
            return response(command, payload: [4,0,11,1,19])
        }
        let mode = try await client.noise(retryOpen: true)
        XCTAssertEqual(mode.0, .cancellation)
        XCTAssertEqual(link.opens, 2)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,243])
    }

    @MainActor func testRejectedModeReadDoesNotRetry() async {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        defer { client.stop() }
        link.answer = { response($0, status: 1) }
        do {
            _ = try await client.noise(retryOpen: true)
            XCTFail("耳机拒绝读取时不应报告成功")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .rejected)
        }
        XCTAssertEqual(link.writes.map { $0[4] }, [243])
    }

    @MainActor func testLateOpenDuringRecoveryUsesOriginalChannel() async throws {
        let link = SimulatedChannel()
        link.slow = true
        link.answer = { response($0, payload: [4,0,11,2,0]) }
        let client = MiWearClient(link, timeout: 0.03)
        defer { client.stop() }
        let late = expectation(description: "首个连接已超时")
        client.trace = { if $0.contains("稍后重试") { late.fulfill() } }
        let pending = Task { try await client.noise(retryOpen: true) }
        await fulfillment(of: [late], timeout: 1)
        link.complete()
        let result = try await pending.value
        XCTAssertEqual(result.0, .transparency)
        XCTAssertEqual(link.opens, 1)
        XCTAssertEqual(link.writes.map { $0[4] }, [243])
    }

    @MainActor func testTruncatedAckDoesNotBlockReadbackOnTheSameChannel() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link, timeout: 0.03)
        link.answer = { command in
            if command[4] == 242 {
                // The transport lost the tail. The apparent frame length is
                // plausible, but longer than the following mode reply.
                return [254, 220, 186, 0, 242, 0, 60, 0, command[7]]
            }
            return response(command, payload: [4, 0, 11, 2, 0])
        }
        let result = try await client.noise(.transparency)
        XCTAssertEqual(result.0, .transparency)
        XCTAssertEqual(link.writes.map { $0[4] }, [242, 243])
        XCTAssertEqual(link.opens, 1)
    }

    @MainActor func testPauseDropsAnIncompleteNotificationButKeepsTheChannel() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link, timeout: 0.03)
        link.answer = { response($0, payload: [4, 0, 11, 1, 19]) }
        _ = try await client.noise()
        link.event?(.data([254, 220, 186, 199, 244, 0, 100, 0]))
        client.pause()
        let state = try await client.noise()
        XCTAssertEqual(state.0, .cancellation)
        XCTAssertEqual(link.opens, 1)
    }

    @MainActor func testStaleReadbackWaitsAndQueriesAgain() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        var reads = 0
        link.answer = {
            if $0[4] == 242 { return response($0) }
            reads += 1
            return response($0, payload: [4,0,11,reads == 1 ? 0 : 2,0])
        }
        let result = try await client.noise(.transparency)
        XCTAssertEqual(result.0, .transparency)
        XCTAssertEqual(link.writes.map { $0[4] }, [242,243,243])
    }

    @MainActor func testRejectedCommandDoesNotAssumeSuccess() async {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        link.answer = { response($0, status: 1) }
        do {
            _ = try await client.noise(.off)
            XCTFail("耳机拒绝的指令不应高亮")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .rejected)
        }
        XCTAssertEqual(link.writes.count, 1)
    }

    @MainActor func testRemoteCloseDropsPartialFramesAndNextReadReopens() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        link.answer = { response($0, payload: [4,0,11,2,1]) }
        _ = try await client.noise()
        link.event?(.data([254,220,186,0,243,1,255]))
        link.event?(.failed(.closed))
        let result = try await client.noise()
        XCTAssertEqual(result.0, .transparency)
        XCTAssertEqual(link.opens, 2)
    }

    @MainActor func testStopWhileOpeningDiscardsPendingCommand() async {
        let link = SimulatedChannel()
        link.slow = true
        let client = MiWearClient(link)
        let pending = Task { try await client.noise(.off) }
        while link.opens == 0 { await Task.yield() }
        let late = link.event
        client.stop()
        late?(.opened)
        do {
            _ = try await pending.value
            XCTFail("断开后不应继续切换")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .disconnected)
        }
        XCTAssertTrue(link.writes.isEmpty)
    }

    @MainActor func testNotificationDuringAndBetweenReads() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        let note: [UInt8] = [254,220,186,199,241,0,2,42,0,239]
        link.answer = {
            guard $0[3] == 192 else { return nil }
            return note + response($0, payload: [4,0,11,1,12])
        }
        let result = try await client.noise()
        XCTAssertEqual(result.0, .cancellation)
        link.event?(.data(Array(note.prefix(2))))
        link.event?(.data(Array(note.dropFirst(2))))
        let ack: [UInt8] = [254,220,186,0,241,0,2,0,42,239]
        XCTAssertEqual(Array(link.writes.dropFirst()), [ack,ack])
    }
}

extension MiWearClientTests {
    @MainActor func testPauseCancelsCurrentRequestButPreservesTheLink() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        let pending = Task { try await client.noise() }
        while link.writes.isEmpty { await Task.yield() }
        client.pause()
        do {
            _ = try await pending.value
            XCTFail("暂停后不应接收旧请求")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .disconnected)
        }
        XCTAssertTrue(client.isReady)
        let stale = response(link.writes[0], payload: [4,0,11,0,0])
        link.answer = { stale + response($0, payload: [4,0,11,1,19]) }
        let current = try await client.noise()
        XCTAssertEqual(current.0, .cancellation)
        XCTAssertEqual(link.opens, 1)
        XCTAssertEqual(link.closes, 0)
        client.stop()
    }

    #if DEBUG
    @MainActor private func waitForMode(_ session: BatterySession) async throws {
        let end = ContinuousClock.now + .seconds(2)
        while session.noiseBusy && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(session.noiseBusy)
    }

    @MainActor func testSessionAllowsExplicitChangeAfterInitialReadTimeout() async throws {
        let link = SimulatedChannel()
        let session = BatterySession()
        session.simulateMode(nil, using: MiWearClient(link, timeout: 0.03))
        session.updateNoise()
        try await waitForMode(session)
        XCTAssertNotNil(session.noiseError)
        XCTAssertNil(session.noise)
        XCTAssertTrue(session.supportsNoise)
        link.answer = { command in
            if command[4] == 242 { return response(command) }
            return response(command, payload: [4,0,11,1,19])
        }
        session.updateNoise(.cancellation)
        session.updateNoise(.transparency)
        try await waitForMode(session)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,243,242,243])
        XCTAssertEqual(session.noise, .cancellation)
        XCTAssertNil(session.noiseError)
        session.stop()
        XCTAssertFalse(session.supportsNoise)
        XCTAssertNil(session.noise)
    }

    @MainActor func testSuccessAckWithUnchangedModeDoesNotHighlightRequestedModeOrRepeatWrite() async throws {
        let link = SimulatedChannel()
        link.answer = { command in
            command[4] == 242 ? response(command) : response(command, payload: [4,0,11,0,0])
        }
        let session = BatterySession()
        session.controlsVisible = true
        session.simulateMode(.off, using: MiWearClient(link))
        session.updateNoise(.transparency, manual: true)
        try await waitForMode(session)
        XCTAssertEqual(session.noise, .off)
        XCTAssertNil(session.requested)
        XCTAssertTrue(session.noiseError?.contains("戴好两只耳机") == true)
        XCTAssertEqual(link.writes.map { $0[4] }, [242,243,243])
        session.stop()
    }

    @MainActor func testWornRoundTripRemembersOriginalStrengthAndIgnoresOwnEcho() async throws {
        let link = SimulatedChannel()
        var setting: [UInt8] = [1, 12]
        link.answer = { command in
            guard command[3] == 192 else { return nil }
            if command[4] == 242 {
                setting = Array(command[11...12])
                return response(command) + hint(NoiseMode(rawValue: setting[0])!, strength: setting[1])
            }
            return response(command, payload: [4,0,11] + setting)
        }
        let session = BatterySession()
        session.controlsVisible = true
        session.simulateMode(nil, using: MiWearClient(link))
        for target: NoiseMode? in [nil, .transparency, .cancellation] {
            session.updateNoise(target, manual: true)
            try await waitForMode(session)
            XCTAssertEqual(session.noise, target ?? .cancellation)
            XCTAssertNil(session.noiseError)
        }
        try await Task.sleep(for: .milliseconds(250))
        let commands = link.writes.filter { $0[3] == 192 }
        XCTAssertEqual(commands.map { $0[4] }, [243,242,243,242,243])
        XCTAssertEqual(Array(commands[1][11...12]), [2,0])
        XCTAssertEqual(Array(commands[3][11...12]), [1,12])
        XCTAssertEqual(link.writes.filter { $0[3] == 0 }.count, 2)
        session.stop()
    }

    @MainActor func testNotificationOnlySchedulesOneReadAndCannotOverwriteTheResult() async throws {
        let link = SimulatedChannel()
        link.answer = { $0[3] == 192 ? response($0, payload: [4,0,11,1,19]) : nil }
        let session = BatterySession()
        session.controlsVisible = true
        session.simulateMode(.off, using: MiWearClient(link))
        session.updateNoise()
        try await waitForMode(session)
        link.event?(.data(hint(.transparency) + hint(.off)))
        XCTAssertEqual(session.noise, .cancellation)
        try await Task.sleep(for: .milliseconds(260))
        try await waitForMode(session)
        XCTAssertEqual(session.noise, .cancellation)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,244,244,243])
        link.event?(.data(hint(.off)))
        session.controlsVisible = false
        link.event?(.data(hint(.off)))
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(link.writes.map { $0[4] }, [243,244,244,243,244,244])
        session.stop()
    }

    @MainActor func testNotificationAlongsideInitialReadIsCheckedOnceWithoutPolling() async throws {
        let link = SimulatedChannel()
        var count = 0
        link.answer = { command in
            guard command[3] == 192 else { return nil }
            count += 1
            let payload: [UInt8] = count == 1 ? [4,0,11,0,0] : [4,0,11,1,19]
            return response(command, payload: payload) + hint(.transparency)
        }
        let session = BatterySession()
        session.controlsVisible = true
        session.simulateMode(nil, using: MiWearClient(link))
        session.updateNoise()
        try await waitForMode(session)
        XCTAssertEqual(session.noise, .off)
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertEqual(session.noise, .cancellation)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,244,243,244])
        session.stop()
    }

    @MainActor func testSelectingHighlightedModeChecksForAnUnreportedGestureBeforeWriting() async throws {
        let link = SimulatedChannel()
        var actual: NoiseMode = .off
        link.answer = { command in
            if command[4] == 242 {
                actual = .off
                return response(command)
            }
            return response(command, payload: [4,0,11,actual.rawValue,0])
        }
        let session = BatterySession()
        session.controlsVisible = true
        session.simulateMode(.off, using: MiWearClient(link))
        session.updateNoise(.off, manual: true)
        try await waitForMode(session)
        XCTAssertEqual(link.writes.map { $0[4] }, [243])
        actual = .transparency
        session.updateNoise(.off, manual: true)
        try await waitForMode(session)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,243,242,243])
        XCTAssertEqual(link.writes[2][11], NoiseMode.off.rawValue)
        XCTAssertEqual(session.noise, .off)
        XCTAssertNil(session.noiseError)
        session.stop()
    }

    @MainActor func testClosingPanelDuringReadbackDefersReleaseAndRetainsMode() async throws {
        let link = SimulatedChannel()
        var reads = 0
        link.answer = {
            if $0[4] == 242 { return response($0) }
            reads += 1
            return response($0, payload: [4,0,11,reads == 1 ? 0 : 2,0])
        }
        let session = BatterySession(idleDelay: 0.1)
        session.controlsVisible = true
        session.simulateMode(.off, using: MiWearClient(link))
        session.updateNoise(.transparency, manual: true)
        session.controlsVisible = false
        try await waitForMode(session)
        XCTAssertEqual(link.opens, 1)
        XCTAssertEqual(session.noise, .transparency)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(link.closes, 1)
        XCTAssertEqual(session.noise, .transparency)
        session.controlsVisible = true
        session.updateNoise()
        try await waitForMode(session)
        XCTAssertEqual(link.opens, 2)
        XCTAssertEqual(link.writes.map { $0[4] }, [242,243,243,243])
        session.stop()
    }
    #endif
}

extension MiWearClientTests {
    @MainActor func testManualRetryReplacesOnlyAnExpiredOpen() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link, timeout: 0.03)
        link.slow = true
        let first = Task { try await client.noise() }
        while link.opens == 0 { await Task.yield() }
        client.retryStalledOpen()
        XCTAssertEqual(link.closes, 0)
        do {
            _ = try await first.value
            XCTFail("未就绪的通道不应该返回模式")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .opening)
        }
        link.slow = false
        link.answer = { response($0, payload: [4,0,11,1,19]) }
        client.retryStalledOpen()
        let result = try await client.noise()
        XCTAssertEqual(result.0, .cancellation)
        XCTAssertEqual(link.opens, 2)
        XCTAssertEqual(link.closes, 1)
        XCTAssertEqual(link.openRequests, [false, true])
        client.retryStalledOpen()
        _ = try await client.noise()
        XCTAssertEqual(link.opens, 2)
        XCTAssertEqual(link.closes, 1)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,243])
        client.stop()
    }

    @MainActor func testForegroundBatteryRetryRecoversStalledOpenAndSharesItWithNoise() async throws {
        let link = SimulatedChannel()
        link.stallsUntilDiscovery = true
        let client = MiWearClient(link, timeout: 0.03)
        link.answer = { command in
            response(command, payload: command[4] == 2 ? [4,7,100,100,255] : [4,0,11,1,19])
        }
        let first = await client.readBattery()
        XCTAssertNil(first)
        XCTAssertTrue(link.writes.isEmpty)
        let second = await client.readBattery(retryOpen: true)
        let current = try await client.noise()
        XCTAssertEqual(second?.left?.percent, 100)
        XCTAssertEqual(current.0, .cancellation)
        XCTAssertEqual(current.1, 19)
        XCTAssertEqual(link.openRequests, [false, true])
        XCTAssertEqual(link.writes.map { $0[4] }, [2,243])
        client.stop()
    }

    @MainActor func testPanelReadCanRecoverAndDoesNotReopenAHealthyChannel() async throws {
        let link = SimulatedChannel()
        link.stallsUntilDiscovery = true
        link.answer = { response($0, payload: [4,0,11,0,0]) }
        let client = MiWearClient(link, timeout: 0.025)
        let state = try await client.noise(retryOpen: true)
        XCTAssertEqual(state.0, .off)
        _ = try await client.noise(retryOpen: true)
        XCTAssertEqual(link.openRequests, [false, true])
        XCTAssertEqual(link.closes, 1)
        XCTAssertEqual(link.writes.map { $0[4] }, [243,243])
        client.stop()
    }

    @MainActor func testAutomaticRecoveryIsBoundedAndNeverRetriesASetting() async throws {
        for target: NoiseMode? in [nil, .transparency] {
            let link = SimulatedChannel()
            link.slow = true
            let client = MiWearClient(link, timeout: 0.02)
            do {
                _ = try await client.noise(target, retryOpen: true)
                XCTFail("超时不能算作成功")
            } catch {
                XCTAssertEqual(error as? MiWearFailure, .opening)
            }
            XCTAssertEqual(link.openRequests, target == nil ? [false,true] : [false])
            link.complete()
            XCTAssertTrue(link.writes.isEmpty)
            client.stop()
        }
    }

    @MainActor func testIdleReleasePreservesPendingReadAndClearsPartialFrames() async throws {
        let link = SimulatedChannel()
        let client = MiWearClient(link)
        let pending = Task { try await client.noise() }
        while link.writes.isEmpty { await Task.yield() }
        client.releaseIfIdle()
        XCTAssertEqual(link.closes, 0)
        link.event?(.data(response(link.writes[0], payload: [4,0,11,1,19])))
        _ = try await pending.value
        link.event?(.data([254,220,186,199,244,0,64]))
        client.releaseIfIdle()
        client.releaseIfIdle()
        XCTAssertEqual(link.closes, 1)
        XCTAssertFalse(client.isReady)
        link.answer = { response($0, payload: [4,0,11,2,1]) }
        let updated = try await client.noise()
        XCTAssertEqual(updated.0, .transparency)
        XCTAssertEqual(link.openRequests, [false, false])
        client.stop()
    }
}

extension MiWearClientTests {
    @MainActor func testBatteryRestoresControlAfterAudioOnlyStartWithoutReplayingSelection() async {
        let link = SimulatedChannel()
        let session = BatterySession { _, _ in nil }
        defer { session.stop() }
        let restored = expectation(description: "直读电量成功后自动核对模式")
        link.openFailure = .disconnected
        link.answer = { command in
            response(command, payload: command[4] == 2 ? [4,7,75,80,60] : [4,0,11,1,19])
        }
        session.onNoiseChange = { [weak session, weak link] in
            guard let session, !session.noiseBusy else { return }
            if session.noiseError != nil { link?.openFailure = nil }
            else { restored.fulfill() }
        }
        session.bind(Headset(.redmi8Pro, address: "02-01-02-03-04-05")) { link }
        session.controlsVisible = true
        session.updateNoise(.transparency, manual: true)
        await fulfillment(of: [restored], timeout: 2)
        XCTAssertNil(session.noiseError)
        XCTAssertEqual(session.noise, .cancellation)
        XCTAssertEqual(link.writes.map { $0[4] }, [2,243])
    }

    @MainActor func testSwitchingDeviceCancelsPendingRecovery() async {
        let link = SimulatedChannel()
        let next = SimulatedChannel()
        let session = BatterySession { _, _ in nil }
        defer { session.stop() }
        let retry = expectation(description: "准备重新查找服务")
        link.openFailure = .service
        session.trace = { if $0.contains("稍后重试") { retry.fulfill() } }
        session.bind(Headset(.redmi8Pro, address: "02-01-02-03-04-05")) { link }
        session.controlsVisible = true
        session.updateNoise()
        await fulfillment(of: [retry], timeout: 1)
        next.answer = { command in
            response(command, payload: command[4] == 2 ? [4,7,75,80,60] : [4,0,11,2,1])
        }
        let finished = expectation(description: "新设备电量查询完成")
        session.onChange = { [weak session] _ in
            if session?.reading == false { finished.fulfill() }
        }
        session.bind(Headset(.redmi8Pro, address: "02-01-02-03-04-06")) { next }
        session.updateNoise()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(link.opens, 1)
        XCTAssertTrue(link.writes.isEmpty)
        XCTAssertNil(session.noiseError)
        XCTAssertEqual(session.noise, .transparency)
        XCTAssertEqual(next.writes.map { $0[4] }, [243,2])
    }

    @MainActor func testNoiseWaitsForBatteryPacketButNotForBatteryRetryDelay() async throws {
        let link = SimulatedChannel()
        let session = BatterySession { _, _ in nil }
        defer { session.stop() }
        let started = expectation(description: "首次电量请求")
        let read = expectation(description: "等待电量重试期间读出模式")
        link.answer = { command in
            if command[4] == 2 { started.fulfill(); return nil }
            return response(command, payload: [4,0,11,1,12])
        }
        session.onNoiseChange = { [weak session] in
            if session?.noiseBusy == false { read.fulfill() }
        }
        session.bind(Headset(.redmi8Pro, address: "02-01-02-03-04-05")) { link }
        await fulfillment(of: [started], timeout: 2)
        let battery = try XCTUnwrap(link.writes.first)
        session.controlsVisible = true
        session.updateNoise()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(session.noiseBusy)
        XCTAssertEqual(link.writes.count, 1)
        // The case reports its charge before the ears are ready.
        link.event?(.data(response(battery, payload: [4,7,255,255,60])))
        await fulfillment(of: [read], timeout: 1.5)
        XCTAssertTrue(session.reading)
        XCTAssertEqual(session.noise, .cancellation)
        XCTAssertNil(session.noiseError)
        XCTAssertEqual(link.writes.map { $0[4] }, [2,243])
        XCTAssertEqual(link.opens, 1)
    }

    @MainActor func testBatteryDelayYieldsToNoiseAndDoesNotInterruptItsReadback() async throws {
        let link = SimulatedChannel()
        let session = BatterySession { _, _ in nil }
        defer { session.stop() }
        let finished = expectation(description: "等待模式确认后继续查询电量")
        link.answer = { command in
            if command[4] == 242 { return response(command) }
            if command[4] == 2 { return response(command, payload: [4,7,75,80,60]) }
            return nil
        }
        session.onChange = { [weak session] _ in
            if session?.reading == false { finished.fulfill() }
        }
        session.bind(Headset(.redmi8Pro, address: "02-01-02-03-04-05")) { link }
        session.controlsVisible = true
        session.updateNoise(.transparency, manual: true)
        try await Task.sleep(for: .milliseconds(520))
        XCTAssertEqual(link.writes.map { $0[4] }, [242,243])
        let read = try XCTUnwrap(link.writes.last)
        link.event?(.data(response(read, payload: [4,0,11,2,0])))
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(session.noise, .transparency)
        XCTAssertNil(session.noiseError)
        XCTAssertEqual(session.levels?.earPercent, 75)
        XCTAssertEqual(link.writes.map { $0[4] }, [242,243,2])
        XCTAssertEqual(link.opens, 1)
    }

    @MainActor func testMissingDeviceAtOpenFailsWithoutSending() async {
        let link = MiWearChannel(address: "02-01-02-03-04-05") { nil }
        let client = MiWearClient(link)
        do {
            _ = try await client.noise(.off)
            XCTFail("设备消失后不应发送模式指令")
        } catch {
            XCTAssertEqual(error as? MiWearFailure, .disconnected)
        }
        XCTAssertFalse(client.isReady)
        client.stop()
    }

    @MainActor func testSystemSessionSurvivesReenumerationAndResetsOnChange() async throws {
        let model = try XCTUnwrap(BudsModel.identify("REDMI Buds 6 Lite"))
        let first = Headset(model, address: "02-01-02-03-04-05")
        let second = Headset(model, address: "02-01-02-03-04-06")
        let levels = Levels([72, 75, 81])!
        let session = BatterySession { address, target in
            XCTAssertEqual(address, first.address)
            XCTAssertEqual(target, model)
            return levels
        }
        defer { session.stop() }
        func bind(_ item: Headset) {
            session.bind(item) {
                XCTFail("系统电量查询不应创建 MIWEAR 通道")
                return SimulatedChannel()
            }
        }
        let finished = expectation(description: "等待系统电量查询完成")
        session.onChange = { [weak session] _ in
            if session?.reading == false { finished.fulfill() }
        }
        bind(first)
        for _ in 0..<20 { bind(first) }
        await fulfillment(of: [finished], timeout: 3)
        let samples = session.watch.history.samples
        XCTAssertEqual(samples.map(\.levels), [levels])
        for _ in 0..<20 { bind(first) }
        XCTAssertFalse(session.reading)
        XCTAssertEqual(session.watch.history.samples, samples)
        bind(second)
        XCTAssertTrue(session.reading)
        XCTAssertTrue(session.watch.history.samples.isEmpty)
        XCTAssertNil(session.levels)
        bind(Headset(model))
        XCTAssertFalse(session.reading)
    }

    @MainActor func testIdleRebindKeepsHistoryAndResumeStartsFresh() async {
        let target = Headset(.redmi8Pro, address: "02-01-02-03-04-05")
        let link = SimulatedChannel()
        link.answer = { response($0, payload: [4, 7, 85, 60, 50]) }
        let session = BatterySession(idleDelay: 0.1) { _, _ in
            XCTFail("直读成功时不应运行系统查询")
            return nil
        }
        defer { session.stop() }
        let released = expectation(description: "等待后台读取后释放通道")
        link.onClose = { released.fulfill() }
        var created = 0
        func bind() {
            session.bind(target) {
                created += 1
                return link
            }
        }
        bind()
        bind()
        await fulfillment(of: [released], timeout: 3)
        link.onClose = nil
        XCTAssertEqual(link.closes, 1)
        XCTAssertEqual(link.writes.map { $0[4] }, [2])
        bind()
        XCTAssertFalse(session.reading)
        XCTAssertEqual(session.watch.history.samples.count, 1)
        XCTAssertEqual(session.levels?.earPercent, 60)
        session.pause()
        XCTAssertTrue(session.watch.history.samples.isEmpty)
        bind()
        XCTAssertTrue(session.reading)
        XCTAssertEqual(created, 1)
    }
}
