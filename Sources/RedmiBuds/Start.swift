import AppKit
import SwiftUI
import BudsCore

#if DEBUG
@MainActor func checkProduct() {
    ProductSurface.frameTimes = []
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let popup = Popup()
    precondition(popup.cardWindow == nil && popup.model.renderer == nil)
    var cost = 0.0
    popup.onTiming = { cost = $0 }
    // Match the event loop's autorelease pool boundaries when measuring
    // object lifetimes from this synchronous test entry point.
    autoreleasepool {
        popup.present(.preview)
        if !reduced {
            let until = Date(timeIntervalSinceNow: 4)
            while popup.model.renderer == nil && Date() < until {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            guard popup.model.renderer != nil else { print("未能创建 Metal 渲染器"); exit(2) }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3.50))
    }
    let times = ProductSurface.frameTimes ?? []
    let intervals = zip(times.dropFirst(), times).map { ($0 - $1)*1000 }.sorted()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.38))
    let paused = ProductSurface.frameTimes?.count == times.count
    let released = { [weak renderer = popup.model.renderer, weak window = popup.cardWindow] in
        renderer == nil && window == nil
    }
    autoreleasepool { popup.hide() }
    let deadline = Date(timeIntervalSinceNow: 2)
    while !released() && Date() < deadline {
        autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    }
    guard released() else { print("弹窗或渲染器未释放"); exit(5) }
    print("窗口提交毫秒",cost,"渲染帧数",times.count,"自动停止",paused)
    if reduced {
        print("系统已启用减弱动态效果")
        guard times.isEmpty, popup.model.renderer == nil else { exit(4) }
    } else {
        guard let begin = times.first, let end = times.last, times.count > 40, paused else {
            print("未能验证显示刷新和自动停止。请在屏幕点亮且会话已解锁时运行检查。")
            exit(3)
        }
        print("平均每秒提交",Double(times.count - 1)/(end - begin),
              "帧间隔 P95 毫秒", intervals[intervals.count * 95 / 100], "最长间隔",intervals.last!)
    }
}

/// Exercise the actual panel, not a mock or video. No Bluetooth manager.
@MainActor
func checkMotion() {
    let popup = Popup()
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var submissions = [Double]()
    popup.onTiming = { submissions.append($0) }
    var samples = [(CGFloat, Float, NSPoint, Bool)]()
    popup.model.product = .redmi8Pro
    let start = CACurrentMediaTime()
    popup.present(.connected)
    while CACurrentMediaTime() - start < 0.32 {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        samples.append(popup.motionSample)
    }
    let travel = samples.map { $0.0 }
    let changes = zip(travel, travel.dropFirst()).filter { abs($0 - $1) > 0.01 }.count
    print("入场位移变化次数", changes, "末帧偏移", travel.last ?? 0)
    precondition(samples.allSatisfy { $0.2 == samples[0].2 && $0.3 })
    precondition(samples.last?.1 == 1 && travel.last == 0)
    if !reduced { precondition(changes > 2) }
    // Interrupt the exit. A live card keeps its Metal timeline and starts
    // from the presentation layer, even when opacity is still above 50%.
    let began = popup.model.movement.began
    popup.hide()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
    let interrupted = popup.motionSample
    precondition(interrupted.3 && interrupted.2 == samples[0].2)
    popup.present(.connected)
    if reduced {
        precondition(popup.motionStart == nil && began == nil && interrupted.0 == 0)
    } else {
        guard let resume = popup.motionStart, abs(interrupted.0) > 0.05,
              abs(resume - interrupted.0) < 1.5, began != nil && popup.model.movement.began == began else {
            print("打断退场后未能从当前帧继续")
            exit(6)
        }
        print("中断和重开时的位移（点）", interrupted.0, resume)
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.32))
    precondition(popup.motionSample.3 && popup.motionSample.1 == 1 && popup.motionSample.0 == 0)
    let low = Levels([18, 42, 65])!.warning(at: .twenty)!
    popup.present(.low(low, demo: true))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    precondition(popup.cardSize == BudsCard.noticeSize && popup.motionSample.3)
    precondition(popup.model.renderer == nil && popup.model.movement.began == nil)
    popup.present(.preview)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    precondition(popup.cardSize == BudsCard.size && popup.motionSample.3)
    // Exercise a result later than the normal dismissal without any radio.
    let reading = CardBattery(state: .reading)
    popup.present(.connected, battery: reading, timeout: 0.1)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    precondition(popup.visible && popup.model.battery.state == .reading)
    let box = Levels([255, 255, 128 + 72])!
    popup.updateBattery(CardBattery(levels: box))
    precondition(popup.model.battery.missingEars && popup.model.battery.summary.contains("72%"))
    popup.updateBattery(CardBattery(levels: box, state: .reading))
    precondition(popup.model.battery.levels == box && popup.model.battery.state == .reading)
    let battery = CardBattery(levels: Levels([32, 80, 60]))
    popup.updateBattery(battery)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    precondition(popup.visible && popup.model.battery == battery && !battery.missingEars)
    popup.updateBattery(reading)
    popup.hide()
    popup.updateBattery(battery)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
    precondition(!popup.visible && popup.cardWindow == nil && popup.model.battery == CardBattery())
    popup.present(.idle)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    precondition(popup.motionSample.3 && popup.model.renderer == nil)
    popup.hide()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
    precondition(popup.cardWindow == nil)
    // Check the fallback on every machine without changing system settings.
    let still = Popup(reduceMotion: { true })
    still.present(.preview)
    precondition(still.motionStart == nil && still.model.movement.began == nil)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    precondition(still.motionSample.0 == 0 && still.motionSample.1 == 1 && still.model.renderer == nil)
    still.hide()
    precondition(still.motionStart == nil)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    precondition(still.cardWindow == nil)
    print("减弱动态效果时仅淡入淡出，无位移或 Metal 动画")
    print("电量延迟返回和读取中关闭均已通过检查")
    print("首次和再次提交耗时（毫秒）", submissions)
}

// Render the actual SwiftUI view without starting radio or login services.
@MainActor
func renderCards(at folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let warning = Levels([18, 42, 65])!.warning(at: .twenty)!
    let examples: [(String, CardMode, Bool)] = [
        ("nearby", .nearby, false), ("connecting", .connecting, false), ("connected", .connected, true),
        ("connected-simple", .connected, false), ("reading", .connected, false),
        ("case-only", .connected, false), ("case-reading", .connected, false),
        ("audio-only", .connected, false), ("battery-permission", .connected, false),
        ("preview", .preview, false),
        ("nearby-battery", .nearby, true), ("prepare", .prepare, false),
        ("learn", .learn(.firstOpen, 7), false), ("permission", .permission, false),
        ("idle", .idle, false), ("fail", .failed, false),
        ("low", .low(warning, demo: false), false), ("low-preview", .low(warning, demo: true), false),
        ("connected-low", .connected, true), ("other", .connected, true),
        ("other-nearby", .nearby, false), ("unpaired", .pair, false), ("choose", .choose, false)
    ]
    for (name, mode, withLevels) in examples {
        for scheme in [ColorScheme.light, .dark] {
            let model = CardModel()
            model.mode = mode
            model.product = name.hasPrefix("other") ? BudsModel.identify("Xiaomi Buds 5 Pro Wi-Fi") : .redmi8Pro
            if name == "unpaired" { model.product = nil }
            if withLevels { model.battery.levels = Levels([0x80 + 96, 94, 72]) }
            if name.hasPrefix("case-") { model.battery.levels = Levels([255, 255, 128 + 72]) }
            if name == "reading" || name == "case-reading" { model.battery.state = .reading }
            if name == "audio-only" { model.battery.state = .audioOnly }
            if name == "battery-permission" { model.battery.state = .permission }
            if name == "connected-low" {
                model.battery = CardBattery(levels: Levels([18, 42, 65]), warning: warning)
            }
            let view = BudsCard(model: model).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let cg = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: folder.appendingPathComponent(name + (scheme == .dark ? "-dark" : "") + ".png"))
        }
    }
}
#endif

@main
@MainActor
struct RedmiBudsApp {
    static func main() throws {
        let command = LaunchCommand(Array(CommandLine.arguments.dropFirst()))
        switch command {
        case .help:
            print(LaunchCommand.usage)
            return
        case .invalid:
            FileHandle.standardError.write(Data(("参数无效或当前构建不支持此操作。\n" + LaunchCommand.usage + "\n").utf8))
            exit(64)
        case .checkResources:
            guard ProductResource.validate() else {
                FileHandle.standardError.write(Data("静态图或 Metal 源文件缺失或无效。\n".utf8))
                exit(1)
            }
            print("已验证静态图和 Metal 源文件")
            return
        default: break
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        #if DEBUG
        switch command {
        case .check(let check):
            app.finishLaunching()
            switch check {
            case .focus:
                let suite = "RedmiBudsPanelCheck-" + UUID().uuidString
                guard let preferences = UserDefaults(suiteName: suite) else { exit(16) }
                defer { preferences.removePersistentDomain(forName: suite) }
                AppDelegate(preferences: preferences).checkPanelFocus()
            case .toggle: AppDelegate().checkPanelToggle()
            case .motion: checkMotion()
            case .product: checkProduct()
            case .volume: VolumeSliderCheck.run()
            }
            return
        case .render(let scene, let path):
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            switch scene {
            case .cards: try renderCards(at: folder)
            case .animation: try exportMotion(to: folder)
            case .panels:
                app.finishLaunching()
                try AppDelegate().renderPanels(at: folder)
            case .controls:
                app.finishLaunching()
                try AppDelegate().renderControls(at: folder)
            }
            return
        default: break
        }
        #endif
        let delegate = AppDelegate(preferences: .standard)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
