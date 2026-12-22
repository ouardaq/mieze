import CoreGraphics
import Foundation

/// Runs the pet's brain through a long, scripted, sped-up life and checks it never misbehaves.
/// Run with: ScreenPet --self-test
enum SelfTest {
    static func run() -> Bool {
        var problems: [String] = []
        func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
            if !condition && problems.count < 12 { problems.append(message()) }
        }

        var world = World(floorY: 80, minX: 0, maxX: 1440, topY: 900)
        let brain = PetBrain(start: CGPoint(x: 700, y: 890), world: world, seed: 42)
        var script = Dice(seed: 7)
        var seconds: [PetBrain.State: CGFloat] = [:]
        var time: CGFloat = 0
        var pointer = CGPoint(x: 400, y: 400)
        var nextEvent: CGFloat = 6
        var holdingUntil: CGFloat?
        var fallingSince: CGFloat?
        let frameTimes: [CGFloat] = [1.0 / 60, 1.0 / 60, 1.0 / 30, 1.0 / 15]
        let sizes: [CGFloat] = [0.75, 1, 1.5, 2.25]
        let minutes: CGFloat = 45

        while time < minutes * 60 {
            let dt = frameTimes[Int(script.range(0, CGFloat(frameTimes.count)))]
            time += dt

            // The pointer wanders, with stretches where it sits still.
            if Int(time / 25) % 3 != 2 {
                pointer = CGPoint(x: 720 + 700 * sin(time * 0.21) * cos(time * 0.047), y: 450 + 380 * sin(time * 0.13))
            }
            // Now and then the Dock is resized and the display changes width.
            world.floorY = Int(time / 240) % 2 == 0 ? 80 : 30
            world.maxX = Int(time / 410) % 2 == 0 ? 1440 : 1024

            if let end = holdingUntil {
                if time >= end {
                    brain.release(velocity: CGVector(dx: script.range(-2800, 2800), dy: script.range(-1500, 2800)))
                    holdingUntil = nil
                }
            } else if time >= nextEvent {
                nextEvent = time + script.range(3, 35)
                switch Int(script.range(0, 7)) {
                case 0: brain.pet()
                case 1:
                    brain.grab(at: pointer)
                    holdingUntil = time + script.range(0.2, 2.5)
                case 2: brain.comeHere(to: pointer.x)
                case 3: brain.nap()
                case 4: brain.wake()
                case 5: brain.followCursor.toggle()
                default: brain.scale = sizes[Int(script.range(0, CGFloat(sizes.count)))]
                }
            }

            brain.update(dt: dt, pointer: pointer, world: world)

            let state = brain.state
            seconds[state, default: 0] += dt
            let at = "in \(state.rawValue) at t=\(Int(time))s"

            let position = brain.position
            expect(position.x.isFinite && position.y.isFinite, "position is not a number \(at)")
            let margin = 34 * brain.scale
            if state != .held {
                expect(position.x >= world.minX + margin - 0.5 && position.x <= world.maxX - margin + 0.5,
                       "walked off the side of the screen (x=\(position.x)) \(at)")
            }
            if state != .held && state != .fall && state != .jump {
                expect(abs(position.y - world.floorY) < 0.01, "not standing on the floor (y=\(position.y)) \(at)")
            }
            if state == .fall {
                if let since = fallingSince {
                    expect(time - since < 15, "has been falling for 15 seconds \(at)")
                } else {
                    fallingSince = time
                }
            } else {
                fallingSince = nil
            }

            let pose = brain.pose
            let numbers: [CGFloat] = [pose.crouch, pose.bob, pose.bodyAngle, pose.headAngle, pose.headDrop, pose.breath,
                                      pose.squash, pose.hop, pose.tailLift, pose.tailSway, pose.blink,
                                      pose.look.dx, pose.look.dy, pose.blush, pose.shadow] + pose.legAngle + pose.legLift
            expect(numbers.allSatisfy { $0.isFinite }, "a pose value is not a number \(at)")
            expect(abs(pose.bodyAngle) < 2.4, "the body spun too far (\(pose.bodyAngle)) \(at)")
            expect(pose.blink >= 0 && pose.blink <= 1.001, "blink out of range (\(pose.blink)) \(at)")
            expect(hypot(pose.look.dx, pose.look.dy) <= 1.001, "eyes looking outside their sockets \(at)")
            let rig = Rig(pose)
            expect(rig.legs.allSatisfy { $0.paw.x.isFinite && $0.paw.y.isFinite }, "a paw position is not a number \(at)")
            if !pose.airborne && pose.crouch < 0.5 && abs(pose.bodyAngle) < 0.2 {
                expect(rig.legs.allSatisfy { $0.paw.y > Rig.pawRadius - 0.01 }, "a paw sank into the floor \(at)")
            }
            expect(brain.particles.count < 40, "too many particles (\(brain.particles.count)) \(at)")
        }

        for state in PetBrain.State.allCases {
            expect((seconds[state] ?? 0) > 0, "never entered the \(state.rawValue) state")
        }

        // Clicks should land on the pet and pass through the empty space around it.
        let standing = Rig(brain.previewPose(.idle))
        expect(standing.contains(CGPoint(x: -4, y: 20)), "a click on the body should land")
        expect(standing.contains(CGPoint(x: 13, y: 34)), "a click on the head should land")
        expect(standing.contains(CGPoint(x: -17, y: 5)), "a click on a leg should land")
        expect(!standing.contains(CGPoint(x: 55, y: 60)), "a click beside the pet should pass through")
        expect(!standing.contains(CGPoint(x: -4, y: 80)), "a click above the pet should pass through")

        // Quick commands typed to the cat.
        func reminder(_ text: String) -> String {
            QuickParse.reminder(text).map { "\(Int($0.seconds))|\($0.text)" } ?? "nil"
        }
        let reminderCases: [(String, String)] = [
            ("10 min call mom", "600|call mom"),
            ("in 1h stretch", "3600|stretch"),
            ("remind me in 5 minutes to drink water", "300|drink water"),
            ("call mom in 10 minutes", "600|call mom"),
            ("remind me to feed the cat in 2 hours", "7200|feed the cat"),
            ("30s", "30|Time's up!"),
            ("1.5 h: meeting", "5400|meeting"),
            ("what's the weather?", "nil"),
        ]
        for (input, wanted) in reminderCases {
            let got = reminder(input)
            expect(got == wanted, "reminder \"\(input)\" parsed as \(got), wanted \(wanted)")
        }
        let morning = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 38))!
        let six = QuickParse.clockTime("18:00", now: morning).map { Int($0.timeIntervalSince(morning) / 60) }
        expect(six == 82, "6pm from 16:38 should be 82 minutes away, got \(String(describing: six))")
        let early = QuickParse.clockTime("09:15", now: morning).map { Int($0.timeIntervalSince(morning) / 60) }
        expect(early == 997, "09:15 from 16:38 should be tomorrow morning, got \(String(describing: early))")
        expect(QuickParse.note("note: buy milk") == "buy milk", "note: prefix")
        expect(QuickParse.note("Remember - wifi password is on the router") == "wifi password is on the router", "remember prefix")
        expect(QuickParse.note("what notes do I have?") == nil, "a question is not a note")
        let parsed = CatAgent.parse("Sure!\n{\"say\": \"Done\", \"actions\": [{\"type\":\"note\",\"text\":\"x\"}]}")
        expect(parsed.say == "Done" && parsed.actions.count == 1, "agent JSON reply parsing")
        expect(CatAgent.parse("just words").say == "just words", "plain-text agent reply")

        // Day and night: sleepy at 2 am, lively at 8 am.
        func share(at hour: CGFloat) -> (resting: CGFloat, active: CGFloat) {
            let pet = PetBrain(start: CGPoint(x: 700, y: 80), world: World(floorY: 80, minX: 0, maxX: 1440, topY: 900), seed: 9)
            pet.hour = hour
            var spent: [PetBrain.State: CGFloat] = [:]
            var t: CGFloat = 0
            while t < 40 * 60 {
                t += 1.0 / 30
                pet.update(dt: 1.0 / 30, pointer: CGPoint(x: 720 + 600 * sin(t * 0.2), y: 400), world: World(floorY: 80, minX: 0, maxX: 1440, topY: 900))
                spent[pet.state, default: 0] += 1.0 / 30
            }
            let total = spent.values.reduce(0, +)
            let resting = ((spent[.loaf] ?? 0) + (spent[.sleep] ?? 0)) / total
            let active = ((spent[.walk] ?? 0) + (spent[.run] ?? 0) + (spent[.jump] ?? 0)) / total
            return (resting, active)
        }
        let night = share(at: 2), dawn = share(at: 8)
        print(String(format: "Night (2 am): %.0f%% resting, %.0f%% on the move · Morning (8 am): %.0f%% resting, %.0f%% on the move",
                     night.resting * 100, night.active * 100, dawn.resting * 100, dawn.active * 100))
        expect(night.resting > dawn.resting + 0.2, "should rest much more at night")
        expect(dawn.active > night.active * 2, "should move around much more in the morning")
        let curve = PetBrain(start: .zero, world: world)
        curve.hour = 3; let e3 = curve.energy
        curve.hour = 8; let e8 = curve.energy
        curve.hour = 21; let e21 = curve.energy
        expect(e3 < 0.3 && e8 > 0.9 && e21 > e3 && e21 < e8, "energy curve: 3am \(e3), 8am \(e8), 9pm \(e21)")

        // German practice: marking answers
        let marks: [(String, String, VocabCheck.Verdict)] = [
            ("der Hund", "der Hund", .correct), ("Der hund", "der Hund", .correct), ("die Tuer", "die Tür", .correct),
            ("schliessen", "schließen", .correct), ("Hund", "der Hund", .article), ("das Hund", "der Hund", .article),
            ("die Katzen", "die Katze", .typo), ("Katze", "die Katze", .article), ("der Kaze", "die Katze", .article),
            ("mache", "machen", .typo), ("hund", "die Katze", .wrong), ("", "der Hund", .wrong), ("gut", "gat", .wrong),
            ("schwierig", "schwer / schwierig", .correct), ("Entschuldigung!", "Entschuldigung", .correct),
        ]
        for (answer, wanted, verdict) in marks {
            let got = VocabCheck.check(answer, against: wanted)
            expect(got == verdict, "\"\(answer)\" for \"\(wanted)\" marked \(got), wanted \(verdict)")
        }

        // German practice: schedule and streak
        let suite = "io.github.ouardaq.mieze.selftest"
        UserDefaults().removePersistentDomain(forName: suite)
        let testDefaults = UserDefaults(suiteName: suite)!
        let deck = VocabStore(defaults: testDefaults)
        expect(deck.cards.count >= 150, "starter deck has only \(deck.cards.count) words")
        expect(Set(deck.cards.map { VocabCheck.fold($0.de) }).count == deck.cards.count, "starter deck has duplicates")
        expect(deck.cards.allSatisfy { !$0.de.isEmpty && !$0.en.isEmpty && !$0.de.contains("=") }, "a starter card is malformed")
        let day1 = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 19))!
        let first = deck.session(now: day1, shuffle: false)
        expect(first.count == VocabStore.newPerDay && first.allSatisfy(\.isNew), "day 1 should be \(VocabStore.newPerDay) new words, got \(first.count)")
        expect(deck.add(de: "der Löffel", en: "spoon") && !deck.add(de: "der loeffel", en: "spoon"), "adding a word / refusing a duplicate")
        expect(deck.session(now: day1, shuffle: false).first?.de == "der Löffel", "your own words should come first")
        for (i, card) in first.enumerated() { deck.grade(card.id, correct: i != 0, now: day1) }
        expect(deck.finishDay(now: day1) == 1 && deck.practisedToday(now: day1), "streak after day 1")
        let day2 = Calendar.current.date(byAdding: .day, value: 1, to: day1)!
        let second = deck.session(now: day2, shuffle: false)
        expect(second.contains { $0.id == first[0].id }, "a missed word should come back the next day")
        expect(!second.contains { $0.id == first[1].id }, "a known word shouldn't come back the next day")
        let day4 = Calendar.current.date(byAdding: .day, value: 3, to: day1)!
        expect(deck.session(now: day4, shuffle: false).contains { $0.id == first[1].id }, "a known word should come back after 3 days")
        expect(deck.finishDay(now: day2) == 2, "streak after day 2")
        expect(deck.streak(now: day4) == 0, "a skipped day ends the streak")
        expect(deck.finishDay(now: day4) == 1, "streak restarts")
        let levelled = VocabStore(defaults: testDefaults)
        for lvl in VocabStarter.levels {
            expect(levelled.count(level: lvl).total >= 40, "level \(lvl) has only \(levelled.count(level: lvl).total) words")
        }
        levelled.level = "C1"
        let c1 = levelled.session(now: day4, shuffle: false).filter { $0.isNew && !$0.mine }
        expect(!c1.isEmpty && c1.allSatisfy { $0.level == "C1" }, "with C1 chosen, new words should be C1")
        levelled.level = "mixed"
        let mixedLevels = Set(levelled.session(now: day4, shuffle: false).filter { $0.isNew && !$0.mine }.compactMap(\.level))
        expect(mixedLevels.count >= 4, "mixed should bring several levels, got \(mixedLevels.sorted())")
        let pairs = VocabStore.parsePairs("der Hund = dog; schnell=fast\nSchmetterling")
        expect(pairs.pairs.count == 2 && pairs.unpaired == ["Schmetterling"], "parsing added words")
        UserDefaults().removePersistentDomain(forName: suite)

        // One-word moments: every word gets three different meanings with one right answer
        let quick = VocabStore(defaults: UserDefaults(suiteName: suite)!)
        for card in quick.cards {
            guard let question = quick.meanings(for: card) else {
                expect(false, "no meanings to offer for \(card.de)")
                continue
            }
            expect(question.options.count == 3 && Set(question.options).count == 3 && question.options[question.answer] == card.en,
                   "bad choices for \(card.de): \(question.options)")
        }
        let asked = quick.nextMoment(now: day1)!
        expect(asked.isNew, "with nothing due, a moment should bring a new word")
        expect(!quick.answerMoment(asked.id, correct: true, now: day1), "one answer shouldn't count as practising")
        expect(quick.cards.first { $0.id == asked.id }?.box == 1, "picking the meaning moves a new word up one step")
        expect(quick.nextMoment(now: day1)?.id != asked.id, "the same word shouldn't be asked twice in a day")
        expect(quick.nextMoment(now: day2)?.id == asked.id, "yesterday's word should be asked again first")
        for _ in 0..<8 { quick.grade(asked.id, correct: true, picked: true, now: day1) }
        expect(quick.cards.first { $0.id == asked.id }?.box == VocabStore.highestPickedBox, "picking shouldn't reach the longest waits")
        for _ in 0..<8 { quick.grade(asked.id, correct: true, now: day1) }
        quick.grade(asked.id, correct: true, picked: true, now: day1)
        expect(quick.cards.first { $0.id == asked.id }?.box == VocabStore.intervals.count - 1, "picking shouldn't set a typed word back")
        _ = quick.answerMoment(quick.nextMoment(now: day1)!.id, correct: false, now: day1)
        expect(quick.answerMoment(quick.nextMoment(now: day1)!.id, correct: true, now: day1) && quick.practisedToday(now: day1),
               "the third answer should make the day count")
        expect(quick.momentsOn(day1).answered == 3 && quick.momentsOn(day2).answered == 0, "answers are counted per day")
        UserDefaults().removePersistentDomain(forName: suite)

        // …and they come at sensible times
        let plan = MomentPlan(perDay: 5)
        func ask(_ hour: Int, answered: Int = 0, ignored: Int = 0, minutesAgo: Double? = nil, running: TimeInterval = 3600) -> Bool {
            let now = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: hour, minute: 5))!
            return plan.isTime(now: now, answered: answered, ignored: ignored, last: minutesAgo.map { now.addingTimeInterval(-$0 * 60) }, running: running)
        }
        expect(ask(9) && ask(21) && !ask(8) && !ask(22) && !ask(2), "moments only between 9:00 and 22:00")
        expect(!ask(12, minutesAgo: 60) && ask(12, minutesAgo: 90), "moments are spread out")
        expect(!ask(12, answered: 5) && !ask(12, ignored: 3) && !ask(12, running: 60), "moments stop when done, ignored, or just launched")
        expect(!MomentPlan(perDay: 0).isTime(now: day1, answered: 0, ignored: 0, last: nil, running: 3600), "\"Never\" means never")

        // She stands still while she waits for an answer
        let waiting = PetBrain(start: CGPoint(x: 700, y: 80), world: world, seed: 5)
        waiting.hour = 8
        for _ in 0..<60 { waiting.update(dt: 1.0 / 30, pointer: CGPoint(x: 900, y: 400), world: world) }
        waiting.strollOver(to: 900)
        for _ in 0..<30 { waiting.update(dt: 1.0 / 30, pointer: CGPoint(x: 900, y: 400), world: world) }
        waiting.isWaiting = true
        let spot = waiting.position.x
        for _ in 0..<(60 * 30) { waiting.update(dt: 1.0 / 30, pointer: CGPoint(x: 200, y: 400), world: world) }
        expect(waiting.position.x == spot && waiting.state == .idle, "she should stand still while waiting, but moved \(waiting.position.x - spot) (\(waiting.state))")

        let summary = PetBrain.State.allCases
            .map { "\($0.rawValue) \(Int(seconds[$0] ?? 0))s" }
            .joined(separator: ", ")
        print("Simulated \(Int(minutes)) minutes: \(summary)")
        if problems.isEmpty {
            print("Self-test passed.")
        } else {
            print("Self-test FAILED:")
            problems.forEach { print("  - \($0)") }
        }
        return problems.isEmpty
    }
}
