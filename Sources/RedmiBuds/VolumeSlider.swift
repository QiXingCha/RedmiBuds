import SwiftUI

/// Only a preset recall supplies an animated transaction. Interpolate the
/// visual position, never send animation frames to the output device.
struct VolumeSlider: View, Animatable {
    let value: Float
    let muted: Bool
    let change: (Float, VolumeDrag?) -> Float?
    var animatableData: Float

    init(value: Float, muted: Bool, change: @escaping (Float, VolumeDrag?) -> Float?) {
        self.value = value
        self.muted = muted
        self.change = change
        animatableData = value
    }

    var body: some View {
        NativeVolumeSlider(value: value, position: animatableData, muted: muted, change: change)
    }
}

/// Draw a legible track even in an inactive menu bar popover. NSSlider still
/// owns pointer tracking, keyboard navigation, focus and accessibility.
private struct NativeVolumeSlider: NSViewRepresentable {
    let value, position: Float
    let muted: Bool
    let change: (Float, VolumeDrag?) -> Float?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelPalette) private var colors
    @Environment(\.colorSchemeContrast) private var contrast

    final class Control: NSSlider {
        var change: ((Float, VolumeDrag?) -> Float?)?
        private var drag: VolumeDrag?
        private var confirmed: Float = 0

        func display(_ value: Float, position: Float? = nil) {
            confirmed = value
            let level = (position ?? value) * 100
            if drag == nil && floatValue != level { floatValue = level }
            let label = "\(Int((value * 100).rounded()))%"
            if accessibilityValueDescription() != label { setAccessibilityValueDescription(label) }
        }

        override func keyDown(with event: NSEvent) {
            // Keyboard steps are relative to the confirmed volume, including
            // when the key interrupts a moving preset indicator.
            display(confirmed)
            super.keyDown(with: event)
        }

        @objc func moved() {
            let value = floatValue / 100
            if let drag { drag.move(to: value) }
            else if let actual = change?(value, nil) { display(actual) }
        }

        // Keep the route captured at mouse-down. Readbacks during tracking
        // must not pull the knob back to the last sampled pointer position.
        override func mouseDown(with event: NSEvent) {
            guard isEnabled, let change else { return }
            drag = VolumeDrag { [weak self] value, drag in
                guard let self, let actual = change(value, drag) else { drag.finish(commit: false); return }
                self.display(actual)
            }
            super.mouseDown(with: event)
            drag?.finish(commit: window?.isVisible == true && isEnabled)
            drag = nil
            display(confirmed)
        }

        func cancelDrag() { drag?.finish(commit: false) }
    }

    private struct Palette {
        let theme: PanelTheme
        let start, end, rail, detail: NSColor

        init(_ colors: PanelPalette, dark: Bool, muted: Bool, contrast: ColorSchemeContrast) {
            theme = colors.theme
            let slate = dark ? NSColor(srgbRed: 0.65, green: 0.71, blue: 0.79, alpha: 1)
                             : NSColor(srgbRed: 0.36, green: 0.42, blue: 0.50, alpha: 1)
            end = muted ? slate : NSColor(colors.accent)
            start = muted || contrast == .increased ? end : NSColor(colors.start)
            let segmented = theme == .amber || theme == .violet
            rail = end.withAlphaComponent((dark ? 0.20 : 0.14) + (segmented ? 0.09 : 0))
            detail = dark ? NSColor(colors.base) : .white
        }
    }

    private final class Track: NSSliderCell {
        override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint,
                                   in controlView: NSView, mouseIsUp flag: Bool) {
            if !flag { (controlView as? Control)?.cancelDrag() }
            super.stopTracking(last: lastPoint, current: stopPoint, in: controlView, mouseIsUp: flag)
        }

        // SwiftUI publishes every volume readback. Rebuild the AppKit
        // colors and gradients only when the appearance actually changes.
        var appearance: Appearance?
        var palette = Palette(PanelTheme.glacier.palette(.light), dark: false, muted: false, contrast: .standard) {
            didSet {
                gradient = palette.start == palette.end ? nil : NSGradient(starting: palette.start, ending: palette.end)
                if palette.theme != oldValue.theme { cachedPath = nil }
            }
        }
        private static let silver = NSGradient(starting: .white,
                                                ending: NSColor(srgbRed: 0.82, green: 0.85, blue: 0.90, alpha: 1))
        private static let shadow: NSShadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: 0.5)
            return shadow
        }()
        private lazy var gradient = NSGradient(starting: palette.start, ending: palette.end)
        private var cachedPath: (rect: NSRect, path: NSBezierPath)?

        // The silhouettes stay fixed while dragging. Clip a continuous fill to
        // the path, so even the segmented display has no discrete volume steps.
        private func trackPath(in rect: NSRect) -> NSBezierPath {
            if let cachedPath, cachedPath.rect == rect { return cachedPath.path }
            let path = NSBezierPath()
            func bar(x: CGFloat, width: CGFloat, height: CGFloat) {
                let bounds = NSRect(x: x, y: rect.midY - height / 2, width: width, height: height)
                let radius = min(width, height) / 2
                path.appendRoundedRect(bounds, xRadius: radius, yRadius: radius)
            }
            switch palette.theme {
            case .silver: bar(x: rect.minX + 4, width: rect.width - 8, height: 4)
            case .glacier: bar(x: rect.minX + 4, width: rect.width - 8, height: 10)
            case .mint: bar(x: rect.minX + 2, width: rect.width - 4, height: 16)
            case .amber, .violet:
                let wave = palette.theme == .violet
                let heights: [CGFloat] = [5, 8, 13, 18, 11, 7, 5, 9, 15, 10, 6, 4, 8, 12, 8, 5]
                let count = wave ? 48 : 32
                let pitch = (rect.width - 20) / CGFloat(count)
                let width = pitch * (wave ? 0.58 : 0.68)
                for i in 0..<count {
                    let x = rect.minX + 10 + (CGFloat(i) + 0.5) * pitch
                    bar(x: x - width / 2, width: width, height: wave ? heights[i % heights.count] : 13)
                }
            }
            cachedPath = (rect, path)
            return path
        }

        override func drawBar(inside rect: NSRect, flipped: Bool) {
            guard rect.width > 20 else { return }
            let path = trackPath(in: rect)
            palette.rail.setFill()
            path.fill()
            let bounds = path.bounds
            let end = knobRect(flipped: flipped).midX
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            path.addClip()
            let fill = NSRect(x: bounds.minX, y: bounds.minY, width: max(0, end - bounds.minX), height: bounds.height)
            guard fill.width > 0 else { return }
            if let gradient {
                gradient.draw(in: fill, angle: 0)
            } else {
                palette.end.setFill()
                fill.fill()
            }
        }

        override func drawKnob(_ rect: NSRect) {
            // The native knob rect includes asymmetric space for its shadow.
            let y = barRect(flipped: controlView?.isFlipped ?? true).midY
            func handle(_ width: CGFloat, _ height: CGFloat) -> NSBezierPath {
                let bounds = NSRect(x: rect.midX - width / 2, y: y - height / 2, width: width, height: height)
                return NSBezierPath(roundedRect: bounds, xRadius: width / 2, yRadius: width / 2)
            }
            let size: CGFloat = isHighlighted ? 20 : 18
            switch palette.theme {
            case .glacier, .silver:
                NSGraphicsContext.saveGraphicsState()
                Self.shadow.set()
                NSColor.white.setFill()
                handle(size, size).fill()
                NSGraphicsContext.restoreGraphicsState()
                if palette.theme == .glacier {
                    palette.end.setFill()
                    handle(size - 6, size - 6).fill()
                } else {
                    Self.silver?.draw(in: handle(size, size), angle: 90)
                    NSColor.black.withAlphaComponent(0.28).setStroke()
                    handle(size, size).stroke()
                }
            case .mint:
                palette.end.setFill()
                handle(16, 16).fill()
                palette.detail.setFill()
                handle(isHighlighted ? 4 : 2.5, 9).fill()
            case .amber, .violet:
                let width: CGFloat = palette.theme == .amber ? 4 : 7
                palette.detail.setFill()
                handle(width + 3, size + 4).fill()
                palette.end.setFill()
                handle(width, size + 1).fill()
            }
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

    private struct Appearance: Equatable {
        let theme: PanelTheme
        let dark, muted: Bool
        let contrast: ColorSchemeContrast
    }

    func updateNSView(_ slider: Control, context: Context) {
        slider.change = change
        let appearance = Appearance(theme: colors.theme, dark: scheme == .dark, muted: muted, contrast: contrast)
        if let cell = slider.cell as? Track, cell.appearance != appearance {
            cell.appearance = appearance
            cell.palette = Palette(colors, dark: appearance.dark, muted: muted, contrast: contrast)
            slider.needsDisplay = true
        }
        slider.display(value, position: position)
    }

    static func dismantleNSView(_ slider: Control, coordinator: ()) {
        slider.cancelDrag()
        slider.change = nil
    }
}
