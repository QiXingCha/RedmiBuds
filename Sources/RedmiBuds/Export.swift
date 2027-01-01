#if DEBUG
import AppKit
import SwiftUI
import Metal
import BudsCore

extension View {
    func previewSurface(_ appearance: ColorScheme) -> some View {
        background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, appearance)
            .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }
}

/// Use a real hosting view so AppKit controls (pickers, sliders and toggles)
/// appear in the snapshots. The window stays entirely off screen.
@MainActor
func withPanelPreview<Content: View>(_ content: Content, dark: Bool,
                                     render: (NSView) throws -> Void) rethrows {
    let view = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor))
        .environment(\.controlActiveState, .key))
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    try render(view)
}

@MainActor
func savePanelFrame(_ view: NSView, to url: URL) throws {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        throw CocoaError(.fileWriteUnknown)
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: url)
}

/// Render the exact preview surface and card at deterministic instants.
/// This does not read the screen, the Bluetooth controller or any audio.
@MainActor
func exportMotion(to folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let renderer = try ProductRenderer()
    let w = 540, h = 408
    let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                       width: w, height: h, mipmapped: false)
    spec.storageMode = .shared
    spec.usage = [.renderTarget]
    guard let texture = renderer.device.makeTexture(descriptor: spec) else { throw ProductRenderer.Failure.noDevice }
    let color = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                            space: color, bitmapInfo: info)!
    var tour = Choreography()
    tour.show(.preview, at: 0, new: true)
    for index in 0..<252 {
        try autoreleasepool {
            let time = Double(index)/60
            let card = CardModel()
            card.mode = .preview
            let cmd = renderer.encode(tour.pose(at: time), to: texture, samples: 4)!
            cmd.commit()
            cmd.waitUntilCompleted()
            if let error = cmd.error { throw error }
            texture.getBytes(context.data!, bytesPerRow: 4*w, from: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0)
            card.exportedPose = NSImage(cgImage: context.makeImage()!, size: NSSize(width: w/2, height: h/2))
            let progress = 1.0 - pow(1 - min(1,time / 0.235), 3)
            let scene = ZStack {
                LinearGradient(colors: [Color(red: 0.32, green: 0.55, blue: 0.75),
                                        Color(red: 0.71, green: 0.83, blue: 0.91),
                                        Color(red: 0.48, green: 0.63, blue: 0.81)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                BudsCard(model: card)
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
                    .scaleEffect(0.965 + 0.035 * progress)
                    .offset(y: (1-progress)*16)
                    .opacity(1 - pow(1 - min(1,time / 0.115), 2))
            }.frame(width: 418, height: 430).environment(\.colorScheme, .light)
            let snapshot = ImageRenderer(content: scene)
            snapshot.scale = 2
            guard let cg = snapshot.cgImage,
                  let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: folder.appendingPathComponent(String(format: "preview%03d.png", index)))
        }
    }
}
#endif
