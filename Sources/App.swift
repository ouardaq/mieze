import AppKit
import ServiceManagement

/// A see-through, always-on-top window that never takes focus away from what you're doing.
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Let the pet hang off the edge of the screen instead of being nudged back onto it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class PetView: NSView {
    weak var controller: AppDelegate?
    private var bitmap: CGContext?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The view hosts a plain layer and each frame becomes that layer's contents.
        layer = CALayer()
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PetView is only created in code") }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Draws one frame of the pet and puts it on screen.
    func show(pose: Pose, coat: Coat, particles: [Particle], scale: CGFloat, pixel: Bool) {
        guard let layer = layer else { return }
        let image: CGImage?
        if pixel {
            // A tiny image, scaled up on the GPU with hard edges.
            image = PetRenderer.pixelImage(pose: pose, coat: coat, particles: particles)
        } else {
            image = smoothImage(pose: pose, coat: coat, particles: particles, scale: scale)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)        // swap frames instantly instead of cross-fading
        layer.magnificationFilter = pixel ? .nearest : .linear
        layer.contentsGravity = .resize
        layer.contents = image
        CATransaction.commit()
    }

    private func smoothImage(pose: Pose, coat: Coat, particles: [Particle], scale: CGFloat) -> CGImage? {
        let pixelsPerPoint = window?.backingScaleFactor ?? 2
        let width = Int((bounds.width * pixelsPerPoint).rounded(.up))
        let height = Int((bounds.height * pixelsPerPoint).rounded(.up))
        guard width > 0, height > 0 else { return nil }
        if bitmap?.width != width || bitmap?.height != height {
            // Drawing in the display's own colour space spares the system a colour conversion every frame.
            let space = window?.screen?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
            bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        }
        guard let ctx = bitmap else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.saveGState()
        ctx.scaleBy(x: pixelsPerPoint, y: pixelsPerPoint)
        PetRenderer.draw(pose: pose, coat: coat, particles: particles, in: ctx, scale: scale)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    override func mouseDown(with event: NSEvent) { controller?.petPressed() }
    override func mouseDragged(with event: NSEvent) { controller?.petDragged() }
    override func mouseUp(with event: NSEvent) { controller?.petReleased(clicks: event.clickCount) }
    override func rightMouseDown(with event: NSEvent) { controller?.showMenu(with: event, for: self) }
}

/// Owns the window, runs the animation timer, and wires the mouse and menus to the pet's brain.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // Each size makes one art pixel a whole number of screen pixels on a Retina display.
    private static let sizes: [(name: String, scale: CGFloat)] = [
        ("Small", 0.8), ("Medium", 1.2), ("Large", 1.6), ("Huge", 2.4),
    ]

    private let verbose: Bool
    /// Everything is saved here; the scripted tests use a throwaway copy instead of your settings.
    private let defaults: UserDefaults = {
        let suite = "io.github.ouardaq.mieze.test.\(getpid())"
        guard CommandLine.arguments.contains("--test-data"), let test = UserDefaults(suiteName: suite) else { return .standard }
        UserDefaults().removePersistentDomain(forName: suite)
        return test
    }()
    private var brain: PetBrain!
    private var panel: PetPanel!
    private var view: PetView!
    private var statusItem: NSStatusItem!
    private var contextMenu: NSMenu!
    private var timer: Timer?
    private var currentCoat = Coat.all[0]

    // Helping out
    private lazy var store = HelperStore(defaults: defaults)
    private let agent = CatAgent()
    private var bubble: SpeechBubble!
    private let prompt = PromptBox()
    private var lastSecond: TimeInterval = 0
    private var focusMinutes: Int?          // shown in the menu bar while a focus timer runs

    // German practice
    private lazy var vocab = VocabStore(defaults: defaults)
    private lazy var practice = makePractice()
    private var lastNudgeCheck: TimeInterval = 0
    private lazy var moment = makeMoment()
    private let voice = GermanVoice()
    private var momentComing: VocabCard?        // she's on her way over with this word
    private var momentDeadline: TimeInterval = 0
    private let launched = ProcessInfo.processInfo.systemUptime
    private var alreadyKnown: [String] = []     // words Claude tried to add that were already in the deck

    private var lastTick: TimeInterval = 0
    private var pendingTime: CGFloat = 0
    private var lastLog: TimeInterval = 0

    private var mouseIsDown = false
    private var dragging = false
    private var pressPoint = CGPoint.zero
    private var trail: [(time: TimeInterval, point: CGPoint)] = []

    init(verbose: Bool) {
        self.verbose = verbose
        super.init()
    }

    // MARK: - Saved settings

    private var sizeIndex: Int {
        get {
            guard defaults.object(forKey: "size") != nil else { return 1 }
            return min(max(defaults.integer(forKey: "size"), 0), Self.sizes.count - 1)
        }
        set { defaults.set(newValue, forKey: "size") }
    }

    private var coat: Coat {
        get { Coat.with(id: defaults.string(forKey: "coat") ?? "") }
        set { defaults.set(newValue.id, forKey: "coat") }
    }

    private var followsCursor: Bool {
        get { defaults.bool(forKey: "followCursor") }
        set { defaults.set(newValue, forKey: "followCursor") }
    }

    private var pixelArt: Bool {
        get { defaults.object(forKey: "pixelArt") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "pixelArt") }
    }

    /// The hour the cat reminds you to practise German, or -1 for never.
    private var nudgeHour: Int {
        get { defaults.object(forKey: "vocabNudgeHour") as? Int ?? 18 }
        set { defaults.set(newValue, forKey: "vocabNudgeHour") }
    }

    private var lastNudge: Date? {
        get { defaults.object(forKey: "vocabLastNudge") as? Date }
        set { defaults.set(newValue, forKey: "vocabLastNudge") }
    }

    /// How many one-word questions a day, 0 for none.
    private var momentsPerDay: Int {
        get { defaults.object(forKey: "vocabMomentsPerDay") as? Int ?? 5 }
        set { defaults.set(newValue, forKey: "vocabMomentsPerDay") }
    }

    private var lastMoment: Date? {
        get { defaults.object(forKey: "vocabLastMoment") as? Date }
        set { defaults.set(newValue, forKey: "vocabLastMoment") }
    }

    private var speaksGerman: Bool {
        get { defaults.object(forKey: "vocabSpeak") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "vocabSpeak") }
    }

    /// Size while living in the menu bar: -1 shrinks to fit inside the bar, otherwise an index into `sizes`.
    private var menuBarSizeIndex: Int {
        get { defaults.object(forKey: "menuBarSize") as? Int ?? -1 }
        set { defaults.set(newValue, forKey: "menuBarSize") }
    }

    /// Lives in the menu bar at the top of the screen instead of on the Dock.
    private var inMenuBar: Bool {
        get { defaults.bool(forKey: "menuBar") }
        set { defaults.set(newValue, forKey: "menuBar") }
    }

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start just inside the top of the screen you're working on, and drop in.
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let visible = screen?.visibleFrame ?? frame
        let start = CGPoint(x: visible.minX + visible.width * CGFloat.random(in: 0.25...0.75), y: frame.maxY - 2)

        currentCoat = coat
        brain = PetBrain(start: start, world: world(around: start))
        brain.followCursor = followsCursor

        view = PetView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        view.controller = self

        panel = PetPanel(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false          // panels hide when their app is inactive unless told not to
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true          // click-through until the pointer is on the pet
        panel.contentView = view
        bubble = SpeechBubble(level: .floating)
        applyHome()
        if CommandLine.arguments.contains("--demo-reminder") {       // for testing: a reminder 3 seconds in
            store.addReminder(after: 3, text: "This is a demo reminder")
        }
        if CommandLine.arguments.contains("--test-practice") {       // for testing: a scripted session
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.runScriptedPractice(step: 0) }
        }
        if CommandLine.arguments.contains("--test-typing") {         // for testing: real key presses in the practice card
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.runTypingTest() }
        }
        if CommandLine.arguments.contains("--test-moment") {         // for testing: one-word questions, clicked
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.runMomentTest(step: 0) }
        }
        if CommandLine.arguments.contains("--demo-nudge") {          // for testing: the German nudge right away
            lastNudge = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.nudgeForGerman() }
        }
        refreshWindow()
        panel.orderFrontRegardless()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let symbol = NSImage(systemSymbolName: "cat.fill", accessibilityDescription: "Mieze")
                ?? NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "Mieze")
            if let symbol = symbol {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "🐾"
            }
            button.toolTip = "Mieze"
        }
        statusItem.menu = makeMenu()
        contextMenu = makeMenu()

        // Screens added, removed or rearranged: the menu bar size and the floor may have changed.
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)     // keeps animating while a menu is open
        self.timer = timer
    }

    /// Size and window level for where the pet lives.
    private func applyHome() {
        if inMenuBar {
            let index = menuBarSizeIndex
            brain.scale = Self.sizes.indices.contains(index) ? Self.sizes[index].scale
                                                              : menuBarScale(for: screen(around: brain.position))
            // Just above the menu bar itself, so the pet walks across it.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        } else {
            brain.scale = Self.sizes[sizeIndex].scale
            panel.level = .floating
        }
        panel.setContentSize(CGSize(width: Rig.canvas.width * brain.scale, height: Rig.canvas.height * brain.scale))
        bubble.level = panel.level
        moment.level = panel.level
    }

    /// The biggest size at which a standing pet (about 60 design units tall) fits inside the menu bar.
    private func menuBarScale(for screen: NSScreen?) -> CGFloat {
        let barHeight = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 24
        let usable = max(barHeight, 22) - 3
        return max(0.3, (usable / 60 * 10).rounded(.down) / 10)
    }

    @objc private func screensChanged() {
        applyHome()
        refreshWindow()
    }

    // MARK: - Animation

    @objc private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        pendingTime += CGFloat(min(now - lastTick, 0.1))
        lastTick = now

        let pointer = NSEvent.mouseLocation

        if now - lastSecond >= 1 {
            lastSecond = now
            checkReminders()
            let clock = Calendar.current.dateComponents([.hour, .minute], from: Date())
            brain.hour = CGFloat(clock.hour ?? 12) + CGFloat(clock.minute ?? 0) / 60      // sleepy at night, lively in the morning
        }
        if now - lastNudgeCheck >= 30 {
            lastNudgeCheck = now
            checkGermanNudge()
            checkMoment()
        }
        if momentComing != nil { arriveWithMoment(now) }

        // The window only catches clicks while the pointer is actually on the pet.
        let catchClicks = mouseIsDown || brain.hitTest(pointer)
        if panel.ignoresMouseEvents == catchClicks { panel.ignoresMouseEvents = !catchClicks }

        // Slow, quiet moments don't need sixty frames a second.
        let frameTime: CGFloat
        switch brain.state {
        case .sleep: frameTime = 1.0 / 10
        case .loaf: frameTime = 1.0 / 15
        case .idle: frameTime = 1.0 / 20
        case .walk: frameTime = 1.0 / 30
        default: frameTime = 1.0 / 60
        }
        if !mouseIsDown && pendingTime < frameTime - 0.004 { return }
        let dt = min(pendingTime, 0.12)
        pendingTime = 0

        brain.update(dt: dt, pointer: pointer, world: world(around: brain.position))
        refreshWindow()

        if verbose && now - lastLog >= 1 {
            lastLog = now
            let p = brain.position
            print(String(format: "state=%@ x=%.0f y=%.0f floor=%.0f scale=%.1f clicks=%@", brain.state.rawValue, p.x, p.y,
                         world(around: p).floorY, brain.scale, panel.ignoresMouseEvents ? "pass-through" : "caught"))
            fflush(stdout)
        }
    }

    /// Moves the window to wherever the pet is now and redraws it.
    private func refreshWindow() {
        let scale = brain.scale
        let pixels = panel.screen?.backingScaleFactor ?? 2
        let origin = CGPoint(x: ((brain.position.x - Rig.anchor.x * scale) * pixels).rounded() / pixels,
                             y: ((brain.position.y - Rig.anchor.y * scale) * pixels).rounded() / pixels)
        if origin != panel.frame.origin { panel.setFrameOrigin(origin) }
        view.show(pose: brain.pose, coat: currentCoat, particles: brain.particles, scale: scale, pixel: pixelArt)

        if moment.isOpen, let screen = screen(around: brain.position) {
            let head = CGPoint(x: brain.position.x, y: brain.position.y + 66 * scale)
            moment.follow(headTop: head, feet: brain.position, within: screen.visibleFrame)
        }
        if bubble.isVisible, let screen = screen(around: brain.position) {
            let head = CGPoint(x: brain.position.x + 13 * brain.facing * scale, y: brain.position.y + 64 * scale)
            // In the menu bar there's no room above the cat, so the bubble hangs below it instead.
            bubble.follow(headTop: head, feet: brain.position, within: screen.visibleFrame)
        }
    }

    /// The display a point is on, or the nearest one.
    private func screen(around point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        func gap(_ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return hypot(dx, dy)
        }
        return screens.first(where: { $0.frame.contains(point) }) ?? screens.min(by: { gap($0.frame) < gap($1.frame) })
    }

    /// The floor and walls for a point on screen.
    private func world(around point: CGPoint) -> World {
        guard let screen = screen(around: point) else {
            return World(floorY: 0, minX: 0, maxX: 1280, topY: 800)
        }
        let frame = screen.frame, visible = screen.visibleFrame
        if inMenuBar {
            // Paws just above the bottom edge of the menu bar, across the whole width of the screen.
            // Bigger than the bar: its ears touch the top of the screen and it hangs down over the windows below.
            let tall = Rig.canvas.height - Rig.anchor.y - 50           // design units from paws to ear tips, plus a little room
            let floor = min(visible.maxY + 1.5, frame.maxY - tall * (brain?.scale ?? 0))
            return World(floorY: floor, minX: frame.minX, maxX: frame.maxX, topY: frame.maxY)
        }
        // visibleFrame leaves out the Dock and menu bar, so the pet walks along the top of the Dock.
        return World(floorY: visible.minY, minX: visible.minX, maxX: visible.maxX, topY: frame.maxY)
    }

    // MARK: - Mouse

    func petPressed() {
        mouseIsDown = true
        dragging = false
        pressPoint = NSEvent.mouseLocation
        trail = [(ProcessInfo.processInfo.systemUptime, pressPoint)]
    }

    func petDragged() {
        let point = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        trail.append((now, point))
        trail.removeAll { now - $0.time > 0.12 }
        if !dragging && hypot(point.x - pressPoint.x, point.y - pressPoint.y) > 3 {
            dragging = true
            brain.grab(at: point)
        }
    }

    func petReleased(clicks: Int) {
        mouseIsDown = false
        guard dragging else {
            if clicks >= 2 {
                talk()                  // double-click: type something to the cat
            } else {
                brain.pet()             // a plain click is a pat on the head
            }
            return
        }
        dragging = false

        if inMenuBar && brain.position.y < world(around: brain.position).floorY - 4 {
            // Let go below the menu bar: it hops straight back up to its home.
            brain.drop(at: CGPoint(x: brain.position.x, y: (screen(around: brain.position)?.frame.maxY ?? brain.position.y) - 2))
            return
        }

        // Throw it with whatever speed the pointer had over the last moment.
        var velocity = CGVector.zero
        let now = ProcessInfo.processInfo.systemUptime
        let recent = trail.filter { now - $0.time <= 0.12 }
        if let first = recent.first, let last = recent.last, last.time - first.time > 0.015 {
            let span = CGFloat(last.time - first.time)
            velocity = CGVector(dx: (last.point.x - first.point.x) / span, dy: (last.point.y - first.point.y) / span)
        }
        brain.release(velocity: velocity)
    }

    func showMenu(with event: NSEvent, for view: NSView) {
        NSMenu.popUpContextMenu(contextMenu, with: event, for: view)
    }

    // MARK: - Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self            // rebuilt each time it opens, see menuNeedsUpdate
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        addItem(to: menu, "Talk to Me…", #selector(talk))
        if let focus = store.focus {
            let left = max(1, Int((focus.fire.timeIntervalSinceNow / 60).rounded(.up)))
            addItem(to: menu, "Stop Focus Timer (\(left) min left)", #selector(stopFocus))
        } else {
            addItem(to: menu, "Focus for 25 Minutes", #selector(startDefaultFocus))
        }
        addItem(to: menu, "Remind Me…", #selector(askForReminder))
        addItem(to: menu, "New Note…", #selector(askForNote))

        let notesMenu = NSMenu()
        if store.notes.isEmpty {
            notesMenu.addItem(withTitle: "No notes yet", action: nil, keyEquivalent: "").isEnabled = false
        } else {
            for (index, note) in store.notes.enumerated().reversed().prefix(20) {
                let title = note.text.count > 60 ? String(note.text.prefix(59)) + "…" : note.text
                let item = addItem(to: notesMenu, title, #selector(copyNote(_:)))
                item.tag = index
                item.toolTip = "Click to copy · saved \(HelperStore.format(note.date))"
            }
            notesMenu.addItem(.separator())
            addItem(to: notesMenu, "Copy All Notes", #selector(copyAllNotes))
            addItem(to: notesMenu, "Delete All Notes", #selector(clearNotes))
        }
        let notesItem = NSMenuItem(title: "Notes (\(store.notes.count))", action: nil, keyEquivalent: "")
        notesItem.submenu = notesMenu
        menu.addItem(notesItem)

        let streak = vocab.streak()
        if vocab.practisedToday() {
            addItem(to: menu, "Practice German 🇩🇪 ✓ done today" + (streak > 1 ? " · 🔥 \(streak) days" : ""), #selector(startPractice))
        } else {
            let count = vocab.session(shuffle: false).count
            addItem(to: menu, "Practice German 🇩🇪 (\(count) words, 5 min)", #selector(startPractice))
        }
        addItem(to: menu, "One Quick Word", #selector(askOneWord))
        let germanMenu = NSMenu()
        germanMenu.addItem(withTitle: "\(vocab.cards.count) words · \(vocab.learnedCount) learned · \(vocab.dueCount()) due today",
                           action: nil, keyEquivalent: "").isEnabled = false
        germanMenu.addItem(withTitle: streak > 0 ? "🔥 \(streak)-day streak" : "No streak yet: practise today to start one",
                           action: nil, keyEquivalent: "").isEnabled = false
        germanMenu.addItem(.separator())
        addItem(to: germanMenu, "Add Words…", #selector(addGermanWords))
        let levelMenu = NSMenu()
        let mixed = addItem(to: levelMenu, "Mixed: a bit of A1–C1 every day", #selector(pickLevel(_:)))
        mixed.representedObject = "mixed"
        mixed.state = vocab.level == "mixed" ? .on : .off
        levelMenu.addItem(.separator())
        let names = ["A1": "beginner", "A2": "elementary", "B1": "intermediate", "B2": "upper intermediate", "C1": "advanced"]
        for level in VocabStarter.levels {
            let count = vocab.count(level: level)
            let item = addItem(to: levelMenu, "\(level) · \(names[level] ?? "")  (\(count.learned)/\(count.total) learned)", #selector(pickLevel(_:)))
            item.representedObject = level
            item.state = vocab.level == level ? .on : .off
        }
        let levelItem = NSMenuItem(title: "New Words From", action: nil, keyEquivalent: "")
        levelItem.submenu = levelMenu
        germanMenu.addItem(levelItem)
        let momentMenu = NSMenu()
        for (count, title) in [(3, "3 a day"), (5, "5 a day"), (8, "8 a day"), (0, "Never")] {
            let item = addItem(to: momentMenu, title, #selector(pickMoments(_:)))
            item.tag = count
            item.state = count == momentsPerDay ? .on : .off
        }
        if momentsPerDay > 0 {
            momentMenu.addItem(.separator())
            let status = Quiet.reason().map { "Quiet now: \($0)" } ?? "\(vocab.momentsOn(Date()).answered) answered today"
            momentMenu.addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false
        }
        let momentItem = NSMenuItem(title: "Quick Words", action: nil, keyEquivalent: "")
        momentItem.submenu = momentMenu
        germanMenu.addItem(momentItem)
        addItem(to: germanMenu, "Say Quick Words Aloud", #selector(toggleSpeech)).state = speaksGerman ? .on : .off
        let nudgeMenu = NSMenu()
        for (hour, title) in [(9, "Morning (9:00)"), (13, "Lunch (13:00)"), (18, "Evening (18:00)"), (21, "Night (21:00)"), (-1, "Never")] {
            let item = addItem(to: nudgeMenu, title, #selector(pickNudgeHour(_:)))
            item.tag = hour
            item.state = hour == nudgeHour ? .on : .off
        }
        let nudgeItem = NSMenuItem(title: "Daily Reminder", action: nil, keyEquivalent: "")
        nudgeItem.submenu = nudgeMenu
        germanMenu.addItem(nudgeItem)
        let germanItem = NSMenuItem(title: "German Words", action: nil, keyEquivalent: "")
        germanItem.submenu = germanMenu
        menu.addItem(germanItem)

        let upcoming = store.reminders.filter { !$0.isFocus }
        if !upcoming.isEmpty {
            let remindersMenu = NSMenu()
            for reminder in upcoming {
                let minutes = max(1, Int((reminder.fire.timeIntervalSinceNow / 60).rounded(.up)))
                let item = addItem(to: remindersMenu, "in \(minutes) min: \(reminder.text)", #selector(cancelReminder(_:)))
                item.representedObject = reminder.id.uuidString
                item.toolTip = "Click to cancel"
            }
            let remindersItem = NSMenuItem(title: "Reminders (\(upcoming.count))", action: nil, keyEquivalent: "")
            remindersItem.submenu = remindersMenu
            menu.addItem(remindersItem)
        }
        menu.addItem(.separator())

        addItem(to: menu, "Come Here", #selector(comeHere))
        addItem(to: menu, brain.isResting ? "Wake Up" : "Take a Nap", #selector(toggleNap))
        menu.addItem(.separator())

        addItem(to: menu, "Live in the Menu Bar", #selector(toggleMenuBar)).state = inMenuBar ? .on : .off
        addItem(to: menu, "Follow My Pointer", #selector(toggleFollow)).state = followsCursor ? .on : .off
        addItem(to: menu, "Pixel Art", #selector(togglePixelArt)).state = pixelArt ? .on : .off
        addItem(to: menu, "Start at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off

        let sizeMenu = NSMenu()
        let current = inMenuBar ? menuBarSizeIndex : sizeIndex
        if inMenuBar {
            let fit = addItem(to: sizeMenu, "Fit the Menu Bar", #selector(pickSize(_:)))
            fit.tag = -1
            fit.state = current < 0 ? .on : .off
            sizeMenu.addItem(.separator())
        }
        for (index, size) in Self.sizes.enumerated() {
            let item = addItem(to: sizeMenu, size.name, #selector(pickSize(_:)))
            item.tag = index
            item.state = index == current ? .on : .off
        }
        let sizeItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        let coatMenu = NSMenu()
        for option in Coat.all {
            let item = addItem(to: coatMenu, option.name, #selector(pickCoat(_:)))
            item.representedObject = option.id
            item.state = option.id == currentCoat.id ? .on : .off
        }
        let coatItem = NSMenuItem(title: "Coat", action: nil, keyEquivalent: "")
        coatItem.submenu = coatMenu
        menu.addItem(coatItem)

        menu.addItem(.separator())
        addItem(to: menu, "Quit Mieze", #selector(quit), key: "q")
    }

    @discardableResult
    private func addItem(to menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func comeHere() {
        let pointer = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(pointer) }
        if let screen = pointerScreen, !screen.frame.contains(brain.position), !brain.isAirborne {
            // The pointer is on another display: drop in from the top of that one.
            brain.drop(at: CGPoint(x: pointer.x, y: screen.frame.maxY - 2))
        } else {
            brain.comeHere(to: pointer.x)
        }
    }

    @objc private func toggleNap() {
        if brain.isResting { brain.wake() } else { brain.nap() }
    }

    @objc private func toggleMenuBar() {
        inMenuBar.toggle()
        applyHome()
        // Drop in from the top of the screen: it lands in the menu bar, or falls all the way to the Dock.
        let top = (screen(around: brain.position)?.frame.maxY ?? brain.position.y) - 2
        brain.drop(at: CGPoint(x: brain.position.x, y: top))
        refreshWindow()
    }

    @objc private func toggleFollow() {
        let follow = !followsCursor
        followsCursor = follow
        brain.followCursor = follow
    }

    /// Uses macOS's own login items (System Settings → General → Login Items lists it too).
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                say("Okay, I won't start when you log in.")
            } else {
                try service.register()
                say("I'll be here every time you log in! 🐾")
            }
        } catch {
            say("😿 macOS said no: \(error.localizedDescription)", seconds: 10)
        }
    }

    @objc private func togglePixelArt() {
        pixelArt.toggle()
        refreshWindow()
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        if inMenuBar {
            menuBarSizeIndex = sender.tag
        } else {
            sizeIndex = max(0, sender.tag)
        }
        applyHome()
        brain.drop(at: CGPoint(x: brain.position.x, y: (screen(around: brain.position)?.frame.maxY ?? brain.position.y) - 2))
        refreshWindow()
    }

    @objc private func pickCoat(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let chosen = Coat.with(id: id)
        coat = chosen
        currentCoat = chosen
        refreshWindow()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Helping out

    /// Says something in a bubble over the cat's head.
    func say(_ text: String, seconds: TimeInterval? = nil, onClick: (() -> Void)? = nil) {
        dropMoment()
        bubble.show(text, seconds: seconds, onClick: onClick)
        refreshWindow()
    }

    private func openPrompt(_ placeholder: String, submit: @escaping (String) -> Void) {
        guard let screen = screen(around: brain.position) else { return }
        let head = CGPoint(x: brain.position.x, y: brain.position.y + 64 * brain.scale)
        dropMoment()
        bubble.hide()
        prompt.show(placeholder: placeholder, above: head, within: screen.visibleFrame, submit: submit)
    }

    @objc private func talk() {
        let hint = agent.isAvailable ? "Ask me anything, or tell me what to do…" : "note: …  or  10 min call mom"
        openPrompt(hint) { [weak self] text in self?.handleRequest(text) }
    }

    @objc private func askForReminder() {
        openPrompt("e.g. 10 min call mom · 1h stretch") { [weak self] text in
            guard let self = self else { return }
            if let parsed = QuickParse.reminder(text) {
                self.remind(after: parsed.seconds, text: parsed.text)
            } else if self.agent.isAvailable {
                self.handleRequest("Remind me: " + text)        // let Claude work out "at 3pm" and the like
            } else {
                self.say("I didn't catch the time. Try \"10 min call mom\".")
            }
        }
    }

    @objc private func askForNote() {
        openPrompt("Write a note…") { [weak self] text in self?.saveNote(text) }
    }

    /// Anything typed to the cat. Simple notes and reminders are handled right here; the rest goes to Claude.
    private func handleRequest(_ text: String) {
        if let note = QuickParse.note(text) {
            saveNote(note)
            return
        }
        guard agent.isAvailable else {
            if let parsed = QuickParse.reminder(text) {
                remind(after: parsed.seconds, text: parsed.text)
            } else {
                say("I can't find Claude on this Mac, so I can only do notes (\"note: …\") and reminders (\"10 min call mom\").")
            }
            return
        }
        guard !agent.isBusy else {
            say("One thing at a time, I'm still thinking! 🐾")
            return
        }
        say("Hmm… 💭", seconds: 120)
        agent.ask(text, context: store.summary() + "\n" + vocab.summary()) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let reply):
                self.alreadyKnown = []
                let done = reply.actions.compactMap { self.perform($0) }
                var message = reply.say.trimmingCharacters(in: .whitespacesAndNewlines)
                if message.isEmpty { message = done.isEmpty ? "Meow?" : done.joined(separator: " ") }
                if !self.alreadyKnown.isEmpty {
                    message += "\n(Already in your deck: " + self.alreadyKnown.joined(separator: ", ") + ")"
                }
                self.say(message)
                if !reply.actions.isEmpty { self.brain.pet() }
            case .failure(let failure):
                self.say("😿 " + failure.message, seconds: 12)
            }
        }
    }

    /// Carries out one action Claude asked for. Only these few things are possible.
    private func perform(_ action: [String: Any]) -> String? {
        let type = (action["type"] as? String)?.lowercased() ?? ""
        let text = (action["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let minutes = (action["minutes"] as? NSNumber)?.doubleValue ?? Double(action["minutes"] as? String ?? "")
        switch type {
        case "note" where !text.isEmpty:
            store.addNote(text)
            return "Noted!"
        case "remind":
            var seconds = minutes.map { $0 * 60 }
            if let at = action["at"] as? String,
               let when = QuickParse.clockTime(at, date: action["date"] as? String) {
                seconds = when.timeIntervalSinceNow
            }
            guard let wait = seconds, wait > 0, wait <= 3600 * 24 * 31 else { return nil }
            store.addReminder(after: wait, text: text.isEmpty ? "Time's up!" : text)
            return "Reminder set."
        case "focus":
            startFocus(minutes: Int(minutes ?? 25))
            return nil
        case "stop_focus":
            store.stopFocus()
            updateStatusTitle()
            return "Focus timer stopped."
        case "open":
            return open((action["target"] as? String) ?? "") ? nil : "I couldn't open that."
        case "vocab_add":
            let de = (action["de"] as? String) ?? "", en = (action["en"] as? String) ?? ""
            if vocab.add(de: de, en: en, level: action["level"] as? String) { return "Added \(de) to your German words." }
            if !de.isEmpty { alreadyKnown.append(de) }
            return nil
        case "vocab_practice":
            DispatchQueue.main.async { self.startPractice() }
            return nil
        default:
            return nil
        }
    }

    /// Opens an app by name, or a web page. Nothing else.
    private func open(_ target: String) -> Bool {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return false }
        if let url = URL(string: target), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            return NSWorkspace.shared.open(url)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", target]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func saveNote(_ text: String) {
        store.addNote(text)
        brain.pet()
        say("Noted! 📝 (\(store.notes.count) in my Notes menu)")
    }

    private func remind(after seconds: TimeInterval, text: String) {
        store.addReminder(after: seconds, text: text)
        let minutes = seconds < 60 ? "\(Int(seconds)) seconds" : seconds < 3600
            ? "\(Int((seconds / 60).rounded())) min" : String(format: "%.1f h", seconds / 3600)
        brain.pet()
        say("Okay! I'll remind you in \(minutes): \(text) ⏰")
    }

    @objc private func startDefaultFocus() { startFocus(minutes: 25) }

    private func startFocus(minutes: Int) {
        let minutes = min(max(minutes, 1), 240)
        store.addReminder(after: TimeInterval(minutes * 60), text: "Focus session done", focus: true)
        updateStatusTitle()
        say("Focus time! \(minutes) minutes. I'll nap quietly and wake you at the end. 🍅")
        brain.nap()
    }

    @objc private func stopFocus() {
        store.stopFocus()
        updateStatusTitle()
        brain.wake()
        say("Focus timer stopped.")
    }

    @objc private func copyNote(_ sender: NSMenuItem) {
        guard store.notes.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.notes[sender.tag].text, forType: .string)
        say("Copied! 📋")
    }

    @objc private func copyAllNotes() {
        let all = store.notes.map { "• " + $0.text }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(all, forType: .string)
        say("Copied all \(store.notes.count) notes! 📋")
    }

    @objc private func clearNotes() {
        let alert = NSAlert()
        alert.messageText = "Delete all \(store.notes.count) notes?"
        alert.informativeText = "This can't be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if alert.runModal() == .alertFirstButtonReturn {
            store.clearNotes()
            say("All clean! ✨")
        }
    }

    @objc private func cancelReminder(_ sender: NSMenuItem) {
        guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
        store.cancelReminder(id: id)
        say("Reminder cancelled.")
    }

    /// Fires anything that's due: the cat runs over to your pointer, chimes and shows the message.
    private func checkReminders() {
        updateStatusTitle()
        let due = store.takeDue()
        guard !due.isEmpty else { return }
        NSSound(named: "Glass")?.play()
        if brain.isResting { brain.wake() }
        if !brain.isAirborne { comeHere() }
        let lines = due.map { $0.isFocus ? "🎉 Focus done! Time for a little break." : "⏰ " + $0.text }
        say(lines.joined(separator: "\n"), seconds: 20)
        updateStatusTitle()
    }

    // MARK: - German practice

    private func makePractice() -> VocabPractice {
        let practice = VocabPractice(store: vocab)
        practice.onAnswer = { [weak self] correct in
            if correct { self?.brain.pet() }            // a little heart for every right answer
        }
        practice.onFinish = { [weak self] result in self?.practiceFinished(result) }
        return practice
    }

    @objc private func startPractice() {
        if practice.isOpen {
            practice.focus()
            return
        }
        guard let screen = screen(around: brain.position) else { return }
        dropMoment()
        bubble.hide()
        prompt.close()
        if brain.isResting && store.focus == nil { brain.wake() }
        let head = CGPoint(x: brain.position.x, y: brain.position.y + 64 * brain.scale)
        if !practice.start(near: head, within: screen.visibleFrame) {
            say("Nothing to practise right now: you're all caught up! Add new words from the German Words menu. 📚")
        }
    }

    private func runScriptedPractice(step: Int) {
        if step == 0 { startPractice() }
        let plan: [(Bool, Bool)] = [(true, false), (false, false), (true, true), (true, false), (false, false)]
        guard step < plan.count, practice.isOpen else { return }
        print(practice.scriptedAnswer(correctly: plan[step].0, typo: plan[step].1))
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.runScriptedPractice(step: step + 1) }
    }

    private func practiceFinished(_ result: VocabPractice.Result) {
        guard result.answered > 0 else {
            say("Bis später! 👋")
            return
        }
        var message = "✓ \(result.right) of \(result.answered) right."
        if result.finished {
            let streak = vocab.finishDay()
            message = "Fertig! 🎉 " + message + (streak > 1 ? " 🔥 \(streak)-day streak!" : " Day 1 of your streak!")
        } else {
            message = "Progress saved. " + message + " Finish a session to keep your streak going."
        }
        let tricky = result.missed.prefix(3).map(\.de)
        if !tricky.isEmpty { message += "\nTricky ones: " + tricky.joined(separator: ", ") }
        brain.pet()
        say(message, seconds: 12)
    }

    @objc private func addGermanWords() {
        openPrompt("der Hund = dog; schnell = fast (or just a word)") { [weak self] text in
            guard let self = self else { return }
            let parsed = VocabStore.parsePairs(text)
            let added = parsed.pairs.filter { self.vocab.add(de: $0.de, en: $0.en) }.count
            if !parsed.unpaired.isEmpty, self.agent.isAvailable {
                // No translation given: Claude fills in the meaning (and der/die/das for nouns).
                self.handleRequest("Add these to my German vocab practice: " + parsed.unpaired.joined(separator: ", "))
            } else if !parsed.unpaired.isEmpty {
                self.say("I need the meaning too, like \"der Hund = dog\".")
            } else if added > 0 {
                self.brain.pet()
                self.say("Added \(added) word\(added == 1 ? "" : "s")! They'll come up in your next practice. 📚")
            } else {
                self.say("Those are already in your deck. 🐾")
            }
        }
    }

    @objc private func pickLevel(_ sender: NSMenuItem) {
        guard let level = sender.representedObject as? String else { return }
        vocab.level = level
        say(level == "mixed" ? "New words will come from every level, A1 to C1. 🇩🇪"
                             : "New words will come from \(level) first, then the levels above it. 🇩🇪")
    }

    @objc private func pickNudgeHour(_ sender: NSMenuItem) {
        nudgeHour = sender.tag
        lastNudge = nil
        say(sender.tag < 0 ? "Okay, no more German reminders." : "I'll remind you to practise every day after \(sender.tag):00. 🇩🇪")
    }

    /// Once a day, from the chosen hour, the cat asks you to practise (again every 90 minutes until you do, until 23:00).
    private func checkGermanNudge(now: Date = Date()) {
        guard nudgeHour >= 0, !vocab.practisedToday(now: now), !practice.isOpen, !prompt.isOpen, store.focus == nil,
              !moment.isOpen, momentComing == nil else { return }
        let hour = Calendar.current.component(.hour, from: now)
        guard hour >= nudgeHour, hour < 23 else { return }
        if let last = lastNudge, now.timeIntervalSince(last) < 90 * 60 { return }
        guard Quiet.reason() == nil else { return }
        nudgeForGerman()
    }

    private func nudgeForGerman() {
        lastNudge = Date()
        NSSound(named: "Tink")?.play()
        if brain.isResting { brain.wake() }
        if !brain.isAirborne { comeHere() }
        let count = vocab.session(shuffle: false).count
        let streak = vocab.streak()
        let line = streak > 0 ? "Keep your 🔥 \(streak)-day streak going!" : "Just 5 minutes."
        say("Zeit für Deutsch! 🇩🇪 \(count) words are waiting. \(line)\nClick me to start.", seconds: 60) { [weak self] in
            self?.startPractice()
        }
    }

    // MARK: - One-word moments

    private func makeMoment() -> MomentCard {
        let card = MomentCard()
        card.onAnswer = { [weak self] word, right in
            guard let self = self else { return }
            let madeTheDay = self.vocab.answerMoment(word.id, correct: right)
            if self.speaksGerman && !Quiet.microphoneInUse() { self.voice.say(word.de) }
            if right { self.brain.pet() }
            if madeTheDay {
                let streak = self.vocab.streak()
                DispatchQueue.main.asyncAfter(deadline: .now() + (right ? 2.4 : 4.2)) { [weak self] in
                    self?.say("That's \(MomentPlan.forStreak) words today, so today counts! 🔥 \(streak) day\(streak == 1 ? "" : "s")")
                }
            }
        }
        card.onClose = { [weak self] outcome in
            self?.brain.isWaiting = false
            if outcome == .ignored { self?.vocab.ignoreMoment() }
        }
        return card
    }

    /// Every half minute: is this a good time for a word? Only while you're at the Mac, not mid-sentence, and not busy.
    private func checkMoment(now: Date = Date()) {
        let today = vocab.momentsOn(now)
        guard MomentPlan(perDay: momentsPerDay).isTime(now: now, answered: today.answered, ignored: today.ignored, last: lastMoment,
                                                       running: ProcessInfo.processInfo.systemUptime - launched),
              store.focus == nil, momentComing == nil, !moment.isOpen, !practice.isOpen, !prompt.isOpen, !bubble.isVisible,
              !agent.isBusy, !mouseIsDown, !brain.isAirborne, !brain.isNappingOnRequest else { return }
        func idle(_ type: CGEventType) -> TimeInterval { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type) }
        let typing = idle(.keyDown)
        guard typing > 4, min(typing, idle(.mouseMoved), idle(.scrollWheel)) < 60, Quiet.reason() == nil else { return }
        bringMoment()
    }

    @objc private func askOneWord() {
        if practice.isOpen {
            practice.focus()
            return
        }
        guard !moment.isOpen, momentComing == nil else { return }
        if !bringMoment() { say("No words to ask right now: you're all caught up! 📚") }
    }

    @discardableResult
    private func bringMoment() -> Bool {
        guard let word = vocab.nextMoment() else { return false }
        lastMoment = Date()
        bubble.hide()
        momentComing = word
        momentDeadline = ProcessInfo.processInfo.systemUptime + 6
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }), !screen.frame.contains(brain.position), !brain.isAirborne {
            brain.drop(at: CGPoint(x: pointer.x, y: screen.frame.maxY - 2))
        } else {
            brain.strollOver(to: pointer.x)
        }
        return true
    }

    /// Shows the card once she's there, or wherever she's got to after a few seconds.
    private func arriveWithMoment(_ now: TimeInterval) {
        guard let word = momentComing, !brain.isAirborne, !mouseIsDown else { return }
        let onTheWay = brain.state == .walk || brain.state == .run || brain.state == .land
        guard !onTheWay || now >= momentDeadline else { return }
        momentComing = nil
        guard let question = vocab.meanings(for: word) else { return }
        brain.isWaiting = true
        moment.show(word, meanings: question.options, answer: question.answer)
        refreshWindow()
    }

    /// Something else needs the space over her head.
    private func dropMoment() {
        momentComing = nil
        moment.interrupt()
    }

    @objc private func pickMoments(_ sender: NSMenuItem) {
        momentsPerDay = sender.tag
        say(sender.tag == 0 ? "Okay, no more quick words." : "I'll bring you up to \(sender.tag) quick words a day. 🇩🇪")
    }

    @objc private func toggleSpeech() {
        speaksGerman.toggle()
        if speaksGerman { voice.say("Hallo! Ich bin Mieze.") }
    }

    private func runTypingTest() {
        startPractice()
        let answers: [String?] = [nil, "xyz", nil]
        for (i, answer) in answers.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 + Double(i) * 1.4) { [weak self] in
                guard let self = self else { return }
                print("typing test:", self.practice.testType(answer))
                if answer != nil { _ = self.practice.testType("") }       // Return again moves on from a wrong answer
                if i == answers.count - 1 { NSApp.terminate(nil) }
                fflush(stdout)
            }
        }
    }

    private func runMomentTest(step: Int) {
        guard step < 3 else {
            let today = vocab.momentsOn(Date())
            print("moment test: answered \(today.answered), counts for today: \(vocab.practisedToday()), streak \(vocab.streak())")
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
            return
        }
        askOneWord()
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.5) { [weak self] in
            guard let self = self else { return }
            let folder = ProcessInfo.processInfo.environment["MIEZE_TEST_PICTURES"]
            if let folder = folder { self.moment.testPicture(to: "\(folder)/moment-\(step)-asked.png") }
            let still = self.brain.position.x
            print("moment test:", self.moment.testClick(right: step != 1), "| she waits: \(self.brain.isWaiting) at \(Int(still))")
            if let folder = folder { self.moment.testPicture(to: "\(folder)/moment-\(step)-answered.png") }
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.6) { [weak self] in self?.runMomentTest(step: step + 1) }
        }
    }

    /// While a focus timer runs, the minutes left show next to the cat icon in the menu bar.
    private func updateStatusTitle() {
        let left = store.focus.map { max(1, Int(($0.fire.timeIntervalSinceNow / 60).rounded(.up))) }
        guard left != focusMinutes, let button = statusItem?.button else { return }
        focusMinutes = left
        button.title = left.map { " \($0)m" } ?? ""
        button.imagePosition = left == nil ? .imageOnly : .imageLeading
    }
}
