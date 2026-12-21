import CoreGraphics
import Foundation

/// Draws the pet. In pixel mode the same shapes are drawn without antialiasing into a tiny bitmap,
/// which the screen then scales up with hard edges: a pixel-art look that is also very cheap to draw.
enum PetRenderer {
    /// Design units per art pixel in pixel mode.
    static let pixelUnits: CGFloat = 2.5

    private static var pixel = false
    private static var line: CGFloat { pixel ? pixelUnits : 1.8 }
    /// A line width that never drops below one art pixel in pixel mode.
    private static func width(_ w: CGFloat) -> CGFloat { pixel ? max(w, pixelUnits) : w }

    private static let ink = color(0x2B2320)
    private static let white = color(0xFFFFFF)

    /// The pet as a small pixel-art image the size of the canvas divided by `pixelUnits`.
    static func pixelImage(pose: Pose, coat: Coat, particles: [Particle]) -> CGImage? {
        let w = Int((Rig.canvas.width / pixelUnits).rounded())
        let h = Int((Rig.canvas.height / pixelUnits).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        draw(pose: pose, coat: coat, particles: particles, in: ctx, scale: 1 / pixelUnits, pixel: true)
        return ctx.makeImage()
    }

    /// Draws into a context whose origin is the bottom-left corner of the pet's canvas.
    static func draw(pose: Pose, coat: Coat, particles: [Particle], in ctx: CGContext, scale: CGFloat, pixel: Bool = false) {
        Self.pixel = pixel
        defer { Self.pixel = false }
        let rig = Rig(pose)

        ctx.saveGState()
        ctx.setShouldAntialias(!pixel)
        ctx.translateBy(x: Rig.anchor.x * scale, y: Rig.anchor.y * scale)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setLineCap(pixel ? .square : .round)
        ctx.setLineJoin(.round)

        if pose.shadow > 0.01 {
            let halfWidth = 27 * (1 - pose.squash * 0.5) * (1 - pose.hop * 0.03)
            ctx.setFillColor(color(0x000000, alpha: 0.17 * pose.shadow))
            ctx.fillEllipse(in: CGRect(x: -halfWidth, y: -3.5, width: halfWidth * 2, height: 7))
        }

        ctx.saveGState()
        ctx.scaleBy(x: pose.facing, y: 1)
        ctx.translateBy(x: 0, y: pose.hop)
        ctx.scaleBy(x: 1 - pose.squash * 0.55, y: 1 + pose.squash)
        ctx.setLineCap(.round)
        drawTail(ctx, rig, pose, coat)
        drawLegs(ctx, rig, pose, coat)
        drawBody(ctx, rig, coat)
        drawHead(ctx, rig, pose, coat)
        ctx.restoreGState()

        if let phase = pose.dizzyPhase {
            drawStars(ctx, above: CGPoint(x: rig.headCenter.x * pose.facing, y: rig.headCenter.y), phase: phase)
        }
        for particle in particles { drawParticle(ctx, particle) }
        ctx.restoreGState()
    }

    // MARK: - Body parts

    private static func drawTail(_ ctx: CGContext, _ rig: Rig, _ pose: Pose, _ coat: Coat) {
        let root = rig.tailRoot
        let rise = clamp(pose.tailLift, -1, 1) * 1.3 + 0.12      // angle above "straight back"
        let sway = clamp(pose.tailSway, -1, 1)
        let length: CGFloat = 31
        let along = CGPoint(x: -cos(rise), y: sin(rise))
        let across = CGPoint(x: sin(rise), y: cos(rise))
        let hook = rise + 0.55 + sway * 0.45                      // the tip curls a little further

        var tip = CGPoint(x: root.x + along.x * length + across.x * sway * 5,
                          y: root.y + along.y * length + across.y * sway * 5)
        var c1 = CGPoint(x: root.x - cos(rig.bodyAngle) * 12, y: root.y - sin(rig.bodyAngle) * 12)
        var c2 = CGPoint(x: tip.x + cos(hook) * 10, y: tip.y - sin(hook) * 10)
        if !pose.airborne {
            // Lie on the ground rather than poke through it.
            let ground: CGFloat = 3.4
            tip.y = max(tip.y, ground)
            c1.y = max(c1.y, ground)
            c2.y = max(c2.y, ground)
        }

        let tailWidth: CGFloat = pixel ? 5.5 : 4.8
        func stroke(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ paint: CGColor, _ lineWidth: CGFloat) {
            ctx.move(to: p0)
            ctx.addCurve(to: p3, control1: p1, control2: p2)
            ctx.setStrokeColor(paint)
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
        }
        stroke(root, c1, c2, tip, coat.outline, tailWidth + line)
        stroke(root, c1, c2, tip, coat.fur, tailWidth - line)
        if coat.tailTip {
            let end = cubicTail(root, c1, c2, tip, from: 0.76)
            stroke(end.0, end.1, end.2, end.3, coat.light, tailWidth - line)
        }
    }

    private static func drawLegs(_ ctx: CGContext, _ rig: Rig, _ pose: Pose, _ coat: Coat) {
        if !pose.airborne && pose.crouch > 0.85 { return }       // tucked under the loaf
        let legWidth = Rig.pawRadius * 2
        for leg in rig.legs {
            func stroke(from start: CGPoint, _ paint: CGColor, _ lineWidth: CGFloat) {
                ctx.move(to: start)
                ctx.addLine(to: leg.paw)
                ctx.setStrokeColor(paint)
                ctx.setLineWidth(lineWidth)
                ctx.strokePath()
            }
            stroke(from: leg.hip, coat.outline, legWidth + line)
            stroke(from: leg.hip, leg.isFar ? coat.shade : coat.fur, legWidth - line)

            // White paws (dimmer on the far side, for a bit of depth).
            let dx = leg.hip.x - leg.paw.x, dy = leg.hip.y - leg.paw.y
            let length = max(hypot(dx, dy), 0.001)
            let sock = min(coat.sock, length)
            let ankle = CGPoint(x: leg.paw.x + dx / length * sock, y: leg.paw.y + dy / length * sock)
            stroke(from: ankle, leg.isFar ? blend(coat.light, coat.shade, 0.12) : coat.light, legWidth - line)
        }
    }

    private static func drawBody(_ ctx: CGContext, _ rig: Rig, _ coat: Coat) {
        let rx = rig.bodyRadii.width, ry = rig.bodyRadii.height
        let shape = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)

        ctx.saveGState()
        ctx.translateBy(x: rig.bodyCenter.x, y: rig.bodyCenter.y)
        ctx.rotate(by: rig.bodyAngle)

        ctx.setFillColor(coat.highlight ?? coat.fur)
        ctx.fillEllipse(in: shape)

        ctx.saveGState()
        ctx.addEllipse(in: shape)
        ctx.clip()
        if coat.highlight != nil {
            // The fur is the body shape nudged down and back, leaving a lit rim along the spine and shoulders.
            ctx.setFillColor(coat.fur)
            ctx.fillEllipse(in: shape.offsetBy(dx: -2.5, dy: -3.5))
        }
        ctx.setFillColor(coat.light)
        ctx.fillEllipse(in: CGRect(x: -12, y: -ry - 7, width: 34, height: 12))            // belly
        if coat.bib {
            ctx.fillEllipse(in: CGRect(x: 6, y: -ry - 4, width: 24, height: ry * 1.55))    // white chest
        }
        if coat.stripes {
            ctx.setStrokeColor(coat.shade)
            ctx.setLineWidth(width(2.6))
            for x in [-15, -8, -1] as [CGFloat] {
                ctx.move(to: CGPoint(x: x, y: ry + 2))
                ctx.addLine(to: CGPoint(x: x - 1.5, y: ry - 8))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        ctx.setStrokeColor(coat.outline)
        ctx.setLineWidth(line)
        ctx.strokeEllipse(in: shape)
        ctx.restoreGState()
    }

    private static func drawHead(_ ctx: CGContext, _ rig: Rig, _ pose: Pose, _ coat: Coat) {
        let rx = Rig.headRadii.width, ry = Rig.headRadii.height
        // The context is mirrored when the pet faces left, so mirror the gaze back into head space.
        let gaze = CGVector(dx: pose.look.dx * pose.facing, dy: pose.look.dy)
        // Sliding the face across the skull reads as the head turning toward what it's watching.
        let turn = CGVector(dx: gaze.dx * 1.6, dy: gaze.dy * 1.1)

        ctx.saveGState()
        ctx.translateBy(x: rig.headCenter.x, y: rig.headCenter.y)
        ctx.rotate(by: rig.headAngle)

        // Tall, pointed ears.
        drawEar(ctx, coat, CGPoint(x: -12.5, y: 4), CGPoint(x: -10.5 - turn.dx * 0.5, y: 22), CGPoint(x: -2.5, y: 11))
        drawEar(ctx, coat, CGPoint(x: 3.5, y: 11.5), CGPoint(x: 11.5 - turn.dx * 0.5, y: 22), CGPoint(x: 13, y: 3.5))

        let skull = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
        ctx.setFillColor(coat.highlight ?? coat.fur)
        ctx.fillEllipse(in: skull)

        ctx.saveGState()
        ctx.addEllipse(in: skull)
        ctx.clip()
        if coat.highlight != nil {
            ctx.setFillColor(coat.fur)                                                  // lit at the top and back of the head
            ctx.fillEllipse(in: skull.offsetBy(dx: 2.5, dy: -3))
        }
        ctx.translateBy(x: turn.dx, y: turn.dy)
        ctx.setFillColor(coat.light)
        if !coat.plainFace {
            ctx.fillEllipse(in: CGRect(x: -2.8, y: -11, width: 12.5, height: 8.2))          // muzzle
        }
        if coat.bib {
            let blaze = CGMutablePath()                                                 // white stripe up the nose
            blaze.move(to: CGPoint(x: 1.2, y: -4.5))
            blaze.addLine(to: CGPoint(x: 5.2, y: -4.5))
            blaze.addLine(to: CGPoint(x: 3.2, y: 3))
            blaze.closeSubpath()
            ctx.addPath(blaze)
            ctx.fillPath()
        }
        if coat.stripes {
            ctx.setStrokeColor(coat.shade)
            ctx.setLineWidth(width(2.2))
            for (x, bottom) in [(-0.5, 8.5), (2.8, 7), (6.1, 8.5)] as [(CGFloat, CGFloat)] {
                ctx.move(to: CGPoint(x: x, y: ry + 3))
                ctx.addLine(to: CGPoint(x: x, y: bottom))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        ctx.setStrokeColor(coat.outline)
        ctx.setLineWidth(line)
        ctx.strokeEllipse(in: skull)

        ctx.translateBy(x: turn.dx, y: turn.dy)
        if pose.blush > 0.01 && !coat.plainFace {
            ctx.setFillColor(coat.pink.copy(alpha: 0.55 * pose.blush) ?? coat.pink)
            ctx.fillEllipse(in: CGRect(x: -8.5, y: -6.5, width: 4.6, height: 2.8))
            ctx.fillEllipse(in: CGRect(x: 9.6, y: -6.5, width: 4.6, height: 2.8))
        }
        // The face sits toward the front of the head: a three-quarter view.
        drawEye(ctx, CGPoint(x: -1.6, y: 0.5), pose, coat, gaze)
        drawEye(ctx, CGPoint(x: 7.8, y: 0.5), pose, coat, gaze)
        drawMuzzle(ctx, pose, coat)
        ctx.restoreGState()
    }

    private static func drawEar(_ ctx: CGContext, _ coat: Coat, _ a: CGPoint, _ tip: CGPoint, _ b: CGPoint) {
        let outer = CGMutablePath()
        outer.move(to: a)
        outer.addLine(to: tip)
        outer.addLine(to: b)
        outer.closeSubpath()
        ctx.addPath(outer)
        ctx.setFillColor(coat.fur)
        ctx.fillPath()

        // Inside (pink, or a lighter tone on the sleek coats): the same triangle shrunk toward its middle.
        let middle = CGPoint(x: (a.x + b.x + tip.x) / 3, y: (a.y + b.y + tip.y) / 3)
        func inner(_ p: CGPoint) -> CGPoint { CGPoint(x: mix(middle.x, p.x, 0.5), y: mix(middle.y, p.y, 0.5)) }
        ctx.move(to: inner(a))
        ctx.addLine(to: inner(tip))
        ctx.addLine(to: inner(b))
        ctx.closePath()
        ctx.setFillColor(coat.highlight ?? coat.pink)
        ctx.fillPath()

        ctx.addPath(outer)
        ctx.setStrokeColor(coat.outline)
        ctx.setLineWidth(line)
        ctx.strokePath()
    }

    private static func drawEye(_ ctx: CGContext, _ c: CGPoint, _ pose: Pose, _ coat: Coat, _ gaze: CGVector) {
        ctx.setStrokeColor(coat.lines)
        ctx.setLineWidth(width(1.4))

        switch pose.eyes {
        case .asleep:                                             // ‿
            ctx.move(to: CGPoint(x: c.x - 3.6, y: c.y + 0.4))
            ctx.addQuadCurve(to: CGPoint(x: c.x + 3.6, y: c.y + 0.4), control: CGPoint(x: c.x, y: c.y - 3.4))
            ctx.strokePath()

        case .happy:                                              // ⌒
            ctx.move(to: CGPoint(x: c.x - 3.6, y: c.y - 1.4))
            ctx.addQuadCurve(to: CGPoint(x: c.x + 3.6, y: c.y - 1.4), control: CGPoint(x: c.x, y: c.y + 3.8))
            ctx.strokePath()

        case .dizzy:                                              // ×
            let d: CGFloat = pixel ? 3.2 : 2.7
            ctx.move(to: CGPoint(x: c.x - d, y: c.y - d))
            ctx.addLine(to: CGPoint(x: c.x + d, y: c.y + d))
            ctx.move(to: CGPoint(x: c.x - d, y: c.y + d))
            ctx.addLine(to: CGPoint(x: c.x + d, y: c.y - d))
            ctx.strokePath()

        case .open where pixel, .wide where pixel:
            // Drawn straight onto the art-pixel grid so they stay crisp at any head angle.
            let openness = 1 - clamp(pose.blink, 0, 1)
            let device = c.applying(ctx.ctm)                         // (convertToDeviceSpace flips y in bitmaps)
            let x = device.x.rounded(.down), y = device.y.rounded(.down)
            ctx.saveGState()
            ctx.concatenate(ctx.ctm.inverted())                     // now one unit is one art pixel
            if openness < 0.5 {
                ctx.setFillColor(coat.lines)
                ctx.fill(CGRect(x: x - (coat.plainFace ? 0 : 1), y: y, width: coat.plainFace ? 1 : 2, height: 1))
            } else if coat.plainFace {
                // Sleek coats: a small upright golden eye, taller when startled.
                ctx.setFillColor(coat.eye)
                let tall: CGFloat = pose.eyes == .wide ? 3 : 2
                ctx.fill(CGRect(x: x, y: y - 1 + (pose.look.dy > 0.5 ? 1 : 0), width: 1, height: tall))
            } else {
                // Two pixels square, with a one-pixel pupil in the corner it's looking toward.
                ctx.setFillColor(coat.eye)
                ctx.fill(CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                if pose.eyes == .open {
                    ctx.setFillColor(ink)
                    let column: CGFloat = pose.look.dx * pose.facing < -0.3 ? -1 : 0
                    ctx.fill(CGRect(x: x + column * pose.facing - (pose.facing < 0 ? 1 : 0) + (pose.facing < 0 ? 1 : 0),
                                    y: y - (pose.look.dy > 0.45 ? 0 : 1), width: 1, height: 1))
                }
            }
            ctx.restoreGState()

        case .open, .wide:
            let wide = pose.eyes == .wide
            let rx: CGFloat = wide ? 3.9 : 3.6
            let fullHeight: CGFloat = wide ? 4.6 : 4.2
            let openness = 1 - clamp(pose.blink, 0, 1)
            if openness < 0.2 {
                ctx.move(to: CGPoint(x: c.x - rx + 0.6, y: c.y))
                ctx.addLine(to: CGPoint(x: c.x + rx - 0.6, y: c.y))
                ctx.strokePath()
                return
            }
            let ry = fullHeight * openness
            let socket = CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)

            ctx.saveGState()
            ctx.addEllipse(in: socket)
            ctx.clip()
            ctx.setFillColor(coat.eye)
            ctx.fill(socket)
            let pupil: CGFloat = wide ? 1.4 : 2.0
            let center = CGPoint(x: c.x + gaze.dx * (rx - pupil - 0.3),
                                 y: c.y + gaze.dy * (fullHeight - pupil * 1.15 - 0.3))
            ctx.setFillColor(ink)
            ctx.fillEllipse(in: CGRect(x: center.x - pupil, y: center.y - pupil * 1.15, width: pupil * 2, height: pupil * 2.3))
            ctx.setFillColor(white)
            ctx.fillEllipse(in: CGRect(x: center.x + pupil * 0.15, y: center.y + pupil * 0.3, width: pupil * 0.62, height: pupil * 0.62))
            ctx.restoreGState()

            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: socket)
        }
    }

    private static func drawMuzzle(_ ctx: CGContext, _ pose: Pose, _ coat: Coat) {
        let nose = CGPoint(x: 3.1, y: -4.6)
        let chin = CGPoint(x: nose.x, y: nose.y - 2.0)

        if pixel && coat.plainFace {                              // the sleek coats only show a mouth when it's open
            if pose.mouth == .open {
                ctx.setFillColor(color(0xC2405E))
                ctx.fill(CGRect(x: nose.x - pixelUnits * 0.5, y: nose.y - pixelUnits * 1.5, width: pixelUnits, height: pixelUnits))
            }
            return
        }
        if pixel {
            let u = pixelUnits
            ctx.setFillColor(coat.pink)                                           // nose: two pixels
            ctx.fill(CGRect(x: nose.x - u, y: nose.y - u * 0.5, width: 2 * u, height: u))
            if pose.mouth != .neutral {                                           // at this size a closed mouth is just implied
                ctx.setFillColor(pose.mouth == .open ? color(0xC2405E) : ink)
                ctx.fill(CGRect(x: nose.x - u * 0.5, y: nose.y - u * 2, width: u, height: u))
            }
            return
        }

        switch pose.mouth {
        case .open:
            let mouth = CGRect(x: chin.x - 1.9, y: chin.y - 3.4, width: 3.8, height: 3.7)
            ctx.setFillColor(coat.pink)
            ctx.fillEllipse(in: mouth)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(0.9)
            ctx.strokeEllipse(in: mouth)
        case .tiny:
            ctx.setFillColor(ink)
            ctx.fillEllipse(in: CGRect(x: chin.x - 1.1, y: chin.y - 2.6, width: 2.2, height: 2.6))
        case .neutral:
            break
        }

        ctx.setStrokeColor(ink)
        ctx.setLineWidth(1.1)
        ctx.move(to: CGPoint(x: nose.x, y: nose.y - 0.8))
        ctx.addLine(to: chin)
        if pose.mouth != .tiny {
            ctx.addQuadCurve(to: CGPoint(x: chin.x - 3.4, y: chin.y - 0.2), control: CGPoint(x: chin.x - 1.7, y: chin.y - 2.3))
            ctx.move(to: chin)
            ctx.addQuadCurve(to: CGPoint(x: chin.x + 3.4, y: chin.y - 0.2), control: CGPoint(x: chin.x + 1.7, y: chin.y - 2.3))
        }
        ctx.strokePath()

        let tip = CGMutablePath()
        tip.move(to: CGPoint(x: nose.x - 1.7, y: nose.y + 0.9))
        tip.addLine(to: CGPoint(x: nose.x + 1.7, y: nose.y + 0.9))
        tip.addLine(to: CGPoint(x: nose.x, y: nose.y - 1.0))
        tip.closeSubpath()
        ctx.addPath(tip)
        ctx.setFillColor(coat.pink)
        ctx.fillPath()
        ctx.addPath(tip)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(0.8)
        ctx.strokePath()

        ctx.setStrokeColor(coat.outline.copy(alpha: 0.55) ?? coat.outline)
        ctx.setLineWidth(0.8)
        for side in [-1, 1] as [CGFloat] {
            let near = nose.x + side * 7.5, far = nose.x + side * 15.5
            ctx.move(to: CGPoint(x: near, y: nose.y - 0.6))
            ctx.addLine(to: CGPoint(x: far, y: nose.y + 1.2))
            ctx.move(to: CGPoint(x: near, y: nose.y - 2.6))
            ctx.addLine(to: CGPoint(x: far, y: nose.y - 4.2))
        }
        ctx.strokePath()
    }

    // MARK: - Extras

    private static func drawStars(_ ctx: CGContext, above head: CGPoint, phase: CGFloat) {
        let grow: CGFloat = pixel ? 1.6 : 1
        for i in 0..<3 {
            let orbit = phase * 5 + CGFloat(i) * 2 * .pi / 3
            let center = CGPoint(x: head.x + cos(orbit) * 14, y: head.y + 20 + sin(orbit) * 4)
            let star = CGMutablePath()
            for k in 0..<10 {
                let radius: CGFloat = (k % 2 == 0 ? 3.4 : 1.5) * grow
                let a = CGFloat(k) * .pi / 5 + .pi / 2 + phase * 3
                let point = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
                if k == 0 { star.move(to: point) } else { star.addLine(to: point) }
            }
            star.closeSubpath()
            ctx.addPath(star)
            ctx.setFillColor(color(0xFFD84D))
            ctx.fillPath()
            if !pixel {
                ctx.addPath(star)
                ctx.setStrokeColor(color(0x8A6100))
                ctx.setLineWidth(0.9)
                ctx.strokePath()
            }
        }
    }

    private static func drawParticle(_ ctx: CGContext, _ particle: Particle) {
        let opacity = particle.opacity
        guard opacity > 0.01 else { return }
        let grow: CGFloat = pixel ? 1.4 : 1

        ctx.saveGState()
        ctx.setAlpha(pixel ? (opacity > 0.4 ? 1 : 0) : opacity)        // pixel art blinks out instead of fading
        ctx.translateBy(x: particle.position.x, y: particle.position.y)

        switch particle.kind {
        case .heart:
            let size = particle.size * grow * (0.6 + 0.4 * min(1, particle.age / 0.18))    // pops in
            ctx.scaleBy(x: size, y: size)
            let heart = CGMutablePath()
            heart.move(to: CGPoint(x: 0, y: -0.95))
            heart.addCurve(to: CGPoint(x: -1, y: 0.3), control1: CGPoint(x: -0.45, y: -0.6), control2: CGPoint(x: -1, y: -0.2))
            heart.addCurve(to: CGPoint(x: 0, y: 0.5), control1: CGPoint(x: -1, y: 1.0), control2: CGPoint(x: -0.2, y: 1.0))
            heart.addCurve(to: CGPoint(x: 1, y: 0.3), control1: CGPoint(x: 0.2, y: 1.0), control2: CGPoint(x: 1, y: 1.0))
            heart.addCurve(to: CGPoint(x: 0, y: -0.95), control1: CGPoint(x: 1, y: -0.2), control2: CGPoint(x: 0.45, y: -0.6))
            heart.closeSubpath()
            ctx.addPath(heart)
            ctx.setFillColor(color(0xFF5C8A))
            ctx.fillPath()
            if !pixel {
                ctx.addPath(heart)
                ctx.setStrokeColor(color(0x8E2148))
                ctx.setLineWidth(1.0 / size)
                ctx.strokePath()
            }

        case .zee:
            let size = particle.size * (pixel ? 2.4 : 1) * (0.7 + 0.8 * particle.age / particle.life)   // grows as it drifts
            ctx.scaleBy(x: size, y: size)
            func stroke(_ paint: CGColor, _ lineWidth: CGFloat) {
                ctx.move(to: CGPoint(x: -0.7, y: 0.8))
                ctx.addLine(to: CGPoint(x: 0.7, y: 0.8))
                ctx.addLine(to: CGPoint(x: -0.7, y: -0.8))
                ctx.addLine(to: CGPoint(x: 0.7, y: -0.8))
                ctx.setStrokeColor(paint)
                ctx.setLineWidth(lineWidth)
                ctx.strokePath()
            }
            if pixel {
                stroke(white, pixelUnits / size)
            } else {
                stroke(color(0x26324A, alpha: 0.8), 2.7 / size)
                stroke(white, 1.3 / size)
            }
        }
        ctx.restoreGState()
    }
}
