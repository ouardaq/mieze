import AppKit

// MARK: - Speech bubble

private final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The rounded white bubble with a little tail pointing at the cat.
private final class BubbleView: NSView {
    var tailUp = false
    var tailX: CGFloat = 0
    var onClick: (() -> Void)?
    static let tail: CGFloat = 8

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let t = Self.tail
        let body = tailUp
            ? NSRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - t - 2)
            : NSRect(x: 1, y: t + 1, width: bounds.width - 2, height: bounds.height - t - 2)
        let path = NSBezierPath(roundedRect: body, xRadius: 10, yRadius: 10)
        let x = min(max(tailX, body.minX + 14), body.maxX - 14)
        let tail = NSBezierPath()
        if tailUp {
            tail.move(to: NSPoint(x: x - 7, y: body.maxY - 1))
            tail.line(to: NSPoint(x: x, y: bounds.maxY - 1))
            tail.line(to: NSPoint(x: x + 7, y: body.maxY - 1))
        } else {
            tail.move(to: NSPoint(x: x - 7, y: body.minY + 1))
            tail.line(to: NSPoint(x: x, y: 1))
            tail.line(to: NSPoint(x: x + 7, y: body.minY + 1))
        }
        tail.close()
        path.append(tail)
        NSColor.white.setFill()
        path.fill()
        NSColor(white: 0.12, alpha: 1).setStroke()
        path.lineWidth = 2
        path.stroke()
        NSColor.white.setFill()                              // hide the outline where the tail joins
        let seam = tailUp ? NSRect(x: x - 6, y: body.maxY - 3, width: 12, height: 4)
                          : NSRect(x: x - 6, y: body.minY - 1, width: 12, height: 4)
        seam.fill()
    }
}

/// A speech bubble that floats over the cat's head and follows it around.
final class SpeechBubble {
    private let panel: BubblePanel
    private let view = BubbleView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var hideAt: TimeInterval = .infinity
    private let maxTextWidth: CGFloat = 260

    var isVisible: Bool { panel.isVisible }

    init(level: NSWindow.Level) {
        panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = view

        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = NSColor(white: 0.1, alpha: 1)
        label.isSelectable = false
        label.preferredMaxLayoutWidth = maxTextWidth
        view.addSubview(label)
        view.onClick = { [weak self] in                     // click a bubble to dismiss it (or do its action)
            let action = self?.clickAction
            self?.hide()
            action?()
        }
    }

    private var clickAction: (() -> Void)?

    var level: NSWindow.Level {
        get { panel.level }
        set { panel.level = newValue }
    }

    /// Shows a message. It stays up longer for longer messages; click it to dismiss.
    func show(_ text: String, seconds: TimeInterval? = nil, onClick: (() -> Void)? = nil) {
        clickAction = onClick
        label.stringValue = text
        let fit = label.sizeThatFits(NSSize(width: maxTextWidth, height: .greatestFiniteMagnitude))
        let size = NSSize(width: min(maxTextWidth, ceil(fit.width)) + 22, height: ceil(fit.height) + 16 + BubbleView.tail)
        panel.setContentSize(size)
        let duration = seconds ?? min(25, 3.5 + Double(text.count) * 0.06)
        hideAt = ProcessInfo.processInfo.systemUptime + duration
        if !panel.isVisible { panel.orderFrontRegardless() }
        view.needsDisplay = true
    }

    func hide() {
        hideAt = .infinity
        clickAction = nil
        panel.orderOut(nil)
    }

    /// Keeps the bubble next to the cat: above its head, or below it when there's no room above
    /// (as in the menu bar). Called every frame while the bubble is showing.
    func follow(headTop: CGPoint, feet: CGPoint, within visible: CGRect) {
        guard panel.isVisible else { return }
        if ProcessInfo.processInfo.systemUptime >= hideAt {
            hide()
            return
        }
        let size = panel.frame.size
        let tailUp = headTop.y + size.height + 4 > visible.maxY
        let x = min(max(headTop.x - size.width / 2, visible.minX + 4), visible.maxX - size.width - 4)
        let y = tailUp ? feet.y - size.height - 2 : headTop.y + 2
        let origin = NSPoint(x: x.rounded(), y: y.rounded())
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }

        let tailX = headTop.x - x
        if view.tailUp != tailUp || abs(view.tailX - tailX) > 0.5 {
            view.tailUp = tailUp
            view.tailX = tailX
            view.needsDisplay = true
        }
        label.frame = NSRect(x: 11, y: (tailUp ? 8 : 8 + BubbleView.tail), width: size.width - 22, height: size.height - 16 - BubbleView.tail)
    }
}

// MARK: - Type-to-the-cat box

private final class PromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A small text box that pops up next to the cat. Return sends, Esc (or clicking elsewhere) closes.
final class PromptBox: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let panel: PromptPanel
    private let field = NSTextField()
    private var onSubmit: ((String) -> Void)?

    override init() {
        panel = PromptPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 46),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let background = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 46))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.white.cgColor
        background.layer?.cornerRadius = 12
        background.layer?.borderWidth = 2
        background.layer?.borderColor = NSColor(white: 0.12, alpha: 1).cgColor
        panel.contentView = background

        field.frame = NSRect(x: 14, y: 12, width: 312, height: 22)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 15)
        field.textColor = NSColor(white: 0.1, alpha: 1)
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        background.addSubview(field)
    }

    var isOpen: Bool { panel.isVisible }

    func show(placeholder: String, above point: CGPoint, within visible: CGRect, submit: @escaping (String) -> Void) {
        onSubmit = submit
        field.stringValue = ""
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: NSColor(white: 0.55, alpha: 1), .font: NSFont.systemFont(ofSize: 15)])
        let size = panel.frame.size
        var x = point.x - size.width / 2, y = point.y + 8
        if y + size.height > visible.maxY { y = point.y - size.height - 70 }   // no room above (menu bar): go below
        x = min(max(x, visible.minX + 6), visible.maxX - size.width - 6)
        y = min(max(y, visible.minY + 6), visible.maxY - size.height - 6)
        panel.setFrameOrigin(NSPoint(x: x, y: y))

        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func close() {
        onSubmit = nil
        panel.orderOut(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            close()
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let submit = onSubmit
            close()
            if !text.isEmpty { submit?(text) }
            return true
        }
        return false
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}
