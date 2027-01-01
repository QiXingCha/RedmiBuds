import Foundation

/// One clock drives opening and connection. A late connection adds the orbit
/// to the current pose, never resetting the hinge or dropping the earbuds.
public struct Choreography: Equatable {
    public enum Phase: Equatable { case waiting, connecting, connected, preview }
    public private(set) var began: Double?
    public private(set) var turn: Double?
    public private(set) var linked: Double?

    public init() {}

    public mutating func show(_ phase: Phase, at time: Double, new: Bool) {
        if new || began == nil {
            began = time
            turn = nil
            linked = nil
        }
        if phase != .waiting && turn == nil { turn = max(time, (began ?? time) + 1.08) }
        if phase == .connected || phase == .preview {
            if linked == nil { linked = max(time, (turn ?? time) + 0.88) }
        }
    }

    public mutating func stop() { self = Self() }

    public func playing(at now: Double) -> Bool {
        guard let began else { return false }
        return now < began + 2.20 || turn.map { now < $0 + 2.0 } == true
            || linked.map { now < $0 + 0.94 } == true
    }

    public func pose(at now: Double) -> BudsPose {
        BudsPose(open: now - (began ?? now), orbit: turn.map { now - $0 } ?? -1,
                 success: linked.map { now - $0 } ?? -1)
    }
}

public struct BudsPose {
    public let lid: Float
    public let left: SIMD4<Float>
    public let right: SIMD4<Float>
    public let scale: Float
    public let focus: Float
    public let yaw: Float
    public let pitch: Float
    public let glow: Float
    public let light: Float

    // Millimetres and radians. Origin at the lid seam, +Y up, +Z toward viewer.
    init(open: Double, orbit: Double, success: Double) {
        func ramp(_ t: Double, _ a: Double, _ b: Double) -> Float {
            let q = Float(max(0, min(1, (t-a)/(b-a))))
            return q*q*(3 - 2*q)
        }
        func arch(_ t: Double, _ a: Double, _ b: Double) -> Float {
            let s = sin(Float.pi * Float(max(0, min(1, (t-a)/(b-a)))))
            return s*s
        }
        let opened = ramp(open, 0.12, 0.82)
        let rise = ramp(open, 0.54, 1.46)
        let bow = arch(orbit, 0.04, 1.94)
        let pulse = arch(success, 0, 0.92)
        lid = opened * 1.798 + arch(open, 0.47, 0.98) * 0.065
        yaw = -0.78 + 1.07 * ramp(open, -0.24, 1.19)
             - 0.31 * ramp(open, 1.0, 2.2)
             - 0.5 * bow + 0.08 * arch(orbit, 1.34, 2)
        pitch = 0.19 + 0.16 * arch(open, 0, 1.4) + 0.055 * rise
        scale = 72 + 10.5 * rise + 4.5 * bow
        focus = -3.25 + 3.55 * opened + 4.3 * rise + 1.15 * bow
        glow = pulse
        light = ramp(success, 0, 0.22)
        func pod(_ delay: Double, _ right: Bool) -> SIMD4<Float> {
            let t = open - delay
            let lift = ramp(t, 0.63, 1.35)
            // Lift vertically until the charge contacts have cleared the well.
            let stretch = ramp(t, 1.085, 1.65)
            let rotate = ramp(orbit, 0.07 + delay, 1.76 + delay)
            let angle = 2 * Float.pi * rotate - stretch * (right ? 0.34 : 0.21)
            let height = 3.4 + (right ? 26.8 : 21.6) * lift + 1.75 * arch(t, 1.07, 1.6)
            let y = height + bow * 3.5 + pulse * 0.7
            let x = 15.55 + stretch * 2.30 + bow * 5.8
            return SIMD4(x, y, 0.8 + stretch * 5.0 + bow * 1.35, angle)
        }
        left = pod(0.105, false)
        right = pod(0, true)
    }

    public func uniforms(width: Int, height: Int, samples: Int) -> [SIMD4<Float>] {
        func pair(_ angle: Float, _ tilt: Float) -> SIMD4<Float> {
            SIMD4(cos(angle), sin(angle), cos(tilt), sin(tilt))
        }
        return [
            SIMD4(Float(width), Float(height), scale, focus),
            pair(yaw, -pitch), pair(lid, 0), left, right,
            pair(-left.w, -0.15 * min(1, max(0, (left.y-20.2)/4.8))),
            pair(-right.w, -0.21 * min(1, max(0, (right.y-20.2)/10))),
            SIMD4(glow, light, Float(samples), 0)
        ]
    }
}
