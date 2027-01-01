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
    private var placedAtRight = false
    private(set) var visible = false
    var upperRight: Bool { UserDefaults.standard.bool(forKey: "upperRight") }
    private let reduceMotion: () -> Bool
    private let margin: CGFloat = 28
    var onTiming: ((Double) -> Void)?

    init(reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.reduceMotion = reduceMotion
    }

    #if DEBUG
    var cardSize: NSSize { presentation?.surface.bounds.size ?? .zero }
    var cardWindow: NSWindow? { presentation?.window }
    var motionStart: CGFloat? {
        let move = presentation?.surface.layer?.animation(forKey: "motion") as? CABasicAnimation
        return (move?.fromValue as? NSValue)?.caTransform3DValue.m42
    }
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
        let reduced = reduceMotion()
        let size = mode.isNotice ? BudsCard.noticeSize : BudsCard.size
        let resize = presentation?.surface.bounds.size != size
        let changing = visible && !resize && !reduced && !mode.isGuide && !model.mode.isGuide
        // A dismissal can be cancelled before the host is torn down. Keep
        // the product at its current pose when reopening the same live card.
        let restart = resize || model.mode.isPreview || (!visible && model.mode != mode)
        model.animate(mode, new: restart, reduced: reduced)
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
        placedAtRight = right
        let x = right ? area.maxX - size.width - 20 : area.midX - size.width/2
        let y = right ? area.maxY - size.height - 18 : area.minY + min(64, area.height * 0.08)
        window.setFrameOrigin(NSPoint(x: round(x) - margin, y: round(y) - margin))
        window.ignoresMouseEvents = false
        visible = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transition(layer, showing: true, fresh: !window.isVisible, reduced: reduced, screen: screen)
        window.orderFrontRegardless()
        CATransaction.commit()
        onTiming?((CACurrentMediaTime() - start) * 1000)
    }

    // Both directions begin at the displayed values, even if the opposite
    // animation hasn't finished. Only the surface moves, never the window.
    private func transition(_ layer: CALayer, showing: Bool, fresh: Bool = false,
                            reduced: Bool, screen: NSScreen?) {
        let current = fresh ? nil : layer.presentation()
        let opacity = current?.opacity ?? (fresh ? 0.08 : layer.opacity)
        let transform = current?.transform ?? CATransform3DIdentity
        layer.opacity = showing ? 1 : 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = layer.opacity
        fade.duration = reduced ? 0.09 : (showing ? 0.115 : 0.13)
        fade.timingFunction = CAMediaTimingFunction(name: showing ? .easeOut : .easeIn)
        layer.add(fade, forKey: "fade")
        guard !reduced else {
            layer.removeAnimation(forKey: "motion")
            return
        }

        let amount: CGFloat = showing ? 1 : 0.5
        let offset = CATransform3DMakeTranslation(0, (placedAtRight ? 13 : -16) * amount, 0)
        let scale = 1 - 0.035 * amount
        let away = CATransform3DScale(offset, scale, scale, 1)
        let start = fresh ? away : transform
        let end = showing ? CATransform3DIdentity : away
        guard !CATransform3DEqualToTransform(start, end) else {
            layer.removeAnimation(forKey: "motion")
            return
        }
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: start)
        move.toValue = NSValue(caTransform3D: end)
        move.duration = showing ? (fresh ? 0.235 : 0.17) : fade.duration
        move.timingFunction = showing ? CAMediaTimingFunction(controlPoints: 0.20, 0.82, 0.24, 1)
                                      : CAMediaTimingFunction(name: .easeIn)
        let fps = Float(max(60, screen?.maximumFramesPerSecond ?? 60))
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: fps, preferred: fps)
        layer.add(move, forKey: "motion")
    }

    func updateBattery(_ battery: CardBattery) {
        guard visible, model.battery != battery,
              model.mode == .connected || model.mode == .nearby || model.mode == .connecting else { return }
        let wasReading = model.battery.state == .reading
        withAnimation(reduceMotion() ? nil : .easeOut(duration: 0.16)) {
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
        transition(layer, showing: false, reduced: reduceMotion(), screen: window.screen)
        CATransaction.commit()
    }
}
