import AppKit

private final class PracticeWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The 5-minute German practice card that pops up next to the cat.
/// It shows the English word; you type the German and press Return.
final class VocabPractice: NSObject, NSTextFieldDelegate {
    struct Result {
        var answered: Int
        var right: Int
        var finished: Bool        // went through every word, or used up the 5 minutes
        var missed: [VocabCard]
    }

    var onAnswer: ((Bool) -> Void)?
    var onFinish: ((Result) -> Void)?

    private let store: VocabStore
    private let panel: PracticeWindow
    private let header = VocabPractice.label(size: 12, color: NSColor(white: 0.45, alpha: 1))
    private let question = VocabPractice.label(size: 24, weight: .semibold, color: NSColor(white: 0.1, alpha: 1))
    private let hint = VocabPractice.label(size: 12, color: NSColor(white: 0.5, alpha: 1))
    private let field = NSTextField()
    private let feedback = VocabPractice.label(size: 15, weight: .semibold, color: .black)
    private let footer = VocabPractice.label(size: 11, color: NSColor(white: 0.55, alpha: 1))

    private enum Step { case asking, correct, revealed }
    private var step = Step.asking
    private var queue: [VocabCard] = []
    private var position = 0
    private var graded = Set<UUID>()
    private var retries: [UUID: Int] = [:]
    private var missed: [VocabCard] = []
    private var right = 0
    private var started = Date()
    private var clock: Timer?
    private var advance: DispatchWorkItem?

    private static let size = NSSize(width: 420, height: 206)
    private static let green = NSColor(red: 0.13, green: 0.55, blue: 0.25, alpha: 1)
    private static let red = NSColor(red: 0.78, green: 0.16, blue: 0.16, alpha: 1)
    private static let amber = NSColor(red: 0.72, green: 0.45, blue: 0.0, alpha: 1)

    init(store: VocabStore) {
        self.store = store
        panel = PracticeWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let card = NSView(frame: NSRect(origin: .zero, size: Self.size))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.white.cgColor
        card.layer?.cornerRadius = 14
        card.layer?.borderWidth = 2
        card.layer?.borderColor = NSColor(white: 0.12, alpha: 1).cgColor
        panel.contentView = card

        let w = Self.size.width
        header.alignment = .left
        header.frame = NSRect(x: 16, y: 178, width: w - 60, height: 16)
        question.frame = NSRect(x: 12, y: 132, width: w - 24, height: 32)
        hint.frame = NSRect(x: 12, y: 114, width: w - 24, height: 16)
        field.frame = NSRect(x: 40, y: 74, width: w - 80, height: 30)
        feedback.frame = NSRect(x: 12, y: 44, width: w - 24, height: 22)
        footer.frame = NSRect(x: 12, y: 14, width: w - 24, height: 16)

        field.font = NSFont.systemFont(ofSize: 18)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.textColor = NSColor(white: 0.1, alpha: 1)
        field.backgroundColor = .white
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true

        let close = NSButton(title: "✕", target: self, action: #selector(stopEarly))
        close.isBordered = false
        close.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        close.contentTintColor = NSColor(white: 0.5, alpha: 1)
        close.frame = NSRect(x: w - 36, y: 174, width: 24, height: 24)
        close.toolTip = "Stop for today (Esc)"

        footer.stringValue = "Return to check · Return on an empty box shows the answer · Esc to stop"
        for view in [header, question, hint, field, feedback, footer, close] { card.addSubview(view) }
    }

    private static func label(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    var isOpen: Bool { panel.isVisible }

    /// Brings the open session back to the front.
    func focus() {
        activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    /// Starts today's session next to the cat. Returns false when there's nothing to practise.
    func start(near point: CGPoint, within visible: CGRect) -> Bool {
        queue = store.session()
        guard !queue.isEmpty else { return false }
        position = 0
        graded = []
        retries = [:]
        missed = []
        right = 0
        started = Date()

        let size = panel.frame.size
        var x = point.x - size.width / 2, y = point.y + 10
        if y + size.height > visible.maxY { y = point.y - size.height - 70 }     // no room above (menu bar): go below
        x = min(max(x, visible.minX + 6), visible.maxX - size.width - 6)
        y = min(max(y, visible.minY + 6), visible.maxY - size.height - 6)
        panel.setFrameOrigin(NSPoint(x: x, y: y))

        showCard()
        focus()
        updateHeader()                     // the card is on screen now, so the counter can show
        clock?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateHeader() }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
        return true
    }

    private func activate() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private var current: VocabCard { queue[position] }
    private var secondsLeft: Int { max(0, Int(VocabStore.sessionSeconds - Date().timeIntervalSince(started))) }

    private func updateHeader() {
        guard isOpen, position < queue.count else { return }
        let firstRound = queue.count - retries.values.reduce(0, +)
        let shown = min(graded.count + (graded.contains(current.id) ? 0 : 1), firstRound)
        let s = secondsLeft
        header.stringValue = "🇩🇪 Deutsch · word \(shown) of \(firstRound) · " + String(format: "%d:%02d left", s / 60, s % 60)
    }

    private func showCard() {
        advance?.cancel()
        step = .asking
        let card = current
        question.stringValue = card.en
        var notes: [String] = []
        if let level = card.level { notes.append(level) } else if card.mine { notes.append("your word") }
        if VocabCheck.needsArticle(card.de) { notes.append("noun · include der / die / das") }
        if card.isNew && !graded.contains(card.id) { notes.append("new word ✨") }
        if graded.contains(card.id) { notes.append("one more try") }
        hint.stringValue = notes.joined(separator: " · ")
        field.stringValue = ""
        field.isEditable = true
        feedback.stringValue = ""
        updateHeader()
    }

    private func check() {
        let card = current
        let typed = field.stringValue
        let verdict = typed.trimmingCharacters(in: .whitespaces).isEmpty ? .wrong : VocabCheck.check(typed, against: card.de)
        let isRight = verdict == .correct || verdict == .typo
        let first = !graded.contains(card.id)
        if first {
            graded.insert(card.id)
            store.grade(card.id, correct: isRight)
            if isRight { right += 1 } else { missed.append(card) }
        }
        onAnswer?(isRight)

        switch verdict {
        case .correct:
            feedback.textColor = Self.green
            feedback.stringValue = card.de.contains("/") ? "✓ Richtig! (\(card.de))" : "✓ Richtig!"
        case .typo:
            feedback.textColor = Self.green
            feedback.stringValue = "✓ Almost perfect: \(card.de)"
        case .article:
            feedback.textColor = Self.amber
            feedback.stringValue = "Watch the article: \(card.de)"
        case .wrong:
            feedback.textColor = Self.red
            feedback.stringValue = typed.isEmpty ? "→ \(card.de)" : "✗ It's \(card.de)"
        }

        if isRight {
            step = .correct
            field.isEditable = false
            let next = DispatchWorkItem { [weak self] in self?.next() }
            advance = next
            DispatchQueue.main.asyncAfter(deadline: .now() + (verdict == .typo ? 1.6 : 0.8), execute: next)
        } else {
            // It comes back at the end of the session (up to twice) so you leave having typed it right.
            if (retries[card.id] ?? 0) < 2 {
                retries[card.id, default: 0] += 1
                queue.append(card)
            }
            step = .revealed
            footer.stringValue = "Type it out if you like, then press Return for the next word"
        }
    }

    private func next() {
        advance?.cancel()
        footer.stringValue = "Return to check · Return on an empty box shows the answer · Esc to stop"
        position += 1
        if position >= queue.count || secondsLeft == 0 {
            finish(finished: true)
        } else {
            showCard()
        }
    }

    @objc private func stopEarly() {
        finish(finished: false)
    }

    private func finish(finished: Bool) {
        advance?.cancel()
        clock?.invalidate()
        clock = nil
        panel.orderOut(nil)
        let result = Result(answered: graded.count, right: right, finished: finished, missed: missed)
        queue = []
        onFinish?(result)
    }

    /// For the scripted test (--test-practice): answers the current card as if typed, then reads the card back.
    func scriptedAnswer(correctly: Bool, typo: Bool = false) -> String {
        guard isOpen, position < queue.count else { return "closed" }
        let card = current
        let shownWord = question.stringValue
        var typed = correctly ? VocabCheck.answers(card.de)[0] : "xyz"
        if typo { typed = String(typed.dropLast()) }
        field.stringValue = typed
        check()
        let report = "[\(header.stringValue)] \(shownWord) | \(hint.stringValue) | typed \"\(typed)\" → \(feedback.stringValue)"
        if step != .correct { next() }      // right answers move on by themselves
        return report
    }

    /// For --test-typing: sends real key presses through the window and reports what came of them.
    func testType(_ text: String?) -> String {
        guard isOpen, position < queue.count else { return "closed" }
        let wanted = text ?? VocabCheck.answers(current.de)[0]
        let state = "has keyboard: \(panel.isKeyWindow)"
        for character in wanted.map(String.init) + ["\r"] {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: panel.windowNumber, context: nil, characters: character,
                                            charactersIgnoringModifiers: character, isARepeat: false, keyCode: character == "\r" ? 36 : 0) {
                panel.sendEvent(event)
            }
        }
        return "\(state) | pressed keys \"\(wanted)\" ⏎ | box shows \"\(field.stringValue)\" → \(feedback.stringValue)"
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            stopEarly()
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            switch step {
            case .asking: check()
            case .correct, .revealed: next()
            }
            return true
        }
        return false
    }
}
