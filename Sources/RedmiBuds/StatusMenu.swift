import AppKit
import BudsCore

/// One snapshot per opening. Tracking a menu never starts a device query.
@MainActor
final class StatusMenu: NSMenu {
    enum Command: Equatable {
        case status, history(Headset), compact(Bool), pause(PromptPause), resume, settings, quit
    }

    private(set) var selection: Command?

    static func requested(by event: NSEvent?) -> Bool {
        guard let event else { return false }
        return event.type == .rightMouseUp ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    }

    init(heading: String, levels: Levels?, historyTarget: Headset?, learning: Bool, deadline: Date?, compact: Bool) {
        super.init(title: "Redmi Buds")
        autoenablesItems = false

        @discardableResult
        func item(_ title: String, _ symbol: String? = nil, key: String = "",
                  command: Command? = nil, in menu: NSMenu? = nil) -> NSMenuItem {
            let action = command == nil ? nil : #selector(chooseCommand(_:))
            let entry = (menu ?? self).addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.representedObject = command
            entry.isEnabled = command != nil
            if let symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return entry
        }

        item(heading)
        if let levels { item(levels.summary) }
        addItem(.separator())
        item("显示耳机状态", "headphones", command: .status).isEnabled = !learning
        if let historyTarget {
            item("电量记录", "chart.xyaxis.line", key: "y", command: .history(historyTarget))
        }
        addItem(.separator())
        let label = deadline.map { "暂停至 " + $0.formatted(.dateTime.hour().minute()) } ?? "暂停提示"
        let pause = item(label, "bell.slash")
        let durations = NSMenu(title: label)
        durations.autoenablesItems = false
        item("暂停开盖和连接提示", in: durations)
        for duration in PromptPause.allCases {
            item(duration.label, command: .pause(duration), in: durations)
        }
        durations.addItem(.separator())
        item("低电量提醒不受影响", in: durations)
        pause.submenu = durations
        pause.isEnabled = true
        if deadline != nil { item("立即恢复提示", "bell", command: .resume) }
        addItem(.separator())
        item("精简面板", "arrow.down.right.and.arrow.up.left", key: "k", command: .compact(!compact))
            .state = compact ? .on : .off
        item("设置…", "gearshape", key: ",", command: .settings)
        item("退出 Redmi Buds", "power", key: "q", command: .quit)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func chooseCommand(_ sender: NSMenuItem) {
        selection = sender.representedObject as? Command
    }

    // Present the popover only after native menu tracking has finished.
    func track(from button: NSStatusBarButton) -> Command? {
        button.highlight(true)
        defer { button.highlight(false) }
        let bounds = button.bounds
        let origin = NSPoint(x: bounds.minX, y: button.isFlipped ? bounds.maxY : bounds.minY)
        popUp(positioning: nil, at: origin, in: button)
        return selection
    }
}
