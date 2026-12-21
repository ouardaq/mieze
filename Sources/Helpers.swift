import Foundation

// MARK: - Notes and reminders

struct Note: Codable {
    var text: String
    var date: Date
}

struct Reminder: Codable {
    var id = UUID()
    var fire: Date
    var text: String
    var isFocus = false
}

/// Saves the cat's notes and reminders between launches.
final class HelperStore {
    private let defaults: UserDefaults
    private(set) var notes: [Note] = []
    private(set) var reminders: [Reminder] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        notes = load("notes") ?? []
        reminders = load("reminders") ?? []
        // Anything that came due more than half a day ago (say the Mac was off) is dropped quietly.
        let stale = Date().addingTimeInterval(-12 * 3600)
        if reminders.contains(where: { $0.fire < stale }) {
            reminders.removeAll { $0.fire < stale }
            save()
        }
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(notes), forKey: "notes")
        defaults.set(try? JSONEncoder().encode(reminders), forKey: "reminders")
    }

    func addNote(_ text: String) {
        notes.append(Note(text: text, date: Date()))
        if notes.count > 200 { notes.removeFirst(notes.count - 200) }
        save()
    }

    func removeNote(at index: Int) {
        guard notes.indices.contains(index) else { return }
        notes.remove(at: index)
        save()
    }

    func clearNotes() {
        notes = []
        save()
    }

    @discardableResult
    func addReminder(after seconds: TimeInterval, text: String, focus: Bool = false) -> Reminder {
        if focus { reminders.removeAll { $0.isFocus } }       // only one focus session at a time
        let reminder = Reminder(fire: Date().addingTimeInterval(max(1, seconds)), text: text, isFocus: focus)
        reminders.append(reminder)
        reminders.sort { $0.fire < $1.fire }
        save()
        return reminder
    }

    func cancelReminder(id: UUID) {
        reminders.removeAll { $0.id == id }
        save()
    }

    var focus: Reminder? { reminders.first { $0.isFocus } }

    func stopFocus() {
        reminders.removeAll { $0.isFocus }
        save()
    }

    /// Removes and returns everything that's due.
    func takeDue(now: Date = Date()) -> [Reminder] {
        let due = reminders.filter { $0.fire <= now }
        if !due.isEmpty {
            reminders.removeAll { $0.fire <= now }
            save()
        }
        return due
    }

    /// A summary the AI agent reads, so it can answer "what are my notes?" and so on.
    func summary(now: Date = Date()) -> String {
        var lines: [String] = []
        if notes.isEmpty {
            lines.append("Saved notes: none.")
        } else {
            lines.append("Saved notes (oldest first):")
            for note in notes.suffix(30) {
                lines.append("- \(note.text) (saved \(Self.format(note.date)))")
            }
        }
        if reminders.isEmpty {
            lines.append("Upcoming reminders: none.")
        } else {
            lines.append("Upcoming reminders:")
            for reminder in reminders {
                let minutes = Int((reminder.fire.timeIntervalSince(now) / 60).rounded(.up))
                lines.append("- \(reminder.isFocus ? "focus timer ends" : reminder.text) in \(minutes) min (at \(Self.format(reminder.fire)))")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM, HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Understanding quick commands without the AI

enum QuickParse {
    /// "18:00" (optionally with "2026-12-24") → the next moment that clock time comes round.
    static func clockTime(_ time: String, date: String? = nil, now: Date = Date()) -> Date? {
        let parts = time.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        let calendar = Calendar.current
        if let date = date {
            let day = date.split(separator: "-").compactMap { Int($0) }
            guard day.count == 3 else { return nil }
            return calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: parts[0], minute: parts[1]))
        }
        return calendar.nextDate(after: now, matching: DateComponents(hour: parts[0], minute: parts[1], second: 0),
                                 matchingPolicy: .nextTime)
    }

    /// "note: buy milk" → "buy milk"
    static func note(_ text: String) -> String? {
        guard let match = first(#"^\s*(?:note|remember)\s*[:\-]\s*(.+)$"#, in: text) else { return nil }
        let body = match[1].trimmingCharacters(in: .whitespaces)
        return body.isEmpty ? nil : body
    }

    /// "10 min call mom", "in 1h stretch", "remind me in 5 minutes to drink water", "call mom in 10 minutes"
    static func reminder(_ text: String) -> (seconds: TimeInterval, text: String)? {
        let amount = #"(\d+(?:[.,]\d+)?)\s*(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h)?"#
        if let m = first(#"^\s*(?:remind me\s+)?(?:in\s+)?"# + amount + #"\b\s*(?:to\s+|that\s+|-\s*|:\s*)?(.*)$"#, in: text),
           let seconds = seconds(m[1], m[2]) {
            return (seconds, label(m[3]))
        }
        if let m = first(#"^\s*(?:remind me\s+)?(?:to\s+)?(.+?)\s+in\s+"# + amount + #"\s*$"#, in: text),
           let seconds = seconds(m[2], m[3]) {
            return (seconds, label(m[1]))
        }
        return nil
    }

    private static func label(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Time's up!" : trimmed
    }

    private static func seconds(_ number: String, _ unit: String) -> TimeInterval? {
        guard let value = Double(number.replacingOccurrences(of: ",", with: ".")), value > 0 else { return nil }
        let u = unit.lowercased()
        if u.hasPrefix("h") { return value * 3600 }
        if u.hasPrefix("s") { return value }
        return value * 60                                       // minutes by default
    }

    /// The capture groups of the first match ("" for groups that didn't take part).
    private static func first(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { i in
            Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

// MARK: - The AI agent

/// Asks Claude (through the Claude Code app already on this Mac) what the cat should say and do.
/// Claude gets no tools: it can only answer with JSON naming actions from a short list,
/// and the app decides what to carry out.
final class CatAgent {
    struct Reply {
        var say: String
        var actions: [[String: Any]]
    }

    struct Failure: Error {
        var message: String
    }

    let executable: URL?
    private(set) var isBusy = false
    private var history: [(user: String, cat: String)] = []

    init() {
        executable = Self.findClaude()
    }

    var isAvailable: Bool { executable != nil }

    private static func findClaude() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    private static let instructions = """
    You are Mieze, a small pixel-art cat who lives on the user's Mac screen and helps them out. You talk in a short, \
    warm, slightly playful way (an occasional "meow" is fine; don't overdo it).
    Reply with ONLY one JSON object, no markdown, no code fences:
    {"say": "<what you say in your speech bubble, at most 300 characters>", "actions": [ ... ]}
    Actions you can take (only when the user asks for them or clearly wants them; otherwise "actions": []):
    - {"type":"note","text":"..."} saves a note
    - {"type":"remind","minutes":<number>,"text":"..."} reminds the user after that many minutes
    - {"type":"remind","at":"HH:MM","text":"..."} reminds the user at a clock time, 24-hour (e.g. "18:00" for 6pm); add "date":"YYYY-MM-DD" if it isn't the next time that clock time comes round
    - {"type":"focus","minutes":<number>} starts a focus timer (25 minutes unless they say otherwise)
    - {"type":"stop_focus"} stops the focus timer
    - {"type":"open","target":"<a Mac app name, or a full https:// URL>"} opens an app or a web page (for a web search, open a search URL)
    - {"type":"vocab_add","de":"<German>","en":"<short English meaning>","level":"A1|A2|B1|B2|C1"} adds a word to the user's daily German \
    vocab practice. They're learning German. Nouns get their article and a capital ("der Schmetterling"); verbs are \
    infinitives with "to" in English ("gehen" / "to go"); separate alternatives with " / ". If they give the English, \
    translate it; if they give German, check spelling and article. Give each word its CEFR level. If they ask for \
    words at a level or on a topic, pick useful ones they don't have yet. One action per word (at most 30).
    - {"type":"vocab_practice"} opens today's 5-minute German practice
    You can't do anything else on the computer: no files, email, messages, settings or purchases. If asked, \
    say so kindly and offer what you can do. You can answer questions from your own knowledge.
    """

    /// Asks in the background and calls back on the main thread.
    func ask(_ text: String, context: String, completion: @escaping (Result<Reply, Failure>) -> Void) {
        guard let executable = executable else {
            completion(.failure(Failure(message: "I can't find Claude on this Mac, so I can only do notes and reminders.")))
            return
        }
        isBusy = true

        let now = Date()
        let clock = DateFormatter()
        clock.dateFormat = "EEEE d MMMM yyyy, HH:mm (zzz)"
        var prompt = "Right now it is \(clock.string(from: now)).\n\(context)\n"
        if !history.isEmpty {
            prompt += "\nEarlier in this conversation:\n"
            for turn in history.suffix(6) { prompt += "User: \(turn.user)\nCat: \(turn.cat)\n" }
        }
        prompt += "\nThe user says: \(text)"

        let process = Process()
        process.executableURL = executable
        process.arguments = ["-p", "--model", "sonnet", "--tools", "", "--strict-mcp-config",
                             "--no-session-persistence", "--system-prompt", Self.instructions, prompt]
        process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice

        DispatchQueue.global(qos: .userInitiated).async {
            var result: Result<Reply, Failure>
            do {
                try process.run()
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: deadline)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let problem = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                deadline.cancel()
                let reply = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if process.terminationStatus == 0, !reply.isEmpty {
                    result = .success(Self.parse(reply))
                } else {
                    let detail = (reply.isEmpty ? String(decoding: problem, as: UTF8.self) : reply)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    result = .failure(Failure(message: "Claude didn't answer" + (detail.isEmpty ? "." : ": \(detail.prefix(160))")))
                }
            } catch {
                result = .failure(Failure(message: "I couldn't start Claude: \(error.localizedDescription)"))
            }
            DispatchQueue.main.async {
                self.isBusy = false
                if case .success(let reply) = result { self.history.append((text, reply.say)) }
                completion(result)
            }
        }
    }

    /// Pulls the JSON object out of Claude's answer; plain text becomes something the cat says.
    static func parse(_ text: String) -> Reply {
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
           let object = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any] {
            let say = (object["say"] as? String) ?? ""
            let actions = (object["actions"] as? [[String: Any]]) ?? []
            return Reply(say: say, actions: actions)
        }
        return Reply(say: String(text.prefix(300)), actions: [])
    }
}
