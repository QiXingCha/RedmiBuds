import SwiftUI
import BudsCore

/// The mirrored waves settle after each confirmed mode change. No display
/// link, microphone or repeating animation runs while the panel is idle.
struct SoundField: View {
    let mode: NoiseMode?
    let appeared: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let active = reduced || appeared
        let weights = AnimatablePair<CGFloat, CGFloat>(
            active && mode == .cancellation ? 1 : 0,
            active && mode == .transparency ? 1 : 0)
        Waves(animatableData: weights, tint: scheme == .dark ? .panelMint : .panelAccent)
            .frame(height: 70).padding(.horizontal, 12)
            .opacity(mode == nil ? 0.21 : 0.76)
            .animation(reduced ? nil : .linear(duration: 0.42), value: weights)
            .accessibilityHidden(true).allowsHitTesting(false)
    }

    /// One interpolated pair drives both sides. Stagger in the drawing,
    /// avoiding 28 independent layout animations and delayed transactions.
    private struct Waves: View, Animatable {
        var animatableData: AnimatablePair<CGFloat, CGFloat>
        let tint: Color
        private static let quiet: [CGFloat] = [6, 16, 36, 52, 30, 17, 11, 7, 5, 3, 3, 3, 3, 3]
        private static let open: [CGFloat] = [7, 16, 31, 49, 64, 37, 19, 30, 42, 25, 16, 10, 6, 3]

        private func weight(_ progress: CGFloat, delay: Int) -> CGFloat {
            let t = min(1, max(0, (progress - CGFloat(delay) * 0.025) / 0.675))
            return t * t * (3 - 2 * t)
        }

        var body: some View {
            Canvas { context, size in
                let edge = size.width / 2 - 64
                for i in Self.open.indices {
                    let quiet = weight(animatableData.first, delay: 13 - i)
                    let open = weight(animatableData.second, delay: i)
                    let height = 3 + (Self.quiet[i] - 3) * quiet + (Self.open[i] - 3) * open
                    let x = edge - CGFloat(i) * 6.35 - 3
                    var bars = Path()
                    for origin in [x, size.width - x - 3] {
                        let rect = CGRect(x: origin, y: (size.height - height) / 2, width: 3, height: height)
                        bars.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5))
                    }
                    context.fill(bars, with: .color(tint.opacity(1 - Double(i) / 16)))
                }
            }
        }
    }
}

struct NoiseControls: View {
    let mode: NoiseMode?
    let pending: NoiseMode?
    let busy: Bool
    let error: String?
    let select: (NoiseMode?) -> Void
    private typealias Choice = (mode: NoiseMode, title: String, symbol: String)
    private static let choices: [Choice] = [
        (.cancellation, "降噪", "waveform"), (.off, "关闭", "circle.slash"), (.transparency, "通透", "ear")
    ]
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Text("噪声控制").fontWeight(.semibold).fixedSize()
                Spacer(minLength: 0)
                Group {
                    if busy {
                        Text(pending == nil ? "正在读取…" : "正在切换…")
                    } else if let error {
                        Text(error).lineLimit(1).minimumScaleFactor(0.9).help(error)
                        Button { select(nil) } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("重新读取噪声模式").accessibilityLabel("重新读取噪声模式")
                    } else if mode == .off {
                        Text("切换前请戴好两只耳机")
                    }
                }.font(.system(size: 11.5)).foregroundStyle(.secondary)
            }.frame(height: 18)

            HStack(spacing: 4) {
                ForEach(Self.choices, id: \.mode) { item in
                    let active = item.mode == mode
                    Button { select(item.mode) } label: {
                        label(item, selected: false).contentShape(Rectangle())
                    }.buttonStyle(ModePress())
                        .accessibilityLabel(item.title)
                        .accessibilityValue(pending == item.mode ? "正在切换" : (active ? "当前模式" : "未选中"))
                        .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .overlay { highlight.allowsHitTesting(false).accessibilityHidden(true) }
            .disabled(busy)
        }
    }

    /// Slide the colour and its contrasting labels together. The three
    /// actual buttons stay stationary, including while a readback arrives.
    @ViewBuilder private var highlight: some View {
        if let index = Self.choices.firstIndex(where: { $0.mode == mode }) {
            GeometryReader { geometry in
                let width = (geometry.size.width - 8) / 3
                HStack(spacing: 4) {
                    ForEach(Self.choices, id: \.mode) { label($0, selected: true) }
                }
                .foregroundStyle(scheme == .dark ? Color.black : .white)
                .background(scheme == .dark ? Color.panelMint : Color.panelAccent)
                .mask(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .frame(width: width)
                        .offset(x: CGFloat(index) * (width + 4))
                        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: index)
                }
            }
        }
    }

    private func label(_ item: Choice, selected: Bool) -> some View {
        VStack(spacing: 4) {
            Group {
                if pending == item.mode { ProgressView().controlSize(.small) }
                else { Image(systemName: item.symbol).font(.system(size: 17, weight: .medium)) }
            }.frame(height: 20)
            Text(item.title).font(.system(size: 12, weight: selected ? .semibold : .medium))
        }.frame(maxWidth: .infinity).frame(height: 54)
    }
}

private struct ModePress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(hover ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 12))
            .onHover { hover = $0 }
            .scaleEffect(configuration.isPressed && !reduced ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduced ? nil : .spring(response: 0.22, dampingFraction: 0.75),
                       value: configuration.isPressed)
    }
}
