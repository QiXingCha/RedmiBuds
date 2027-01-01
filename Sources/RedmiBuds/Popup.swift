import AppKit
import SwiftUI
import BudsCore

private final class FloatingCard: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class CardHost: NSHostingView<BudsCard> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class Popup {
    let model = CardModel()
    private typealias Presentation = (window: FloatingCard, surface: NSView)
    private var presentation: Presentation?
    private var expiry: DispatchWorkItem?
    private var connectedDeadline: TimeInterval?
    private var generation = 0
    private(set) var visible = false
    var upperRight: Bool { UserDefaults.standard.bool(forKey: "upperRight") }
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private let margin: CGFloat = 28
    var onTiming: ((Double) -> Void)?
    #if DEBUG
    var cardSize: NSSize { presentation?.surface.bounds.size ?? .zero }
    var cardWindow: NSWindow? { presentation?.window }
    var motionSample: (CGFloat, Float, NSPoint, Bool) {
        guard let (window, surface) = presentation else { return (0, 0, .zero, false) }
        let layer = surface.layer?.presentation()
        return (layer?.transform.m42 ?? 0, layer?.opacity ?? -1, window.frame.origin, window.isVisible)
    }
    #endif

    private func makePresentation(size: NSSize) -> Presentation {
        // Leave room for the shadow and motion inside a fixed, transparent
        // panel. WindowServer never has to reposition it frame by frame.
        let card = NSRect(origin: NSPoint(x: margin, y: margin), size: size)
        let bounds = card.insetBy(dx: -margin, dy: -margin)
        let window = FloatingCard(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        let surface = NSView(frame: card)
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.hasShadow = false
        window.backgroundColor = .clear
        window.animationBehavior = .none
        window.isMovableByWindowBackground = false
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        let root = NSView(frame: bounds)
        root.wantsLayer = true
        surface.wantsLayer = true
        let host = CardHost(rootView: BudsCard(model: model))
        host.sizingOptions = []
        host.frame = surface.bounds
        host.autoresizingMask = [.width, .height]
        surface.addSubview(host)
        root.addSubview(surface)
        window.contentView = root
        window.setContentSize(bounds.size)
        let layer = surface.layer
        layer?.masksToBounds = false
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        layer?.shadowRadius = 12
        layer?.shadowOpacity = 0.22
        return (window, surface)
    }

    func present(_ mode: CardMode, battery: CardBattery = .init(), timeout: Double? = nil) {
        let start = CACurrentMediaTime()
        guard let screen = NSScreen.screens.first(where: {
            $0.frame.contains(NSEvent.mouseLocation)
        }) ?? NSScreen.main else { return }
        generation += 1
        let reduced = self.reduced
        let size = mode.isNotice ? BudsCard.noticeSize : BudsCard.size
        let resize = presentation?.surface.bounds.size != size
        let changing = visible && !resize && !reduced && !mode.isGuide && !model.mode.isGuide
        model.animate(mode, new: !visible || resize || model.mode.isPreview, reduced: reduced)
        withAnimation(changing ? .easeOut(duration: 0.16) : nil) {
            if model.mode != mode { model.mode = mode }
            if model.battery != battery { model.battery = battery }
        }
        // Build the host with the requested mode, avoiding an initial layout
        // of the full card when only a small battery notice is needed.
        if presentation == nil { presentation = makePresentation(size: size) }
        guard let (window, surface) = presentation else { return }
        window.title = model.title
        expiry?.cancel()
        connectedDeadline = mode == .connected ? timeout.map { start + $0 } : nil
        if let timeout {
            if mode == .connected { scheduleBatteryDismissal() }
            else { dismissAfter(timeout) }
        }
        guard !visible || resize, let layer = surface.layer else { return }
        let area = screen.visibleFrame
        if surface.bounds.size != size {
            // Shrink the actual panel as well as its content. Transparent
            // space above a notice must not intercept clicks in other apps.
            let card = NSRect(origin: NSPoint(x: margin, y: margin), size: size)
            window.setContentSize(card.insetBy(dx: -margin, dy: -margin).size)
            surface.frame = card
        }
        if resize {
            let radius = mode.isNotice ? 24.0 : BudsCard.radius
            layer.shadowPath = CGPath(roundedRect: surface.bounds, cornerWidth: radius,
                                      cornerHeight: radius, transform: nil)
        }
        let right = upperRight
        let x = right ? area.maxX - size.width - 20 : area.midX - size.width/2
        let y = right ? area.maxY - size.height - 18 : area.minY + min(64, area.height * 0.08)
        window.setFrameOrigin(NSPoint(x: round(x) - margin, y: round(y) - margin))
        window.ignoresMouseEvents = false
        visible = true
        let from = window.isVisible ? layer.presentation()?.opacity ?? 0 : 0
        let motion = !reduced
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.opacity = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = max(from, 0.08)
        fade.toValue = 1
        fade.duration = motion ? 0.115 : 0.09
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "appear")
        if motion && from < 0.5 {
            let rise = CABasicAnimation(keyPath: "transform")
            let slide = CATransform3DMakeTranslation(0, right ? 13 : -16, 0)
            rise.fromValue = NSValue(caTransform3D: CATransform3DScale(slide, 0.965, 0.965, 1))
            rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            rise.duration = 0.235
            rise.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 0.82, 0.24, 1)
            let fps = Float(max(60, screen.maximumFramesPerSecond))
            rise.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: fps, preferred: fps)
            layer.add(rise, forKey: "rise")
        }
        window.orderFrontRegardless()
        CATransaction.commit()
        onTiming?((CACurrentMediaTime() - start) * 1000)
    }

    func updateBattery(_ battery: CardBattery) {
        guard visible, model.battery != battery,
              model.mode == .connected || model.mode == .nearby || model.mode == .connecting else { return }
        let wasReading = model.battery.state == .reading
        withAnimation(reduced ? nil : .easeOut(duration: 0.16)) {
            model.battery = battery
        }
        if wasReading != (battery.state == .reading) { scheduleBatteryDismissal() }
    }

    // A direct read can take two four-second attempts. Bound the wait, then
    // give a late result time to be seen without prolonging fast connections.
    private func scheduleBatteryDismissal() {
        guard let connectedDeadline else { return }
        let remaining = connectedDeadline - CACurrentMediaTime()
        dismissAfter(model.battery.state == .reading ? 12 : max(remaining, 3.5))
    }

    func dismissAfter(_ seconds: Double) {
        expiry?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.visible, let window = self.presentation?.window else { return }
            if window.frame.insetBy(dx: self.margin, dy: self.margin).contains(NSEvent.mouseLocation) {
                self.dismissAfter(1.5)
            } else { self.hide() }
        }
        expiry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func hide() {
        guard visible, let (window, surface) = presentation, let layer = surface.layer else { return }
        visible = false
        generation += 1
        let token = generation
        expiry?.cancel()
        expiry = nil
        connectedDeadline = nil
        window.ignoresMouseEvents = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = 0.13
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                // A reopen during the fade reuses the same window. Only
                // tear down the host after the final dismissal completes.
                self.presentation?.window.close()
                self.presentation?.window.contentView = nil
                self.presentation = nil
                self.model.stopAnimation()
                if self.model.mode == .connecting { self.model.mode = .idle }
                self.model.battery = CardBattery()
            }
        }
        layer.opacity = 0
        layer.add(fade, forKey: "appear")
        CATransaction.commit()
    }
}
