import AppKit

enum MenuSymbol {
    static let offline = make(connected: false)
    static let online = make(connected: true)

    private static func make(connected: Bool) -> NSImage {
        let pair = BudsMark.symbol(small: true)
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { rect in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.saveGState()
            defer { g.restoreGState() }
            g.translateBy(x: rect.midX, y: rect.midY)
            g.scaleBy(x: 0.027, y: 0.029)
            g.translateBy(x: -512, y: -501)
            g.setFillColor(NSColor.black.cgColor)
            g.addPath(pair)
            g.fillPath(using: .evenOdd)
            if connected {
                for i in -1...1 { g.addPath(BudsMark.pulse(i, small: true)) }
                g.fillPath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Redmi Buds"
        return image
    }
}
