import Foundation

/// Limit only the hardware work during one pointer gesture. The native knob
/// still follows every event. A trailing delivery covers pauses mid-drag.
@MainActor
final class VolumeDrag {
    private let interval: TimeInterval
    private var send: ((Float, VolumeDrag) -> Void)?
    private var last: Float?
    private var pending: Float?
    private var timer: Timer?

    init(interval: TimeInterval = 1.0 / 60, send: @escaping (Float, VolumeDrag) -> Void) {
        self.interval = interval
        self.send = send
    }

    deinit { timer?.invalidate() }

    func move(to level: Float) {
        guard send != nil, (0...1).contains(level) else { return }
        pending = level == last ? nil : level
        if timer == nil { deliver() }
    }

    private func deliver() {
        guard let pending, let send else { return }
        self.pending = nil
        last = pending
        let next = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.deliver()
            }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
        send(pending, self)
    }

    func finish(commit: Bool) {
        timer?.invalidate()
        timer = nil
        let action = send
        send = nil
        if commit, let pending { action?(pending, self) }
        pending = nil
    }
}
