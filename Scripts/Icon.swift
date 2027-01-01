import AppKit
import SwiftUI

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func makeIcon(_ pixels: Int) throws -> Data {
    let scale = CGFloat(pixels) / 1024
    guard let g = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                           bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    g.scaleBy(x: scale, y: scale)
    func inside(_ path: CGPath, _ draw: () -> Void) {
        g.saveGState()
        g.addPath(path)
        g.clip()
        draw()
        g.restoreGState()
    }
    func shadow(_ path: CGPath, _ y: CGFloat, _ blur: CGFloat, _ ink: CGColor, _ fill: CGColor) {
        g.saveGState()
        g.setShadow(offset: .init(width: 0, height: -y * scale), blur: blur * scale, color: ink)
        g.setFillColor(fill)
        g.addPath(path)
        g.fillPath()
        g.restoreGState()
    }
    func gradient(_ colors: [CGColor], _ x: CGFloat, _ y: CGFloat, _ xx: CGFloat, _ yy: CGFloat) {
        g.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
            start: .init(x: x, y: y), end: .init(x: xx, y: yy),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ ink: Int, _ opacity: CGFloat) {
        let center = CGPoint(x: x, y: y)
        let blend = CGGradient(colorsSpace: space, colors: [color(ink, opacity), color(ink, 0)] as CFArray,
                               locations: nil)!
        g.drawRadialGradient(blend, startCenter: center, startRadius: 0, endCenter: center,
                             endRadius: radius, options: [])
    }

    let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)
        .path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath
    shadow(tile, 12, 19, color(0x0c1230, 0.28), color(0x414454))
    inside(tile) {
        gradient([color(0x303649), color(0x171d2c), color(0x080b14)], 420, 945, 600, 90)
        glow(325, 1010, 610, 0xa4e9ff, 0.14)
        glow(560, 92, 515, 0x056879, 0.24)
        if pixels >= 64 {
            g.saveGState()
            g.addPath(tile)
            g.setLineWidth(11)
            g.replacePathWithStrokedPath()
            g.clip()
            gradient([color(0xffffff, 0.69), color(0xffffff, 0.04), color(0xffffff, 0.27)], 300, 930, 660, 95)
            g.restoreGState()
        }

        // Leave at least one pixel between stems and enough room for the pulse.
        let small = pixels <= 32
        for s in -1...1 {
            let wave = BudsMark.pulse(s, small: small)
            let x = wave.boundingBox.midX
            shadow(wave, 0, 25, color(0x46fedb, 0.30), color(0x26acc8))
            inside(wave) { gradient([color(0x8affce), color(0x11e6d9), color(0x23bcff)], x, 467, x, 323) }
        }

        for side: CGFloat in [-1, 1] {
            g.saveGState()
            g.concatenate(BudsMark.transform(side: side, small: small))
            let earbud = BudsMark.earbud
            shadow(earbud, 12, 22, color(0x09121d, 0.33), color(0xcbdce7))
            inside(earbud) {
                gradient([color(0xffffff), color(0xffffff), color(0xcbdce7)], -56, 103, 64, -330)
            }
            g.translateBy(x: -33, y: 29)
            g.rotate(by: -0.2)
            let w: CGFloat = small ? 44 : 34
            shadow(BudsMark.capsule(-w/2, -37, w, 74), 3, 2, color(0xffffff, 0.68), color(0x09121d))
            g.restoreGState()
        }
    }
    guard let image = g.makeImage(),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    return data
}

@main
enum IconGenerator {
    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for factor in 1...2 {
                let suffix = factor == 2 ? "@2x" : ""
                try makeIcon(size * factor).write(to: dir.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
            }
        }
    }
}
