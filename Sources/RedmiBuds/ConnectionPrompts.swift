import Foundation
import BudsCore

enum PromptPause: Int, CaseIterable {
    case halfHour = 30, hour = 60, twoHours = 120

    var label: String { rawValue < 60 ? "\(rawValue) 分钟" : "\(rawValue / 60) 小时" }

    // A menu may have been open for a while. Start the pause on selection.
    func deadline(from now: Date = Date()) -> Date {
        now.addingTimeInterval(TimeInterval(rawValue * 60))
    }
}

/// One temporary pause, independent of the saved lid preference, alerts and
/// connection monitoring. A wall-clock deadline includes time spent asleep.
@MainActor
final class ConnectionPrompts {
    private(set) var deadline: Date?
    private var timer: Timer?
    var onChange: () -> Void = {}

    var paused: Bool { deadline.map { $0 > Date() } ?? false }

    func setPause(until date: Date?) {
        timer?.invalidate()
        timer = nil
        if let date, date > Date() {
            deadline = date
            let expiry = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkClock() }
            }
            RunLoop.main.add(expiry, forMode: .common)
            timer = expiry
        } else {
            deadline = nil
        }
        onChange()
    }

    func checkClock() {
        if let deadline { setPause(until: deadline) }
    }

    func shouldPresentConnection(_ action: Presence.Action, completingRequest: Bool) -> Bool {
        completingRequest || (action == .connected && !paused)
    }

    deinit { timer?.invalidate() }
}
