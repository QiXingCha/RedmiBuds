import SwiftUI
import BudsCore

/// The mirrored waves settle after each confirmed mode change. No display
/// link, microphone or repeating animation runs while the panel is idle.
struct SoundField: View {
    let mode: NoiseMode?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.panelPalette) private var palette

    var body: some View {
        let weights = AnimatablePair<CGFloat, CGFloat>(
            mode == .cancellation ? 1 : 0,
            mode == .transparency ? 1 : 0)
        Waves(animatableData: weights, tint: palette.accent)
            .frame(height: 72).padding(.horizontal, 4)
            .opacity(mode == nil ? 0 : 0.82)
            .animation(reduced ? nil : .linear(duration: 0.42), value: weights)
            .accessibilityHidden(true).allowsHitTesting(false)
    }

    /// One interpolated pair drives both sides. Stagger in the drawing,
    /// avoiding independent layout animations and delayed transactions.
    private struct Waves: View, Animatable {
        var animatableData: AnimatablePair<CGFloat, CGFloat>
        let tint: Color
        private static let quiet: [CGFloat] = [6, 12, 23, 39, 56, 38, 19, 12, 18, 27, 16, 10, 6, 4, 3, 2, 2, 2]
        private static let open: [CGFloat] = [8, 16, 25, 39, 29, 19, 30, 52, 65, 43, 23, 14, 26, 32, 20, 11, 6, 3]

        private func weight(_ progress: CGFloat, delay: Int) -> CGFloat {
            let t = min(1, max(0, (progress - CGFloat(delay) * 0.02) / 0.66))
            return t * t * (3 - 2 * t)
        }

        var body: some View {
            Canvas { context, size in
                let edge = size.width / 2 - 70
                for i in Self.open.indices {
                    let quiet = weight(animatableData.first, delay: Self.open.count - 1 - i)
                    let open = weight(animatableData.second, delay: i)
                    let height = 2 + (Self.quiet[i] - 2) * quiet + (Self.open[i] - 2) * open
                    let x = edge - CGFloat(i) * 5 - 2.5
                    var bars = Path()
                    for origin in [x, size.width - x - 2.5] {
                        let rect = CGRect(x: origin, y: (size.height - height) / 2, width: 2.5, height: height)
                        bars.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5))
                    }
                    context.fill(bars, with: .color(tint.opacity(1 - Double(i) / 20)))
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
    @Environment(\.panelPalette) private var palette

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text("噪声控制").font(.system(size: 14, weight: .semibold)).fixedSize()
                Spacer(minLength: 0)
                Group {
                    if busy {
                        Text(pending == nil ? "正在读取…" : "正在切换…")
                    } else if let error {
                        Text(error).foregroundStyle(scheme.panelWarning)
                            .lineLimit(1).minimumScaleFactor(0.9).help(error)
                        Button("刷新") { select(nil) }
                            .buttonStyle(PanelSecondaryStyle())
                            .help("重新读取噪声模式").accessibilityLabel("重新读取噪声模式")
                    } else if mode == .off {
                        Text("切换前请戴好两只耳机")
                    }
                }.font(.system(size: 12)).foregroundStyle(Color.panelSecondary)
            }.frame(height: 26)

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
            .padding(4)
            .background(.primary.opacity(scheme == .dark ? 0.085 : 0.055),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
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
                .background(palette.accent)
                .mask(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .frame(width: width)
                        .offset(x: CGFloat(index) * (width + 4))
                        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: index)
                }
            }
        }
    }

    private func label(_ item: Choice, selected: Bool) -> some View {
        HStack(spacing: 7) {
            Group {
                if pending == item.mode { ProgressView().controlSize(.small) }
                else { Image(systemName: item.symbol).font(.system(size: 15, weight: .medium)) }
            }.frame(width: 18, height: 20)
            Text(item.title).font(.system(size: 13, weight: selected ? .semibold : .medium))
        }.frame(maxWidth: .infinity).frame(height: 38)
    }
}

private struct ModePress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(hover ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 9))
            .onHover { hover = $0 }
            .scaleEffect(configuration.isPressed && !reduced ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduced ? nil : .spring(response: 0.22, dampingFraction: 0.75),
                       value: configuration.isPressed)
    }
}
