import Foundation
import BudsCore

/// Serial requests share one link. A slow open can still complete until
/// the next bounded retry. An expired write is never sent on a late open.
@MainActor
final class MiWearClient {
    private enum State { case idle, opening, ready, stopped }
    private var state = State.idle
    private let link: MiWearTransport
    private let timeout: TimeInterval
    private var refreshServices = false
    private var sequence: UInt8 = 0
    private var stream = MiWearStream()
    private var reader: MiWearReader?
    private var deadline: DispatchWorkItem?
    private var completion: CheckedContinuation<MiWearReader.Reply, Error>?
    var onLateOpen: () -> Void = {}
    var onNoiseHint: (NoiseMode, UInt8) -> Void = { _, _ in }
    var trace: (String) -> Void = { _ in }
    var isReady: Bool { state == .ready && link.isOpen }

    init(_ link: MiWearTransport, timeout: TimeInterval = 4) {
        self.link = link
        self.timeout = timeout
        link.event = { [weak self] event in self?.receive(event) }
    }

    func stop() {
        state = .stopped
        link.event = nil
        link.close()
        finish(.failure(.disconnected))
    }

    /// Cancel work on screen sleep without closing a healthy control channel.
    func pause() {
        stream = MiWearStream()
        finish(.failure(.disconnected))
    }

    /// A second host may release the buds without completing our old open.
    /// Only replace an expired attempt. Leave a late, usable connection alone.
    func retryStalledOpen() {
        guard state == .opening, completion == nil, !link.isOpen else { return }
        reset()
    }

    func releaseIfIdle() {
        guard completion == nil, state == .opening || state == .ready else { return }
        trace("释放空闲控制通道")
        reset()
    }

    func readBattery(retryOpen: Bool = false) async -> Levels? {
        if retryOpen && !Task.isCancelled { retryStalledOpen() }
        guard case .battery(let levels) = try? await exchange(.battery) else { return nil }
        return levels
    }

    func noise(_ target: NoiseMode? = nil, strength: UInt8 = 0,
               retryOpen: Bool = false) async throws -> (NoiseMode, UInt8) {
        if target == nil && retryOpen {
            // A fresh panel read has no preceding battery retry. Recover
            // once, strictly before any settings command could be sent.
            do { return try await readMode() }
            catch MiWearFailure.opening {
                try Task.checkCancellation()
                retryStalledOpen()
                return try await readMode()
            }
        }
        if let target {
            do {
                guard case .acknowledged = try await exchange(.setNoise(target, strength: strength)) else {
                    throw MiWearFailure.rejected
                }
            } catch MiWearFailure.timeout {
                // Receipt is uncertain. Only query state from here on.
            }
        }
        let first = try await readMode()
        guard let target, first.0 != target else { return first }
        // A device may acknowledge the change before applying it.
        try await Task.sleep(for: .milliseconds(200))
        return try await readMode()
    }

    private func readMode() async throws -> (NoiseMode, UInt8) {
        guard case .noise(let mode, let strength) = try await exchange(.noise) else {
            throw MiWearFailure.rejected
        }
        return (mode, strength)
    }

    private func exchange(_ command: MiWearReader.Command) async throws -> MiWearReader.Reply {
        try Task.checkCancellation()
        guard state != .stopped else { throw MiWearFailure.disconnected }
        guard completion == nil else { throw MiWearFailure.busy }
        if state == .opening {
            guard link.isOpen else { throw MiWearFailure.opening }
            state = .ready
        }
        if state == .ready && !link.isOpen { reset() }
        return try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            sequence &+= 1
            reader = MiWearReader(command, sequence: sequence)
            if state == .ready {
                transmit()
            } else {
                state = .opening
                armDeadline()
                trace(refreshServices ? "重新发现 MIWEAR 服务并打开通道" : "正在打开 MIWEAR 通道")
                link.open(refreshServices: refreshServices)
            }
        }
    }

    private func armDeadline() {
        deadline?.cancel()
        let job = DispatchWorkItem { [weak self] in
            guard let self, self.completion != nil else { return }
            if self.state == .opening {
                self.trace("控制通道打开超时，未发送指令")
                self.finish(.failure(.opening))
                if self.link.isOpen { self.receive(.opened) }
            } else {
                self.trace("通道已打开，等待耳机回复超时")
                // A truncated packet with a plausible length would consume
                // later replies, including the readback after a timed-out write.
                self.stream = MiWearStream()
                self.finish(.failure(.timeout))
            }
        }
        deadline = job
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: job)
    }

    private func transmit() {
        guard let reader else { return }
        armDeadline()
        if !link.send(reader.request) {
            reset()
            finish(.failure(.write))
        }
    }

    private func receive(_ event: MiWearEvent) {
        guard state != .stopped else { return }
        switch event {
        case .opened:
            guard state == .opening else { return }
            state = .ready
            trace("控制通道已打开")
            if completion != nil { transmit() }
            else { onLateOpen() }
        case .failed(let error):
            trace("控制通道失败，\(error)")
            reset()
            finish(.failure(error))
        case .data(let bytes):
            guard state == .ready else { return }
            for frame in stream.consume(bytes) {
                if let ack = frame.acknowledgement {
                    _ = link.send(ack)
                    if let hint = frame.noiseHint { onNoiseHint(hint.mode, hint.strength) }
                } else if let reply = reader?.reply(to: frame) {
                    if case .rejected = reply { finish(.failure(.rejected)) }
                    else { finish(.success(reply)) }
                }
            }
        }
    }

    private func reset() {
        refreshServices = state == .opening
        state = .idle
        stream = MiWearStream()
        link.close()
    }

    private func finish(_ result: Result<MiWearReader.Reply, MiWearFailure>) {
        deadline?.cancel()
        deadline = nil
        reader = nil
        let callback = completion
        completion = nil
        callback?.resume(with: result.mapError { $0 as Error })
    }
}
