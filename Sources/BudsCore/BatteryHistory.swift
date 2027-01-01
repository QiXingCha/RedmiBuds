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
    private var counts = Array(repeating: 0, count: Part.allCases.count)

    mutating func append(_ levels: Levels, at time: TimeInterval, date: Date, afterFailure: Bool) {
        var removed: Levels?
        if let last = samples.last {
            if time < last.time { self = BatteryHistory() }
            else if time == last.time { removed = samples.removeLast().levels }
        }
        // Leave gaps after failed queries and pauses longer than even the
        // slowest normal refresh interval (five minutes plus tolerance).
        let join = !afterFailure && samples.last.map { time - $0.time <= 360 } == true
        if samples.count == Self.capacity { removed = samples.removeFirst().levels }
        samples.append(Sample(levels: levels, time: time, date: date, joinsPrevious: join))
        // A missing component (often the combined reading) used to require
        // a full scan on every append. Count only changes at the two ends.
        var changed = false
        for (index, part) in Part.allCases.enumerated() {
            let present = part.cell(in: levels) != nil
            let dropped = removed.flatMap { part.cell(in: $0) } != nil
            guard present != dropped else { continue }
            let wasEmpty = counts[index] == 0
            counts[index] += present ? 1 : -1
            if wasEmpty || counts[index] == 0 { changed = true }
        }
        if changed {
            parts = zip(Part.allCases, counts).compactMap { $1 > 0 ? $0 : nil }
        }
    }

    public struct Extremes {
        public let part: Part
        public let low: (index: Int, percent: Int)
        public let high: (index: Int, percent: Int)
    }

    /// A time range ends at the last confirmed sample, not at the wall clock.
    /// Its indices refer to the original log. No samples are copied or invented.
    public func window(last seconds: TimeInterval? = nil) -> Window {
        let full = Window(samples: samples[...], parts: parts)
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < full.duration,
              let last = samples.last else { return full }
        let start = full.lowerBound(last.time - seconds)
        let slice = samples[start...]
        let visible = parts.filter { part in slice.contains { part.cell(in: $0.levels) != nil } }
        return Window(samples: slice, parts: visible)
    }

    public var duration: TimeInterval { window().duration }
    public func position(of sample: Sample) -> Double { window().position(of: sample) }
    public func extremes(for part: Part) -> Extremes? { window().extremes(for: part) }
    public func index(at time: TimeInterval) -> Int? { window().index(at: time) }
    public func nearestIndex(to fraction: Double) -> Int? { window().nearestIndex(to: fraction) }

    public struct Window {
        public let samples: ArraySlice<Sample>
        public let parts: [Part]
        public let duration: TimeInterval

        fileprivate init(samples: ArraySlice<Sample>, parts: [Part]) {
            self.samples = samples
            self.parts = parts
            self.duration = (samples.last?.time ?? 0) - (samples.first?.time ?? 0)
        }

        public func position(of sample: Sample) -> Double {
            guard let first = samples.first, duration > 0 else { return 0.5 }
            return (sample.time - first.time) / duration
        }

        /// Indices belong to this snapshot. Prefer the most recent occurrence
        /// on a plateau, including across gaps, without filling missing values.
        public func extremes(for part: Part) -> Extremes? {
            var low: (index: Int, percent: Int)?
            var high: (index: Int, percent: Int)?
            for index in samples.indices {
                guard let value = part.cell(in: samples[index].levels)?.percent else { continue }
                if value <= (low?.percent ?? value) { low = (index, value) }
                if value >= (high?.percent ?? value) { high = (index, value) }
            }
            guard let low, let high else { return nil }
            return Extremes(part: part, low: low, high: high)
        }

        /// Keep every turn, gap and isolated point. A dense plateau only
        /// needs its endpoints. Selection still uses every original sample.
        public func forEachPoint(for part: Part, markerSpacing: Double,
                                 draw: (_ x: Double, _ percent: Int, _ joined: Bool, _ marked: Bool) -> Void) {
            let interval = duration * markerSpacing
            var previous: Cell?
            for index in samples.indices {
                let sample = samples[index]
                guard let cell = part.cell(in: sample.levels) else { previous = nil; continue }
                let joined = previous != nil && sample.joinsPrevious
                var marked = true
                if joined, index + 1 < samples.endIndex,
                   sample.time - samples[index - 1].time < interval {
                    let next = samples[index + 1]
                    if next.joinsPrevious, next.time - sample.time < interval,
                       let after = part.cell(in: next.levels) {
                        if previous?.percent == cell.percent, cell.percent == after.percent { continue }
                        marked = false
                    }
                }
                draw(position(of: sample), cell.percent, joined, marked)
                previous = cell
            }
        }

        fileprivate func lowerBound(_ target: TimeInterval) -> Int {
            var low = samples.startIndex, high = samples.endIndex - 1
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
            if low > samples.startIndex, target - samples[low - 1].time < samples[low].time - target { return low - 1 }
            return low
        }
    }
}
