import AppKit
import BudsCore
import XCTest
@testable import RedmiBuds

final class StatusMenuTests: XCTestCase {
    @MainActor func testOnlySecondaryClicksRequestTheMenu() async {
        func mouse(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        }
        XCTAssertTrue(StatusMenu.requested(by: mouse(.rightMouseUp)))
        XCTAssertTrue(StatusMenu.requested(by: mouse(.leftMouseDown, [.control, .shift])))
        XCTAssertFalse(StatusMenu.requested(by: mouse(.leftMouseDown)))
        XCTAssertFalse(StatusMenu.requested(by: mouse(.leftMouseUp)))
        XCTAssertFalse(StatusMenu.requested(by: mouse(.leftMouseDown, .command)))
        XCTAssertFalse(StatusMenu.requested(by: mouse(.leftMouseUp, .control)))
        XCTAssertFalse(StatusMenu.requested(by: nil))
    }

    @MainActor func testConnectedMenuUsesCachedLevelsAndBindsHistoryToThisHeadset() async throws {
        let headset = Headset(.redmi8Pro, address: "02-01-02-03-04-05")
        let levels = try XCTUnwrap(Levels([0, 255, 128 + 75]))
        let menu = StatusMenu(heading: headset.model.name, levels: levels, historyTarget: headset,
                              learning: false, deadline: nil, compact: false)
        XCTAssertNil(menu.selection)
        XCTAssertEqual(menu.items[1].title, levels.summary)
        XCTAssertFalse(menu.items[1].isEnabled)
        let commands = menu.items.compactMap { $0.representedObject as? StatusMenu.Command }
        XCTAssertEqual(commands, [.status, .history(headset), .compact(true), .settings, .quit])
        XCTAssertTrue(menu.items.allSatisfy { !$0.title.contains(headset.address!) })
        XCTAssertEqual(menu.item(withTitle: "电量记录")?.keyEquivalent, "y")
        XCTAssertNil(menu.item(withTitle: "立即恢复提示"))
    }

    @MainActor func testPausedMenuSupportsResumeAndReplacementWhileLearning() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let menu = StatusMenu(heading: "未连接", levels: nil, historyTarget: nil,
                              learning: true, deadline: PromptPause.hour.deadline(from: now), compact: true)
        XCTAssertNil(menu.item(withTitle: "电量记录"))
        XCTAssertEqual(menu.item(withTitle: "显示耳机状态")?.isEnabled, false)
        let resume = try XCTUnwrap(menu.item(withTitle: "立即恢复提示"))
        XCTAssertTrue(resume.isEnabled)
        XCTAssertEqual(resume.representedObject as? StatusMenu.Command, .resume)
        let submenu = try XCTUnwrap(menu.items.compactMap(\.submenu).first)
        let actions = submenu.items.filter(\.isEnabled)
        XCTAssertEqual(actions.map(\.title), ["30 分钟", "1 小时", "2 小时"])
        XCTAssertEqual(actions.compactMap { $0.representedObject as? StatusMenu.Command },
                       [.pause(.halfHour), .pause(.hour), .pause(.twoHours)])
        let selected = now.addingTimeInterval(10)
        XCTAssertEqual(PromptPause.allCases.map { $0.deadline(from: selected).timeIntervalSince(selected) },
                       [1800, 3600, 7200])
    }

    @MainActor func testCompactMenuReflectsCurrentLayoutAndRequestsTheOpposite() async throws {
        for compact in [false, true] {
            let menu = StatusMenu(heading: "未连接", levels: nil, historyTarget: nil,
                                  learning: false, deadline: nil, compact: compact)
            let item = try XCTUnwrap(menu.item(withTitle: "精简面板"))
            XCTAssertNotNil(item.image)
            XCTAssertEqual(item.keyEquivalent, "k")
            XCTAssertEqual(item.state, compact ? .on : .off)
            XCTAssertTrue(item.isEnabled)
            XCTAssertEqual(item.representedObject as? StatusMenu.Command, .compact(!compact))
        }
    }
}
