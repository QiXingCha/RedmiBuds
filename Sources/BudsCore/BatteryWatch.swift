import Foundation

public enum AlertThreshold: Int, CaseIterable {
    case off = 0, ten = 10, twenty = 20, thirty = 30
}

/// A skipped foreground read must leave the next scheduled check intact.
/// Explicit retries are coalesced while waiting for the minimum spacing.
public struct BatteryReadPacing {
    public enum Request { case foreground, background, retry }
    private var lastAttempt: TimeInterval?
    private var lastSystemRead: TimeInterval?
    public init() {}

    public mutating func begin(_ request: Request, direct: Bool, at now: TimeInterval) -> TimeInterval? {
        let elapsed = lastAttempt.map { now - $0 } ?? .infinity
        if request == .foreground && elapsed < 10 { return nil }
        if !direct && !canReadSystem(request, at: now) { return nil }
        // Let the card enter before touching the Bluetooth or profiler APIs.
        let delay = request == .retry ? max(0.32, 3 - elapsed) : 0.32
        lastAttempt = now + delay
        return delay
    }

    private func canReadSystem(_ request: Request, at now: TimeInterval) -> Bool {
        guard let lastSystemRead, request != .retry else { return true }
        return now - lastSystemRead >= (request == .background ? 300 : 30)
    }

    public mutating func startSystemRead(_ request: Request, at now: TimeInterval) -> Bool {
        guard canReadSystem(request, at: now) else { return false }
        lastSystemRead = now
        return true
    }
}

public struct LowBattery: Equatable {
    public enum Part: String { case left = "左耳", right = "右耳", both = "双耳", headset = "耳机" }
    public let part: Part
    public let percent: Int
    public var title: String { part.rawValue + "电量低" }
}

extension Levels {
    /// A case level alone says nothing about listening time.
    public var earPercent: Int? {
        [left, right].compactMap { $0?.percent }.min() ?? combined?.percent
    }

    public func warning(at threshold: AlertThreshold) -> LowBattery? {
        guard threshold != .off else { return nil }
        func low(_ cell: Cell?) -> Int? {
            guard let cell, !cell.charging, cell.percent <= threshold.rawValue else { return nil }
            return cell.percent
        }
        switch (low(left), low(right)) {
        case let (l?, r?): return LowBattery(part: .both, percent: min(l, r))
        case let (l?, nil): return LowBattery(part: .left, percent: l)
        case let (nil, r?): return LowBattery(part: .right, percent: r)
        case (nil, nil): return low(combined).map { LowBattery(part: .headset, percent: $0) }
        }
    }
}

/// Results from one device and one query only. Direct reports carry charging
/// flags that the system report lacks. Never synthesize ears across sources.
public struct BatteryReadings {
    public var direct: Levels?
    public var system: Levels?
    public init() {}

    public var result: Levels? {
        guard let direct else { return system }
        if direct.earPercent != nil || system?.earPercent == nil {
            return direct.includingCase(from: system)
        }
        return system?.includingCase(from: direct)
    }

    public func display(whileKeeping cached: Levels?) -> Levels? {
        if let cached, cached.earPercent != nil { return cached }
        return result ?? cached
    }
}

/// Only confirmed, connected readings enter this cache. A short-lived
/// advertisement or a demo card must never trigger a desktop warning.
public struct BatteryWatch {
    public var showPercentage = false
    public var threshold: AlertThreshold = .off {
        didSet {
            if threshold == .off || (threshold.rawValue < oldValue.rawValue &&
                last?.levels.warning(at: threshold) == nil) {
                notified = nil
            }
        }
    }
    public var enabled: Bool { showPercentage || threshold != .off }
    public private(set) var history = BatteryHistory()
    private var last: (levels: Levels, time: TimeInterval)?
    private var lastCompletion: TimeInterval?
    private var failures = 0
    private var notified: LowBattery.Part?
    public init() {}

    public func levels(at now: TimeInterval) -> Levels? {
        guard let last, let expiry, now < expiry else { return nil }
        return last.levels
    }

    /// Only date the reading that can still be displayed, never a failed
    /// attempt, a temporary broadcast or a preference change.
    public func readingTime(at now: TimeInterval) -> TimeInterval? {
        levels(at: now) == nil ? nil : last?.time
    }

    public var lastReadFailed: Bool { failures > 0 }

    public var expiry: TimeInterval? {
        guard let last else { return nil }
        return last.time + (enabled ? cadence(last.levels) + 60 : 90)
    }

    private func cadence(_ levels: Levels) -> TimeInterval {
        // A system_profiler fallback is more expensive than the short read.
        guard !levels.fromSystem, let charge = levels.earPercent else { return 300 }
        return charge <= 30 ? 60 : 180
    }

    public var nextInterval: TimeInterval? {
        guard enabled else { return nil }
        if failures > 0 || last == nil {
            return failures <= 1 ? 300 : (failures == 2 ? 600 : 900)
        }
        return last.map { cadence($0.levels) }
    }

    /// Changing a preference must not postpone an already due check.
    public func refreshDelay(at now: TimeInterval) -> TimeInterval? {
        guard let interval = nextInterval else { return nil }
        guard let lastCompletion else { return 0 }
        return max(0, lastCompletion + interval - now)
    }

    public mutating func miss(at now: TimeInterval) {
        lastCompletion = now
        failures = min(failures + 1, 3)
    }

    /// Evaluate confirmed readings without making them younger or resetting
    /// failure backoff. Check expiry before enabling a longer cache lifetime.
    public mutating func configure(showPercentage: Bool, threshold: AlertThreshold,
                                   at now: TimeInterval) -> LowBattery? {
        if levels(at: now) == nil { last = nil }
        self.showPercentage = showPercentage
        let changed = self.threshold != threshold
        self.threshold = threshold
        guard changed, let current = levels(at: now) else { return nil }
        return evaluate(current)
    }

    public mutating func clear(keepWarning: Bool = false) {
        history = BatteryHistory()
        last = nil
        lastCompletion = nil
        failures = 0
        if !keepWarning { notified = nil }
    }

    /// Arm a new alert only after the affected ear actually recovers. A
    /// missing ear, switching data sources or hovering at 20/21% is not a charge.
    @discardableResult
    public mutating func receive(_ levels: Levels, at now: TimeInterval, date: Date = Date()) -> LowBattery? {
        history.append(levels, at: now, date: date, afterFailure: lastReadFailed)
        last = (levels, now)
        lastCompletion = now
        failures = 0
        return evaluate(levels)
    }

    private mutating func evaluate(_ levels: Levels) -> LowBattery? {
        let recovery = threshold.rawValue + 5
        func recovered(_ cell: Cell?) -> Bool { (cell?.percent ?? -1) >= recovery }
        if let notified {
            let ready: Bool
            switch notified {
            case .left: ready = recovered(levels.left)
            case .right: ready = recovered(levels.right)
            case .both: ready = recovered(levels.left) && recovered(levels.right)
            case .headset:
                ready = recovered(levels.combined) || (recovered(levels.left) && recovered(levels.right))
            }
            guard ready else { return nil }
            self.notified = nil
        }
        guard let alert = levels.warning(at: threshold) else { return nil }
        notified = alert.part
        return alert
    }
}
