import CoreGraphics
import Foundation

enum EyeStyle { case open, wide, asleep, happy, dizzy }
enum MouthStyle { case neutral, open, tiny }

/// One frame of the pet: everything the renderer needs. `PetBrain` produces these.
struct Pose {
    var facing: CGFloat = 1          // +1 faces right, -1 faces left

    // Body
    var crouch: CGFloat = 0          // 0 standing … 1 loafed on the ground
    var bob: CGFloat = 0             // lift from the walk cycle
    var bodyAngle: CGFloat = 0       // swing around the scruff, in radians
    var headAngle: CGFloat = 0
    var headDrop: CGFloat = 0
    var breath: CGFloat = 0          // -1…1
    var squash: CGFloat = 0          // below 0 flattened, above 0 stretched
    var hop: CGFloat = 0
    var airborne = false             // legs dangle instead of reaching for the ground

    // Legs, in the order [near back, near front, far back, far front]
    var legAngle: [CGFloat] = [0, 0, 0, 0]
    var legLift: [CGFloat] = [0, 0, 0, 0]
    var legStretch: CGFloat = 1

    // Tail
    var tailLift: CGFloat = 0.75     // -1 hanging … 0 straight back … 1 upright
    var tailSway: CGFloat = 0        // -1…1

    // Face
    var eyes: EyeStyle = .open
    var blink: CGFloat = 0           // 0 open … 1 shut
    var look: CGVector = .zero       // where it's looking, in screen space, length ≤ 1
    var mouth: MouthStyle = .neutral
    var blush: CGFloat = 0
    var dizzyPhase: CGFloat?         // when set, stars circle the head

    var shadow: CGFloat = 1
}

/// Something small that floats up from the pet: a heart, or a sleepy "z".
struct Particle {
    enum Kind { case heart, zee }

    var kind: Kind
    var position: CGPoint            // design units from the pet's anchor, never mirrored
    var velocity: CGVector
    var age: CGFloat = 0
    var life: CGFloat
    var size: CGFloat
    var wobble: CGFloat = 0

    var opacity: CGFloat {
        let t = age / life
        return clamp(min(t / 0.15, (1 - t) / 0.35), 0, 1)
    }
}

/// A fur colour scheme.
struct Coat {
    let id: String
    let name: String
    let fur: CGColor
    let shade: CGColor       // stripes and the legs on the far side
    let light: CGColor       // muzzle, belly, socks, tail tip
    let outline: CGColor
    let lines: CGColor       // closed eyes, drawn straight onto the fur
    let eye: CGColor
    let pink: CGColor        // nose, ears, blush
    var stripes = true       // tabby stripes on the back and forehead
    var bib = false          // tuxedo markings: white chest and a blaze between the eyes
    var sock: CGFloat = 1.6  // how far up the legs the white paws reach
    var tailTip = true
    var highlight: CGColor? = nil   // a lighter rim along the back and head (the sleek look)
    var plainFace = false    // no pale muzzle or pink nose: one colour all over the face

    static let all: [Coat] = [
        // Sleek navy-black with a cool blue sheen on its back and golden eyes. The default.
        Coat(id: "night", name: "Night", fur: color(0x232B45), shade: color(0x161B2F), light: color(0x1B2139),
             outline: color(0x0B0E1A), lines: color(0x7482B4), eye: color(0xF2D649), pink: color(0x3A4672),
             stripes: false, sock: 0, tailTip: false, highlight: color(0x3A4671), plainFace: true),
        Coat(id: "tuxedo", name: "Tuxedo", fur: color(0x2E2E37), shade: color(0x1D1D24), light: color(0xF7F5F0),
             outline: color(0x0C0C10), lines: color(0xEDEDF2), eye: color(0xC9E35B), pink: color(0xF29BB0),
             stripes: false, bib: true, sock: 6, tailTip: false),
        // All black, no white anywhere: the "light" parts are just a touch lighter than the fur.
        Coat(id: "black", name: "Black", fur: color(0x26262D), shade: color(0x18181D), light: color(0x1F1F25),
             outline: color(0x08080B), lines: color(0x777784), eye: color(0xF4C430), pink: color(0x3B3B46),
             stripes: false, sock: 0, tailTip: false, highlight: color(0x3D3D48), plainFace: true),
        Coat(id: "ginger", name: "Ginger", fur: color(0xF4A259), shade: color(0xDE8236), light: color(0xFFF3E0),
             outline: color(0x5B3A24), lines: color(0x3A2416), eye: color(0xFFFFFF), pink: color(0xF58FA5)),
        Coat(id: "grey", name: "Grey", fur: color(0xAEB6C1), shade: color(0x8891A0), light: color(0xF5F7F9),
             outline: color(0x3A414D), lines: color(0x2A2F38), eye: color(0xFFFFFF), pink: color(0xF29BAE)),
        Coat(id: "midnight", name: "Midnight", fur: color(0x45454F), shade: color(0x2F2F38), light: color(0xECECF0),
             outline: color(0x15151A), lines: color(0xF1F1F5), eye: color(0xF6E66B), pink: color(0xE88BA0)),
        Coat(id: "cream", name: "Cream", fur: color(0xFBEBD3), shade: color(0xE6CFAE), light: color(0xFFFFFF),
             outline: color(0x6B5847), lines: color(0x4A3B2E), eye: color(0xFFFFFF), pink: color(0xF5A3B5)),
        Coat(id: "bubblegum", name: "Bubblegum", fur: color(0xF8AFC9), shade: color(0xEC86AC), light: color(0xFFEAF2),
             outline: color(0x6E3552), lines: color(0x54233C), eye: color(0xFFFFFF), pink: color(0xE5527F)),
    ]

    static func with(id: String) -> Coat { all.first { $0.id == id } ?? all[0] }
}

/// Where each body part ends up for a given pose, in design units.
/// The origin is the spot on the ground between the paws, y points up, and the pet faces +x.
/// (The renderer mirrors the whole thing when the pet faces left.)
struct Rig {
    static let canvas = CGSize(width: 150, height: 150)   // the pet's window
    static let anchor = CGPoint(x: 75, y: 36)             // where the origin sits inside that window
                                                          // (room below for a dangling tail when carried)
    static let scruff = CGPoint(x: 6, y: 32)              // the body swings around this point
    static let headRest = CGPoint(x: 18, y: 37)
    static let headRadii = CGSize(width: 13.5, height: 12.5)
    static let pawRadius: CGFloat = 3

    struct Leg {
        var hip: CGPoint
        var paw: CGPoint
        var isFar: Bool
    }

    let bodyCenter: CGPoint
    let bodyRadii: CGSize
    let bodyAngle: CGFloat
    let headCenter: CGPoint
    let headAngle: CGFloat
    let tailRoot: CGPoint
    let legs: [Leg]          // in drawing order, far side first

    init(_ pose: Pose) {
        let drop = pose.crouch * 8.5 - pose.bob
        let pivot = CGPoint(x: Rig.scruff.x, y: Rig.scruff.y - drop)
        let angle = pose.bodyAngle
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x, y: y - drop).rotated(by: angle, around: pivot)
        }

        let breath = 0.5 * pose.breath
        // A long, slim body with the head held up in front: sleek rather than round.
        bodyRadii = CGSize(width: 25 + pose.crouch * 2, height: 10.5 + breath + pose.crouch * 1.5)
        bodyCenter = place(-6, 23 + breath)
        bodyAngle = angle
        headCenter = place(Rig.headRest.x - pose.crouch * 1.5,
                           Rig.headRest.y - pose.crouch * 3 - pose.headDrop + breath)
        headAngle = pose.headAngle
        tailRoot = place(-29, 26)

        // (hip position, index into the pose's leg arrays, far side?)
        let layout: [(x: CGFloat, index: Int, isFar: Bool)] = [
            (-18, 2, true), (12, 3, true), (-23, 0, false), (7, 1, false),
        ]
        var legs: [Leg] = []
        for entry in layout {
            let hip = place(entry.x, 17)
            let swing = pose.legAngle[entry.index]
            let length: CGFloat
            if pose.airborne {
                length = 12 * pose.legStretch
            } else {
                // Reach for the ground, so planted paws stay planted while the body bobs.
                length = max(0, (hip.y - Rig.pawRadius - pose.legLift[entry.index]) / max(cos(swing), 0.5))
            }
            let paw = CGPoint(x: hip.x + length * sin(swing), y: hip.y - length * cos(swing))
            legs.append(Leg(hip: hip, paw: paw, isFar: entry.isFar))
        }
        self.legs = legs
    }

    /// A rough "is this point on the pet?" test, used to decide when the window should catch clicks.
    func contains(_ point: CGPoint) -> Bool {
        let pad: CGFloat = 3

        let hx = (point.x - headCenter.x) / (Rig.headRadii.width + pad)
        let hy = (point.y - headCenter.y) / (Rig.headRadii.height + pad + 4)   // a bit extra for the ears
        if hx * hx + hy * hy <= 1 { return true }

        let local = point.rotated(by: -bodyAngle, around: bodyCenter)
        let bx = (local.x - bodyCenter.x) / (bodyRadii.width + pad)
        let by = (local.y - bodyCenter.y) / (bodyRadii.height + pad)
        if bx * bx + by * by <= 1 { return true }

        return legs.contains { distance(from: point, toSegment: $0.hip, $0.paw) <= Rig.pawRadius + pad }
    }
}
