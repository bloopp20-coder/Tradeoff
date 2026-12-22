import Foundation

/// A time someone said. "at 6" could be morning or evening, so it's marked ambiguous and the app
/// picks the next one that hasn't passed.
public struct SpokenTime: Sendable, Hashable {
    public var minute: Minute
    /// No am/pm, no 24-hour clock and no "morning"/"evening": could be 12 hours later.
    public var isAmbiguous: Bool

    public init(minute: Minute, isAmbiguous: Bool = false) {
        self.minute = minute
        self.isAmbiguous = isAmbiguous
    }

    /// The first reading that is still ahead of `now` on that day (only matters for today).
    public func resolved(after now: Minute?) -> Minute {
        guard isAmbiguous, let now, minute <= now, minute < 12 * 60 else { return minute }
        return minute + 12 * 60
    }
}

/// What a spoken or typed command asks for. Days are counted from today (0 = today, 1 = tomorrow).
public enum PlannerCommand: Sendable, Hashable {
    case add(title: String, day: Int?, time: SpokenTime?, duration: Minute?)
    case move(target: String, day: Int?, time: SpokenTime?)
    case cancel(target: String, day: Int?)
    case whenIs(target: String)
    case freeAt(day: Int?, time: SpokenTime?)
    case next
    case unknown
}

/// The offline command parser: verbs, days, times and lengths, in English.
/// Handles "add gym tomorrow at 6 for an hour", "move guitar to 8", "cancel guitar",
/// "when's my test?", "am I free at 6?" and "what's next".
public struct CommandParser: Sendable {
    /// 1 = Sunday … 7 = Saturday, for "on Friday".
    public var todayWeekday: Int

    public init(todayWeekday: Int) {
        self.todayWeekday = todayWeekday
    }

    public func parse(_ input: String) -> PlannerCommand {
        var text = Self.normalize(input)
        guard !text.isEmpty else { return .unknown }

        if ["whats next", "what is next", "what next", "whats my next", "what do i have next", "whats coming up",
            "what is coming up", "next"].contains(where: { text == $0 || text.hasPrefix($0 + " ") }) {
            return .next
        }
        for prefix in ["when is my ", "when is the ", "when is ", "whens my ", "whens the ", "whens ",
                       "when do i have my ", "when do i have ", "what time is my ", "what time is "] where text.hasPrefix(prefix) {
            let target = Self.cleanTitle(String(text.dropFirst(prefix.count)))
            return target.isEmpty ? .unknown : .whenIs(target: target)
        }

        let duration = Self.take(duration: &text)
        let day = take(day: &text)
        let time = Self.take(time: &text)

        if ["am i free", "am i busy", "do i have anything", "is there anything", "anything on"]
            .contains(where: text.hasPrefix) {
            return .freeAt(day: day, time: time)
        }

        let verbs: [(words: [String], make: (String) -> PlannerCommand)] = [
            (["add", "schedule", "put", "plan", "create", "new", "book"],
             { .add(title: $0, day: day, time: time, duration: duration) }),
            (["move", "reschedule", "push", "shift", "change"],
             { .move(target: $0, day: day, time: time) }),
            (["cancel", "delete", "remove", "drop", "skip", "clear"],
             { .cancel(target: $0, day: day) }),
        ]
        for verb in verbs {
            for word in verb.words where text.hasPrefix(word + " ") {
                let rest = Self.cleanTitle(String(text.dropFirst(word.count + 1)))
                guard !rest.isEmpty else { return .unknown }
                if case .move = verb.make(rest), day == nil, time == nil { return .unknown }
                return verb.make(rest)
            }
        }
        return .unknown
    }

    // MARK: Pieces

    /// Lowercase, no apostrophes ("what's" → "whats"), punctuation becomes spaces except ":" in times.
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "-", with: " ")
        let kept = lowered.map { $0.isLetter || $0.isNumber || $0 == ":" || $0 == "." ? $0 : " " }
        return String(kept).replacingOccurrences(of: ". ", with: " ")
            .split(separator: " ").joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    /// Drops filler around a name: "my", "the", "a", and dangling "to", "at", "on", "for", "from".
    public static func cleanTitle(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        let leading: Set = ["my", "the", "a", "an", "to", "event", "task"]
        let trailing: Set = ["to", "at", "on", "for", "from", "until", "till", "please", "today", "event", "task"]
        while let first = words.first, leading.contains(first) { words.removeFirst() }
        while let last = words.last, trailing.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    /// Finds the first match, removes it from `text`, and returns its capture groups ("" when a group is empty).
    private static func cut(_ pattern: String, from text: inout String) -> [String]? {
        let ns = text as NSString
        guard let match = regex(pattern).firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let groups = (0..<match.numberOfRanges).map { i -> String in
            let r = match.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        text = ns.replacingCharacters(in: match.range, with: " ")
            .split(separator: " ").joined(separator: " ")
        return groups
    }

    private static let numberWords = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "a": 1, "an": 1]

    /// "for an hour", "for 90 minutes", "for 2 hours", "for half an hour", "for an hour and a half".
    static func take(duration text: inout String) -> Minute? {
        if cut(#"\bfor (?:an|one|a) hour and a half\b"#, from: &text) != nil { return 90 }
        if cut(#"\bfor half an hour\b"#, from: &text) != nil { return 30 }
        if let g = cut(#"\bfor (\d+(?:\.\d+)?|an|a|one|two|three|four|five|six) (hours|hour|hrs|hr|h)\b"#, from: &text) {
            let n = Double(g[1]) ?? Double(numberWords[g[1]] ?? 1)
            return Int(n * 60)
        }
        if let g = cut(#"\bfor (\d+) (minutes|minute|mins|min|m)\b"#, from: &text) {
            return Int(g[1])
        }
        return nil
    }

    private static let weekdays = ["sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5,
                                   "friday": 6, "saturday": 7]

    /// "today", "tonight", "tomorrow", "the day after tomorrow", "(on|next) friday", "in 3 days".
    func take(day text: inout String) -> Int? {
        if Self.cut(#"\b(?:on |to )?(?:the )?day after tomorrow\b"#, from: &text) != nil { return 2 }
        if Self.cut(#"\b(?:to |for )?tomorrow\b"#, from: &text) != nil { return 1 }
        if Self.cut(#"\b(?:to |for )?(?:today|tonight)\b"#, from: &text) != nil { return 0 }
        if let g = Self.cut(#"\bin (\d+) days?\b"#, from: &text) { return Int(g[1]) }
        if let g = Self.cut(#"\b(?:to |on )?(next )?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#,
                            from: &text), let target = Self.weekdays[g[2]] {
            let ahead = (target - todayWeekday + 7) % 7
            return g[1].isEmpty ? ahead : (ahead == 0 ? 7 : ahead)
        }
        return nil
    }

    /// "at 6", "to 8", "at 6:30pm", "18:00", "4pm", "noon". Words like "morning" settle am/pm.
    static func take(time text: inout String) -> SpokenTime? {
        var morning = false, evening = false
        if cut(#"\b(?:in the |this )?(morning)\b"#, from: &text) != nil { morning = true }
        if cut(#"\b(?:in the |this )?(evening|afternoon|night)\b"#, from: &text) != nil { evening = true }
        if text.contains("tonight") { evening = true }
        if cut(#"\b(?:at |to |by )?noon\b"#, from: &text) != nil { return SpokenTime(minute: 12 * 60) }

        let patterns = [
            #"\b(?:at|to|by|from) (\d{1,2})(?::(\d{2}))? ?(am|pm|a\.m\.?|p\.m\.?)?(?![\d:])"#,
            #"\b(\d{1,2}):(\d{2}) ?(am|pm)?\b"#,
            #"\b(\d{1,2}) ?(?:())(am|pm)\b"#,
        ]
        for pattern in patterns {
            guard let g = cut(pattern, from: &text), var hour = Int(g[1]), hour < 24 else { continue }
            let minute = Int(g[2]) ?? 0
            guard minute < 60 else { continue }
            let suffix = g[3].replacingOccurrences(of: ".", with: "")
            var ambiguous = false
            if suffix == "pm" || (evening && suffix.isEmpty) {
                if hour < 12 { hour += 12 }
            } else if suffix == "am" || morning {
                if hour == 12 { hour = 0 }
            } else if hour >= 1 && hour <= 7 {
                hour += 12          // "at 6" means 18:00 far more often than 06:00
            } else if hour >= 8 && hour <= 11 {
                ambiguous = true    // "at 8": morning unless that has passed today
            }
            return SpokenTime(minute: hour * 60 + minute, isAmbiguous: ambiguous)
        }
        return nil
    }
}
