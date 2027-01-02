import SwiftUI
import BudsCore

/// Keep the icy reflection behind the silver case, clear of the controls.
struct PanelBackground: View {
    let dashboard: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let dark = scheme == .dark
        ZStack(alignment: .top) {
            if dashboard && !dark {
                Color.white
            } else {
                palette.base.opacity(solid ? 1 : 0.96)
            }
            if dashboard {
                // Anchor the light to the product even when controls appear or disappear.
                LinearGradient(colors: [palette.base, palette.base.opacity(0.8), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 280)
                RadialGradient(colors: [palette.glow.opacity(dark ? 0.30 : 0.48), .clear],
                               center: .center, startRadius: 8, endRadius: 142)
                    .frame(height: 270)
            }
        }.allowsHitTesting(false)
    }
}

extension ColorScheme {
    var panelWarning: Color {
        self == .dark ? Color(red: 1, green: 0.71, blue: 0.39)
                      : Color(red: 0.65, green: 0.28, blue: 0.02)
    }

    var panelGreen: Color {
        self == .dark ? Color(red: 0.29, green: 0.86, blue: 0.65)
                      : Color(red: 0, green: 0.53, blue: 0.38)
    }
}

extension Color {
    static let panelSecondary = Color.primary.opacity(0.74)
}

struct PanelActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelPalette) private var palette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(scheme == .dark ? Color.black : .white)
            .padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 40)
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : (enabled ? 1 : 0.5))
    }
}

struct PanelSecondaryStyle: ButtonStyle {
    @Environment(\.panelPalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 9).frame(height: 26).fixedSize()
            .background(palette.accent.opacity(configuration.isPressed ? 0.20 : (hover ? 0.13 : 0.08)),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .onHover { hover = $0 }
    }
}

private struct PanelGroup: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .background(shape.fill(.white.opacity(scheme == .dark ? 0.055 : 1)))
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.42 : 0.065),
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
            .frame(width: 32, height: 32)
            .foregroundStyle(Color.primary.opacity(hover ? 1 : 0.8))
            .background(.primary.opacity(hover ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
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
    @State private var hover = false

    var body: some View {
        let side: CGFloat = connected ? 158 : 178
        let height: CGFloat = connected ? 150 : 170
        ZStack {
            if model == .redmi8Pro {
                SoundField(mode: mode)
            }
            Button(action: action) {
                Group {
                    if model == .redmi8Pro || model == nil {
                        Image(nsImage: Artwork.product).resizable().interpolation(.high).scaledToFit()
                            .shadow(color: .black.opacity(scheme == .dark ? 0.26 : 0.10), radius: 6, y: 5)
                    } else {
                        BudsEmblem(connected: connected).padding(12)
                    }
                }.frame(width: side, height: side)
                    // The render has transparent margins. Do not let those
                    // extend the focus rect into the toolbar or battery row.
                    .frame(width: height - 14, height: height - 14)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).accessibilityLabel("显示耳机状态").help("展开连接卡片")
            .onHover { hover = $0 }
            .scaleEffect(hover && !reduced ? 1.045 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.18), value: hover)
        }
        .frame(maxWidth: .infinity).frame(height: height)
    }
}

struct ReadingStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(hover && enabled ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 9))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .onHover { hover = $0 }
            .scaleEffect(configuration.isPressed && !reduced ? 0.96 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: hover)
    }
}

struct BatteryStrip: View {
    let levels: Levels
    var openHistory: ((BatteryHistory.Part) -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 0) {
            if levels.combined != nil {
                gauge(.combined, "headphones")
                if levels.caseLevel != nil {
                    gauge(.box, "airpods.chargingcase")
                }
            } else {
                gauge(.left, "airpodpro.left")
                gauge(.right, "airpodpro.right")
                gauge(.box, "airpods.chargingcase")
            }
        }.frame(height: 52)
    }

    private func tint(_ cell: Cell?) -> Color {
        guard let cell else { return .secondary }
        if cell.charging { return scheme.panelGreen }
        if cell.percent <= 10 { return .red }
        if cell.percent <= 20 { return .orange }
        return palette.accent
    }

    @ViewBuilder private func gauge(_ part: BatteryHistory.Part, _ symbol: String) -> some View {
        let title = part.rawValue
        let cell = part.cell(in: levels)
        let value = cell.map { "\($0.percent)%" } ?? "—"
        let charging = cell?.charging == true
        let description = title + (cell == nil ? "暂无电量数据" : "电量 " + value + (charging ? "，正在充电" : ""))
        let fill = CGFloat(cell?.percent ?? 0) / 100
        let content = HStack(spacing: 9) {
            ZStack {
                Circle().stroke(.primary.opacity(scheme == .dark ? 0.16 : 0.10), lineWidth: 3.5)
                Circle().trim(from: 0, to: fill)
                    .stroke(tint(cell), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduced ? nil : .easeInOut(duration: 0.28), value: cell)
                Image(systemName: charging ? "bolt.fill" : symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(charging ? tint(cell) : Color.primary.opacity(cell == nil ? 0.48 : 0.82))
            }.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.panelSecondary)
                Text(value).font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.88)
                    .foregroundStyle(cell == nil ? Color.panelSecondary : .primary)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduced ? nil : .easeOut(duration: 0.22), value: value)
            }.frame(width: 52, alignment: .leading)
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
    let checking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    let openSound: () -> Void
    @Environment(\.panelPalette) private var palette

    private var tint: Color { palette.accent }

    var body: some View {
        let state = audio.state
        VStack(alignment: .leading, spacing: 9) {
            if state.isCurrent, let volume = state.volume {
                HStack(spacing: 6) {
                    Button(action: openSound) {
                        HStack(spacing: 5) {
                            Text("耳机音量").font(.system(size: 14, weight: .semibold))
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.panelSecondary)
                        }.frame(height: 26).contentShape(Rectangle())
                    }.buttonStyle(ReadingStyle()).help("打开系统声音设置")
                        .accessibilityLabel("耳机音量，打开系统声音设置")
                    Text(percent(volume))
                        .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(state.muted == true ? Color.panelSecondary : tint)
                        .fixedSize()
                    if let error = audio.error {
                        Text(error).font(.callout).foregroundStyle(Color.panelSecondary)
                    } else if state.muted == true {
                        Text("已静音").font(.callout).foregroundStyle(Color.panelSecondary)
                    }
                    Spacer(minLength: 0)
                    bookmark(state, volume: volume).fixedSize()
                }.frame(height: 26)
                HStack(spacing: 9) {
                    if let muted = state.muted {
                        Button { audio.apply(.mute(!muted), from: state) } label: {
                            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.1.fill")
                                .foregroundStyle(muted ? tint : Color.panelSecondary)
                                .frame(width: 24, height: 24).contentShape(Rectangle())
                        }.buttonStyle(ReadingStyle())
                            .help(muted ? "取消静音" : "静音").accessibilityLabel(muted ? "取消静音" : "静音")
                    } else {
                        Image(systemName: "speaker.fill").frame(width: 24).accessibilityHidden(true)
                    }
                    VolumeSlider(value: volume, muted: state.muted == true) {
                        audio.apply(.volume($0), from: state)
                    }.id(state.device?.uid).frame(height: 24)
                    Image(systemName: "speaker.wave.3.fill").frame(width: 24).accessibilityHidden(true)
                }
                .foregroundStyle(Color.panelSecondary)
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("声音输出").font(.system(size: 14, weight: .semibold))
                        let fallback = state.isCurrent ? "使用系统调节音量" : "暂未识别耳机输出"
                        Text(audio.error ?? state.currentName ?? (checking ? "正在确认声音输出…" : fallback))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.panelSecondary).font(.callout)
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
                }.buttonStyle(PanelSecondaryStyle())
            }
        }.frame(height: 59)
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
                    .padding(.leading, 8).padding(.trailing, 6).frame(height: 26)
                    .contentShape(Rectangle())
                }.help(label).accessibilityLabel(label)
                Rectangle().fill(tint.opacity(0.28)).frame(width: 1, height: 12)
                Menu {
                    Button("将常用音量更新为 " + percent(volume)) { audio.rememberVolume(from: state) }
                    Divider()
                    Button("清除常用音量") { audio.forgetVolume() }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("管理常用音量").accessibilityLabel("管理常用音量")
            } else {
                Button { audio.rememberVolume(from: state) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark")
                        Text("记住音量")
                    }.padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                }.help("将 " + percent(volume) + " 设为常用音量")
            }
        }
        .font(.system(size: 12, weight: .medium)).buttonStyle(ReadingStyle())
        .lineLimit(1)
        .foregroundStyle(tint).tint(tint)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: audio.favoriteVolume)
    }
}

struct PromptMenu: View {
    let deadline: Date?
    let change: (Date?) -> Void
    @Environment(\.panelPalette) private var palette

    var body: some View {
        Menu {
            if deadline != nil {
                Button("立即恢复提示") { change(nil) }
                Divider()
            }
            Section("暂停开盖和连接提示") {
                ForEach(PromptPause.allCases, id: \.self) { duration in
                    Button(duration.label) { change(duration.deadline()) }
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
        .tint(deadline == nil ? Color.panelSecondary : palette.accent)
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("暂停开盖和连接提示，保留低电量提醒")
    }
}
