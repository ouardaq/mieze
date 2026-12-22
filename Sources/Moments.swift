import AVFoundation
import AppKit
import CoreAudio
import IOKit.pwr_mgt

// One-word German moments: now and then the cat strolls over with a single word and three meanings to
// pick from. One click, no typing, and she's gone again.

// MARK: - When to ask

/// Spreads the day's words out, and backs off when they're ignored.
struct MomentPlan {
    static let firstHour = 9, lastHour = 22              // asks from 9:00 until 22:00
    static let settleIn: TimeInterval = 10 * 60          // not right after launch
    static let maxIgnored = 3                            // ignored this often in a day: leaves you alone until tomorrow
    static let forStreak = 3                             // this many answers count as practising today

    var perDay: Int                                      // 0 = never

    var gap: TimeInterval {
        switch perDay {
        case ...3: return 150 * 60
        case ...5: return 80 * 60
        default: return 45 * 60
        }
    }

    func isTime(now: Date, answered: Int, ignored: Int, last: Date?, running: TimeInterval) -> Bool {
        guard perDay > 0, answered < perDay, ignored < Self.maxIgnored, running >= Self.settleIn else { return false }
        let hour = Calendar.current.component(.hour, from: now)
        guard hour >= Self.firstHour, hour < Self.lastHour else { return false }
        guard let last = last else { return true }
        return now.timeIntervalSince(last) >= gap
    }
}

// MARK: - When not to ask

/// Notices calls, videos and presentations. None of this needs a macOS permission: it only sees
/// whether something is in use, never what is said or shown.
enum Quiet {
    static func reason() -> String? {
        if microphoneInUse() { return "your microphone is in use" }
        if screenIsKeptAwake() && frontWindowFillsScreen() { return "a video or presentation is full screen" }
        return nil
    }

    static func microphoneInUse() -> Bool {
        if #available(macOS 14.0, *) {
            // Asks each app separately, so a headset that is only playing music doesn't count.
            return objects(kAudioHardwarePropertyProcessObjectList).contains { process in
                guard number(process, kAudioProcessPropertyIsRunningInput) != 0 else { return false }
                return bundleID(process)?.hasPrefix("com.apple.CoreSpeech") != true      // "Hey Siri" always listens
            }
        }
        let device = number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        return device != 0 && number(device, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var where_ = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &where_, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var where_ = address(selector), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &where_, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &where_, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    @available(macOS 14.0, *)
    private static func bundleID(_ process: AudioObjectID) -> String? {
        var where_ = address(kAudioProcessPropertyBundleID), value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &where_, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    /// Video players, calls and slide shows all ask macOS not to dim the screen.
    private static func screenIsKeptAwake() -> Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let levels = status?.takeRetainedValue() as? [String: Int] else { return false }
        return (levels["PreventUserIdleDisplaySleep"] ?? 0) > 0
    }

    private static func frontWindowFillsScreen() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw) else { return false }
            return NSScreen.screens.contains { screen in
                // On a MacBook with a notch, full screen stops just below it.
                bounds.width >= screen.frame.width && bounds.height >= screen.frame.height - screen.safeAreaInsets.top - 1
            }
        }
    }
}

// MARK: - Saying it

/// Reads German words aloud with the voices built into macOS.
final class GermanVoice {
    private let speaker = AVSpeechSynthesizer()

    /// The best German voice installed; the novelty ones (Grandma, Rocko…) only when there's nothing else.
    static func best() -> AVSpeechSynthesisVoice? {
        let german = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "de-DE" }
        let natural = german.filter { !$0.identifier.contains("eloquence") }
        return natural.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "de-DE")
    }

    func say(_ german: String) {
        guard let voice = Self.best() else { return }
        speaker.stopSpeaking(at: .immediate)
        let words = AVSpeechUtterance(string: VocabCheck.answers(german).joined(separator: ", "))
        words.voice = voice
        words.rate = AVSpeechUtteranceDefaultSpeechRate * 0.88       // a touch slower, for learners
        speaker.speak(words)
    }
}

// MARK: - The card

private final class MomentPanel: NSPanel {
    override var canBecomeKey: Bool { false }                        // never takes the keyboard from what you're doing
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One of the three meanings.
private final class ChoiceView: NSView {
    enum Look { case plain, right, wrong, faded }

    var onPick: (() -> Void)?
    var look = Look.plain { didSet { restyle() } }
    private var hovering = false { didSet { restyle() } }
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            toolTip = newValue.count > 30 ? newValue : nil
            setAccessibilityLabel(newValue)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1.5
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 8, y: (frame.height - 18) / 2, width: frame.width - 16, height: 18)
        addSubview(label)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick?() }
    }
    override func accessibilityPerformPress() -> Bool { onPick?(); return true }

    func reset() { hovering = false; look = .plain }

    private func restyle() {
        let fill: NSColor, edge: NSColor, ink: NSColor
        switch look {
        case .plain:
            fill = NSColor(white: hovering ? 0.91 : 0.97, alpha: 1)
            edge = NSColor(white: hovering ? 0.45 : 0.8, alpha: 1)
            ink = NSColor(white: 0.1, alpha: 1)
        case .right:
            fill = NSColor(red: 0.86, green: 0.96, blue: 0.88, alpha: 1)
            edge = NSColor(red: 0.13, green: 0.55, blue: 0.25, alpha: 1)
            ink = NSColor(red: 0.07, green: 0.38, blue: 0.16, alpha: 1)
        case .wrong:
            fill = NSColor(red: 0.99, green: 0.9, blue: 0.9, alpha: 1)
            edge = NSColor(red: 0.78, green: 0.16, blue: 0.16, alpha: 1)
            ink = NSColor(red: 0.62, green: 0.1, blue: 0.1, alpha: 1)
        case .faded:
            fill = .white
            edge = NSColor(white: 0.9, alpha: 1)
            ink = NSColor(white: 0.6, alpha: 1)
        }
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = edge.cgColor
        label.textColor = ink
    }
}

/// The little card over the cat's head: a German word and three meanings.
final class MomentCard {
    enum Outcome { case answered, ignored, interrupted }

    var onAnswer: ((VocabCard, Bool) -> Void)?
    var onClose: ((Outcome) -> Void)?

    static let patience: TimeInterval = 30                // unanswered for this long, she wanders off
    private static let content = NSSize(width: 268, height: 206)

    private let panel: MomentPanel
    private let bubble = BubbleView()
    private let content = FlippedView(frame: NSRect(origin: .zero, size: MomentCard.content))
    private let header = NSTextField(labelWithString: "")
    private let word = NSTextField(labelWithString: "")
    private let feedback = NSTextField(labelWithString: "")
    private var choices: [ChoiceView] = []
    private var card: VocabCard?
    private var answer = 0
    private var answered = false
    private var shownAt: TimeInterval = 0
    private var hideAt: TimeInterval = .infinity

    var isOpen: Bool { panel.isVisible }
    var level: NSWindow.Level {
        get { panel.level }
        set { panel.level = newValue }
    }

    init() {
        let size = NSSize(width: Self.content.width, height: Self.content.height + BubbleView.tail)
        panel = MomentPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = bubble
        bubble.addSubview(content)

        let w = Self.content.width
        func place(_ label: NSTextField, _ frame: NSRect, size: CGFloat, weight: NSFont.Weight, white: CGFloat) {
            label.frame = frame
            label.font = NSFont.systemFont(ofSize: size, weight: weight)
            label.textColor = NSColor(white: white, alpha: 1)
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            content.addSubview(label)
        }
        place(header, NSRect(x: 34, y: 10, width: w - 68, height: 15), size: 11, weight: .regular, white: 0.45)
        place(word, NSRect(x: 10, y: 28, width: w - 20, height: 28), size: 21, weight: .semibold, white: 0.1)
        for i in 0..<3 {
            let choice = ChoiceView(frame: NSRect(x: 14, y: 64 + CGFloat(i) * 37, width: w - 28, height: 31))
            choice.onPick = { [weak self] in self?.pick(i) }
            content.addSubview(choice)
            choices.append(choice)
        }
        place(feedback, NSRect(x: 10, y: 179, width: w - 20, height: 16), size: 12, weight: .medium, white: 0.4)

        let close = NSButton(title: "✕", target: self, action: #selector(notNow))
        close.isBordered = false
        close.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        close.contentTintColor = NSColor(white: 0.5, alpha: 1)
        close.frame = NSRect(x: w - 30, y: 6, width: 22, height: 22)
        close.toolTip = "Not now"
        close.setAccessibilityLabel("Not now")
        content.addSubview(close)
    }

    /// `meanings` holds the right answer at `answer`.
    func show(_ card: VocabCard, meanings: [String], answer: Int) {
        self.card = card
        self.answer = answer
        answered = false
        header.stringValue = "🇩🇪 Was heißt das?" + (card.level.map { " · \($0)" } ?? "")
        word.stringValue = card.de
        var size: CGFloat = 21                            // long German words get smaller letters, not dots
        repeat {
            word.font = NSFont.systemFont(ofSize: size, weight: .semibold)
            size -= 1
        } while size >= 12 && word.intrinsicContentSize.width > word.frame.width
        for (view, text) in zip(choices, meanings) {
            view.text = text
            view.reset()
        }
        feedback.stringValue = ""
        shownAt = ProcessInfo.processInfo.systemUptime
        hideAt = shownAt + Self.patience
        panel.orderFrontRegardless()
    }

    private func pick(_ index: Int) {
        // It can appear right under the pointer, so a click already on its way doesn't count.
        guard let card = card, !answered, ProcessInfo.processInfo.systemUptime - shownAt > 0.6 else { return }
        answered = true
        let right = index == answer
        for (i, view) in choices.enumerated() { view.look = i == answer ? .right : i == index ? .wrong : .faded }
        feedback.stringValue = right ? "Richtig! 🎉" : "Not quite. You'll see it again tomorrow."
        hideAt = ProcessInfo.processInfo.systemUptime + (right ? 2.2 : 4)
        onAnswer?(card, right)
    }

    @objc private func notNow() { close(answered ? .answered : .ignored) }

    /// Something more important came up; doesn't count as ignoring her.
    func interrupt() { if isOpen { close(answered ? .answered : .interrupted) } }

    private func close(_ outcome: Outcome) {
        card = nil
        panel.orderOut(nil)
        onClose?(outcome)
    }

    /// Keeps the card by the cat: above her, or below when there's no room (the menu bar). Called every frame.
    func follow(headTop: CGPoint, feet: CGPoint, within visible: CGRect) {
        guard isOpen else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= hideAt {
            if answered || !panel.frame.contains(NSEvent.mouseLocation) {
                close(answered ? .answered : .ignored)
                return
            }
            hideAt = now + 3                              // the pointer is on it: still thinking
        }
        let size = panel.frame.size
        let tailUp = headTop.y + size.height + 4 > visible.maxY
        let x = min(max(headTop.x - size.width / 2, visible.minX + 4), visible.maxX - size.width - 4).rounded()
        let y = max(visible.minY + 4, tailUp ? feet.y - size.height - 2 : headTop.y + 2).rounded()
        if panel.frame.origin != NSPoint(x: x, y: y) { panel.setFrameOrigin(NSPoint(x: x, y: y)) }
        if bubble.tailUp != tailUp || abs(bubble.tailX - (headTop.x - x)) > 0.5 {
            bubble.tailUp = tailUp
            bubble.tailX = headTop.x - x
            bubble.needsDisplay = true
        }
        content.setFrameOrigin(NSPoint(x: 0, y: tailUp ? 0 : BubbleView.tail))
    }

    // MARK: For the scripted test (--test-moment)

    /// Sends a real mouse click through the window to a meaning, so hit-testing is tested too.
    func testClick(right: Bool) -> String {
        guard isOpen, let card = card else { return "closed" }
        let index = right ? answer : (answer + 1) % choices.count
        let view = choices[index]
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                panel.sendEvent(event)
            }
        }
        return "\(card.de) | \(choices.map(\.text)) | clicked \"\(view.text)\" → \(feedback.stringValue) | took keyboard: \(panel.isKeyWindow)"
    }

    func testPicture(to path: String) {
        guard let rep = bubble.bitmapImageRepForCachingDisplay(in: bubble.bounds) else { return }
        bubble.cacheDisplay(in: bubble.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
