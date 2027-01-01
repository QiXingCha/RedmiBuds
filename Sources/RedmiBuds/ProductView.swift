import AppKit
import SwiftUI
import MetalKit
import BudsCore

/// SwiftUI only hands over a timeline when the connection changes. The display
/// link drives the Metal surface directly, without invalidating the whole card.
struct ProductView: NSViewRepresentable {
    let renderer: ProductRenderer
    let sequence: Choreography

    func makeNSView(context: Context) -> ProductSurface { ProductSurface(renderer) }

    func updateNSView(_ view: ProductSurface, context: Context) {
        view.play(sequence)
    }

    static func dismantleNSView(_ view: ProductSurface, coordinator: ()) {
        view.isPaused = true
        view.delegate = nil
    }
}

final class ProductSurface: MTKView, MTKViewDelegate {
    private let renderer: ProductRenderer
    private let slots = DispatchSemaphore(value: 2)
    private var sequence = Choreography()
    private var samples = 2
    private var lastWidth = 0
    private var frames = 0

    #if DEBUG
    static var frameTimes: [Double]?
    #endif

    init(_ renderer: ProductRenderer) {
        self.renderer = renderer
        super.init(frame: NSRect(x: 0, y: 0, width: 268, height: 204), device: renderer.device)
        isPaused = true
        enableSetNeedsDisplay = false
        framebufferOnly = true
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColorMake(0,0,0,0)
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        (layer as? CAMetalLayer)?.allowsNextDrawableTimeout = true
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("表面由代码创建") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    func play(_ newValue: Choreography) {
        guard newValue != sequence else { return }
        if newValue.began != sequence.began { frames = 0 }
        sequence = newValue
        if window != nil { startLink() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { isPaused = true }
        else if sequence.began != nil { startLink() }
    }

    private func startLink() {
        let hz = window?.screen?.maximumFramesPerSecond ?? 60
        preferredFramesPerSecond = max(60, min(hz, 120))
        isPaused = false
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if size.width > 0, Int(size.width) != lastWidth, sequence.began != nil, window != nil {
            lastWidth = Int(size.width)
            isPaused = false
        }
    }

    func draw(in view: MTKView) {
        guard let window, window.isVisible, sequence.began != nil else {
            if frames > 0 { isPaused = true }
            return
        }
        guard slots.wait(timeout: .now()) == .success else { return }
        let now = CACurrentMediaTime()
        let last = !sequence.playing(at: now)
        guard let drawable = view.currentDrawable,
              let cmd = renderer.encode(sequence.pose(at: now), to: drawable.texture,
                                        samples: last ? 4 : samples) else {
            slots.signal()
            return
        }
        #if DEBUG
        Self.frameTimes?.append(now)
        #endif
        frames += 1
        let checkBudget = frames == 12 || frames == 36
        let budget = 1.0 / Double(preferredFramesPerSecond)
        cmd.addCompletedHandler { [weak self, slots] buffer in
            slots.signal()
            if checkBudget, buffer.gpuEndTime - buffer.gpuStartTime > budget * 0.82 {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.samples > 1 { self.samples = 1 }
                    else { self.preferredFramesPerSecond = 60 }
                }
            }
        }
        cmd.present(drawable)
        cmd.commit()
        // Leave the last frame on the layer. A new state restarts the link.
        if last { isPaused = true }
    }
}
