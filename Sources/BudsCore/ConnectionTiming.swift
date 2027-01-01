import Foundation

/// Connection notifications and Core Audio stay active between these checks.
/// A single appearance requests a short burst, not one burst per BLE packet.
public struct ConnectionChecks {
    private var fastUntil: TimeInterval = 0

    public init() {}

    public mutating func expectConnection(at now: TimeInterval) {
        fastUntil = now + 12
    }

    public func interval(at now: TimeInterval, paired: Bool, connected: Bool,
                         connecting: Bool, hasNotifications: Bool) -> TimeInterval {
        guard paired else { return 8 }
        if connected { return hasNotifications ? 12 : 3 }
        if connecting || now < fastUntil || !hasNotifications { return 0.65 }
        return 8
    }
}

/// macOS may wake the computer before the screen or user session is active.
public struct Suspension {
    public enum Reason { case computer, display, session }
    private var reasons: Set<Reason> = []
    public var paused: Bool { !reasons.isEmpty }

    public init() {}

    /// Only run teardown or restart work when the overall state changes.
    public mutating func set(_ reason: Reason, inactive: Bool) -> Bool {
        let wasPaused = paused
        if inactive { reasons.insert(reason) }
        else { reasons.remove(reason) }
        return paused != wasPaused
    }
}
