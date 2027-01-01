#if DEBUG
import AppKit

/// Time the actual status item action through AppKit's completion notifications.
/// No system-wide events, Bluetooth enumeration or audio device access.
@MainActor
final class PanelToggleCheck: NSObject {
    private var shown: TimeInterval?
    private var closed: TimeInterval?
    private var completions = 0

    @objc private func didShow(_ notification: Notification) {
        shown = CACurrentMediaTime()
        completions += 1
    }

    @objc private func didClose(_ notification: Notification) {
        closed = CACurrentMediaTime()
        completions += 1
    }

    /// Dispatch a whole click to the temporary status item. Let AppKit track
    /// mouse-up itself if needed, without moving the pointer or posting globally.
    private func checkClicks(on button: NSStatusBarButton, isOpen: () -> Bool) {
        guard let window = button.window else { exit(14) }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for step in 0..<4 {
            completions = 0
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: step + 1, clickCount: 1, pressure: 1)!
                NSApp.postEvent(event, atStart: true)
            }
            let until = Date(timeIntervalSinceNow: 0.1)
            while Date() < until,
                  let event = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            guard completions == 1, isOpen() == step.isMultiple(of: 2) else {
                print("点击菜单栏图标后面板状态异常", step + 1)
                exit(14)
            }
        }
        print("菜单栏按下和抬起事件每组仅切换一次")
    }

    func run(button: NSStatusBarButton, toggle: () -> Void, isOpen: () -> Bool) {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didShow), name: NSPopover.didShowNotification, object: nil)
        center.addObserver(self, selector: #selector(didClose), name: NSPopover.didCloseNotification, object: nil)
        defer { center.removeObserver(self) }
        var openTimes = [Double](), closeTimes = [Double]()
        func measure(show: Bool) -> Double {
            shown = nil
            closed = nil
            let start = CACurrentMediaTime()
            toggle()
            while (show ? shown : closed) == nil, CACurrentMediaTime() - start < 2 {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
            }
            guard let end = show ? shown : closed, show == isOpen() else {
                print("未收到面板开关完成通知")
                exit(11)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            return (end - start) * 1000
        }
        for _ in 0..<10 {
            autoreleasepool {
                openTimes.append(measure(show: true))
                closeTimes.append(measure(show: false))
            }
        }
        print(String(format: "首次打开 %.1f 毫秒，重复打开中位数 %.1f 毫秒，关闭中位数 %.1f 毫秒",
                     openTimes[0], openTimes.dropFirst().sorted()[4], closeTimes.dropFirst().sorted()[4]))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3.3))
        print(String(format: "停用 3.3 秒后重开 %.1f 毫秒，关闭 %.1f 毫秒",
                     measure(show: true), measure(show: false)))
        var matches = 0
        for step in 0..<12 {
            toggle()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            if isOpen() == step.isMultiple(of: 2) { matches += 1 }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        print("连续切换 12 次，符合预期", matches, "次，最终关闭", !isOpen())
        guard matches == 12 && !isOpen() else { exit(12) }
        checkClicks(on: button, isOpen: isOpen)
    }
}
#endif
