import SwiftUI
import BudsCore

private typealias Part = BatteryHistory.Part

private extension Part {
    func color(_ dark: Bool) -> Color {
        switch self {
        case .left: return dark ? .panelMint : .panelAccent
        case .right: return dark ? Color(red: 0.65, green: 0.71, blue: 1) : Color(red: 0.25, green: 0.33, blue: 0.78)
        case .box: return dark ? Color(red: 1, green: 0.74, blue: 0.36) : Color(red: 0.70, green: 0.36, blue: 0.02)
        case .combined: return dark ? .green : Color(red: 0.07, green: 0.48, blue: 0.23)
        }
    }

    // Repeat the shape in the plot and legend so color isn't the only key.
    var symbol: String {
        switch self {
        case .left: return "circle.fill"
        case .right: return "diamond.fill"
        case .box: return "square.fill"
        case .combined: return "triangle.fill"
        }
    }
}

extension BatteryHistory {
    /// The interactive example owns its own readings. It cannot change the
    /// live watch, issue a query or trigger a low battery warning.
    static let example: Self = {
        var preview = BatteryWatch()
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(10 * 3600)
        for i in 0...30 {
            let t = TimeInterval(i * 180)
            let left = 95 - i - max(0, i - 7) + max(0, i - 19)
            let right = 100 - i + min(i, 5) - max(0, i - 20) / 2
            let box = 18 + min(66, i * 3)
            if let levels = Levels([UInt8(left), UInt8(right), UInt8(box + (i < 22 ? 128 : 0))]) {
                preview.receive(levels, at: t, date: start.addingTimeInterval(t))
            }
        }
        return preview.history
    }()
}

struct BatteryHistoryView: View {
    let history: BatteryHistory
    let automatic: Bool
    let reading: Bool
    let failed: Bool
    var demo = false
    @State var focus: BatteryHistory.Part? = nil

    // A scrub changes only the child view. Derive extrema from the same
    // snapshot as its buttons, without scanning the log per pointer event.
    var body: some View {
        HistoryReadings(history: history, automatic: automatic, reading: reading, failed: failed,
                        demo: demo, extremes: focus.flatMap(history.extremes(for:)), focus: $focus)
            .onChange(of: history.parts) { parts in
                if let focus, !parts.contains(focus) { self.focus = nil }
            }
    }
}

private struct HistoryReadings: View {
    let history: BatteryHistory
    let automatic: Bool
    let reading: Bool
    let failed: Bool
    let demo: Bool
    let extremes: BatteryHistory.Extremes?
    @Binding var focus: Part?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var revealed = false
    @State private var referenceTime: TimeInterval?
    @State private var selectedTime: TimeInterval?
    @State private var hoverTime: TimeInterval?

    private var samples: [BatteryHistory.Sample] { history.samples }
    // AppKit may retain a shortcut action across multiple key presses.
    // Resolve the live cursor when the action runs, even between renders.
    private var cursorIndex: Int {
        (hoverTime ?? selectedTime).flatMap(history.index(at:)) ?? samples.count - 1
    }

    private func toggleReference() {
        if referenceTime.flatMap(history.index(at:)) != nil {
            referenceTime = nil
        } else if samples.indices.contains(cursorIndex) {
            referenceTime = samples[cursorIndex].time
            select(samples.count - 1)
        }
    }

    private var tint: Color { scheme == .dark ? .panelMint : .panelAccent }

    private var status: String {
        if demo { return referenceTime == nil ? "点击选中读数，再设为基准" : "移动指针，查看与基准的差值" }
        if reading { return "正在读取电量…" }
        if failed { return "上次读取失败，可按 ⌘R 重试" }
        return (automatic ? "自动更新中" : "按 ⌘R 更新") + "，断开后清空记录"
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: samples.count > 1 ? 8 : 12) {
                if samples.count > 1 {
                    let index = cursorIndex
                    let pinned = referenceTime.flatMap(history.index(at:))
                    let reference = samples[pinned ?? 0]
                    let selected = samples[index]
                    comparison(reference, selected: selected, pinned: pinned != nil)
                    legend(selected, reference: reference)
                    rangeBar(index)
                    plot(selected, reference: reference)
                    scrubber(index)
                } else {
                    HStack {
                        Text(demo ? "示例数据" : "本次连接").fontWeight(.semibold)
                        Spacer()
                        Text("\(samples.count) 次读数").font(.callout).foregroundStyle(Color.panelSecondary)
                    }
                    if let sample = samples.first {
                        legend(sample, reference: nil)
                        placeholder
                        clock(sample.date, seconds: true).monospacedDigit()
                    } else {
                        placeholder
                    }
                }
            }
            .padding(16).frame(maxWidth: .infinity).panelGroup()
            Text(status).font(.callout).foregroundStyle(Color.panelSecondary)
        }
    }

    private func comparison(_ reference: BatteryHistory.Sample, selected: BatteryHistory.Sample,
                            pinned: Bool) -> some View {
        let seconds = Int(abs(selected.time - reference.time))
        let interval = seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分钟"
        return HStack(spacing: 5) {
            Text("基准").foregroundStyle(Color.panelSecondary).fixedSize()
            clock(reference.date, seconds: true).fontWeight(.semibold).monospacedDigit().fixedSize()
            Text("· 相隔 " + interval).font(.callout).monospacedDigit()
                .foregroundStyle(Color.panelSecondary).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            Button(action: toggleReference) {
                HStack(spacing: 4) {
                    Image(systemName: pinned ? "pin.slash" : "pin")
                    Text(pinned ? "恢复首条" : "设为基准")
                }.font(.callout.weight(.medium)).foregroundStyle(tint)
                    .padding(.horizontal, 8).frame(height: 23)
                    .background(tint.opacity(0.09), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).fixedSize().keyboardShortcut("d", modifiers: .command)
            .help(pinned ? "重新与首条读数比较" : "将选中的读数设为基准，并与最新读数比较")
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.xyaxis.line").font(.system(size: 28, weight: .light))
                .foregroundStyle(scheme == .dark ? Color.panelMint : .panelAccent)
            Text(samples.isEmpty ? "还没有电量记录" : "下次读数后显示趋势")
                .font(.system(size: 14, weight: .semibold))
            Text(automatic ? "等待耳机上报电量，或点右上角刷新。" : "开启菜单栏电量或低电量提醒后，\n连接期间会定期更新。")
                .multilineTextAlignment(.center).lineSpacing(3)
                .font(.callout).foregroundStyle(Color.panelSecondary)
        }.frame(height: samples.isEmpty ? 268 : 176)
    }

    private func difference(_ change: Int?) -> (label: String, detail: String) {
        guard let change else { return ("—", "缺少可对比的读数") }
        if change == 0 { return ("持平", "电量持平") }
        let amount = String(abs(change))
        return ((change > 0 ? "+" : "−") + amount + " 点",
                (change > 0 ? "增加" : "减少") + amount + " 个百分点")
    }

    private var focusAnimation: Animation? { reduced ? nil : .easeOut(duration: 0.18) }

    private func legend(_ sample: BatteryHistory.Sample, reference: BatteryHistory.Sample?) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(history.parts.enumerated()), id: \.element) { index, part in
                let selected = extremes?.part == part
                let label = readingLabel(part, sample: sample, reference: reference)
                if reference != nil {
                    Button { focus = selected ? nil : part } label: {
                        let ink = part.color(scheme == .dark)
                        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                        label.padding(.vertical, 5)
                            .background(ink.opacity(selected ? 0.11 : 0), in: shape)
                            .overlay(shape.strokeBorder(ink.opacity(selected ? 0.6 : 0)))
                            .contentShape(Rectangle())
                            .animation(focusAnimation, value: selected)
                    }
                    .buttonStyle(ReadingStyle())
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(selected ? "显示全部曲线" : "聚焦" + part.rawValue + "，查看最低和最高电量")
                } else {
                    label
                }
            }
        }
    }

    private func readingLabel(_ part: Part, sample: BatteryHistory.Sample,
                              reference: BatteryHistory.Sample?) -> some View {
        let cell = part.cell(in: sample.levels)
        let value = cell.map { "\($0.percent)%" } ?? "—"
        let charging = cell?.charging == true
        let change = reference.flatMap { sample.change(for: part, relativeTo: $0) }
        let (delta, detail) = difference(change)
        return VStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: part.symbol).font(.system(size: 8))
                    .foregroundStyle(part.color(scheme == .dark))
                Text(part.rawValue).font(.system(size: 12, weight: .medium))
                if charging { Image(systemName: "bolt.fill").font(.caption) }
            }
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(cell == nil ? Color.secondary : .primary)
            if reference != nil {
                Text(delta).font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit().foregroundStyle(Color.panelSecondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.86)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(part.rawValue + (cell == nil ? "暂无读数" : value) + (charging ? "，正在充电" : "")
                            + (reference == nil ? "" : "，" + detail))
    }

    private func rangeBar(_ index: Int) -> some View {
        HStack(spacing: 6) {
            if let extremes {
                let ink = extremes.part.color(scheme == .dark)
                jump("最低", extremes.low, up: false, selected: index == extremes.low.index, ink: ink)
                jump("最高", extremes.high, up: true, selected: index == extremes.high.index, ink: ink)
                Spacer(minLength: 0)
                Button { focus = nil } label: {
                    Label("全部", systemImage: "xmark.circle.fill")
                        .frame(height: 24).contentShape(Rectangle())
                }
                .foregroundStyle(Color.panelSecondary)
                .keyboardShortcut("0", modifiers: .command)
                .accessibilityLabel("显示全部曲线")
            } else {
                Text("\(samples.count) 次读数").monospacedDigit()
                Spacer()
                Text("点选上方电量查看高低点")
            }
        }
        .frame(height: 24).font(.callout).buttonStyle(.plain)
        .foregroundStyle(Color.panelSecondary)
        .animation(focusAnimation, value: extremes?.part)
    }

    private func jump(_ label: String, _ point: (index: Int, percent: Int), up: Bool,
                      selected: Bool, ink: Color) -> some View {
        Button {
            select(point.index)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: up ? "arrow.up" : "arrow.down").font(.caption.weight(.semibold))
                Text(label)
                Text("\(point.percent)%").fontWeight(.semibold).monospacedDigit()
            }
            .foregroundStyle(ink).padding(.horizontal, 8).frame(height: 24)
            .background(ink.opacity(0.09), in: Capsule())
            .overlay(Capsule().strokeBorder(ink.opacity(selected ? 0.55 : 0)))
            .contentShape(Capsule())
        }
        .keyboardShortcut(up ? .upArrow : .downArrow, modifiers: [])
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("跳到" + label + "电量，\(point.percent)%")
        .help("跳到最近一次" + label + "电量")
    }

    private func traceOpacity(_ part: Part) -> Double {
        extremes == nil || extremes?.part == part ? 1 : 0.16
    }

    private func plot(_ sample: BatteryHistory.Sample, reference: BatteryHistory.Sample) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 9) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("100%")
                    Spacer()
                    Text("50%")
                    Spacer()
                    Text("0%")
                }
                GeometryReader { geometry in
                    let size = geometry.size
                    let x = history.position(of: sample) * size.width
                    let start = history.position(of: reference) * size.width
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(tint.opacity(0.065))
                            .frame(width: abs(x - start)).offset(x: min(x, start))
                            .animation(reduced ? nil : .easeOut(duration: 0.2), value: reference.time)
                        PlotGrid()
                        ForEach(history.parts, id: \.self) { part in
                            BatteryTrace(history: history, part: part).equatable()
                                .opacity(traceOpacity(part))
                                .zIndex(extremes?.part == part ? 1 : 0)
                                .animation(focusAnimation, value: extremes?.part)
                        }
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 0))
                            path.addLine(to: CGPoint(x: 0, y: size.height))
                        }
                        .stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .offset(x: start)
                        .animation(reduced ? nil : .easeOut(duration: 0.2), value: reference.time)
                        Rectangle().fill(.primary.opacity(0.30)).frame(width: 1).offset(x: x - 0.5)
                        ForEach(history.parts, id: \.self) { part in
                            if let cell = part.cell(in: sample.levels) {
                                Image(systemName: part.symbol).font(.system(size: 9))
                                    .foregroundStyle(part.color(scheme == .dark))
                                    .position(x: x, y: size.height * (1 - CGFloat(cell.percent) / 100))
                                    .opacity(traceOpacity(part))
                                    .zIndex(extremes?.part == part ? 1 : 0)
                                    .animation(focusAnimation, value: extremes?.part)
                            }
                        }
                    }
                    // Reveal the plot, interval and cursor as one layer.
                    .mask {
                        Rectangle().padding(-6).scaleEffect(x: reduced || revealed ? 1 : 0, anchor: .leading)
                    }
                    .animation(reduced ? nil : .easeOut(duration: 0.34), value: revealed)
                    .onAppear { revealed = true }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let i = history.nearestIndex(to: location.x / size.width) else { return }
                            if hoverTime != samples[i].time { hoverTime = samples[i].time }
                        case .ended: hoverTime = nil
                        }
                    }
                    .onTapGesture { location in
                        if let i = history.nearestIndex(to: location.x / size.width) { select(i) }
                    }
                }.padding(.vertical, 7)
            }
            .frame(height: 106)
            HStack {
                if let first = samples.first, let last = samples.last {
                    clock(first.date, seconds: history.duration < 60)
                    Spacer()
                    clock(last.date, seconds: history.duration < 60)
                }
            }.padding(.leading, 39)
        }
        .padding(.trailing, 5)
        .font(.system(size: 11, design: .rounded)).monospacedDigit().foregroundStyle(Color.panelSecondary)
        .accessibilityHidden(true)
    }

    private func clock(_ date: Date, seconds: Bool) -> Text {
        let style = Date.FormatStyle().hour().minute()
        return Text(date, format: seconds ? style.second() : style)
    }

    private func select(_ i: Int) {
        guard samples.indices.contains(i) else { return }
        hoverTime = nil
        selectedTime = i == samples.count - 1 ? nil : samples[i].time
    }

    private func scrubber(_ index: Int) -> some View {
        HStack {
            PanelIcon(label: "上一条读数", symbol: "chevron.left") { select(cursorIndex - 1) }
                .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
            Spacer()
            let latest = index == samples.count - 1
            Button { select(samples.count - 1) } label: {
                HStack(spacing: 7) {
                    clock(samples[index].date, seconds: true).fontWeight(.medium)
                    Text(latest ? "最新" : "回到最新").font(.callout)
                        .foregroundStyle(scheme == .dark ? Color.panelMint : .panelAccent)
                }.monospacedDigit().contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer()
            PanelIcon(label: "下一条读数", symbol: "chevron.right") { select(cursorIndex + 1) }
                .keyboardShortcut(.rightArrow, modifiers: []).disabled(latest)
        }
    }
}

private struct PlotGrid: View {
    var body: some View {
        Canvas { context, size in
            for i in 0...4 {
                var rule = Path()
                let y = size.height * CGFloat(i) / 4
                rule.move(to: CGPoint(x: 0, y: y))
                rule.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(rule, with: .color(.primary.opacity(0.13)),
                               style: StrokeStyle(lineWidth: 1, dash: i.isMultiple(of: 2) ? [] : [3, 4]))
            }
        }
    }
}

/// Keep each path independent of hover, selection and focus. Fading a
/// neighbouring trace only changes its layer opacity.
private struct BatteryTrace: View, Equatable {
    let history: BatteryHistory
    let part: Part
    @Environment(\.colorScheme) private var scheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.part == rhs.part && lhs.history.samples == rhs.history.samples
    }

    var body: some View {
        Canvas { context, bounds in
            let size = CGSize(width: bounds.width - 6, height: bounds.height - 6)
            context.translateBy(x: 3, y: 3)
            var line = Path(), dots = Path()
            var previous = false
            for sample in history.samples {
                guard let cell = part.cell(in: sample.levels) else { previous = false; continue }
                let x = size.width * history.position(of: sample)
                let y = size.height * (1 - CGFloat(cell.percent) / 100)
                let point = CGPoint(x: x, y: y)
                if previous && sample.joinsPrevious { line.addLine(to: point) }
                else { line.move(to: point) }
                dots.addEllipse(in: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2))
                previous = true
            }
            let ink = GraphicsContext.Shading.color(part.color(scheme == .dark))
            context.stroke(line, with: ink, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            context.fill(dots, with: ink)
        }
        .padding(-3) // Keep the 0% and 100% strokes inside the drawing surface.
    }
}
