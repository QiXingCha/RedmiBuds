import BudsCore
import Foundation

enum HistoryPeriod: String, CaseIterable {
    case all = "全部时段", hour = "近 1 小时", halfHour = "近 30 分钟"

    var seconds: TimeInterval? {
        switch self {
        case .all: return nil
        case .hour: return 3600
        case .halfHour: return 1800
        }
    }
}

/// Persist times, never offsets into the rolling log. A missing selection
/// follows new readings. Hover and drag only temporarily override it.
struct HistorySelection: Equatable {
    private(set) var reference: TimeInterval?
    private(set) var selected: TimeInterval?
    var hover: TimeInterval?

    func index(in window: BatteryHistory.Window) -> Int? {
        hover.flatMap(window.index(at:)) ?? selected.flatMap(window.index(at:)) ?? window.samples.indices.last
    }

    mutating func select(_ index: Int, in window: BatteryHistory.Window) {
        let samples = window.samples
        guard samples.indices.contains(index) else { return }
        hover = nil
        selected = index == samples.endIndex - 1 ? nil : samples[index].time
    }

    mutating func toggleReference(in window: BatteryHistory.Window) {
        if reference.flatMap(window.index(at:)) != nil {
            reference = nil
        } else if let index = index(in: window) {
            reference = window.samples[index].time
            select(window.samples.endIndex - 1, in: window)
        }
    }

    mutating func constrain(to window: BatteryHistory.Window) {
        if let reference, window.index(at: reference) == nil { self.reference = nil }
        if let selected, window.index(at: selected) == nil { self.selected = nil }
        hover = nil
    }

    /// A short click leaves the pin intact. A drag uses its actual direction,
    /// so dragging backwards compares an earlier reading to a later one.
    func dragging(from start: Double, to end: Double, width: Double,
                  in window: BatteryHistory.Window) -> Self {
        guard width.isFinite, width > 0,
              let first = window.nearestIndex(to: start / width),
              let last = window.nearestIndex(to: end / width) else { return self }
        var result = self
        if abs(end - start) >= 3, first != last {
            result.reference = window.samples[first].time
        }
        result.select(last, in: window)
        return result
    }
}
