import Foundation

/// A bounded log of confirmed samples from one connection. The plot uses
/// monotonic time for distances and the clock at capture for labels.
public struct BatteryHistory {
    public enum Part: String, CaseIterable {
        case left = "左耳", right = "右耳", combined = "耳机", box = "充电盒"

        public func cell(in levels: Levels) -> Cell? {
            switch self {
            case .left: return levels.left
            case .right: return levels.right
            case .combined: return levels.combined
            case .box: return levels.caseLevel
            }
        }
    }

    public struct Sample: Equatable {
        public let levels: Levels
        public let time: TimeInterval
        public let date: Date
        public let joinsPrevious: Bool

        /// Signed percentage points between actual endpoints, including
        /// charging. Never substitute a combined reading for a missing ear.
        public func change(for part: Part, relativeTo reference: Sample) -> Int? {
            guard let before = part.cell(in: reference.levels),
                  let after = part.cell(in: levels) else { return nil }
            return after.percent - before.percent
        }
    }

    private static let capacity = 240
    public private(set) var samples: [Sample] = []
    public private(set) var parts: [Part] = []

    mutating func append(_ levels: Levels, at time: TimeInterval, date: Date, afterFailure: Bool) {
        if let last = samples.last {
            if time < last.time { samples.removeAll(keepingCapacity: true) }
            else if time == last.time { samples.removeLast() }
        }
        // Leave gaps after failed queries and pauses longer than even the
        // slowest normal refresh interval (five minutes plus tolerance).
        let join = !afterFailure && samples.last.map { time - $0.time <= 360 } == true
        if samples.count == Self.capacity { samples.removeFirst() }
        samples.append(Sample(levels: levels, time: time, date: date, joinsPrevious: join))
        // Compute once per reading, not once per cursor movement. Include
        // replacements and evictions so obsolete legend entries disappear.
        parts = Part.allCases.filter { part in samples.contains { part.cell(in: $0.levels) != nil } }
    }

    public var duration: TimeInterval {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return last.time - first.time
    }

    public func position(of sample: Sample) -> Double {
        guard let first = samples.first, duration > 0 else { return 0.5 }
        return (sample.time - first.time) / duration
    }

    private func lowerBound(_ target: TimeInterval) -> Int {
        var low = 0, high = samples.count - 1
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].time < target { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Pins refer to a reading, not its moving index in the bounded log.
    public func index(at time: TimeInterval) -> Int? {
        guard !samples.isEmpty else { return nil }
        let i = lowerBound(time)
        return samples[i].time == time ? i : nil
    }

    /// Snap the pointer to an actual reading, even with irregular polling.
    public func nearestIndex(to fraction: Double) -> Int? {
        guard let first = samples.first, fraction.isFinite else { return nil }
        let target = first.time + min(1, max(0, fraction)) * duration
        let low = lowerBound(target)
        if low > 0, target - samples[low - 1].time < samples[low].time - target { return low - 1 }
        return low
    }
}
