import XCTest
import BudsCore
@testable import RedmiBuds

final class HistorySelectionTests: XCTestCase {
    private let history = BatteryHistory.example

    func testDragUsesBothEndpointsInEitherDirectionAndKeepsOriginalDuringPreview() {
        let window = history.window()
        let original = HistorySelection()
        let forward = original.dragging(from: 50, to: 250, width: 300, in: window)
        XCTAssertEqual(forward.reference, 900)
        XCTAssertEqual(forward.selected, 4500)
        XCTAssertEqual(forward.index(in: window), 25)
        let reverse = original.dragging(from: 250, to: 50, width: 300, in: window)
        XCTAssertEqual(reverse.reference, forward.selected)
        XCTAssertEqual(reverse.selected, forward.reference)
        XCTAssertNil(original.reference)
        XCTAssertEqual(original.index(in: window), 30)
    }

    func testClickPreservesPinAndOutOfBoundsDragSnapsToRealReadings() {
        let window = history.window(last: 1800)
        var cursor = HistorySelection().dragging(from: -10, to: 500, width: 300, in: window)
        XCTAssertEqual(cursor.reference, 3600)
        XCTAssertNil(cursor.selected) // Follow the newest reading.
        cursor = cursor.dragging(from: 150, to: 151, width: 300, in: window)
        XCTAssertEqual(cursor.reference, 3600)
        XCTAssertEqual(cursor.index(in: window), 25)
        cursor.hover = 4860
        XCTAssertEqual(cursor.index(in: window), 27)
        cursor.hover = nil
        XCTAssertEqual(cursor.index(in: window), 25)
        cursor.select(19, in: window)
        XCTAssertEqual(cursor.index(in: window), 25)
        XCTAssertEqual(cursor.dragging(from: 0, to: 10, width: 0, in: window), cursor)
        XCTAssertEqual(cursor.dragging(from: .nan, to: 10, width: 300, in: window), cursor)
    }

    func testChangingPeriodKeepsVisibleTimesAndNeverResurrectsHiddenPins() {
        let full = history.window()
        let hour = history.window(last: HistoryPeriod.hour.seconds)
        let half = history.window(last: HistoryPeriod.halfHour.seconds)
        var cursor = HistorySelection().dragging(from: 100, to: 250, width: 300, in: full)
        cursor.constrain(to: hour)
        XCTAssertEqual(cursor.reference, 1800)
        XCTAssertEqual(cursor.index(in: hour), 25)
        cursor.constrain(to: half)
        XCTAssertNil(cursor.reference)
        XCTAssertEqual(cursor.index(in: half), 25)
        cursor.constrain(to: full)
        XCTAssertNil(cursor.reference)
        cursor.toggleReference(in: full)
        XCTAssertEqual(cursor.reference, 4500)
        XCTAssertEqual(cursor.index(in: full), 30)
        cursor.select(5, in: full)
        cursor.constrain(to: half)
        XCTAssertNil(cursor.selected)
        XCTAssertEqual(cursor.reference, 4500)
        cursor.toggleReference(in: half)
        XCTAssertNil(cursor.reference)
    }

    func testEmptyWindowDoesNotCreateASelection() {
        let empty = BatteryWatch().history.window()
        var cursor = HistorySelection()
        cursor.toggleReference(in: empty)
        cursor.select(0, in: empty)
        XCTAssertNil(cursor.index(in: empty))
        XCTAssertEqual(cursor.dragging(from: 0, to: 100, width: 100, in: empty), cursor)
    }
}
