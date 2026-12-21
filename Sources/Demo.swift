import AppKit
import ImageIO

/// The animated demo for the README: Mieze --render-demo demo.gif
/// A short scripted morning, played through the real brain and renderer, so it always shows the cat as she is.
@MainActor
enum Demo {
    private static let size = CGSize(width: 760, height: 260)
    private static let scale: CGFloat = 1.6                 // design units → GIF pixels
    private static let floorY: CGFloat = 58

    private struct Line {
        var from: CGFloat
        var to: CGFloat
        var text: String
    }

    static func render(to path: String) -> Bool {
        let world = World(floorY: floorY, minX: 0, maxX: size.width, topY: size.height + 400)
        let brain = PetBrain(start: CGPoint(x: 190, y: size.height + 30), world: world, seed: 11)
        brain.scale = scale
        brain.hour = 8                                       // a lively morning
        brain.drop(at: CGPoint(x: 190, y: size.height + 30))

        // What happens when, in seconds.
        var events: [(time: CGFloat, run: () -> Void)] = [
            (1.4, { brain.comeHere(to: 560) }),
            (5.2, { brain.startJump() }),
            (7.4, { brain.pet() }),
            (10.2, { brain.nap() }),
        ]
        let lines = [
            Line(from: 3.6, to: 5.1, text: "Guten Morgen! ☀️"),
            Line(from: 7.5, to: 10.0, text: "Zeit für Deutsch! 🇩🇪"),
            Line(from: 12.4, to: 14.4, text: "Nap time… 😴"),
        ]

        let fps: CGFloat = 15, steps = 2              // simulate at 30 Hz, keep every second frame
        let length: CGFloat = 14.6
        let dt = 1 / (fps * CGFloat(steps))
        let frames = Int(length * fps)
        guard let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "com.compuserve.gif" as CFString,
                                                                frames, nil)
        else { return false }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary

        var time: CGFloat = 0
        for _ in 0..<frames {
            for _ in 0..<steps {
                time += dt
                while let next = events.first, next.time <= time {
                    events.removeFirst()
                    next.run()
                }
                // The pointer hovers ahead of the cat, so she looks where she's going.
                let pointer = CGPoint(x: brain.position.x + brain.facing * 220, y: floorY + 150)
                brain.update(dt: dt, pointer: pointer, world: world)
            }
            guard let ctx = makeContext() else { return false }
            drawBackground(ctx)
            drawCat(ctx, brain)
            if let line = lines.first(where: { time >= $0.from && time < $0.to }) {
                drawBubble(ctx, line.text, above: brain)
            }
            guard let image = ctx.makeImage() else { return false }
            CGImageDestinationAddImage(destination, image, frameProperties)
        }
        return CGImageDestinationFinalize(destination)
    }

    private static func makeContext() -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// A soft sky, and a Dock for her to walk along.
    private static func drawBackground(_ ctx: CGContext) {
        ctx.setFillColor(color(0xCDEBF7))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(color(0xBFE3F2))
        for x in stride(from: CGFloat(12), to: size.width, by: 24) {          // a faint dotted pattern
            for y in stride(from: CGFloat(12), to: size.height, by: 24) {
                ctx.fill(CGRect(x: x, y: y, width: 3, height: 3))
            }
        }
        let dock = CGRect(x: 40, y: 10, width: size.width - 80, height: floorY - 14)
        ctx.addPath(CGPath(roundedRect: dock, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setFillColor(color(0xFFFFFF, alpha: 0.55))
        ctx.fillPath()
        let icons: [UInt32] = [0x5B8DEF, 0x48C774, 0xF5A623, 0xEF5B5B, 0x9B6BDF, 0x3CC5C9, 0xF27BB0, 0x8D99AE]
        let side: CGFloat = 30
        let gap = (dock.width - CGFloat(icons.count) * side) / CGFloat(icons.count + 1)
        for (i, hex) in icons.enumerated() {
            let rect = CGRect(x: dock.minX + gap + CGFloat(i) * (side + gap), y: dock.midY - side / 2, width: side, height: side)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
            ctx.setFillColor(color(hex))
            ctx.fillPath()
        }
    }

    private static func drawCat(_ ctx: CGContext, _ brain: PetBrain) {
        guard let image = PetRenderer.pixelImage(pose: brain.pose, coat: Coat.all[0], particles: brain.particles) else { return }
        let origin = CGPoint(x: (brain.position.x - Rig.anchor.x * scale).rounded(), y: (brain.position.y - Rig.anchor.y * scale).rounded())
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(origin: origin, size: CGSize(width: Rig.canvas.width * scale, height: Rig.canvas.height * scale)))
        ctx.restoreGState()
    }

    private static func drawBubble(_ ctx: CGContext, _ text: String, above brain: PetBrain) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 17, weight: .semibold),
                                                         .foregroundColor: NSColor(white: 0.1, alpha: 1)]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        let head = CGPoint(x: brain.position.x + 17 * brain.facing * scale, y: brain.position.y + 66 * scale)
        var body = CGRect(x: head.x - textSize.width / 2 - 14, y: head.y + 10, width: textSize.width + 28, height: textSize.height + 14)
        body.origin.x = min(max(body.minX, 8), size.width - body.width - 8)
        body.origin.y = min(body.minY, size.height - body.height - 6)

        let path = CGMutablePath()
        path.addRoundedRect(in: body, cornerWidth: 12, cornerHeight: 12)
        let tipX = min(max(head.x, body.minX + 16), body.maxX - 16)
        path.move(to: CGPoint(x: tipX - 8, y: body.minY + 1))
        path.addLine(to: CGPoint(x: tipX, y: body.minY - 9))
        path.addLine(to: CGPoint(x: tipX + 8, y: body.minY + 1))
        ctx.addPath(path)
        ctx.setFillColor(color(0xFFFFFF))
        ctx.fillPath()
        ctx.addRoundedRectOutline(body)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        string.draw(at: CGPoint(x: body.minX + 14, y: body.minY + 7))
        NSGraphicsContext.restoreGraphicsState()
    }
}

private extension CGContext {
    func addRoundedRectOutline(_ rect: CGRect) {
        addPath(CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil))
        setStrokeColor(color(0x1F1F24))
        setLineWidth(2)
        strokePath()
    }
}
