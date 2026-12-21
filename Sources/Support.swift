import CoreGraphics
import Foundation

/// A tiny seedable random generator (SplitMix64), so the pet's behaviour can be replayed in tests.
struct Dice {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    static func fresh() -> Dice { Dice(seed: UInt64.random(in: UInt64.min...UInt64.max)) }

    private mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / 9_007_199_254_740_992 }
    mutating func range(_ low: CGFloat, _ high: CGFloat) -> CGFloat { low + (high - low) * unit() }
    mutating func chance(_ probability: CGFloat) -> Bool { unit() < probability }
}

func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, low), high) }
func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

/// How far to move toward a target this frame so the motion looks the same at any frame rate.
func approach(rate: CGFloat, dt: CGFloat) -> CGFloat { 1 - exp(-rate * dt) }

extension CGPoint {
    func rotated(by angle: CGFloat, around pivot: CGPoint) -> CGPoint {
        let s = sin(angle), c = cos(angle)
        let dx = x - pivot.x, dy = y - pivot.y
        return CGPoint(x: pivot.x + dx * c - dy * s, y: pivot.y + dx * s + dy * c)
    }
}

func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
    let abx = b.x - a.x, aby = b.y - a.y
    let lengthSquared = abx * abx + aby * aby
    var t: CGFloat = 0
    if lengthSquared > 0 {
        t = clamp(((point.x - a.x) * abx + (point.y - a.y) * aby) / lengthSquared, 0, 1)
    }
    return hypot(point.x - (a.x + abx * t), point.y - (a.y + aby * t))
}

/// The part of a cubic Bézier curve that comes after parameter `t`, as four new control points.
func cubicTail(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint,
               from t: CGFloat) -> (CGPoint, CGPoint, CGPoint, CGPoint) {
    func between(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: mix(a.x, b.x, t), y: mix(a.y, b.y, t))
    }
    let a = between(p0, p1), b = between(p1, p2), c = between(p2, p3)
    let d = between(a, b), e = between(b, c)
    return (between(d, e), e, c, p3)
}

/// A colour part-way between two others.
func blend(_ a: CGColor, _ b: CGColor, _ t: CGFloat) -> CGColor {
    guard let x = a.components, let y = b.components, x.count >= 3, y.count >= 3 else { return a }
    return CGColor(srgbRed: mix(x[0], y[0], t), green: mix(x[1], y[1], t), blue: mix(x[2], y[2], t), alpha: 1)
}

/// An sRGB colour from a hex value like 0xF4A259.
func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}
