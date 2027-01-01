import AppKit
import SwiftUI
import BudsCore

enum CardMode: Equatable {
    case idle, nearby, connecting, connected, failed, pair, choose, permission, disabled, preview
    case prepare, learn(Learning.Stage, Int), learned, retry
    case low(LowBattery, demo: Bool)

    var isNotice: Bool {
        if case .low = self { return true }
        return false
    }

    var isPreview: Bool {
        if case .low(_, demo: true) = self { return true }
        return self == .preview
    }

    var isGuide: Bool {
        switch self {
        case .prepare, .learn, .learned, .retry: return true
        default: return false
        }
    }

    var message: String {
        switch self {
        case .idle: return "尚未连接"
        case .nearby: return "耳机在附近"
        case .connected: return "已连接到 Mac"
        case .connecting: return "正在连接…"
        case .failed: return "连接失败，请打开耳机盒再试"
        case .pair: return "请检查蓝牙配对和耳机名称"
        case .choose: return "已配对多副同名耳机，请选择一副"
        case .permission: return "请允许蓝牙访问，以便识别开盖信号"
        case .disabled: return "Mac 的蓝牙已关闭"
        case .preview: return "连接动画预览 · 示例电量"
        case .low(let warning, _): return warning.title
        case .prepare: return "将耳机放回盒内，合盖并靠近 Mac。\n接下来按提示开合两次，约需 37 秒。"
        case .learn(let stage, _):
            switch stage {
            case .baseline: return "请保持盒盖关闭"
            case .firstOpen: return "请打开盒盖，暂时不要取出耳机"
            case .close: return "请合上盒盖，保持耳机在盒内"
            case .secondOpen: return "请再次打开盒盖"
            }
        case .learned: return "已记住这副耳机的开盖信号"
        case .retry: return "没有找到唯一的开盖信号。\n请将耳机盒靠近 Mac 后重试。"
        }
    }

    var button: String? {
        switch self {
        case .idle, .nearby: return "连接到 Mac"
        case .pair, .disabled: return "打开蓝牙设置"
        case .choose: return "选择耳机…"
        case .permission: return "打开隐私设置"
        case .failed: return "重新连接"
        case .prepare: return "开始识别"
        case .learned: return "完成"
        case .retry: return "再试一次"
        default: return nil
        }
    }
}

struct CardBattery: Equatable {
    enum State { case reading, finished, permission, audioOnly }
    var levels: Levels?
    var warning: LowBattery?
    var state: State = .finished

    var missingEars: Bool { levels?.earPercent == nil }

    var statusText: String {
        switch state {
        case .reading: return levels == nil ? "正在读取电量…" : "正在读取耳机电量…"
        case .finished: return levels == nil ? "暂未收到电量" : "暂无耳机电量"
        case .permission: return "读取电量需要蓝牙权限"
        case .audioOnly: return levels == nil ? "仅检测到音频连接，暂无电量" : "仅检测到音频连接"
        }
    }

    var summary: String {
        guard let levels else { return statusText }
        return missingEars ? levels.summary + "  ·  " + statusText : levels.summary
    }
}

final class CardModel: ObservableObject {
    @Published var mode: CardMode = .idle
    @Published var product: BudsModel?
    @Published var battery = CardBattery()
    var displayModel: BudsModel? { mode.isPreview ? .redmi8Pro : product }
    var title: String { displayModel?.name ?? "Redmi Buds" }
    @Published var renderer: ProductRenderer?
    private var rendererRequest: UUID?
    @Published var movement = Choreography()
    #if DEBUG
    var exportedPose: NSImage?
    #endif
    var close: () -> Void = {}
    var primary: () -> Void = {}

    private func prepareRenderer() {
        guard rendererRequest == nil else { return }
        let request = UUID()
        rendererRequest = request
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let product = try? ProductRenderer() else { return }
            DispatchQueue.main.async { [weak self] in
                // Compilation can finish after dismissal or a different presentation.
                guard let self, self.rendererRequest == request else { return }
                self.renderer = product
            }
        }
    }

    func stopAnimation() {
        rendererRequest = nil
        if movement.began != nil { movement.stop() }
        if renderer != nil { renderer = nil }
    }

    func animate(_ mode: CardMode, new: Bool, reduced: Bool) {
        guard !reduced, product == .redmi8Pro || mode == .preview else {
            stopAnimation()
            return
        }
        let phase: Choreography.Phase
        switch mode {
        case .nearby: phase = .waiting
        case .connecting: phase = .connecting
        case .connected: phase = .connected
        case .preview: phase = .preview
        default:
            stopAnimation()
            return
        }
        prepareRenderer()
        var next = movement
        next.show(phase, at: CACurrentMediaTime(), new: new || mode == .preview)
        if next != movement { movement = next }
    }
}

@MainActor
enum Artwork {
    // Share the decoded image only while a panel or a card is using it.
    private static weak var cached: NSImage?
    static var product: NSImage {
        if let cached { return cached }
        let image = loadProduct()
        cached = image
        return image
    }

    private static func loadProduct() -> NSImage {
        if let url = ProductResource.artwork.url, let image = NSImage(contentsOf: url) {
            return image
        }
        return NSImage(systemSymbolName: "headphones", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 1, height: 1))
    }
}

private struct BatteryItem: View {
    let name: String
    let cell: Cell
    var color: Color {
        if cell.charging { return .green }
        if cell.percent <= 10 { return .red }
        return cell.percent <= 20 ? .orange : .green
    }
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.17), lineWidth: 3)
                    if cell.percent > 0 {
                        Circle().trim(from: 0, to: CGFloat(cell.percent)/100)
                            .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    if cell.charging {
                        Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold))
                    }
                }.frame(width: 17, height: 17)
                Text("\(cell.percent)%")
                    .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
        .frame(minWidth: 74)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name)电量 \(cell.percent)%\(cell.charging ? "，正在充电" : "")")
    }
}

private struct ProgressRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.16), lineWidth: 2.2)
            Circle().trim(from: 0, to: 0.35)
                .stroke(style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(spinning && !reduced ? 270 : -90))
                .animation(reduced ? nil : .linear(duration: 0.85).repeatForever(autoreverses: false),
                           value: spinning)
        }
        .frame(width: 15, height: 15)
        .onAppear { spinning = true }
        .accessibilityHidden(true)
    }
}

private struct CapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity).frame(height: 42)
            .background(Capsule().fill(Color(red: 0.015, green: 0.435, blue: 0.94)))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.68 : (enabled ? 1 : 0.5))
    }
}

struct BudsCard: View {
    static let size = NSSize(width: 322, height: 342)
    static let noticeSize = NSSize(width: 322, height: 106)
    static let radius: CGFloat = 30
    @ObservedObject var model: CardModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false
    private var mode: CardMode { model.mode }
    private var levels: Levels? {
        switch mode {
        case .preview: return Levels([0x80 + 96, 94, 72])
        case .connected, .nearby, .connecting: return model.battery.levels
        default: return nil
        }
    }
    private var hasAction: Bool { mode.button != nil || mode == .connecting }
    private var accent: Color {
        scheme == .dark ? Color(red: 0.5, green: 0.76, blue: 1) : Color(red: 0.02, green: 0.39, blue: 0.84)
    }

    var body: some View {
        let size = mode.isNotice ? Self.noticeSize : Self.size
        let radius = mode.isNotice ? 24.0 : Self.radius
        ZStack(alignment: .topTrailing) {
            let base = scheme == .dark ? Color(red: 0.115, green: 0.125, blue: 0.15) : Color.white
            base.opacity(solid ? 1 : 0.975)
            RadialGradient(colors: [Color(red: 0.53, green: 0.75, blue: 0.89)
                .opacity(scheme == .dark ? 0.17 : 0.19), .clear],
                center: .center, startRadius: 3, endRadius: 166)
            if case .low(let warning, let demo) = mode {
                notice(warning, demo: demo)
            } else {
                fullCard
            }
            Button(action: model.close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary).frame(width: 24, height: 24)
                    .background(Circle().fill(.secondary.opacity(hover ? 0.23 : 0.11)))
                    .frame(width: 36, height: 36).contentShape(Rectangle())
            }.buttonStyle(.plain).onHover { hover = $0 }
             .accessibilityLabel("关闭").padding(10)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(scheme == .dark ? 0.17 : 0.9), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var fullCard: some View {
        VStack(spacing: 0) {
            Text(mode.isGuide ? "识别开盖信号" : model.title)
                .font(.system(size: 21, weight: .semibold)).tracking(-0.4)
                .lineLimit(1).minimumScaleFactor(0.72).padding(.horizontal, 46)
                .padding(.top, 25)
            if !mode.isGuide {
                status.id(mode.message).transition(.opacity).padding(.top, 6)
            }
            product
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if mode.isGuide { guide }
            if mode == .connected && model.battery.missingEars {
                batteryStatus.frame(height: 42).transition(.opacity)
            } else if let levels, !hasAction {
                HStack(spacing: 16) {
                    if let left = levels.left { BatteryItem(name: "左耳", cell: left) }
                    if let right = levels.right { BatteryItem(name: "右耳", cell: right) }
                    if let value = levels.caseLevel { BatteryItem(name: "充电盒", cell: value) }
                    if let combined = levels.combined { BatteryItem(name: "耳机", cell: combined) }
                }.frame(height: 42).transition(.opacity)
            }
            if let button = mode.button {
                Button(button, action: model.primary).buttonStyle(CapsuleStyle()).padding(.horizontal, 24)
                    .transition(.opacity)
            }
            if mode == .connecting {
                ProgressRing().foregroundStyle(accent).frame(height: 42)
            }
        }.padding(.bottom, 22)
    }

    private var batteryStatus: some View {
        let state = model.battery.state
        return HStack(spacing: 10) {
            if let box = levels?.caseLevel {
                BatteryItem(name: "充电盒", cell: box)
            }
            if state == .reading {
                ProgressRing().foregroundStyle(accent)
            }
            if levels == nil || state == .reading || state == .audioOnly {
                Text(model.battery.statusText)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            }
            if state == .finished || state == .permission {
                let retry = state == .finished
                Button(action: model.primary) {
                    HStack(spacing: 4) {
                        Image(systemName: retry ? "arrow.clockwise" : "gearshape")
                        Text(retry ? (levels == nil ? "重新读取" : "重新读取耳机电量") : "打开设置")
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Capsule().fill(accent.opacity(scheme == .dark ? 0.16 : 0.09)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(retry ? "重新读取电量" : "打开蓝牙隐私设置")
            }
        }.lineLimit(1).minimumScaleFactor(0.9).padding(.horizontal, 12)
    }

    private func notice(_ warning: LowBattery, demo: Bool) -> some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.16), lineWidth: 5)
                Circle().trim(from: 0, to: max(0.01, CGFloat(warning.percent)/100))
                    .stroke(warning.percent <= 10 ? Color.red : .orange,
                            style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(warning.percent)%")
                    .font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit()
            }.frame(width: 61, height: 61)
            .accessibilityLabel("剩余电量 \(warning.percent)%")
            VStack(alignment: .leading, spacing: 4) {
                Text(demo ? "提醒预览 · 示例电量" : model.title)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.80)
                Text(warning.title).font(.system(size: 19, weight: .semibold))
                Button(action: model.primary) {
                    HStack(spacing: 3) {
                        Text(demo ? "知道了" : "查看全部电量")
                        if !demo { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)) }
                    }.font(.system(size: 13, weight: .medium)).foregroundStyle(accent)
                    .frame(height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }.padding(.leading, 24).padding(.trailing, 45)
         .frame(maxHeight: .infinity)
    }

    private var status: some View {
        HStack(spacing: 5) {
            switch mode {
            case .connected:
                if model.battery.warning != nil {
                    Image(systemName: "battery.25percent").foregroundStyle(.orange)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case .nearby:
                Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(accent)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            default: EmptyView()
            }
            if mode == .connected, let warning = model.battery.warning {
                Text("\(warning.title) · \(warning.percent)%").foregroundStyle(.secondary)
            } else {
                Text(hasAction ? levels?.summary ?? mode.message : mode.message).foregroundStyle(.secondary)
            }
        }.font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 14).frame(height: 18)
    }

    private var product: some View {
        GeometryReader { geo in
            let width = min(geo.size.width, geo.size.height * 1.32)
            ZStack {
                #if DEBUG
                if let image = model.exportedPose {
                    Image(nsImage: image).resizable().frame(width: width, height: geo.size.height)
                } else {
                    surface(width: width)
                }
                #else
                surface(width: width)
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.title)
        }
    }

    @ViewBuilder private func surface(width: CGFloat) -> some View {
        if model.displayModel != .redmi8Pro {
            BudsEmblem(connected: mode == .connected)
        } else if !reduced, let renderer = model.renderer, model.movement.began != nil {
            ProductView(renderer: renderer, sequence: model.movement)
                .frame(width: width).allowsHitTesting(false)
        } else {
            still
        }
    }

    private var still: some View {
        GeometryReader { geo in
            let side = min(geo.size.height * 1.08, 270)
            Image(nsImage: Artwork.product).resizable().interpolation(.high)
                .scaledToFit().frame(width: side, height: side)
                .position(x: geo.size.width/2, y: geo.size.height/2 - 2)
        }
    }

    private var guide: some View {
        VStack(spacing: 10) {
            if case .learn(let stage, let seconds) = mode {
                HStack(spacing: 7) {
                    ForEach(Learning.Stage.allCases, id: \.self) { step in
                        Capsule().fill(step == stage ? accent : Color.secondary.opacity(0.2))
                            .frame(width: 25, height: 4)
                    }
                }
                Text("\(seconds) 秒").font(.system(size: 23, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            Text(mode.message).font(.system(size: 14, weight: .medium)).lineSpacing(4)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 18)
    }
}

/// Neutral illustration for models without calibrated 3D assets.
struct BudsEmblem: View {
    let connected: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var revealed = false
    private static let pair = BudsMark.symbol(small: false)

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(Color.cyan.opacity(dark ? 0.08 : 0.055)).frame(width: side * 0.76)
                Circle().stroke(Color.cyan.opacity(dark ? 0.16 : 0.15)).frame(width: side * 0.88)
                Canvas { context, size in
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    context.scaleBy(x: side / 1024, y: -side / 1024)
                    context.translateBy(x: -512, y: -504)
                    let palette: [Color] = dark ? [.white, Color(red: 0.65, green: 0.84, blue: 0.97)]
                        : [Color(red: 0.19, green: 0.32, blue: 0.49), Color(red: 0.06, green: 0.12, blue: 0.22)]
                    context.fill(Path(Self.pair), with: .linearGradient(Gradient(colors: palette),
                        startPoint: CGPoint(x: 512, y: 752), endPoint: CGPoint(x: 512, y: 243)),
                        style: FillStyle(eoFill: true))
                    for i in -1...1 {
                        context.fill(Path(BudsMark.pulse(i, small: false)),
                                     with: .color(connected ? .green : (dark ? .mint : .cyan)))
                    }
                }
                .shadow(color: .black.opacity(dark ? 0.3 : 0.10), radius: 4, y: 5)
                .scaleEffect(revealed || reduced ? 1 : 0.91)
                .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 0.32)) { revealed = true } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
