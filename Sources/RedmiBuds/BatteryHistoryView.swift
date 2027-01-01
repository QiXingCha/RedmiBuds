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

    @Environment(\.colorScheme) private var scheme
    @State private var selectedTime: TimeInterval?
    @State private var hoverTime: TimeInterval?

    private var samples: [BatteryHistory.Sample] { history.samples }
    private var index: Int {
        if let time = hoverTime ?? selectedTime, let i = samples.firstIndex(where: { $0.time == time }) { return i }
        return max(0, samples.count - 1)
    }

    private var status: String {
        if reading { return "正在读取电量…" }
        if failed { return "上次读取失败，可按 ⌘R 重试" }
        return (automatic ? "自动更新中" : "按 ⌘R 更新") + "，断开后清空记录"
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 14) {
                HStack {
                    Text(demo ? "示例数据" : "本次连接").fontWeight(.semibold)
                    Spacer()
                    Text("\(samples.count) 次读数").font(.callout).foregroundStyle(Color.panelSecondary)
                }
                if samples.isEmpty {
                    placeholder
                } else {
                    let parts = history.parts
                    let selected = samples[index]
                    legend(parts, sample: selected)
                    if samples.count > 1 {
                        plot(parts, sample: selected)
                        scrubber
                    } else {
                        placeholder
                        Text(clock(selected.date, seconds: true)).monospacedDigit()
                    }
                }
            }
            .padding(16).frame(maxWidth: .infinity).panelGroup()
            Text(demo ? "悬停查看电量，点击选中读数" : status)
                .font(.callout).foregroundStyle(Color.panelSecondary)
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

    private func legend(_ parts: [Part], sample: BatteryHistory.Sample) -> some View {
        HStack(spacing: 0) {
            ForEach(parts, id: \.self) { part in
                let cell = part.cell(in: sample.levels)
                let value = cell.map { "\($0.percent)%" } ?? "—"
                let charging = cell?.charging == true
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: part.symbol).font(.system(size: 8))
                            .foregroundStyle(part.color(scheme == .dark))
                        Text(part.rawValue).font(.system(size: 12, weight: .medium))
                        if charging { Image(systemName: "bolt.fill").font(.caption) }
                    }
                    Text(value).font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(cell == nil ? Color.secondary : .primary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(part.rawValue + (cell == nil ? "暂无读数" : value) + (charging ? "，正在充电" : ""))
            }
        }
    }

    private func plot(_ parts: [Part], sample: BatteryHistory.Sample) -> some View {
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
                    ZStack(alignment: .topLeading) {
                        BatteryTraces(history: history, parts: parts).equatable()
                        Rectangle().fill(.primary.opacity(0.30)).frame(width: 1).offset(x: x - 0.5)
                        ForEach(parts, id: \.self) { part in
                            if let cell = part.cell(in: sample.levels) {
                                Image(systemName: part.symbol).font(.system(size: 9))
                                    .foregroundStyle(part.color(scheme == .dark))
                                    .position(x: x, y: size.height * (1 - CGFloat(cell.percent) / 100))
                            }
                        }
                    }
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
            .frame(height: 150)
            HStack {
                if let first = samples.first, let last = samples.last {
                    Text(clock(first.date, seconds: history.duration < 60))
                    Spacer()
                    Text(clock(last.date, seconds: history.duration < 60))
                }
            }.padding(.leading, 39)
        }
        .padding(.trailing, 5)
        .font(.system(size: 11, design: .rounded)).monospacedDigit().foregroundStyle(Color.panelSecondary)
        .accessibilityHidden(true)
    }

    private func clock(_ date: Date, seconds: Bool) -> String {
        let style = Date.FormatStyle().hour().minute()
        return date.formatted(seconds ? style.second() : style)
    }

    private func select(_ i: Int) {
        guard samples.indices.contains(i) else { return }
        hoverTime = nil
        selectedTime = i == samples.count - 1 ? nil : samples[i].time
    }

    private var scrubber: some View {
        HStack {
            PanelIcon(label: "上一条读数", symbol: "chevron.left") { select(index - 1) }
                .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
            Spacer()
            let latest = index == samples.count - 1
            Button { select(samples.count - 1) } label: {
                HStack(spacing: 7) {
                    Text(clock(samples[index].date, seconds: true)).fontWeight(.medium)
                    Text(latest ? "最新" : "回到最新").font(.callout)
                        .foregroundStyle(scheme == .dark ? Color.panelMint : .panelAccent)
                }.monospacedDigit().contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer()
            PanelIcon(label: "下一条读数", symbol: "chevron.right") { select(index + 1) }
                .keyboardShortcut(.rightArrow, modifiers: []).disabled(latest)
        }
    }
}

/// The static traces never depend on the scrub position. The cursor and
/// selected marks move independently without rebuilding any paths.
private struct BatteryTraces: View, Equatable {
    let history: BatteryHistory
    let parts: [Part]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var revealed = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.history.samples == rhs.history.samples
    }

    var body: some View {
        Canvas { context, bounds in
            let size = CGSize(width: bounds.width - 6, height: bounds.height - 6)
            context.translateBy(x: 3, y: 3)
            for i in 0...4 {
                var rule = Path()
                let y = size.height * CGFloat(i) / 4
                rule.move(to: CGPoint(x: 0, y: y))
                rule.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(rule, with: .color(.primary.opacity(0.13)),
                               style: StrokeStyle(lineWidth: 1, dash: i.isMultiple(of: 2) ? [] : [3, 4]))
            }
            for part in parts {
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
        }
        .mask { Rectangle().scaleEffect(x: revealed || reduced ? 1 : 0, anchor: .leading) }
        .padding(-3) // Keep the 0% and 100% strokes inside the drawing surface.
        .animation(reduced ? nil : .easeOut(duration: 0.34), value: revealed)
        .onAppear { revealed = true }
    }
}
