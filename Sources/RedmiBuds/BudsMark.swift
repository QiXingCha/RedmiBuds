import CoreGraphics

/// Shared 1024-point, y-up drawing coordinates for the app icon, the menu
/// template and devices without a model-specific illustration.
enum BudsMark {
    static let earbud: CGPath = {
        let p = CGMutablePath()
        p.move(to: .init(x: -106, y: 2))
        p.addCurve(to: .init(x: 1, y: 113), control1: .init(x: -106, y: 69), control2: .init(x: -64, y: 113))
        p.addCurve(to: .init(x: 138, y: 7), control1: .init(x: 71, y: 113), control2: .init(x: 138, y: 74))
        p.addCurve(to: .init(x: 58, y: -91), control1: .init(x: 138, y: -48), control2: .init(x: 116, y: -91))
        p.addLine(to: .init(x: 28, y: -91))
        p.addQuadCurve(to: .init(x: 6, y: -113), control: .init(x: 6, y: -91))
        p.addLine(to: .init(x: 6, y: -292))
        p.addCurve(to: .init(x: -106, y: -292), control1: .init(x: 6, y: -367), control2: .init(x: -106, y: -367))
        p.closeSubpath()
        return p
    }()

    static func transform(side: CGFloat, small: Bool) -> CGAffineTransform {
        CGAffineTransform(translationX: 512 + side * (small ? 171 : 158), y: 615)
            .scaledBy(x: -side, y: 1).rotated(by: -0.236).scaledBy(x: 1.04, y: 1.04)
    }

    static func capsule(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
               cornerWidth: width / 2, cornerHeight: width / 2, transform: nil)
    }

    static func pulse(_ index: Int, small: Bool) -> CGPath {
        let h: CGFloat = index == 0 ? 144 : 76
        let x = 512 + (small ? 72 : 62) * CGFloat(index)
        let w: CGFloat = small ? 50 : 40
        return capsule(x - w/2, 397 - h/2, w, h)
    }

    static func symbol(small: Bool) -> CGPath {
        let pair = CGMutablePath()
        for side: CGFloat in [-1, 1] {
            let pose = transform(side: side, small: small)
            pair.addPath(earbud, transform: pose)
            let w: CGFloat = small ? 48 : 34
            pair.addPath(capsule(-w/2, -37, w, 74),
                         transform: pose.translatedBy(x: -33, y: 29).rotated(by: -0.2))
        }
        return pair
    }
}
