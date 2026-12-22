import Foundation

// MARK: - Cards and the daily schedule

/// One word to learn. The English side is the prompt; you type the German.
struct VocabCard: Codable, Equatable {
    var id = UUID()
    var de: String               // "der Hund"; alternatives separated by " / "
    var en: String               // "dog"
    var mine = false             // added by you (practised before the starter words)
    var level: String? = nil     // "A1" … "C1" for starter words
    var box = 0                  // 0 = never practised; higher = known for longer
    var due: Date?               // the day it next comes up (start of that day)
    var right = 0
    var wrong = 0

    var isNew: Bool { box == 0 }
}

/// The deck, the spaced-repetition schedule and the daily streak, saved between launches.
///
/// It's a Leitner system: a word you get right waits longer before it comes back
/// (1, 3, 7, 14, 30, then 60 days); a word you miss comes back tomorrow.
final class VocabStore {
    static let intervals = [0, 1, 3, 7, 14, 30, 60]      // days, indexed by box
    static let maxReviews = 25
    static let newPerDay = 6
    static let sessionSeconds: TimeInterval = 5 * 60

    private let defaults: UserDefaults
    private let calendar = Calendar.current
    private(set) var cards: [VocabCard] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "vocabCards"),
           let saved = try? JSONDecoder().decode([VocabCard].self, from: data) {
            cards = saved
            mergeStarterWords()
        } else {
            cards = VocabStarter.cards()
            save()
        }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(cards), forKey: "vocabCards")
    }

    /// A deck saved by an older version gets the newer starter words and their levels; progress is kept.
    private func mergeStarterWords() {
        var index: [String: Int] = [:]
        for (i, card) in cards.enumerated() { index[VocabCheck.fold(card.de)] = i }
        var changed = false
        for starter in VocabStarter.cards() {
            if let i = index[VocabCheck.fold(starter.de)] {
                if cards[i].level == nil && !cards[i].mine {
                    cards[i].level = starter.level
                    changed = true
                }
            } else {
                cards.append(starter)
                changed = true
            }
        }
        if changed { save() }
    }

    // MARK: Level

    /// Which new words to bring in: one level ("B1"), or "mixed" for a bit of every level each day.
    var level: String {
        get { defaults.string(forKey: "vocabLevel") ?? "mixed" }
        set { defaults.set(newValue, forKey: "vocabLevel") }
    }

    private static func rank(_ level: String?) -> Int { VocabStarter.levels.firstIndex(of: level ?? "") ?? 0 }

    /// New words in the order they'll be introduced: your own first (newest first), then starter words for your level.
    private func newWordOrder() -> [VocabCard] {
        let fresh = cards.enumerated().filter { $0.element.isNew }
        let mine = fresh.filter { $0.element.mine }.reversed().map(\.element)
        let starter = fresh.filter { !$0.element.mine }.map(\.element)
        if level == "mixed" {
            // Round-robin through A1, A2, B1, B2, C1, so each day brings words from every level.
            var queues = VocabStarter.levels.map { lvl in starter.filter { ($0.level ?? "A1") == lvl } }
            var mixed: [VocabCard] = []
            while queues.contains(where: { !$0.isEmpty }) {
                for i in queues.indices where !queues[i].isEmpty { mixed.append(queues[i].removeFirst()) }
            }
            return mine + mixed
        }
        // Your level first, then the levels above it, then any easier words you haven't seen.
        let chosen = Self.rank(level)
        let ordered = starter.enumerated().sorted { a, b in
            let ra = Self.rank(a.element.level), rb = Self.rank(b.element.level)
            let ka = ra >= chosen ? ra - chosen : 10 + chosen - ra
            let kb = rb >= chosen ? rb - chosen : 10 + chosen - rb
            return (ka, a.offset) < (kb, b.offset)
        }.map(\.element)
        return mine + ordered
    }

    func count(level: String) -> (total: Int, learned: Int) {
        let inLevel = cards.filter { $0.level == level }
        return (inLevel.count, inLevel.filter { $0.box >= 3 }.count)
    }

    // MARK: Days and the streak

    static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private var lastDay: String? {
        get { defaults.string(forKey: "vocabLastDay") }
        set { defaults.set(newValue, forKey: "vocabLastDay") }
    }

    private var storedStreak: Int {
        get { defaults.integer(forKey: "vocabStreak") }
        set { defaults.set(newValue, forKey: "vocabStreak") }
    }

    func practisedToday(now: Date = Date()) -> Bool { lastDay == Self.dayKey(now) }

    /// Days in a row with a finished session or a few one-word answers; it only counts while today or yesterday was one of them.
    func streak(now: Date = Date()) -> Int {
        guard let last = lastDay else { return 0 }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        return last == Self.dayKey(now) || last == Self.dayKey(yesterday) ? storedStreak : 0
    }

    /// Call when a session is finished. Returns the streak.
    @discardableResult
    func finishDay(now: Date = Date()) -> Int {
        let today = Self.dayKey(now)
        if lastDay != today {
            storedStreak = streak(now: now) + 1
            lastDay = today
        }
        return storedStreak
    }

    // MARK: Sessions

    private func startOfDay(_ date: Date) -> Date { calendar.startOfDay(for: date) }

    func isDue(_ card: VocabCard, now: Date = Date()) -> Bool {
        guard !card.isNew, let due = card.due else { return false }
        return due <= startOfDay(now)
    }

    func dueCount(now: Date = Date()) -> Int { cards.filter { isDue($0, now: now) }.count }
    var newCount: Int { cards.filter(\.isNew).count }
    var learnedCount: Int { cards.filter { $0.box >= 3 }.count }

    /// Today's words: what's due (most overdue first), then a few new ones, your own words before the starter ones.
    func session(now: Date = Date(), shuffle: Bool = true) -> [VocabCard] {
        var reviews = cards.filter { isDue($0, now: now) }
            .sorted { ($0.due ?? .distantPast, $0.box) < ($1.due ?? .distantPast, $1.box) }
        reviews = Array(reviews.prefix(Self.maxReviews))
        let fresh = newWordOrder().prefix(reviews.count >= 20 ? 2 : Self.newPerDay)
        if shuffle { reviews.shuffle() }
        // New words are spread through the session rather than bunched at the end.
        var result = reviews
        for (i, card) in fresh.enumerated() {
            let slot = min(result.count, (i + 1) * max(1, result.count / (fresh.count + 1)) + i)
            result.insert(card, at: slot)
        }
        return result
    }

    /// Records the first answer to a card in a session and schedules when it comes back.
    /// Picking the meaning from a list is easier than typing the German, so it moves a word along more slowly
    /// and never to the longest waits.
    func grade(_ id: UUID, correct: Bool, picked: Bool = false, now: Date = Date()) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        if correct && picked {
            cards[i].right += 1
            cards[i].box = max(cards[i].box, min(cards[i].box + 1, Self.highestPickedBox))
        } else if correct {
            cards[i].right += 1
            // A brand-new word you already know skips ahead a little.
            cards[i].box = min(cards[i].box + (cards[i].isNew ? 2 : 1), Self.intervals.count - 1)
        } else {
            cards[i].wrong += 1
            cards[i].box = 1
        }
        cards[i].due = calendar.date(byAdding: .day, value: Self.intervals[cards[i].box], to: startOfDay(now))
        save()
    }

    // MARK: One-word moments

    static let highestPickedBox = 4                      // 14 days

    /// How many one-word questions were answered, and ignored in a row, on a day.
    func momentsOn(_ day: Date) -> (answered: Int, ignored: Int) {
        guard defaults.string(forKey: "vocabMomentDay") == Self.dayKey(day) else { return (0, 0) }
        return (defaults.integer(forKey: "vocabMomentsAnswered"), defaults.integer(forKey: "vocabMomentsIgnored"))
    }

    private func setMoments(_ value: (answered: Int, ignored: Int), on day: Date) {
        defaults.set(Self.dayKey(day), forKey: "vocabMomentDay")
        defaults.set(value.answered, forKey: "vocabMomentsAnswered")
        defaults.set(value.ignored, forKey: "vocabMomentsIgnored")
    }

    /// The next single word to ask: whatever is most overdue, otherwise something new.
    func nextMoment(now: Date = Date()) -> VocabCard? {
        cards.filter { isDue($0, now: now) }.min { ($0.due ?? .distantPast, $0.box) < ($1.due ?? .distantPast, $1.box) }
            ?? newWordOrder().first
    }

    /// Three meanings, one of them right. The wrong ones are the same kind of word, near the same level,
    /// and never share a word with the right one, so there's only one good answer.
    func meanings(for card: VocabCard) -> (options: [String], answer: Int)? {
        let taken = Self.keywords(card.en), kind = Self.kind(card), rank = Self.rank(card.level)
        var used = [taken], wrong: [String] = []
        let others = cards.filter { $0.id != card.id && $0.de != card.de }.shuffled()
        func distance(_ other: VocabCard) -> Int {
            (Self.kind(other) == kind ? 0 : 10) + abs(Self.rank(other.level) - rank)
        }
        for other in others.enumerated().sorted(by: { (distance($0.element), $0.offset) < (distance($1.element), $1.offset) }).map(\.element) {
            let words = Self.keywords(other.en)
            guard !words.isEmpty, used.allSatisfy({ $0.isDisjoint(with: words) }) else { continue }
            used.append(words)
            wrong.append(other.en)
            if wrong.count == 2 { break }
        }
        guard wrong.count == 2 else { return nil }
        let answer = Int.random(in: 0...2)
        wrong.insert(card.en, at: answer)
        return (wrong, answer)
    }

    private static func kind(_ card: VocabCard) -> Int {
        VocabCheck.needsArticle(card.de) ? 0 : card.en.lowercased().hasPrefix("to ") ? 1 : 2
    }

    private static func keywords(_ english: String) -> Set<String> {
        let words = Set(VocabCheck.fold(english).split(separator: " ").map(String.init))
        let small: Set<String> = ["to", "a", "an", "the", "of", "sth", "sb", "something", "someone"]
        let telling = words.subtracting(small)
        return telling.isEmpty ? words : telling
    }

    /// Records an answer. Returns true when it's the one that makes today count for the streak.
    func answerMoment(_ id: UUID, correct: Bool, now: Date = Date()) -> Bool {
        grade(id, correct: correct, picked: true, now: now)
        let today = momentsOn(now)
        setMoments((today.answered + 1, 0), on: now)
        guard today.answered + 1 >= MomentPlan.forStreak, !practisedToday(now: now) else { return false }
        finishDay(now: now)
        return true
    }

    func ignoreMoment(now: Date = Date()) {
        let today = momentsOn(now)
        setMoments((today.answered, today.ignored + 1), on: now)
    }

    // MARK: Adding words

    /// Adds a word unless it's already in the deck. Returns false for duplicates and blanks.
    @discardableResult
    func add(de: String, en: String, level: String? = nil) -> Bool {
        let de = de.trimmingCharacters(in: .whitespacesAndNewlines)
        let en = en.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !de.isEmpty, !en.isEmpty, de.count <= 80, en.count <= 80 else { return false }
        let key = VocabCheck.fold(de)
        guard !cards.contains(where: { VocabCheck.fold($0.de) == key }) else { return false }
        let lvl = level.map { $0.uppercased() }.flatMap { VocabStarter.levels.contains($0) ? $0 : nil }
        cards.append(VocabCard(de: de, en: en, mine: true, level: lvl))
        save()
        return true
    }

    /// "der Hund = dog; schnell = fast" → the pairs. Lines without "=" come back separately.
    static func parsePairs(_ text: String) -> (pairs: [(de: String, en: String)], unpaired: [String]) {
        var pairs: [(String, String)] = [], unpaired: [String] = []
        for chunk in text.split(whereSeparator: { $0 == ";" || $0 == "\n" }) {
            let parts = chunk.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
                pairs.append((parts[0], parts[1]))
            } else if let word = parts.first, !word.isEmpty {
                unpaired.append(word)
            }
        }
        return (pairs, unpaired)
    }

    /// What the AI agent is told about the deck.
    func summary(now: Date = Date()) -> String {
        let mine = cards.filter(\.mine).suffix(15).map { "\($0.de) = \($0.en)" }
        return "German vocab practice (new words from level: \(level == "mixed" ? "mixed A1–C1" : level)): \(cards.count) words (\(learnedCount) well learned, \(newCount) not yet practised), "
            + "\(dueCount(now: now)) due today, practised today: \(practisedToday(now: now) ? "yes" : "no"), "
            + "streak: \(streak(now: now)) days."
            + (mine.isEmpty ? "" : " Words the user added recently: " + mine.joined(separator: "; ") + ".")
    }
}

// MARK: - Marking answers

enum VocabCheck {
    enum Verdict: Equatable {
        case correct
        case typo                 // one letter off: counts as right
        case article              // right word, missing or wrong der/die/das
        case wrong
    }

    private static let articles: Set<String> = ["der", "die", "das"]

    /// Lowercase, umlauts written out (ä → ae, ß → ss) so any keyboard works, punctuation dropped.
    static func fold(_ text: String) -> String {
        var s = text.lowercased()
        for (a, b) in [("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        s = String(s.unicodeScalars.map { CharacterSet.letters.contains($0) ? Character($0) : " " })
        return s.split(separator: " ").joined(separator: " ")
    }

    /// The accepted answers: "schwer / schwierig" → ["schwer", "schwierig"].
    static func answers(_ expected: String) -> [String] {
        expected.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func needsArticle(_ expected: String) -> Bool {
        answers(expected).contains { splitArticle(fold($0)).article != nil }
    }

    private static func splitArticle(_ folded: String) -> (article: String?, word: String) {
        let parts = folded.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, articles.contains(parts[0]) { return (parts[0], parts[1]) }
        return (nil, folded)
    }

    static func check(_ answer: String, against expected: String) -> Verdict {
        let given = fold(answer)
        guard !given.isEmpty else { return .wrong }
        var best = Verdict.wrong
        for option in answers(expected) {
            let want = fold(option)
            if given == want { return .correct }
            let w = splitArticle(want), g = splitArticle(given)
            if w.article != nil, g.article != w.article, g.word == w.word || isTypo(g.word, w.word) {
                best = .article                                   // "Hund" or "das Hund" for "der Hund"
            } else if isTypo(given, want), best == .wrong {
                best = .typo
            }
        }
        return best
    }

    /// One letter added, missing or changed, in a word long enough that it's clearly a slip.
    static func isTypo(_ a: String, _ b: String) -> Bool {
        guard max(a.count, b.count) >= 5 else { return false }
        return distance(Array(a), Array(b)) <= 1
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[b.count]
    }
}

// MARK: - Starter words

/// Everyday words to begin with, grouped by CEFR level (A1 beginner … C1 advanced), most useful first.
/// Add your own from the menu or by asking the cat.
enum VocabStarter {
    static let levels = ["A1", "A2", "B1", "B2", "C1"]

    static let list = """
    #A1
    der Hund=dog; die Katze=cat; das Haus=house; die Wohnung=apartment; das Wasser=water; das Brot=bread
    die Milch=milk; der Kaffee=coffee; der Tee=tea; das Essen=food; der Freund=friend (male); die Freundin=friend (female)
    die Familie=family; die Mutter=mother; der Vater=father; der Bruder=brother; die Schwester=sister; das Kind=child
    der Mann=man; die Frau=woman; die Arbeit=work; die Zeit=time; der Tag=day; die Woche=week
    der Monat=month; das Jahr=year; die Stunde=hour; heute=today; morgen=tomorrow; gestern=yesterday
    der Morgen=morning; der Abend=evening; die Nacht=night; jetzt=now; hier=here; dort=there
    sein=to be; haben=to have; machen=to do / to make; gehen=to go (on foot); kommen=to come; fahren=to drive
    sehen=to see; hören=to hear; sprechen=to speak; sagen=to say; fragen=to ask; essen=to eat
    trinken=to drink; schlafen=to sleep; arbeiten=to work; lernen=to learn; wohnen=to live (reside); kaufen=to buy
    bezahlen=to pay; lesen=to read; schreiben=to write; verstehen=to understand; wissen=to know (a fact); kennen=to know (a person)
    finden=to find; suchen=to look for; brauchen=to need; helfen=to help; warten=to wait; spielen=to play
    bleiben=to stay; geben=to give; nehmen=to take; öffnen=to open; schließen=to close; beginnen=to begin
    groß=big; klein=small; gut=good; schlecht=bad; schön=beautiful; neu=new
    alt=old; jung=young; schnell=fast; langsam=slow; teuer=expensive; billig=cheap
    kalt=cold; heiß=hot; müde=tired; einfach=easy; früh=early; spät=late
    immer=always; nie=never; oft=often; manchmal=sometimes; vielleicht=maybe; links=left
    rechts=right (direction); danke=thank you; bitte=please; Entschuldigung=excuse me / sorry; das Auto=car; der Zug=train
    der Bahnhof=train station; die Straße=street; die Stadt=city; das Land=country; das Geld=money; der Preis=price
    der Markt=market; der Apfel=apple; die Kartoffel=potato; das Ei=egg; der Käse=cheese; das Fleisch=meat
    der Fisch=fish; das Gemüse=vegetables; das Obst=fruit; der Zucker=sugar; das Salz=salt; das Bier=beer
    der Wein=wine; das Büro=office; das Handy=mobile phone; die Schule=school; das Buch=book; die Frage=question
    die Antwort=answer; die Sprache=language; das Wort=word; der Name=name; der Tisch=table; der Stuhl=chair
    das Bett=bed; die Tür=door; das Fenster=window; die Küche=kitchen; das Zimmer=room; der Arzt=doctor
    der Kopf=head; die Hand=hand; das Wetter=weather; die Sonne=sun; der Regen=rain; der Schnee=snow
    der Baum=tree; die Blume=flower; das Meer=sea; der Berg=mountain; die Musik=music; das Wochenende=weekend
    der Geburtstag=birthday; das Fahrrad=bicycle; kochen=to cook; mögen=to like; lieben=to love; denken=to think
    #A2
    der Schlüssel=key; die Rechnung=bill (to pay); das Geschäft=shop; die Apotheke=pharmacy; das Krankenhaus=hospital; das Herz=heart
    der Flughafen=airport; der Urlaub=vacation; das Geschenk=present (gift); die Zeitung=newspaper; der Himmel=sky; die Brille=glasses
    die Erdbeere=strawberry; der Schmetterling=butterfly; der Termin=appointment; die Reise=trip; die Fahrkarte=ticket (for a train or bus); die Haltestelle=stop (bus or tram)
    die Hochzeit=wedding; die Gesundheit=health; der Schmerz=pain; die Erkältung=a cold (illness); die Kleidung=clothes; das Hemd=shirt
    die Hose=trousers; der Schuh=shoe; die Jacke=jacket; der Kühlschrank=fridge; der Nachbar=neighbour; die Miete=rent
    die Ausbildung=vocational training; der Lebenslauf=CV (résumé); die Bewerbung=application (for a job); die Gebühr=fee
    vergessen=to forget; glauben=to believe; reisen=to travel; werden=to become; umsteigen=to change (trains); anrufen=to call (on the phone)
    einladen=to invite; umziehen=to move (house); sich beeilen=to hurry; sich freuen=to be glad; erklären=to explain; erzählen=to tell (a story)
    verdienen=to earn; zeigen=to show; versuchen=to try; benutzen=to use; bestellen=to order; mitbringen=to bring along
    krank=ill; gesund=healthy; bequem=comfortable; gefährlich=dangerous; laut=loud; leise=quiet
    pünktlich=on time; wichtig=important; traurig=sad; glücklich=happy; schwierig=difficult; schwer=heavy
    geradeaus=straight ahead; schon=already; noch=still; deshalb=that's why (therefore); zuerst=first (at first); endlich=finally
    #B1
    die Erfahrung=experience; die Entscheidung=decision; die Möglichkeit=possibility; die Umwelt=environment; die Gesellschaft=society; der Vorteil=advantage
    der Nachteil=disadvantage; die Meinung=opinion; die Lösung=solution; die Verantwortung=responsibility; das Ergebnis=result; der Unterschied=difference
    die Erlaubnis=permission; das Gefühl=feeling; die Ursache=cause; die Folge=consequence; die Gewohnheit=habit; die Beziehung=relationship
    die Zukunft=future; die Vergangenheit=past; die Veranstaltung=event; der Vertrag=contract; die Versicherung=insurance; die Steuer=tax
    die Anzeige=advertisement; die Gelegenheit=opportunity; der Zweck=purpose; die Ahnung=idea (clue); der Unfall=accident; die Pflicht=duty
    sich entscheiden=to decide; sich erinnern=to remember; sich beschweren=to complain; vermeiden=to avoid; erwarten=to expect; überzeugen=to convince
    empfehlen=to recommend; unterstützen=to support; vergleichen=to compare; beschreiben=to describe; behaupten=to claim; teilnehmen=to take part
    verbessern=to improve; erreichen=to reach / to achieve; verlangen=to demand; zögern=to hesitate; vereinbaren=to agree on (arrange); sich gewöhnen=to get used to
    zuverlässig=reliable; ehrlich=honest; neugierig=curious; geduldig=patient; ungefähr=approximately; eigentlich=actually
    wahrscheinlich=probably; selbstständig=independent; enttäuscht=disappointed; überrascht=surprised; erfolgreich=successful; notwendig=necessary
    sowieso=anyway; außerdem=besides (moreover); trotzdem=nevertheless; allerdings=however (admittedly); damals=back then; inzwischen=meanwhile
    #B2
    die Herausforderung=challenge; die Voraussetzung=prerequisite; die Auswirkung=impact (effect); der Zusammenhang=connection (context); die Maßnahme=measure (step taken); die Einschränkung=restriction
    die Wahrnehmung=perception; die Absicht=intention; der Anspruch=entitlement (claim); die Behörde=authority (government office); der Aufwand=effort (time and expense); der Ansatz=approach
    die Nachhaltigkeit=sustainability; die Gleichberechtigung=equal rights; das Vorurteil=prejudice; die Bedingung=condition; der Einfluss=influence; das Verhältnis=ratio (relationship between things)
    die Leistung=performance (achievement); die Kenntnis=knowledge; der Rückgang=decline; die Zustimmung=approval (consent); der Verdacht=suspicion; die Ausnahme=exception
    beeinflussen=to influence; berücksichtigen=to take into account; bewältigen=to cope with; gewährleisten=to ensure (guarantee); verzichten=to do without; hervorheben=to emphasise
    nachweisen=to prove; widersprechen=to contradict; ermöglichen=to make possible; beurteilen=to assess (judge); sich auseinandersetzen=to grapple with (engage with); feststellen=to establish (notice)
    nachhaltig=sustainable; umstritten=controversial; vielfältig=diverse; anspruchsvoll=demanding; offensichtlich=obvious; vorübergehend=temporary
    erheblich=considerable; ausführlich=detailed; zwangsläufig=inevitably; einigermaßen=reasonably (fairly); überwiegend=predominantly; hingegen=on the other hand
    gegebenenfalls=if necessary; bezüglich=regarding; angemessen=appropriate; vorsichtig=careful (cautious); beträchtlich=substantial; gründlich=thorough
    #C1
    die Auseinandersetzung=dispute (argument); die Beeinträchtigung=impairment; der Sachverhalt=the facts (of a matter); die Gegebenheit=circumstance; die Beschaffenheit=nature (makeup of a thing); die Abwägung=weighing up
    der Widerspruch=contradiction; die Tragweite=significance (far-reaching scope); das Anliegen=concern (matter one cares about); die Fahrlässigkeit=negligence; der Wandel=transformation (change); das Ausmaß=extent
    die Befugnis=authority (power to act); die Gepflogenheit=custom (convention); der Vorbehalt=reservation (doubt); der Spagat=balancing act; die Rechenschaft=accountability; der Werdegang=career path (background)
    beanstanden=to object to; untermauern=to back up (substantiate); veranschaulichen=to illustrate; erörtern=to discuss in depth; einräumen=to concede (admit); bemängeln=to find fault with
    erwägen=to consider (contemplate); hinterfragen=to question (critically); bewerkstelligen=to pull off (accomplish); verharmlosen=to play down; abschweifen=to digress; beimessen=to attach (importance)
    unabdingbar=indispensable; nachvollziehbar=understandable (easy to follow); zweckmäßig=expedient (practical); ausschlaggebend=decisive; zwiespältig=ambivalent; mühsam=laborious
    unumgänglich=unavoidable; beiläufig=casual (in passing); weitgehend=largely; gleichwohl=nonetheless (formal); mitnichten=by no means; einschlägig=relevant (pertinent)
    hinlänglich=sufficiently; eigenwillig=idiosyncratic (wilful); vehement=vehement; prägnant=concise (succinct); sachlich=objective (matter-of-fact); unbefangen=unbiased (uninhibited)
    """

    /// The starter words with their levels.
    static func cards() -> [VocabCard] {
        var result: [VocabCard] = []
        var seen = Set<String>()
        var level = "A1"
        for line in list.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                level = String(trimmed.dropFirst())
                continue
            }
            for pair in VocabStore.parsePairs(trimmed).pairs where seen.insert(VocabCheck.fold(pair.de)).inserted {
                result.append(VocabCard(de: pair.de, en: pair.en, level: level))
            }
        }
        return result
    }
}
