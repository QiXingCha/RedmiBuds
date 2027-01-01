import SwiftUI
import BudsCore

/// The popover keeps the system material. A light wash of glacier blue behind
/// the product fades out before the controls, in either system appearance.
struct PanelBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let dark = scheme == .dark
        let base = dark ? Color(red: 0.105, green: 0.12, blue: 0.14)
                        : Color(red: 0.945, green: 0.96, blue: 0.97)
        ZStack {
            base.opacity(solid ? 1 : 0.85)
            RadialGradient(colors: [Color(red: 0.30, green: 0.76, blue: 0.87).opacity(dark ? 0.23 : 0.24), .clear],
                           center: UnitPoint(x: 0.52, y: 0.20), startRadius: 12, endRadius: 232)
            LinearGradient(colors: [.white.opacity(dark ? 0.02 : 0.42), .clear],
                           startPoint: .topLeading, endPoint: .center)
        }.allowsHitTesting(false)
    }
}

extension Color {
    static let panelAccent = Color(red: 0.015, green: 0.45, blue: 0.52)
    static let panelMint = Color(red: 0.32, green: 0.85, blue: 0.88)
    static let panelSecondary = Color.primary.opacity(0.69)
}

struct PanelActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(scheme == .dark ? Color.black : .white)
            .padding(.horizontal, 18).frame(minWidth: 168, minHeight: 35)
            .background(scheme == .dark ? Color.panelMint : .panelAccent, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : (enabled ? 1 : 0.5))
    }
}

private struct PanelGroup: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background(shape.fill(.white.opacity(scheme == .dark ? 0.075 : 0.86)))
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.42 : 0.055),
                                        lineWidth: 1).allowsHitTesting(false))
    }
}

extension View {
    func panelGroup() -> some View { modifier(PanelGroup()) }
}

struct PanelIcon: View {
    let label: String
    let symbol: String
    var busy = false
    var action: () -> Void
    @State private var hover = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: action) {
            Group {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                }
            }
            .frame(width: 31, height: 31)
            .background(.white.opacity((scheme == .dark ? 0.095 : 0.60) + (hover ? 0.25 : 0)), in: Circle())
            .overlay(Circle().strokeBorder(.primary.opacity(0.07)))
            .contentShape(Circle())
        }.buttonStyle(.plain)
            .scaleEffect(hover && !reduced ? 1.055 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.14), value: hover)
            .onHover { hover = $0 }
            .help(label).accessibilityLabel(label)
    }
}

struct PanelProduct: View {
    let model: BudsModel?
    let mode: NoiseMode?
    let connected: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var appeared = false
    @State private var hover = false

    var body: some View {
        let side: CGFloat = connected ? 150 : 178
        let height: CGFloat = connected ? 128 : 145
        ZStack {
            if model == .redmi8Pro {
                SoundField(mode: mode, appeared: appeared)
            }
            Button(action: action) {
                Group {
                    if model == .redmi8Pro || model == nil {
                        Image(nsImage: Artwork.product).resizable().interpolation(.high).scaledToFit()
                            .shadow(color: .black.opacity(scheme == .dark ? 0.27 : 0.13), radius: 7, y: 6)
                    } else {
                        BudsEmblem(connected: connected).padding(12)
                    }
                }.frame(width: side, height: side)
                    // The render has transparent margins. Do not let those
                    // extend the focus rect into the toolbar or battery row.
                    .frame(width: height - 6, height: height - 6)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).accessibilityLabel("显示耳机状态").help("展开连接卡片")
            .onHover { hover = $0 }
            .scaleEffect(hover && !reduced ? 1.045 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.18), value: hover)
            .offset(y: appeared || reduced ? 0 : 7)
            .animation(reduced ? nil : .spring(response: 0.44, dampingFraction: 0.78), value: appeared)
        }
        .frame(maxWidth: .infinity).frame(height: height)
        .onAppear { appeared = true }
    }
}

struct ReadingStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(hover ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 11))
            .onHover { hover = $0 }
            .scaleEffect(configuration.isPressed && !reduced ? 0.96 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: hover)
    }
}

struct BatteryStrip: View {
    let levels: Levels
    var openHistory: ((BatteryHistory.Part) -> Void)?
    @State private var appeared = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 0) {
            if levels.combined != nil {
                gauge(.combined, "headphones")
                if levels.caseLevel != nil {
                    separator
                    gauge(.box, "airpods.chargingcase")
                }
            } else {
                gauge(.left, "airpodpro.left")
                separator
                gauge(.right, "airpodpro.right")
                separator
                gauge(.box, "airpods.chargingcase")
            }
        }.frame(height: 52)
        .onAppear { appeared = true }
    }

    private var separator: some View {
        Rectangle().fill(.primary.opacity(0.10)).frame(width: 1, height: 28)
    }

    private func tint(_ cell: Cell?) -> Color {
        guard let cell else { return .secondary }
        if cell.charging { return scheme == .dark ? .green : Color(red: 0.04, green: 0.63, blue: 0.32) }
        if cell.percent <= 10 { return .red }
        if cell.percent <= 20 { return .orange }
        return scheme == .dark ? .panelMint : Color(red: 0.015, green: 0.57, blue: 0.62)
    }

    @ViewBuilder private func gauge(_ part: BatteryHistory.Part, _ symbol: String) -> some View {
        let title = part.rawValue
        let cell = part.cell(in: levels)
        let value = cell.map { "\($0.percent)%" } ?? "—"
        let charging = cell?.charging == true
        let description = title + (cell == nil ? "暂无电量数据" : "电量 " + value + (charging ? "，正在充电" : ""))
        let fill = CGFloat(cell?.percent ?? 0) / 100
        let content = HStack(spacing: 8) {
            ZStack {
                Circle().stroke(.primary.opacity(0.10), lineWidth: 3)
                Circle().trim(from: 0, to: appeared || reduced ? fill : 0)
                    .stroke(tint(cell), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduced ? nil : .easeInOut(duration: 0.28), value: cell)
                    .animation(reduced ? nil : .easeOut(duration: 0.36), value: appeared)
                Image(systemName: charging ? "bolt.fill" : symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(charging ? tint(cell) : Color.primary.opacity(cell == nil ? 0.35 : 0.78))
            }.frame(width: 29, height: 29)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.panelSecondary)
                Text(value).font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.88)
                    .foregroundStyle(cell == nil ? Color.secondary : .primary)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduced ? nil : .easeOut(duration: 0.22), value: value)
            }.frame(width: 49, alignment: .leading)
        }.frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore).accessibilityLabel(description)
        if let openHistory {
            Button { openHistory(part) } label: {
                content.frame(height: 48).contentShape(Rectangle())
            }
            .buttonStyle(ReadingStyle())
            .help("查看" + title + "电量记录").accessibilityHint("查看电量记录")
        } else {
            content.help(description)
        }
    }
}

struct OutputControls: View {
    @ObservedObject var audio: HeadphoneAudio
    @Environment(\.accessibilityReduceMotion) private var reduced
    let openSound: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var tint: Color { scheme == .dark ? .panelMint : .panelAccent }

    var body: some View {
        let state = audio.state
        VStack(alignment: .leading, spacing: 6) {
            if state.isCurrent, let volume = state.volume {
                HStack(spacing: 6) {
                    Button(action: openSound) {
                        HStack(spacing: 5) {
                            Text("耳机音量").fontWeight(.semibold)
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.panelSecondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("打开系统声音设置")
                        .accessibilityLabel("耳机音量，打开系统声音设置")
                    if let error = audio.error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    } else if state.muted == true {
                        Text("已静音").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    bookmark(state, volume: volume).fixedSize()
                    Text(percent(volume))
                        .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                        .frame(width: 45, alignment: .trailing)
                }.frame(height: 22)
                HStack(spacing: 9) {
                    if let muted = state.muted {
                        Button { audio.apply(.mute(!muted), from: state) } label: {
                            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.1.fill")
                                .foregroundStyle(muted ? tint : Color.primary)
                                .frame(width: 23, height: 24).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .help(muted ? "取消静音" : "静音").accessibilityLabel(muted ? "取消静音" : "静音")
                    } else {
                        Image(systemName: "speaker.fill").frame(width: 23)
                    }
                    VolumeSlider(value: volume, tint: state.muted == true ? .secondary : tint) {
                        audio.apply(.volume($0), from: state)
                    }.id(state.device?.uid).frame(height: 24)
                    Image(systemName: "speaker.wave.3.fill").frame(width: 23).accessibilityHidden(true)
                }
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("声音输出").fontWeight(.semibold)
                        Text(audio.error ?? state.currentName ?? (state.isCurrent ? "使用系统调节音量" : "暂未识别耳机输出"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer(minLength: 0)
                    if state.allows(.useHeadphones) {
                        Button(audio.switching ? "正在切换…" : "切到耳机") {
                            audio.apply(.useHeadphones, from: state)
                        }
                        .disabled(audio.switching)
                        .help("将 Mac 的默认声音输出切换到这副耳机")
                    } else {
                        Button("声音设置…", action: openSound)
                    }
                }
            }
        }.frame(height: 52)
    }

    private func percent(_ value: Float) -> String { "\(Int((value * 100).rounded()))%" }

    private func bookmark(_ state: OutputState, volume: Float) -> some View {
        HStack(spacing: 0) {
            if let saved = audio.favoriteVolume {
                let label = "恢复常用音量 " + percent(saved)
                Button { audio.restoreVolume(from: state) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark.fill")
                        Text(percent(saved)).monospacedDigit()
                    }
                    .padding(.leading, 8).padding(.trailing, 6).frame(height: 22)
                    .contentShape(Rectangle())
                }.help(label).accessibilityLabel(label)
                Rectangle().fill(tint.opacity(0.28)).frame(width: 1, height: 12)
                Menu {
                    Button("将常用音量更新为 " + percent(volume)) { audio.rememberVolume(from: state) }
                    Divider()
                    Button("清除常用音量") { audio.forgetVolume() }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("管理常用音量").accessibilityLabel("管理常用音量")
            } else {
                Button { audio.rememberVolume(from: state) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark")
                        Text("记住音量")
                    }.padding(.horizontal, 8).frame(height: 22).contentShape(Capsule())
                }.help("将 " + percent(volume) + " 设为常用音量")
            }
        }
        .font(.system(size: 11.5, weight: .medium)).buttonStyle(.plain)
        .lineLimit(1)
        .foregroundStyle(tint).tint(tint)
        .background(tint.opacity(0.09), in: Capsule())
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: audio.favoriteVolume)
    }
}

/// Draw a legible track even in an inactive menu bar popover. NSSlider still
/// owns pointer tracking, keyboard navigation, focus and accessibility.
private struct VolumeSlider: NSViewRepresentable {
    let value: Float
    let tint: Color
    let change: (Float) -> Void

    final class Control: NSSlider {
        var change: ((Float) -> Void)?
        @objc func moved() { change?(floatValue / 100) }
    }

    private final class Track: NSSliderCell {
        override func drawBar(inside rect: NSRect, flipped: Bool) {
            let bounds = NSRect(x: rect.minX, y: rect.midY - 2.5, width: rect.width, height: 5)
            let track = NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5)
            NSColor.labelColor.withAlphaComponent(0.13).setFill()
            track.fill()
            let end = knobRect(flipped: flipped).midX
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            ((controlView as? NSSlider)?.trackFillColor ?? .controlAccentColor).setFill()
            NSRect(x: bounds.minX, y: bounds.minY, width: max(0, end - bounds.minX), height: bounds.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    func makeNSView(context: Context) -> Control {
        let slider = Control(frame: .zero)
        slider.cell = Track()
        slider.minValue = 0
        slider.maxValue = 100
        slider.isVertical = false
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(Control.moved)
        slider.setAccessibilityLabel("耳机音量")
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: Control, context: Context) {
        slider.change = change
        let color = NSColor(tint)
        if slider.trackFillColor != color { slider.trackFillColor = color }
        let level = value * 100
        if slider.floatValue != level { slider.floatValue = level }
        let label = "\(Int(level.rounded()))%"
        if slider.accessibilityValueDescription() != label { slider.setAccessibilityValueDescription(label) }
    }
}

struct PromptMenu: View {
    let deadline: Date?
    let change: (Date?) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Menu {
            if deadline != nil {
                Button("立即恢复提示") { change(nil) }
                Divider()
            }
            Section("暂停开盖和连接提示") {
                ForEach([30, 60, 120], id: \.self) { minutes in
                    Button(minutes < 60 ? "30 分钟" : "\(minutes / 60) 小时") {
                        change(Date(timeIntervalSinceNow: Double(minutes * 60)))
                    }
                }
            }
            Divider()
            Text("低电量提醒不受影响")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: deadline == nil ? "bell" : "bell.slash.fill")
                if let deadline {
                    Text("暂停至 " + deadline.formatted(.dateTime.hour().minute())).monospacedDigit()
                } else {
                    Text("暂停提示")
                }
            }
        }
        .tint(deadline == nil ? Color.panelSecondary : (scheme == .dark ? .panelMint : .panelAccent))
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("暂停开盖和连接提示，保留低电量提醒")
    }
}
