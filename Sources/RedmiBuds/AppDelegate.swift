import Combine
import AppKit
import SwiftUI
import CoreBluetooth
import ServiceManagement
import BudsCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject, NSPopoverDelegate {
    private let popup = Popup()
    private let radio = Discovery()
    private let classic = Connection()
    private let battery = BatterySession()
    private let audio: HeadphoneAudio
    private let preferences: UserDefaults?
    private static let compactKey = "compactDashboard"
    @Published private var compact: Bool
    private let prompts = ConnectionPrompts()
    private var presence = Presence()
    private var status: NSStatusItem!
    private struct MenuState: Equatable {
        let name: String
        let connected: Bool
        let levels: Levels?
        let percent: Int?
    }
    private var lastMenuState: MenuState?
    @Published private var state: CBManagerState = .unknown
    private var selected: Headset?
    private let broadcastLifetime: TimeInterval = 15
    private var broadcast: (Levels, TimeInterval)?
    private var broadcastExpiry: Timer?
    private var lastSeen: TimeInterval?
    private var attempt: DispatchWorkItem?
    private var quietUntil: TimeInterval = 0
    private var panel: NSPopover?
    private var dashboardRefresh: DispatchWorkItem?
    private var recentDashboard: NSPopover?
    private var dashboardExpiry: Timer?
    private enum Page: Equatable {
        case dashboard, settings, history(BatteryHistory.Part?, period: HistoryPeriod = .all), historyPreview
        static let animation = Animation.timingCurve(0.24, 0.74, 0.25, 1, duration: 0.28)
    }
    @Published private var page: Page = .dashboard
    private var suspension = Suspension()
    private var paused: Bool { suspension.paused }
    private var firstBoot = false
    private let trace = CommandLine.arguments.contains("--diagnose")

    // Offline checks and renderers never use the live app's layout or
    // volume preferences.
    init(preferences: UserDefaults? = nil) {
        self.preferences = preferences
        compact = preferences?.bool(forKey: Self.compactKey) ?? false
        audio = HeadphoneAudio(preferences: preferences)
        super.init()
    }

    private func setCompact(_ value: Bool) {
        guard compact != value else { return }
        compact = value
        preferences?.set(value, forKey: Self.compactKey)
    }

    private func note(_ message: @autoclosure () -> String) {
        guard trace else { return }
        // Opt-in local test output. Never log radio payloads or device identifiers.
        FileHandle.standardOutput.write(Data((String(format: "%.3f  ", uptime) + message() + "\n").utf8))
    }
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var levels: Levels? {
        if presence.connected, let levels = battery.levels { return levels }
        return broadcastLevels
    }
    private var broadcastLevels: Levels? {
        guard let (values, date) = broadcast, uptime - date < broadcastLifetime else { return nil }
        return values
    }
    private var warning: LowBattery? {
        battery.watch.levels(at: uptime)?.warning(at: battery.watch.threshold)
    }
    private var cardBattery: CardBattery {
        guard presence.connected else { return CardBattery(levels: levels) }
        let status: CardBattery.State
        if battery.reading { status = .reading }
        else if state == .unauthorized { status = .permission }
        else if classic.device == nil { status = .audioOnly }
        else { status = .finished }
        return CardBattery(levels: levels, warning: warning, state: status)
    }
    private var productName: String { selected?.model.name ?? "Redmi Buds" }
    private var historyTarget: Headset? {
        guard state == .poweredOn, presence.connected, selected?.address != nil else { return nil }
        return selected
    }
    private var needsChoice: Bool {
        !presence.connected && selected?.address == nil && !classic.paired.isEmpty
    }
    private var proximityEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: "connectionOnly") }
        set {
            UserDefaults.standard.set(!newValue, forKey: "connectionOnly")
            updateScanning()
            setBroadcast(nil)
            lastSeen = nil
            presence.resetSignals()
        }
    }
    private func updateScanning() {
        let enabled = proximityEnabled && !paused && !prompts.paused
        if radio.enabled != enabled { radio.enabled = enabled }
    }

    @objc private func checkPromptDeadline() { prompts.checkClock() }

    private var inGuide: Bool { popup.visible && popup.model.mode.isGuide }
    private var lastSeenText: String {
        guard let lastSeen else { return "等待耳机广播" }
        let delay = Int(uptime - lastSeen)
        if delay < 10 { return "刚刚收到耳机广播" }
        return delay < 60 ? "\(delay) 秒前收到广播" : "\(delay/60) 分钟前收到广播"
    }

    private func makeStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        status.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
        status.button?.setAccessibilityHelp("点按打开控制面板，右键点按打开快捷菜单")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeStatusItem()
        battery.trace = { [weak self] in self?.note($0) }
        battery.onNoiseChange = { [weak self] in self?.objectWillChange.send() }
        setIcon()
        firstBoot = !UserDefaults.standard.bool(forKey: "hasLaunched")
        UserDefaults.standard.set(true, forKey: "hasLaunched")

        popup.model.close = { [weak self] in self?.dismiss() }
        popup.model.primary = { [weak self] in self?.primaryAction() }
        popup.onTiming = { [weak self] ms in self?.note(String(format: "弹窗提交耗时 %.1f 毫秒", ms)) }
        radio.onAssociation = { [weak self] in self?.note("已确认两次回连前的同一耳机信号") }
        radio.onState = { [weak self] state in self?.handleState(state) }
        radio.onSignal = { [weak self] item, hint in self?.handleSignal(item, hint) }
        radio.onStep = { [weak self] step, count in self?.popup.present(.learn(step, count)) }
        radio.onFinished = { [weak self] success in
            guard let self else { return }
            if success { self.proximityEnabled = true }
            self.popup.present(success ? .learned : .retry, timeout: success ? 8 : nil)
        }
        classic.onChange = { [weak self] source in self?.connectionChanged(source) }
        classic.onFailure = { [weak self] in self?.connectionFailed() }
        battery.onChange = { [weak self] alert in self?.batteryChanged(alert) }
        prompts.onChange = { [weak self] in
            guard let self else { return }
            self.updateScanning()
            if self.prompts.paused {
                self.setBroadcast(nil)
                self.lastSeen = nil
                self.presence.resetSignals()
            }
            self.objectWillChange.send()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(checkPromptDeadline),
                                               name: .NSSystemClockDidChange, object: nil)

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(activityChanged(_:)), name: name, object: nil)
        }

        classic.start()
        updateScanning()
        note("菜单栏已启动")
        radio.start()
        if CommandLine.arguments.contains("--preview") { preview() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showCurrent()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelDashboardRefresh()
        discardDashboard()
        audio.stop()
        battery.stop()
    }

    @objc private func activityChanged(_ notification: Notification) {
        let changed: Bool
        switch notification.name {
        case NSWorkspace.willSleepNotification: changed = suspension.set(.computer, inactive: true)
        case NSWorkspace.didWakeNotification: changed = suspension.set(.computer, inactive: false)
        case NSWorkspace.screensDidSleepNotification: changed = suspension.set(.display, inactive: true)
        case NSWorkspace.screensDidWakeNotification: changed = suspension.set(.display, inactive: false)
        case NSWorkspace.sessionDidResignActiveNotification: changed = suspension.set(.session, inactive: true)
        case NSWorkspace.sessionDidBecomeActiveNotification: changed = suspension.set(.session, inactive: false)
        default: return
        }
        guard changed else { return }
        if paused { pause() } else { resume() }
    }

    private func pause() {
        panel?.close()
        discardDashboard()
        audio.stop()
        popup.hide()
        radio.enabled = false
        radio.stopLearning()
        classic.pause()
        attempt?.cancel()
        attempt = nil
        setBroadcast(nil)
        lastSeen = nil
        battery.pause()
        setIcon()
    }

    private func resume() {
        presence.resetSignals()
        prompts.checkClock()
        classic.resume()
        updateScanning()
        if presence.connected { bindBattery() }
    }

    private func setIcon() {
        guard let button = status.button else { return }
        let connected = presence.connected
        let levels = connected ? battery.levels : nil
        let percent = battery.watch.showPercentage ? levels?.earPercent : nil
        let menu = MenuState(name: productName, connected: connected, levels: levels, percent: percent)
        guard menu != lastMenuState else { return }
        lastMenuState = menu
        status.length = percent == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        button.image = connected ? MenuSymbol.online : MenuSymbol.offline
        button.imagePosition = percent == nil ? .imageOnly : .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        button.title = percent.map { " \($0)%" } ?? ""
        var label = productName + (connected ? " · 已连接" : " · 未连接")
        if let levels { label += "\n" + levels.summary }
        button.toolTip = label + "\n右键点按打开快捷菜单"
        button.setAccessibilityLabel(label)
    }

    private func handleState(_ new: CBManagerState) {
        defer { objectWillChange.send() }
        state = new
        switch new {
        case .poweredOn: note("蓝牙已开启")
        case .poweredOff: note("蓝牙已关闭")
        case .unauthorized: note("无蓝牙权限")
        default: note("蓝牙暂时不可用")
        }
        classic.allowBluetooth(new == .poweredOn, allowAudio: new != .poweredOff && new != .unsupported)
        if new != .poweredOn {
            setBroadcast(nil)
            lastSeen = nil
            presence.resetSignals()
            if inGuide || (popup.visible && !popup.model.mode.isPreview && !presence.connected) {
                popup.hide()
            }
        }
        guard [.poweredOn, .poweredOff, .unauthorized, .unsupported].contains(new) else { return }
        if firstBoot {
            firstBoot = false
            if !popup.visible && !paused && !presence.connected { showCurrent() }
        } else if popup.visible && [.permission, .disabled].contains(popup.model.mode) { showCurrent() }
    }

    private func handleSignal(_ item: Headset, _ hint: PairHint?) {
        guard state == .poweredOn, !paused, !prompts.paused, !inGuide, !presence.connected else { return }
        if item != selected {
            guard hint?.show != false || selected == nil else { return }
            // Do not move a connection button underneath the pointer when
            // two cases appear at the same time.
            if popup.visible, popup.model.mode == .nearby || popup.model.mode == .idle { return }
            if let lastSeen, selected != nil, uptime - lastSeen < 10 { return }
        }
        guard classic.follow(item) else { return }
        if lastSeen.map({ uptime - $0 > 12 }) ?? true { note("识别到耳机广播") }
        let result = presence.observe(at: uptime, showFlag: hint?.show)
        if result == .nearby { classic.expectConnection() }
        if hint?.show == false {
            if popup.visible && popup.model.mode == .nearby { popup.hide() }
            setBroadcast(nil)
            lastSeen = nil
            return
        }
        lastSeen = uptime
        if let hint { setBroadcast(hint.levels) }
        if result == .nearby && attempt == nil && !(popup.visible && popup.model.mode.isPreview) {
            popup.model.product = item.model
            popup.present(item.address == nil ? .pair : .nearby, battery: cardBattery, timeout: 10)
        }
    }

    // Also expire advertising data while the pointer keeps a card open.
    private func setBroadcast(_ values: Levels?) {
        guard values != nil || broadcast != nil else { return }
        let unchanged = values != nil && values == broadcastLevels
        broadcast = values.map { ($0, uptime) }
        if values == nil {
            broadcastExpiry?.invalidate()
            broadcastExpiry = nil
        } else if let broadcastExpiry {
            broadcastExpiry.fireDate = Date(timeIntervalSinceNow: broadcastLifetime)
        } else {
            let timer = Timer(timeInterval: broadcastLifetime, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.setBroadcast(nil) }
            }
            RunLoop.main.add(timer, forMode: .common)
            broadcastExpiry = timer
        }
        // Refresh the expiry deadline on a heartbeat without making SwiftUI
        // rebuild every control for an identical reading.
        guard !unchanged else { return }
        if panel?.isShown == true { objectWillChange.send() }
        popup.updateBattery(cardBattery)
    }

    private func batteryChanged(_ alert: LowBattery?) {
        setIcon()
        // The alert picker also works before a headset connects.
        objectWillChange.send()
        guard !paused, presence.connected else { return }
        if let alert { note("收到低电量提醒，\(alert.part.rawValue)") }
        if popup.visible {
            if popup.model.mode == .connected {
                popup.updateBattery(cardBattery)
                if alert != nil { popup.dismissAfter(8) }
            } else if case .low(_, demo: false) = popup.model.mode {
                if let warning { popup.model.mode = .low(warning, demo: false) }
                else { popup.hide() }
            }
        } else if let alert, uptime >= quietUntil {
            popup.present(.low(alert, demo: false), timeout: 8)
        }
    }

    private func bindBattery() {
        guard let selected, let address = selected.address, address == classic.device?.addressString else {
            battery.stop()
            return
        }
        battery.bind(selected) {
            MiWearChannel(address: address) { [weak classic] in classic?.device }
        }
    }

    private func connectionChanged(_ source: String) {
        let connected = classic.connected
        let changed = selected != classic.selected
        if changed || connected != presence.connected { discardDashboard() }
        defer {
            if panel?.isShown == true, dashboardRefresh == nil { syncPanelControls(targetChanged: changed) }
            objectWillChange.send()
        }
        if case .history = page, changed || !connected { page = .dashboard }
        let priorLearning = radio.isLearning
        radio.update(selected: classic.selected, paired: classic.paired, connected: connected)
        if (priorLearning && !radio.isLearning) || (inGuide && !radio.canLearn) { popup.hide() }
        if changed {
            let resolvedAudio = selected?.address == nil && selected?.model == classic.selected?.model
                && presence.connected && connected
            selected = classic.selected
            setBroadcast(nil)
            lastSeen = nil
            battery.stop()
            popup.model.product = selected?.model
            if !resolvedAudio {
                presence = Presence()
                quietUntil = 0
                if popup.visible && !popup.model.mode.isPreview { popup.hide() }
            }
        }
        if !changed && connected == presence.connected {
            if connected && !paused {
                bindBattery()
                popup.updateBattery(cardBattery)
            }
            return
        }
        note(source + (connected ? "，耳机已连接到 Mac" : "，耳机未连接"))
        let action = presence.setConnected(connected, at: uptime)
        attempt?.cancel()
        attempt = nil
        if connected {
            if !paused { bindBattery() }
            let completing = popup.visible && popup.model.mode == .connecting
            if prompts.shouldPresentConnection(action, completingRequest: completing)
                && !paused && !inGuide && !(popup.visible && popup.model.mode.isPreview) {
                popup.present(.connected, battery: cardBattery, timeout: 5.5)
            }
        } else {
            setBroadcast(nil)
            lastSeen = nil
            battery.stop()
            if popup.visible && !inGuide && !popup.model.mode.isPreview { popup.hide() }
        }
        setIcon()
    }

    @objc private func showCurrent() {
        guard !paused, !radio.isLearning else { return }
        classic.updateDevice()
        popup.model.product = selected?.model
        if presence.connected {
            battery.refresh()
            popup.present(.connected, battery: cardBattery, timeout: 7)
        } else if state == .unauthorized {
            popup.present(.permission, timeout: 15)
        } else if state != .poweredOn {
            popup.present(.disabled, timeout: 10)
        } else if needsChoice {
            popup.present(.choose, timeout: 12)
        } else if classic.device == nil {
            popup.present(.pair, timeout: 12)
        } else if attempt != nil {
            popup.present(.connecting, battery: cardBattery)
        } else {
            popup.present((lastSeen.map { uptime - $0 < 12 } ?? false) ? .nearby : .idle,
                          battery: cardBattery, timeout: 9)
        }
    }

    private func dismiss() {
        if !popup.model.mode.isPreview { quietUntil = uptime + 12 }
        if !inGuide && [.nearby, .connecting, .idle].contains(popup.model.mode) {
            presence.dismiss(at: uptime)
        }
        radio.stopLearning()
        popup.hide()
    }

    private func primaryAction() {
        switch popup.model.mode {
        case .idle, .nearby, .failed: connect()
        case .connected:
            guard !paused, presence.connected, popup.model.battery.missingEars, !battery.reading else { return }
            if state == .unauthorized { openPrivacy(); return }
            let target = selected
            classic.updateDevice()
            guard state == .poweredOn, presence.connected, target == selected,
                  classic.device != nil, levels?.earPercent == nil else { return }
            battery.refresh(.retry)
        case .low(_, demo: false): showCurrent()
        case .choose:
            dismiss()
            showPanel(.choose)
        case .permission: openPrivacy()
        case .disabled, .pair: openBluetooth()
        case .prepare, .retry: radio.beginLearning()
        default: dismiss()
        }
    }

    @objc private func connect() {
        guard !radio.isLearning, let target = selected else { showCurrent(); return }
        classic.updateDevice()
        guard state == .poweredOn, !presence.connected, target == selected,
              classic.device != nil else { showCurrent(); return }
        if attempt != nil { showCurrent(); return }
        popup.present(.connecting, battery: cardBattery)
        let timeout = DispatchWorkItem { [weak self] in self?.classic.finishAttempt() }
        attempt = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
        classic.connect(to: target)
    }

    private func connectionFailed() {
        defer { objectWillChange.send() }
        attempt?.cancel()
        attempt = nil
        if popup.visible && popup.model.mode == .connecting {
            popup.present(.failed, timeout: 9)
        }
    }

    @objc private func preview() {
        if !radio.isLearning { popup.present(.preview, timeout: 7) }
    }

    @objc private func previewLow() {
        guard !radio.isLearning, let demo = Levels([18, 44, 72])?.warning(at: .twenty) else { return }
        popup.present(.low(demo, demo: true), timeout: 8)
    }

    @objc private func toggleBattery() {
        battery.configure(showPercentage: !battery.watch.showPercentage, threshold: battery.watch.threshold)
    }

    @objc private func toggleProximity() { proximityEnabled.toggle() }
    @objc private func guide() {
        guard !radio.isLearning else { dismiss(); return }
        popup.present(.prepare)
    }
    @objc private func forget() {
        radio.forget()
        setBroadcast(nil)
        lastSeen = nil
        presence.resetSignals()
    }
    @objc private func togglePosition() {
        UserDefaults.standard.set(!popup.upperRight, forKey: "upperRight")
        popup.hide()
        preview()
    }

    @objc private func openBluetooth() { openSettings("com.apple.BluetoothSettings") }
    @objc private func openPrivacy() { openSettings("com.apple.preference.security?Privacy_Bluetooth") }
    private func openSound() { openSettings("com.apple.Sound-Settings.extension") }
    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) {
            popup.hide()
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLogin() {
        do {
            let service = SMAppService.mainApp
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法更改登录项"
            alert.informativeText = "将应用移入“应用程序”后重新打开，再试一次。\n" + error.localizedDescription
            alert.runModal()
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    // Only the dashboard displays output and noise controls. Switching pages
    // preserves in-flight readbacks but doesn't hold the link open indefinitely.
    private func syncPanelControls(targetChanged: Bool = false) {
        let active = !paused && presence.connected && panel?.isShown == true && page == .dashboard
        let entering = active && !battery.controlsVisible
        battery.controlsVisible = active
        guard !paused, presence.connected else { audio.stop(); return }
        guard active else { audio.suspend(); return }
        audio.show(selected, paired: state == .poweredOn ? classic.paired : [])
        if entering || targetChanged { battery.updateNoise() }
    }

    private func showPage(_ destination: Page) {
        cancelDashboardRefresh()
        page = destination
        syncPanelControls()
    }

    private func cancelDashboardRefresh() {
        dashboardRefresh?.cancel()
        dashboardRefresh = nil
    }

    private var checkingOutput: Bool {
        panel != nil && presence.connected && !battery.controlsVisible && audio.state == OutputState()
    }

    // Present the last reading first. Enumerating paired devices and installing
    // audio listeners can otherwise hold up the status button's mouse event.
    private func refreshAfterOpening(_ panel: NSPopover) {
        let refresh = DispatchWorkItem { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            defer { self.dashboardRefresh = nil }
            guard panel.isShown, self.page == .dashboard, !self.paused else { return }
            let checkingOutput = self.checkingOutput
            self.classic.updateDevice()
            self.syncPanelControls()
            if checkingOutput { self.objectWillChange.send() }
            if self.presence.connected, self.levels?.earPercent == nil { self.battery.refresh() }
        }
        dashboardRefresh = refresh
        DispatchQueue.main.async(execute: refresh)
    }

    private func refreshPanel() {
        guard !paused, !radio.isLearning, state == .poweredOn, presence.connected,
              !battery.reading, page != .dashboard || !battery.noiseBusy, let target = selected else { return }
        classic.updateDevice()
        guard selected == target, presence.connected, classic.device != nil else { return }
        if page == .dashboard {
            audio.reload()
            battery.updateNoise(manual: true)
        }
        battery.refresh(.retry)
    }

    private func statusMenu() -> StatusMenu {
        let detail: String
        if radio.isLearning { detail = "正在识别开盖信号" }
        else if presence.connected { detail = historyTarget == nil ? "仅音频连接" : "已连接" }
        else if state == .unauthorized { detail = "需要蓝牙权限" }
        else if state == .poweredOff { detail = "蓝牙已关闭" }
        else if needsChoice { detail = "请选择耳机" }
        else { detail = attempt == nil ? "未连接" : "正在连接…" }
        return StatusMenu(heading: productName + " · " + detail,
                          levels: presence.connected ? battery.levels : nil,
                          historyTarget: historyTarget, learning: radio.isLearning,
                          deadline: prompts.paused ? prompts.deadline : nil, compact: compact)
    }

    private func perform(_ command: StatusMenu.Command) {
        guard !paused else { return }
        switch command {
        case .status: showCurrent()
        case .history(let target): showPanel(.history(target))
        case .compact(let enabled): setCompact(enabled)
        case .pause(let duration): prompts.setPause(until: duration.deadline())
        case .resume: prompts.setPause(until: nil)
        case .settings: showPanel(.settings)
        case .quit: quit()
        }
    }

    @objc private func togglePanel() {
        if StatusMenu.requested(by: NSApp.currentEvent), let button = status.button, !paused {
            panel?.close()
            if let command = statusMenu().track(from: button) { perform(command) }
            return
        }
        if let panel, panel.isShown { panel.performClose(nil); return }
        showPanel()
    }

    private enum PanelEntry: Equatable {
        case dashboard, settings, choose, history(Headset)
    }

    private func takeDashboard() -> NSPopover? {
        dashboardExpiry?.invalidate()
        dashboardExpiry = nil
        defer { recentDashboard = nil }
        return recentDashboard
    }

    private func discardDashboard() {
        guard let cached = takeDashboard() else { return }
        cached.contentViewController = nil
        audio.stop()
    }

    private func showPanel(_ entry: PanelEntry = .dashboard) {
        guard let button = status.button, !paused else { return }
        let shown = panel?.isShown == true
        if !shown, entry != .dashboard {
            discardDashboard()
            classic.updateDevice()
        }
        let destination: Page
        switch entry {
        case .dashboard: destination = .dashboard
        case .settings: destination = .settings
        case .choose: destination = classic.paired.isEmpty ? .dashboard : .settings
        case .history(let target):
            // A connection event may have switched headsets during menu tracking.
            guard historyTarget == target else { return }
            destination = .history(nil)
        }
        if shown { showPage(destination); return }
        page = destination
        let panel = takeDashboard() ?? NSPopover()
        self.panel = panel
        if panel.contentViewController == nil {
            panel.behavior = .transient
            panel.delegate = self
            // AppKit delays didClose until the popover animation finishes.
            // A second click in that interval can close the same panel twice.
            panel.animates = false
            panel.contentViewController = NSHostingController(rootView: LiveControls(app: self))
        }
        // Otherwise AppKit starts at 250 × 250. Resolve pending SwiftUI
        // changes too, including a mode switch while the panel was cached.
        if let view = panel.contentViewController?.view {
            view.layoutSubtreeIfNeeded()
            panel.contentSize = view.fittingSize
        }
        let event = NSApp.currentEvent?.type
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // AppKit initially focuses Settings. Leave pointer-opened cards at the
        // window so the first Tab can still focus the button normally.
        if event != .keyDown && event != .keyUp {
            panel.contentViewController?.view.window?.makeFirstResponder(nil)
        }
        if destination == .dashboard, panel.isShown { refreshAfterOpening(panel) }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover else { return }
        guard closed === panel else { closed.contentViewController = nil; return }
        cancelDashboardRefresh()
        panel = nil
        battery.controlsVisible = false
        guard !paused, page == .dashboard else {
            closed.contentViewController = nil
            audio.stop()
            return
        }
        // A second click can reuse AppKit's window and the already sized
        // SwiftUI dashboard. Never keep listeners running while it is closed.
        audio.suspend()
        recentDashboard = closed
        let expiry = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.discardDashboard() }
        }
        dashboardExpiry = expiry
        RunLoop.main.add(expiry, forMode: .common)
    }

    // Offline previews use a constant binding, independent of the user's choice.
    @MainActor private struct LiveControls: View {
        let app: AppDelegate
        @AppStorage("panelTheme") private var theme: PanelTheme = .glacier

        var body: some View { Controls(app: app, theme: $theme) }
    }

    @MainActor private struct Controls: View {
        @Binding var theme: PanelTheme
        init(app: AppDelegate, theme: Binding<PanelTheme> = .constant(.glacier)) {
            self.app = app
            _theme = theme
        }

        @ObservedObject var app: AppDelegate
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.colorScheme) private var scheme
        private var battery: BatterySession { app.battery }
        private var connected: Bool { app.presence.connected }
        private var learning: Bool { app.radio.isLearning }
        private var ready: Bool { app.state == .poweredOn }
        private var login: SMAppService.Status { SMAppService.mainApp.status }
        private var canSwitch: Bool { !learning && app.attempt == nil }
        private var canRefresh: Bool { app.historyTarget != nil }
        private var tint: Color { theme.palette(scheme).accent }

        private var subtitle: String {
            if learning { return "正在识别开盖信号" }
            if app.state == .unauthorized { return connected ? "仅音频连接" : "需要蓝牙权限" }
            if app.state == .poweredOff { return "蓝牙已关闭" }
            if connected {
                if let warning = app.warning { return "已连接 · " + warning.title }
                if battery.reading && app.levels != nil { return "已连接 · 正在刷新电量…" }
                if battery.watch.lastReadFailed && battery.levels != nil { return "已连接 · 刷新失败，保留上次电量" }
                let now = app.uptime
                if let time = battery.watch.readingTime(at: now) {
                    let date = Date(timeIntervalSinceNow: time - now)
                    return "已连接 · " + date.formatted(.dateTime.hour().minute()) + " 更新"
                }
                if app.levels != nil && battery.levels == nil { return "已连接 · 开盖广播电量" }
                return "已连接到 Mac"
            }
            if app.attempt != nil { return "正在连接…" }
            if app.needsChoice { return "请选择要使用的耳机" }
            if !ready { return app.state == .unsupported ? "蓝牙不可用" : "正在检查蓝牙…" }
            if app.lastSeen != nil { return "未连接 · " + app.lastSeenText }
            return app.selected?.address == nil ? "尚未配对" : "未连接"
        }

        var body: some View {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    switch app.page {
                    case .dashboard: dashboard.transition(transition(.leading))
                    case .history(let part, let period):
                        history(part, period: period).transition(transition(.trailing))
                    case .settings, .historyPreview:
                        ZStack(alignment: .top) {
                            if app.page == .settings {
                                settings.transition(transition(.leading))
                            } else {
                                VStack(spacing: 14) {
                                    pageHeader("电量记录预览", back: .settings)
                                    BatteryHistoryView(history: .example, automatic: false, reading: false,
                                                       failed: false, demo: true)
                                }.transition(transition(.trailing))
                            }
                        }.transition(transition(.trailing))
                    }
                }
                // The full 8 Pro dashboard keeps the toolbar and footer in
                // place across pages. Shorter layouts size to their content.
                .frame(minHeight: connected && battery.supportsNoise && !app.compact ? 436 : nil, alignment: .top)
                .clipped()
                Divider().padding(.top, 14).padding(.horizontal, 4)
                HStack {
                    if app.page == .dashboard && !connected && (app.selected?.address == nil || !ready) {
                        Button { leave(app.preview) } label: {
                            Label("预览动画", systemImage: "play.circle").padding(5)
                        }.disabled(!canSwitch)
                    } else {
                        Button { leave(app.openBluetooth) } label: {
                            HStack(spacing: 4) {
                                Text("蓝牙设置")
                                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                            }.padding(5)
                        }
                    }
                    Spacer()
                    Button { app.quit() } label: {
                        Label("退出", systemImage: "power").padding(5)
                    }.help("退出 Redmi Buds").accessibilityLabel("退出 Redmi Buds")
                }.buttonStyle(ReadingStyle()).font(.callout).foregroundStyle(Color.panelSecondary)
                    .frame(height: 44)
                    .overlay { PromptMenu(deadline: app.prompts.deadline, change: app.prompts.setPause) }
            }
            .padding(.horizontal, 16).padding(.top, 16)
            .frame(width: 356)
            .background(PanelBackground(dashboard: app.page == .dashboard, compact: app.compact))
            .clipped()
            .tint(tint)
            .environment(\.panelPalette, theme.palette(scheme))
        }

        private func transition(_ edge: Edge) -> AnyTransition {
            reduced ? .identity : .move(edge: edge)
        }

        private func navigate(to page: Page) {
            withAnimation(reduced ? nil : Page.animation) {
                app.showPage(page)
            }
        }

        private var refreshButton: some View {
            let dashboard = app.page == .dashboard
            let busy = battery.reading || (dashboard && battery.noiseBusy)
            return PanelIcon(label: dashboard ? "刷新耳机状态" : "刷新电量记录", symbol: "arrow.clockwise",
                             busy: busy, action: app.refreshPanel)
                .keyboardShortcut("r", modifiers: .command).disabled(learning || busy || !canRefresh)
        }

        private func pageHeader(_ title: String, back: Page = .dashboard) -> some View {
            ZStack {
                Text(title).font(.system(size: 17, weight: .semibold))
                HStack {
                    PanelIcon(label: "返回", symbol: "chevron.left") { navigate(to: back) }
                        .keyboardShortcut("[", modifiers: .command)
                    Spacer()
                    if case .history = app.page { refreshButton }
                }
            }
        }

        private func history(_ part: BatteryHistory.Part?, period: HistoryPeriod) -> some View {
            VStack(spacing: 14) {
                pageHeader("电量记录")
                BatteryHistoryView(history: battery.watch.history, automatic: battery.watch.enabled,
                                   reading: battery.reading, failed: battery.watch.lastReadFailed,
                                   focus: part, period: period)
            }
        }

        private var deviceLabel: some View {
            let detail = subtitle
            return VStack(alignment: .leading, spacing: 4) {
                Text(app.productName).font(.system(size: 19, weight: .bold))
                    .tracking(-0.4).lineLimit(1).minimumScaleFactor(0.76)
                HStack(spacing: 5) {
                    if connected, ready, !learning, app.warning != nil {
                        Image(systemName: "battery.25percent").foregroundStyle(scheme.panelWarning)
                            .accessibilityHidden(true)
                    } else {
                        Circle().fill(connected ? scheme.panelGreen : (ready ? Color.secondary : .orange))
                            .frame(width: 7, height: 7).accessibilityHidden(true)
                    }
                    Text(detail).font(.system(size: 12, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(Color.panelSecondary)
                    if app.compact && !learning {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.panelSecondary).accessibilityHidden(true)
                    }
                }
            }
            .frame(height: 44).contentShape(Rectangle())
            .help(app.compact && !learning ? detail + "，点按展开连接卡片" : detail)
        }

        private var header: some View {
            HStack(spacing: 5) {
                if app.compact && !learning {
                    Button { leave(app.showCurrent) } label: { deviceLabel }
                        .buttonStyle(ReadingStyle())
                        .accessibilityHint("展开连接卡片")
                        .transition(.identity)
                } else {
                    deviceLabel.transition(.identity)
                }
                Spacer(minLength: 0)
                HStack(spacing: 1) {
                    PanelIcon(label: "设置", symbol: "gearshape") { navigate(to: .settings) }
                        .keyboardShortcut(",", modifiers: .command)
                    PanelIcon(label: app.compact ? "展开完整面板" : "切换到精简面板",
                              symbol: app.compact ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left") {
                        withAnimation(reduced ? nil : .easeOut(duration: 0.22)) {
                            app.setCompact(!app.compact)
                        }
                    }.keyboardShortcut("k", modifiers: .command)
                        .help(app.compact ? "展开完整面板（⌘K）" : "切换到精简面板（⌘K）")
                    if canRefresh {
                        PanelIcon(label: "电量记录", symbol: "chart.xyaxis.line") { navigate(to: .history(nil)) }
                            .keyboardShortcut("y", modifiers: .command)
                        refreshButton
                    }
                }
            }.frame(height: 44).padding(.leading, 5)
        }

        private var dashboard: some View {
            VStack(spacing: 0) {
                header
                if !app.compact {
                    PanelProduct(model: app.selected?.model, mode: battery.noise, connected: connected) {
                        leave(app.showCurrent)
                    }.disabled(learning)
                        // Match the shrinking gap above the readings, so the
                        // case never passes through a gauge during a reversal.
                        .transition(reduced ? .identity : .scale(scale: 0, anchor: .top).combined(with: .opacity))
                }
                if connected {
                    batteryRow.padding(.top, app.compact ? 12 : 4).padding(.bottom, 14)
                    Divider().padding(.horizontal, 4)
                    VStack(spacing: app.compact ? 14 : 18) {
                        if battery.supportsNoise {
                            NoiseControls(mode: battery.noise, pending: battery.requested, busy: battery.noiseBusy,
                                          error: battery.noiseError,
                                          select: { mode in
                                              guard battery.controlsVisible else { return }
                                              battery.updateNoise(mode, manual: true)
                                          })
                                .disabled(learning || !ready)
                        }
                        OutputControls(audio: app.audio, checking: app.checkingOutput) { leave(app.openSound) }
                    }
                    .padding(.top, app.compact ? 12 : 16).padding(.horizontal, 4)
                } else {
                    pairing
                }
            }
        }

        @ViewBuilder private var batteryRow: some View {
            if let levels = app.levels {
                BatteryStrip(levels: levels, openHistory: canRefresh && !learning ? { part in
                    navigate(to: .history(part))
                } : nil)
            } else {
                HStack(spacing: 8) {
                    let card = app.cardBattery
                    if card.state == .reading { ProgressView().controlSize(.small) }
                    Text(card.statusText).font(.callout).foregroundStyle(Color.panelSecondary)
                    if card.state == .permission {
                        Button("允许访问…") { leave(app.openPrivacy) }
                    } else if card.state == .finished && canRefresh {
                        Button("重新读取", action: app.refreshPanel).disabled(battery.noiseBusy || learning)
                    }
                }.buttonStyle(PanelSecondaryStyle()).frame(height: 52)
            }
        }

        @ViewBuilder private var pairing: some View {
            VStack(spacing: 12) {
                if let levels = app.levels {
                    BatteryStrip(levels: levels)
                }
                if learning {
                    Text("请按连接卡片上的提示开合耳机盒。")
                    Button("取消识别") { leave(app.guide) }
                } else if app.state == .unauthorized {
                    Text("允许蓝牙访问后，即可识别耳机和读取电量。")
                    Button("允许蓝牙访问…") { leave(app.openPrivacy) }
                } else if !ready {
                    Text(app.state == .poweredOff ? "打开 Mac 的蓝牙后，再靠近耳机。" : "请在系统设置中检查蓝牙状态。")
                    Button("打开蓝牙设置") { leave(app.openBluetooth) }
                } else if app.needsChoice {
                    Text("有多副同名耳机，请按尾号选择。")
                    Button("选择耳机") { navigate(to: .settings) }
                } else if app.selected?.address == nil {
                    Text("打开充电盒，在蓝牙设置中配对耳机。")
                    Button("打开蓝牙设置") { leave(app.openBluetooth) }
                } else if app.attempt != nil {
                    ProgressView().controlSize(.small)
                    Text("请让耳机靠近这台 Mac。")
                } else {
                    Text("请打开充电盒，让耳机靠近这台 Mac。")
                    Button("连接到 Mac") { leave(app.connect) }
                }
            }
            .multilineTextAlignment(.center).buttonStyle(PanelActionStyle())
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 4).padding(.vertical, 10)
        }

        private var settings: some View {
            VStack(spacing: 10) {
                pageHeader("设置").overlay(alignment: .trailing) { ThemeMenu(theme: $theme) }
                if !app.classic.paired.isEmpty {
                    Picker("耳机", selection: Binding(get: { app.classic.pinned }, set: { app.classic.pin($0) })) {
                        Text("自动选择").tag(Headset?.none)
                        ForEach(app.classic.paired, id: \.self) { target in
                            let suffix = target.distinguishingSuffix(in: app.classic.paired)
                            Text(target.model.name + (suffix.map { " · " + $0 } ?? "")).tag(Optional(target))
                        }
                    }.disabled(!ready || !canSwitch).padding(.horizontal, 6)
                }
                VStack(spacing: 8) {
                    toggle("菜单栏显示电量", battery.watch.showPercentage, app.toggleBattery)
                    HStack {
                        Text("低电量提醒")
                        Spacer()
                        Picker("低电量提醒", selection: Binding(get: { battery.watch.threshold }, set: {
                            battery.configure(showPercentage: battery.watch.showPercentage, threshold: $0)
                        })) {
                            ForEach(AlertThreshold.allCases, id: \.rawValue) { option in
                                Text(option == .off ? "关闭" : "\(option.rawValue)%").tag(option)
                            }
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 198)
                    }
                }.padding(13).panelGroup()
                VStack(spacing: 8) {
                    toggle("开盖时提示", app.proximityEnabled, app.toggleProximity).disabled(learning)
                    toggle("在右上角显示", app.popup.upperRight, app.togglePosition).disabled(!canSwitch)
                    if login == .requiresApproval {
                        action("允许登录时启动…", "person.crop.circle", app.toggleLogin)
                    } else {
                        toggle("登录时启动", login == .enabled, app.toggleLogin)
                    }
                }.padding(13).panelGroup()
                VStack(spacing: 0) {
                    action("显示耳机状态", "headphones", app.showCurrent).disabled(learning)
                    action("预览连接动画", "play.circle", app.preview).disabled(!canSwitch)
                    action("预览低电量提醒", "battery.25", app.previewLow).disabled(!canSwitch)
                    action("预览电量记录", "chart.xyaxis.line", close: false) { navigate(to: .historyPreview) }
                    action(learning ? "取消识别" : "识别开盖信号…", "antenna.radiowaves.left.and.right", app.guide)
                        .disabled(!ready || app.attempt != nil || !app.radio.canLearn)
                    if app.radio.hasLearned {
                        action("忘记开盖信号", "trash", app.forget).disabled(learning)
                    }
                }.padding(6).panelGroup()
            }
        }

        private func leave(_ action: () -> Void) {
            app.panel?.performClose(nil)
            action()
        }

        private func action(_ title: String, _ icon: String, close: Bool = true, _ run: @escaping () -> Void) -> some View {
            Button { if close { leave(run) } else { run() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: icon).frame(width: 19).foregroundStyle(tint)
                    Text(title)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 7).frame(height: 30).contentShape(Rectangle())
            }.buttonStyle(ReadingStyle())
        }

        private func toggle(_ label: String, _ value: Bool, _ run: @escaping () -> Void) -> some View {
            HStack {
                Text(label)
                Spacer()
                Toggle(label, isOn: Binding(get: { value }, set: { new in
                    if new != value { run(); app.objectWillChange.send() }
                })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.frame(height: 21)
        }
    }
}

#if DEBUG
private extension View {
    func panelPreviewBackdrop() -> some View {
        padding(30)
            .background(LinearGradient(colors: [Color(red: 0.84, green: 0.91, blue: 0.93),
                                                 Color(red: 0.55, green: 0.69, blue: 0.74)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

extension AppDelegate {
    /// Offline fixtures use an unregistered address and no service/client.
    private func samplePanel(_ scene: String, includePairing: Bool = true) {
        compact = scene.hasPrefix("compact-")
        let name = compact ? String(scene.dropFirst("compact-".count)) : scene
        let other = name == "other"
        let model = other ? BudsModel.identify("Xiaomi Buds 5 Pro Wi-Fi")! : .redmi8Pro
        let address = "02-01-02-03-04-05"
        let target = Headset(model, address: address)
        let linked = !["idle", "unpaired", "permission", "disabled", "nearby", "choose"].contains(name)
        let audioOnly = name == "audio-only" || name == "audio-permission"
        state = ["permission", "audio-permission"].contains(name) ? .unauthorized :
            (name == "disabled" ? .poweredOff : .poweredOn)
        selected = ["unpaired", "permission", "disabled"].contains(name) ? nil : target
        var paired: [Headset] = includePairing && selected != nil && !audioOnly ? [target] : []
        if name == "choose" { paired.append(Headset(model, address: "02-01-02-03-04-06")) }
        if name == "choose" || audioOnly { selected = Headset(model) }
        classic.simulatePaired(paired)
        radio.update(selected: selected, paired: paired, connected: linked)
        _ = presence.setConnected(linked, at: uptime)
        if name == "settings" { page = .settings }
        else if name == "history-preview" { page = .historyPreview }
        else if name == "history-focus" { page = .history(.box) }
        else if name == "history-recent" { page = .history(.left, period: .halfHour) }
        else if name == "history-gap" { page = .history(nil, period: .hour) }
        else { page = name.hasPrefix("history") ? .history(nil) : .dashboard }
        prompts.setPause(until: name == "snoozed" ? Date(timeIntervalSinceNow: 3600) : nil)
        var levels = Levels([86, 92, 74])
        if name == "history-empty" { levels = nil }
        if name == "low" { levels = Levels([9, 18, 128 + 57]) }
        if name == "charging" { levels = Levels([128 + 90, 128 + 100, 55]) }
        if name == "case" { levels = Levels([255, 255, 68]) }
        if name == "single" { levels = Levels([100, 255, 255]) }
        if other {
            let report = """
                {"SPBluetoothDataType":[{"device_connected":[{"\(model.name)":{
                "device_address":"\(address)","device_batteryLevelMain":"64%"}}]}]}
                """
            levels = Levels(systemReport: Data(report.utf8), address: address)
        }
        let mode: NoiseMode?
        if !linked || other || audioOnly { mode = nil }
        else if ["off", "error"].contains(name) { mode = .off }
        else if ["transparent", "low"].contains(name) { mode = .transparency }
        else { mode = .cancellation }
        lastSeen = name == "nearby" ? uptime : nil
        broadcast = name == "nearby" ? levels.map { ($0, uptime) } : nil
        battery.simulateMode(mode, levels: linked && !audioOnly ? levels : nil,
                             error: name == "error" ? "模式未变，请戴好两只耳机再试" : nil, alert: .twenty)
        if ["history", "history-mixed", "history-focus"].contains(name) {
            battery.simulateHistory(mixed: name != "history")
        }
        if ["history-dense", "history-recent", "history-gap"].contains(name) {
            battery.simulateLongHistory(gap: name == "history-gap")
        }
        let device = HeadphoneOutput(id: 12, uid: address + ":output", model: model)
        if name == "speaker" {
            audio.simulate(OutputState(device: device, currentID: 20, currentName: "MacBook Pro 扬声器", canSwitch: true))
        } else if audioOnly {
            audio.simulate(OutputState(currentID: device.id, currentName: model.name))
        } else if name == "unavailable" {
            audio.simulate(OutputState())
        } else {
            let volume: Float = ["charging", "muted-presets"].contains(name) ? 1 : (name == "single" ? 0 : 0.42)
            let presets: [Float]
            switch name {
            case "off": presets = compact ? [0.20, 0.55] : [1]
            case "low": presets = [0.35]
            case "presets": presets = [0.18, 0.42, 0.65]
            case "muted-presets": presets = [0, 0.55, 1]
            default: presets = []
            }
            audio.simulate(OutputState(device: device, currentID: device.id, volume: volume,
                                       muted: name == "off" || name == "muted-presets"), presets: presets)
        }
    }

    private func renderThemes(at folder: URL) throws {
        let volume = Grid(horizontalSpacing: 14, verticalSpacing: 12) {
            ForEach(PanelTheme.allCases, id: \.self) { theme in
                GridRow {
                    Text(theme.title).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.palette(.light).accent)
                    ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                        let palette = theme.palette(scheme)
                        OutputControls(audio: self.audio, checking: false, openSound: {})
                            .padding(.horizontal, 14).padding(.vertical, 13).frame(width: 324)
                            .panelGroup().background(palette.base, in: RoundedRectangle(cornerRadius: 16))
                            .environment(\.panelPalette, palette).environment(\.colorScheme, scheme)
                    }
                }
            }
        }.padding(20).background(Color(white: 0.94))
        try withPanelPreview(volume, dark: false) { view in
            try savePanelFrame(view, to: folder.appendingPathComponent("volume.png"))
        }

        let themes = PanelTheme.allCases.filter { $0 != .glacier }
        for scheme in [ColorScheme.light, .dark] {
            let columns = [GridItem(.fixed(356), spacing: 28), GridItem(.fixed(356))]
            let sheet = LazyVGrid(columns: columns, spacing: 22) {
                ForEach(themes, id: \.self) { theme in
                    VStack(spacing: 10) {
                        Text(theme.title).font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.palette(scheme).accent)
                        Controls(app: self, theme: .constant(theme)).previewSurface(scheme)
                    }
                }
            }
            .frame(width: 740).padding(26)
            .background(scheme == .dark ? Color(white: 0.06) : Color(white: 0.92))
            try withPanelPreview(sheet, dark: scheme == .dark) { view in
                let name = scheme == .dark ? "themes-dark.png" : "themes.png"
                try savePanelFrame(view, to: folder.appendingPathComponent(name))
            }
        }
    }

    func renderPanels(at folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let darkPanel = AppDelegate()
        for compact in [false, true] {
            samplePanel(compact ? "compact-presets" : "connected")
            darkPanel.samplePanel(compact ? "compact-off" : "low")
            let pair = HStack(spacing: 26) {
                Controls(app: self).previewSurface(.light)
                Controls(app: darkPanel, theme: .constant(compact ? .violet : .glacier)).previewSurface(.dark)
            }
            .panelPreviewBackdrop()
            try withPanelPreview(pair, dark: false) { view in
                try savePanelFrame(view, to: folder.appendingPathComponent(compact ? "compact.png" : "overview.png"))
            }
        }
        samplePanel("presets")
        try renderThemes(at: folder)
        for name in ["connected", "compact-presets", "muted-presets", "compact-low", "compact-other", "compact-idle",
                     "compact-off", "compact-nearby", "compact-audio-permission", "compact-choose",
                     "history", "history-mixed", "history-focus", "history-dense", "history-recent",
                     "history-gap", "history-one", "history-empty", "history-preview", "snoozed",
                     "transparent", "off", "speaker", "unavailable", "low", "charging",
                     "case", "single", "other", "error", "settings", "idle", "nearby", "unpaired", "permission",
                     "disabled", "choose", "audio-only", "audio-permission"] {
            samplePanel(name)
            for dark in [false, true] {
                try autoreleasepool {
                    try withPanelPreview(Controls(app: self), dark: dark) { view in
                        try savePanelFrame(view, to: folder.appendingPathComponent(name + (dark ? "-dark" : "") + ".png"))
                    }
                }
            }
        }
    }

    private func sendKey(_ key: String, _ code: UInt16, to window: NSWindow,
                         modifiers: NSEvent.ModifierFlags = .command) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                    timestamp: uptime, windowNumber: window.windowNumber,
                                    context: nil, characters: key, charactersIgnoringModifiers: key,
                                    isARepeat: false, keyCode: code)!
        return window.performKeyEquivalent(with: event)
    }

    private func checkStatusMenu() {
        for name in ["idle", "nearby", "audio-only", "audio-permission", "choose"] {
            samplePanel(name)
            let menu = statusMenu()
            precondition(menu.item(withTitle: "电量记录") == nil && !battery.controlsVisible)
            precondition(menu.items.allSatisfy { !$0.title.contains("%") })
        }
        samplePanel("connected", includePairing: false)
        battery.simulateHistory()
        let menu = statusMenu()
        let count = battery.watch.history.samples.count
        precondition(count > 1 && panel == nil && !battery.reading && !battery.noiseBusy)
        precondition(menu.items[1].title == battery.levels?.summary)
        func choose(_ title: String, in menu: StatusMenu, submenu: Bool = false) -> StatusMenu.Command {
            let list = submenu ? menu.items.compactMap(\.submenu).first! : menu
            let index = list.indexOfItem(withTitle: title)
            precondition(index >= 0 && list.items[index].isEnabled)
            list.performActionForItem(at: index)
            return menu.selection!
        }
        perform(choose("30 分钟", in: menu, submenu: true))
        precondition(prompts.paused && panel == nil)
        perform(choose("立即恢复提示", in: statusMenu()))
        precondition(!prompts.paused && battery.watch.history.samples.count == count)
        for enabled in [true, false] {
            perform(choose("精简面板", in: statusMenu()))
            precondition(compact == enabled && panel == nil && !battery.controlsVisible)
            precondition(AppDelegate(preferences: preferences).compact == enabled)
        }
        let history = choose("电量记录", in: statusMenu())
        let original = selected
        selected = Headset(.redmi8Pro, address: "02-01-02-03-04-06")
        perform(history)
        precondition(panel == nil)
        selected = original
        for (command, expected) in [(history, Page.history(nil)), (choose("设置…", in: statusMenu()), .settings)] {
            perform(command)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            guard let panel, panel.isShown, let window = panel.contentViewController?.view.window,
                  page == expected, !battery.controlsVisible, !battery.reading, !battery.noiseBusy,
                  battery.watch.history.samples.count == count, sendKey("[", 33, to: window) else {
                print("快捷菜单未直接进入目标页面，或启动了额外查询")
                exit(10)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
            precondition(page == .dashboard && battery.controlsVisible)
            panel.close()
            waitForClose(panel)
        }
        print("快捷菜单可暂停、恢复和直达记录与设置，切换耳机后旧入口失效")
    }

    private func waitForClose(_ closing: NSPopover) {
        let timeout = Date(timeIntervalSinceNow: 2)
        while panel != nil && Date() < timeout {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        precondition(!closing.isShown && panel == nil && !battery.controlsVisible)
        precondition(closing === recentDashboard || closing.contentViewController == nil)
    }

    func checkPanelToggle() {
        makeStatusItem()
        defer { NSStatusBar.system.removeStatusItem(status) }
        samplePanel("connected", includePairing: false)
        setIcon()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        weak var cached: NSPopover?
        weak var controller: NSViewController?
        autoreleasepool {
            PanelToggleCheck().run(button: status.button!, toggle: togglePanel,
                                   isOpen: { self.panel?.isShown == true })
            precondition(panel == nil && !battery.controlsVisible && dashboardRefresh == nil)
            cached = recentDashboard
            controller = cached?.contentViewController
            precondition(controller != nil)
            // Close again before the queued device refresh can start.
            togglePanel()
            precondition(panel === cached && dashboardRefresh != nil && !battery.controlsVisible)
            guard let window = controller?.view.window, window.firstResponder === window else { exit(15) }
            togglePanel()
            precondition(panel == nil && recentDashboard === cached && dashboardRefresh == nil)
            // A secondary click closes the popover before changing its mode.
            // The cached controller must be ready at the new size on reopen.
            togglePanel()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            guard let content = controller?.view else { exit(16) }
            let full = content.bounds.size
            togglePanel()
            perform(.compact(true))
            togglePanel()
            let opened = content.bounds.size
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            guard panel === cached, compact, opened == content.bounds.size, opened.width == full.width,
                  content.bounds.height < full.height - 120,
                  content.bounds.height >= content.fittingSize.height - 1 else {
                print("重开缓存首页时精简面板尺寸异常", full, opened, content.bounds.size)
                exit(16)
            }
            togglePanel()
            perform(.compact(false))
            print("关闭后从快捷菜单切换布局，重开时精简面板尺寸正确")
        }
        let deadline = Date(timeIntervalSinceNow: 5)
        while (cached != nil || controller != nil), Date() < deadline {
            autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        }
        guard cached == nil, controller == nil, dashboardExpiry == nil, !battery.controlsVisible else {
            print("首页或视图控制器未释放，或关闭后仍在监听")
            exit(13)
        }
        togglePanel()
        showPage(.settings)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        precondition(!battery.controlsVisible && dashboardRefresh == nil)
        panel?.close()
        precondition(panel == nil && recentDashboard == nil)
        togglePanel()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        precondition(page == .dashboard && battery.controlsVisible)
        panel?.close()
        precondition(recentDashboard != nil)
        // The offline connection has no selected headset, unlike the fixture.
        connectionChanged("模拟断开")
        precondition(!presence.connected && recentDashboard == nil && dashboardExpiry == nil)
        togglePanel()
        panel?.close()
        precondition(recentDashboard != nil)
        activityChanged(Notification(name: NSWorkspace.willSleepNotification))
        precondition(recentDashboard == nil && dashboardExpiry == nil && !battery.controlsVisible)
        print("首页复用、快速关闭、切页、超时释放、断开连接和休眠清理通过检查")
    }

    /// A real popover takes keyboard focus differently from the offscreen renderer.
    func checkPanelFocus() {
        makeStatusItem()
        status.button?.image = MenuSymbol.offline
        defer { NSStatusBar.system.removeStatusItem(status) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        for example in ["idle", "connected"] {
            samplePanel(example, includePairing: false)
            togglePanel()
            guard let panel, let window = panel.contentViewController?.view.window else { exit(2) }
            precondition(window.firstResponder === window)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            precondition(panel.isShown && window.firstResponder === window && page == .dashboard)
            func shortcut(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
                let handled = sendKey(key, code, to: window, modifiers: modifiers)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
                return handled
            }
            if NSApp.isFullKeyboardAccessEnabled {
                window.selectNextKeyView(nil)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let key = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: uptime, windowNumber: window.windowNumber,
                                               context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                               isARepeat: false, keyCode: 49)!
                    window.sendEvent(key)
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
                guard page == .settings else {
                    print("空格键没有进入设置页。请检查会话是否已解锁，面板是否可获得焦点。")
                    exit(3)
                }
                guard let view = panel.contentViewController?.view else { exit(4) }
                precondition(view.bounds.height >= view.fittingSize.height - 1)
                print(example, "首个 Tab 选中设置，空格键进入设置页，内容完整")
            }
            if page == .settings {
                guard shortcut("[", 33), page == .dashboard else { print("快捷键未返回面板"); exit(5) }
            }
            // The hosting controller handles subsequent size changes.
            // Measure the displayed view, not the initial popover size.
            guard let content = panel.contentViewController?.view else { exit(16) }
            let initial = content.bounds.size
            let controls = battery.controlsVisible
            let count = battery.watch.history.samples.count
            guard shortcut("k", 40), compact, content.bounds.width == initial.width,
                  content.bounds.height < initial.height - 120,
                  content.bounds.height >= content.fittingSize.height - 1,
                  controls == battery.controlsVisible, count == battery.watch.history.samples.count else {
                print("精简布局尺寸或监听状态不正确", initial, content.bounds.size, content.fittingSize)
                exit(16)
            }
            print(example, "完整与精简面板尺寸", initial, content.bounds.size)
            let collapsed = content.bounds.size
            guard sendKey("k", 40, to: window) else { exit(16) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
            guard shortcut("k", 40), compact, content.bounds.size == collapsed,
                  controls == battery.controlsVisible, count == battery.watch.history.samples.count else {
                print("展开途中收起后未恢复精简布局", collapsed, content.bounds.size)
                exit(16)
            }
            guard shortcut(",", 43), page == .settings, !battery.controlsVisible,
                  shortcut("[", 33), page == .dashboard, compact,
                  shortcut("k", 40), !compact, content.bounds.size == initial else {
                print("切页未保留精简布局或展开后未恢复原尺寸", initial, content.bounds.size)
                exit(16)
            }
            if example == "connected" {
                guard shortcut("r", 15) else { print("刷新快捷键未生效"); exit(6) }
                battery.simulateHistory()
                guard battery.controlsVisible, shortcut("y", 16), page == .history(nil), !battery.controlsVisible,
                      shortcut("\u{F702}", 123, [.command, .function, .numericPad]),
                      shortcut("\u{F703}", 124, [.function, .numericPad]),
                      shortcut("\u{F703}", 124, [.command, .function, .numericPad]),
                      shortcut("1", 18), shortcut("\u{F700}", 126, [.function, .numericPad]),
                      shortcut("d", 2), shortcut("\u{F701}", 125, [.function, .numericPad]),
                      shortcut("0", 29), shortcut("d", 2),
                      let view = panel.contentViewController?.view,
                      view.bounds.height >= view.fittingSize.height - 1,
                      shortcut("r", 15), shortcut("[", 33), page == .dashboard, battery.controlsVisible else {
                    print("电量记录导航、布局或刷新检查失败")
                    exit(9)
                }
            }
            guard shortcut(",", 43), page == .settings, !battery.controlsVisible else {
                print("设置快捷键或首页控制释放检查失败")
                exit(7)
            }
            print(example, "面板快捷键通过检查")
            panel.close()
            waitForClose(panel)
        }
        checkStatusMenu()
        samplePanel("choose")
        precondition(needsChoice && classic.paired.count == 2)
        popup.model.mode = .choose
        primaryAction()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        guard let panel, panel.isShown, page == .settings, let view = panel.contentViewController?.view,
              view.bounds.height >= view.fittingSize.height - 1 else {
            print("同名耳机未能直接进入完整的选择页")
            exit(8)
        }
        var notified = false
        let observation = objectWillChange.sink { notified = true }
        batteryChanged(nil)
        observation.cancel()
        precondition(notified && !presence.connected)
        panel.close()
        print("同名耳机可从连接卡片直接进入选择页，未连接时也会刷新电量设置")
        print("首次打开和重开时均未自动聚焦按钮")
    }

    /// Drag inside the offscreen chart from 10:15 to 11:15. Events go only
    /// to the preview window and never move the user's pointer.
    private func previewDrag(_ step: Int, in view: NSView) {
        guard let window = view.window else { return }
        let kind: NSEvent.EventType = step == 0 ? .leftMouseDown : (step == 16 ? .leftMouseUp : .leftMouseDragged)
        let x = 72 + 247 * (1.0 / 6 + Double(step) / 24)
        let point = NSPoint(x: x, y: view.isFlipped ? 271 : view.bounds.height - 271)
        if let event = NSEvent.mouseEvent(with: kind, location: view.convert(point, to: nil),
                                          modifierFlags: [], timestamp: uptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: step, clickCount: 1, pressure: 1) {
            window.sendEvent(event)
        }
    }

    /// Render the actual SwiftUI controls without starting discovery or opening a radio channel.
    func renderControls(at folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try renderLayoutChanges(at: folder)
        samplePanel("connected")
        battery.onNoiseChange = { [weak self] in self?.objectWillChange.send() }
        battery.simulateMode(.off)
        try withPanelPreview(Controls(app: self), dark: false) { view in
            for i in 0..<290 {
                if i == 10 { battery.simulateMode(.transparency) }
                if i == 42 { battery.simulateMode(.cancellation) }
                if i == 76 { battery.simulateMode(.off) }
                if i == 100 || i == 139 || i == 249 || i == 268 {
                    withAnimation(Page.animation) {
                        page = i == 139 ? .historyPreview : (i == 268 ? .dashboard : .settings)
                    }
                }
                if let window = view.window {
                    if (150..<160).contains(i) {
                        _ = sendKey("\u{F702}", 123, to: window, modifiers: [.function, .numericPad])
                    }
                    if i == 162 { _ = sendKey("d", 2, to: window) }
                    if i == 179 { _ = sendKey("3", 20, to: window) }
                    if i == 190 { _ = sendKey("\u{F701}", 125, to: window, modifiers: [.function, .numericPad]) }
                    if i == 200 { _ = sendKey("\u{F700}", 126, to: window, modifiers: [.function, .numericPad]) }
                    if i == 210 { _ = sendKey("0", 29, to: window) }
                    if (219...235).contains(i) { previewDrag(i - 219, in: view) }
                }
                let next = Date(timeIntervalSinceNow: 1.0 / 25)
                try autoreleasepool {
                    try savePanelFrame(view, to: folder.appendingPathComponent(String(format: "control%03d.png", i)))
                }
                RunLoop.main.run(until: next)
            }
        }
    }

    private func renderLayoutChanges(at folder: URL) throws {
        samplePanel("presets")
        let view = Controls(app: self).fixedSize(horizontal: false, vertical: true)
            .previewSurface(.light)
            .frame(height: 511, alignment: .top).panelPreviewBackdrop()
        try withPanelPreview(view, dark: false) { host in
            for i in 0..<50 {
                if [4, 26, 37, 40].contains(i), let window = host.window {
                    _ = sendKey("k", 40, to: window)
                }
                if i == 15 {
                    var next = audio.state
                    next.volume = 0.65
                    withAnimation(.easeOut(duration: 0.18)) {
                        audio.simulate(next, presets: audio.presets.values)
                    }
                }
                let next = Date(timeIntervalSinceNow: 1.0 / 30)
                try autoreleasepool {
                    try savePanelFrame(host, to: folder.appendingPathComponent(String(format: "layout%03d.png", i)))
                }
                RunLoop.main.run(until: next)
            }
        }
    }
}
#endif
