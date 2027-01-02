import SwiftUI

enum PanelTheme: String, CaseIterable {
    case glacier, silver, mint, amber, violet

    var title: String {
        switch self {
        case .glacier: return "冰川银蓝"
        case .silver: return "月岩银"
        case .mint: return "薄荷青"
        case .amber: return "琥珀橙"
        case .violet: return "暮光紫"
        }
    }

    var symbol: String {
        switch self {
        case .glacier: return "slider.horizontal.3"
        case .silver: return "circle.lefthalf.filled"
        case .mint: return "capsule.fill"
        case .amber: return "chart.bar.fill"
        case .violet: return "waveform"
        }
    }

    func palette(_ scheme: ColorScheme) -> PanelPalette {
        let dark = scheme == .dark
        switch self {
        case .glacier:
            return PanelPalette(theme: self, accent: dark ? 0x80C7FF : 0x2459D8,
                                base: dark ? 0x161B24 : 0xF2F6FC, glow: 0x97CBFF,
                                start: dark ? 0x57A3FF : 0x237DE6)
        case .silver:
            let graphite = dark ? 0xE1E6ED : 0x313945
            return PanelPalette(theme: self, accent: graphite,
                                base: dark ? 0x191A1D : 0xEEEFF1, glow: 0xC2CED9,
                                start: graphite)
        case .mint:
            return PanelPalette(theme: self, accent: dark ? 0x73ECD5 : 0x006C68,
                                base: dark ? 0x102322 : 0xEAF6F2, glow: 0x61D9C5,
                                start: dark ? 0x40BCBB : 0x008A81)
        case .amber:
            return PanelPalette(theme: self, accent: dark ? 0xFFB568 : 0xA84309,
                                base: dark ? 0x251E1B : 0xF8F2EB, glow: 0xFFBB73,
                                start: dark ? 0xFF9852 : 0xC85110)
        case .violet:
            return PanelPalette(theme: self, accent: dark ? 0xD1B6FF : 0x6A38C2,
                                base: dark ? 0x211A32 : 0xF4F0FC, glow: 0xC198FF,
                                start: dark ? 0xFA91D0 : 0xBF458E)
        }
    }
}

struct PanelPalette: Equatable {
    let theme: PanelTheme
    let accent, base, glow, start: Color

    fileprivate init(theme: PanelTheme, accent: Int, base: Int, glow: Int, start: Int) {
        func rgb(_ value: Int) -> Color {
            Color(red: Double(value >> 16) / 255,
                  green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
        }
        self.theme = theme
        self.accent = rgb(accent)
        self.base = rgb(base)
        self.glow = rgb(glow)
        self.start = rgb(start)
    }
}

private enum PanelPaletteKey: EnvironmentKey {
    static let defaultValue = PanelTheme.glacier.palette(.light)
}

extension EnvironmentValues {
    var panelPalette: PanelPalette {
        get { self[PanelPaletteKey.self] }
        set { self[PanelPaletteKey.self] = newValue }
    }
}

struct ThemeMenu: View {
    @Binding var theme: PanelTheme
    @Environment(\.panelPalette) private var palette

    var body: some View {
        Menu {
            Picker("面板配色", selection: $theme) {
                ForEach(PanelTheme.allCases, id: \.self) { option in
                    Label(option.title, systemImage: option.symbol).tag(option)
                }
            }.pickerStyle(.inline)
        } label: {
            Label(theme.title, systemImage: "paintpalette")
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .font(.system(size: 12, weight: .medium)).tint(palette.accent)
        .padding(.horizontal, 8).frame(height: 28)
        .background(palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .help("切换面板配色和音量条样式")
        .accessibilityLabel("面板配色").accessibilityValue(theme.title)
    }
}
