import AppKit
import ImageIO

/// Offscreen renders: contact sheets of the poses (for checking the artwork) and the app icon.
@MainActor
enum Preview {
    struct Cell {
        var label: String
        var pose: Pose
        var coat = Coat.all[0]
        var particles: [Particle] = []
        var dark: Bool?               // nil alternates light and dark like a checkerboard
        var pixel = true
    }

    private static let zees = [
        Particle(kind: .zee, position: CGPoint(x: 30, y: 44), velocity: .zero, age: 0.6, life: 2.8, size: 2.6),
        Particle(kind: .zee, position: CGPoint(x: 38, y: 60), velocity: .zero, age: 1.7, life: 2.8, size: 2.6),
    ]
    private static let hearts = [
        Particle(kind: .heart, position: CGPoint(x: 2, y: 68), velocity: .zero, age: 0.4, life: 1.3, size: 5.5),
        Particle(kind: .heart, position: CGPoint(x: 26, y: 78), velocity: .zero, age: 0.6, life: 1.3, size: 4.5),
        Particle(kind: .heart, position: CGPoint(x: 13, y: 94), velocity: .zero, age: 0.8, life: 1.3, size: 5),
    ]

    private static func makeBrain() -> PetBrain {
        PetBrain(start: .zero, world: World(floorY: 0, minX: -2000, maxX: 2000, topY: 2000), seed: 1)
    }

    /// Every pose, small: Mieze --render-sheet out.png
    static func renderSheet(to path: String) -> Bool {
        let brain = makeBrain()
        var cells: [Cell] = []

        cells.append(Cell(label: "idle", pose: brain.previewPose(.idle)))
        cells.append(Cell(label: "idle · looks up-left", pose: brain.previewPose(.idle, look: CGVector(dx: -0.7, dy: 0.7))))
        cells.append(Cell(label: "idle · looks right", pose: brain.previewPose(.idle, look: CGVector(dx: 1, dy: -0.1))))
        cells.append(Cell(label: "idle · blink", pose: brain.previewPose(.idle, blink: 1)))
        cells.append(Cell(label: "idle · facing left", pose: brain.previewPose(.idle, look: CGVector(dx: -0.8, dy: 0.2), facing: -1)))
        cells.append(Cell(label: "loaf", pose: brain.previewPose(.loaf)))
        for step in 0..<4 {
            cells.append(Cell(label: "walk \(step + 1)/4", pose: brain.previewPose(.walk, gait: CGFloat(step) / 4 + 0.08)))
        }
        cells.append(Cell(label: "sleep", pose: brain.previewPose(.sleep), particles: zees))
        cells.append(Cell(label: "happy", pose: brain.previewPose(.happy, time: 0.18), particles: hearts))
        for step in 0..<4 {
            cells.append(Cell(label: "run \(step + 1)/4", pose: brain.previewPose(.run, gait: CGFloat(step) / 4 + 0.08)))
        }
        cells.append(Cell(label: "held", pose: brain.previewPose(.held, tilt: 0.85)))
        cells.append(Cell(label: "held · swung back", pose: brain.previewPose(.held, tilt: 0.3)))
        cells.append(Cell(label: "held · swung forward", pose: brain.previewPose(.held, tilt: 1.35)))
        cells.append(Cell(label: "falling", pose: brain.previewPose(.fall, tilt: -0.2)))
        cells.append(Cell(label: "morning stretch", pose: brain.previewPose(.stretch, time: 0.6)))
        cells.append(Cell(label: "sleepy yawn", pose: brain.previewPose(.idle, time: 1.2, yawning: true)))
        cells.append(Cell(label: "jump · wind-up", pose: brain.previewPose(.jump, time: 0.2)))
        cells.append(Cell(label: "jump · rising", pose: brain.previewPose(.jump, time: 0.45)))
        cells.append(Cell(label: "jump · coming down", pose: brain.previewPose(.jump, time: 0.8)))
        var squashed = brain.previewPose(.land)
        squashed.squash = -0.36
        cells.append(Cell(label: "landing", pose: squashed))
        cells.append(Cell(label: "dizzy", pose: brain.previewPose(.land, time: 0.4, dizzy: true)))
        cells.append(Cell(label: "happy · facing left", pose: brain.previewPose(.happy, time: 0.5, facing: -1), particles: hearts))
        cells.append(Cell(label: "sleep · facing left", pose: brain.previewPose(.sleep, facing: -1)))
        for pixel in [true, false] {
            for coat in Coat.all {
                let pose = brain.previewPose(.idle, look: CGVector(dx: 0.4, dy: 0.3))
                cells.append(Cell(label: coat.name + (pixel ? " · pixel" : " · smooth"), pose: pose, coat: coat, pixel: pixel))
            }
        }
        return renderGrid(cells, zoom: 1.5, columns: 6, to: path)
    }

    /// A few poses, large: Mieze --render-closeup out.png
    static func renderCloseup(to path: String) -> Bool {
        let brain = makeBrain()
        let cells = [
            Cell(label: "idle", pose: brain.previewPose(.idle, look: CGVector(dx: 0.5, dy: 0.3)), dark: false),
            Cell(label: "walk", pose: brain.previewPose(.walk, gait: 0.33), dark: true),
            Cell(label: "happy", pose: brain.previewPose(.happy, time: 0.18), particles: hearts, dark: false),
            Cell(label: "sleep", pose: brain.previewPose(.sleep), particles: zees, dark: true),
            Cell(label: "held", pose: brain.previewPose(.held, tilt: 0.85), dark: false),
            Cell(label: "dizzy", pose: brain.previewPose(.land, time: 0.4, dizzy: true), dark: true),
        ]
        return renderGrid(cells, zoom: 3.5, columns: 3, to: path)
    }

    /// The PNGs that `iconutil` turns into AppIcon.icns: Mieze --render-icon Some.iconset
    static func renderIconSet(to directory: String) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }
        let pose = makeBrain().previewPose(.idle, look: CGVector(dx: 0.45, dy: 0.3))
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                guard let ctx = makeContext(width: pixels, height: pixels) else { return false }
                drawIcon(in: ctx, size: CGFloat(pixels), pose: pose)
                let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
                guard writePNG(ctx, to: directory + "/" + name) else { return false }
            }
        }
        return true
    }

    // MARK: - Drawing

    private static func renderGrid(_ cells: [Cell], zoom: CGFloat, columns: Int, to path: String) -> Bool {
        let labelHeight: CGFloat = 20
        let cellWidth = (Rig.canvas.width * zoom).rounded()
        let cellHeight = (Rig.canvas.height * zoom).rounded() + labelHeight
        let rows = (cells.count + columns - 1) / columns
        guard let ctx = makeContext(width: Int(cellWidth) * columns, height: Int(cellHeight) * rows) else { return false }

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        defer { NSGraphicsContext.current = previous }

        for (index, cell) in cells.enumerated() {
            let column = index % columns, row = index / columns
            let frame = CGRect(x: CGFloat(column) * cellWidth, y: CGFloat(rows - 1 - row) * cellHeight,
                               width: cellWidth, height: cellHeight)
            let dark = cell.dark ?? ((column + row) % 2 == 1)

            ctx.saveGState()
            ctx.clip(to: frame)
            ctx.setFillColor(dark ? color(0x2A2D34) : color(0xECEFF3))
            ctx.fill(frame)
            ctx.setFillColor(dark ? color(0x3A3E47) : color(0xD3D9E0))            // the floor
            ctx.fill(CGRect(x: frame.minX, y: frame.minY, width: cellWidth, height: Rig.anchor.y * zoom))
            ctx.translateBy(x: frame.minX, y: frame.minY)
            drawPet(cell.pose, cell.coat, cell.particles, in: ctx, zoom: zoom, pixel: cell.pixel)
            ctx.restoreGState()

            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: dark ? NSColor(white: 1, alpha: 0.8) : NSColor(white: 0, alpha: 0.65),
            ]
            (cell.label as NSString).draw(at: CGPoint(x: frame.minX + 8, y: frame.maxY - 17), withAttributes: attributes)
        }
        return writePNG(ctx, to: path)
    }

    private static func drawIcon(in ctx: CGContext, size: CGFloat, pose: Pose) {
        let inset = size * 0.1
        let plate = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let corner = plate.width * 0.225

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: plate, cornerWidth: corner, cornerHeight: corner, transform: nil))
        ctx.clip()
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let sky = CGGradient(colorsSpace: space, colors: [color(0xD6EEFF), color(0x8FC0F4)] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
        }
        ctx.setFillColor(color(0x86D194))                                           // grass
        ctx.fill(CGRect(x: plate.minX, y: plate.minY, width: plate.width, height: plate.height * 0.21))

        // Sit the pet on the grass, sized to fill most of the plate.
        let zoom = plate.width * 0.0098
        ctx.translateBy(x: plate.midX + 6 * zoom - Rig.anchor.x * zoom,
                        y: plate.minY + plate.height * 0.17 - Rig.anchor.y * zoom)
        drawPet(pose, Coat.all[0], [], in: ctx, zoom: zoom, pixel: true)
        ctx.restoreGState()
    }

    private static func drawPet(_ pose: Pose, _ coat: Coat, _ particles: [Particle], in ctx: CGContext, zoom: CGFloat, pixel: Bool) {
        guard pixel else {
            PetRenderer.draw(pose: pose, coat: coat, particles: particles, in: ctx, scale: zoom)
            return
        }
        guard let image = PetRenderer.pixelImage(pose: pose, coat: coat, particles: particles) else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: Rig.canvas.width * zoom, height: Rig.canvas.height * zoom))
        ctx.restoreGState()
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func writePNG(_ ctx: CGContext, to path: String) -> Bool {
        guard let image = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                "public.png" as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
