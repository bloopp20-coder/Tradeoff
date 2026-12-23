import Foundation

/// What a shared message seems to be about. A suggestion only: the app always shows it to you before adding anything,
/// and the words of a message are never treated as instructions.
public struct MessageEvent: Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case invite, move, cancel }
    public enum Language: String, Codable, Sendable { case english, hebrew }

    public var kind: Kind
    public var title: String
    /// "test", "appointment", "meeting" or "social": the same hints the Gmail task writes.
    public var hint: String
    /// "yyyy-MM-dd". Nil when the message doesn't say which day.
    public var dayKey: String?
    /// Nil when the message doesn't say what time.
    public var minute: Minute?
    public var duration: Minute
    /// "at 9" could be morning or evening: worth a second look.
    public var isAmbiguous: Bool
    public var sender: String?
    /// The message without chat headers and hidden characters.
    public var body: String
    public var language: Language
    /// The same message shared twice gets the same id.
    public var messageID: String

    /// A day and a time were both said. If not, the app asks; it never guesses.
    public var isClear: Bool { dayKey != nil && minute != nil }
}

/// Finds the event in a message, in English or Hebrew, offline.
/// Days like "tomorrow" count from the day the message was sent.
public struct MessageParser: Sendable {
    public var sentKey: String
    public var zoneID: String

    /// - Parameter sentKey: the day the message was sent, used when the text itself has no date header.
    public init(sentKey: String, zoneID: String = WallClock.defaultZoneID) {
        self.sentKey = sentKey
        self.zoneID = zoneID
    }

    public func parse(_ input: String) -> MessageEvent {
        let (body, sender, headerKey) = Self.stripHeaders(input)
        let sent = headerKey.flatMap { valid($0) } ?? sentKey
        var text = body.lowercased()
        for greeting in ["good morning", "good evening", "good afternoon", "good night", "בוקר טוב", "ערב טוב", "לילה טוב"] {
            text = text.replacingOccurrences(of: greeting, with: " ")
        }
        let language = Self.language(of: body)
        let kind = Self.kind(of: text)
        let topic = Self.topic(of: text)

        let work = NSMutableString(string: text)
        var duration = Self.duration(in: work)
        // "at 7.30" is a time; "24.12" on its own is a date. Times said with "at" go first.
        var times = Self.dottedTimes(in: work)
        let days = self.days(in: work, sent: sent)
        times += Self.times(in: work, isMove: kind == .move)
        times.sort { $0.location < $1.location }

        let day = kind == .move ? days.last : days.first
        let time = kind == .move ? times.last : times.first
        if kind != .move, duration == nil, times.count >= 2 {
            let gapStart = times[0].location + times[0].length
            let gap = gapStart <= times[1].location
                ? work.substring(with: NSRange(location: gapStart, length: times[1].location - gapStart)) : "?"
            if ["-", "–", "—", "to", "until", "till", "עד", "עד ה", "עד-"].contains(gap.trimmingCharacters(in: .whitespaces)) {
                let length = times[1].minute - times[0].minute
                duration = length > 0 ? length : length + 24 * 60
            }
        }

        var title = topic.title(language)
        if topic.withPerson, let sender { title = language == .hebrew ? "\(title) עם \(sender)" : "\(title) with \(sender)" }
        return MessageEvent(kind: kind, title: title, hint: topic.hint, dayKey: day?.key, minute: time?.minute,
                            duration: min(max(duration ?? 60, 5), 12 * 60), isAmbiguous: time?.isAmbiguous ?? false,
                            sender: sender, body: body, language: language,
                            messageID: SyncFingerprint.of([sent, body]))
    }

    // MARK: Chat headers

    /// "[20/12/2026, 18:05:11] Dana: …" (iPhone) or "20/12/2026, 18:05 - Dana: …" (Android), as WhatsApp copies them.
    static func stripHeaders(_ input: String) -> (body: String, sender: String?, sentKey: String?) {
        let hidden: Set<UInt32> = [0x200E, 0x200F, 0xFEFF, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        var clean = String(String.UnicodeScalarView(input.unicodeScalars.filter { !hidden.contains($0.value) }))
        clean = clean.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        let pattern = #"^\[?(\d{1,2})[./](\d{1,2})[./](\d{2,4}),? \d{1,2}:\d{2}(?::\d{2})?(?: ?[AaPp][Mm])?(?:\]| -| –) ?([^:\n]{1,60}): ?"#
        var sender: String?, key: String?
        let lines = clean.components(separatedBy: .newlines).map { line -> String in
            let ns = line as NSString
            guard let m = regex(pattern).firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
            var day = Int(ns.substring(with: m.range(at: 1))) ?? 0, month = Int(ns.substring(with: m.range(at: 2))) ?? 0
            var year = Int(ns.substring(with: m.range(at: 3))) ?? 0
            if month > 12, day <= 12 { swap(&day, &month) }   // a phone set to US dates
            if year < 100 { year += 2000 }
            key = String(format: "%04d-%02d-%02d", year, month, day)
            if sender == nil { sender = ns.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces) }
            return ns.substring(from: m.range.location + m.range.length)
        }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), sender, key)
    }

    static func language(of text: String) -> MessageEvent.Language {
        let hebrew = text.unicodeScalars.filter { (0x05D0...0x05EA).contains($0.value) }.count
        let latin = text.unicodeScalars.filter { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }.count
        return hebrew > 0 && hebrew * 2 >= latin ? .hebrew : .english
    }

    // MARK: What it's about

    static func kind(of text: String) -> MessageEvent.Kind {
        let plain = text.replacingOccurrences(of: "’", with: "'")
        if has(#"\b(?:cancel|cancell?ed|cancell?ing|call(?:ing)? (?:it )?off|(?:can't|cant|cannot|won't|wont) (?:make it|come))\b"#, plain)
            || has(#"(?:לבטל|מבוטל|מבוטלת|מבטל|מבטלת|בוטל|בוטלה|לא (?:אוכל|יכול|יכולה|אצליח) להגיע)"#, plain) { return .cancel }
        if has(#"\b(?:reschedul\w*|postpone\w*|move (?:it|our|the|this)|push (?:it|our|the)|instead)\b"#, plain)
            || has(#"(?:להזיז|לדחות|להקדים|נזיז|נדחה|נקדים|במקום)"#, plain) { return .move }
        return .invite
    }

    struct Topic {
        var pattern: String
        var english: String
        var hebrew: String
        var hint: String
        var withPerson = true
        func title(_ language: MessageEvent.Language) -> String { language == .hebrew ? hebrew : english }
    }

    /// Most specific first: "coffee meeting" is a coffee.
    static let topics: [Topic] = [
        Topic(pattern: #"\b(?:exam|test|quiz|midterm)\b|מבחן|בוחן|בגרות"#, english: "Test", hebrew: "מבחן", hint: "test", withPerson: false),
        Topic(pattern: #"\binterview\b|ראיון"#, english: "Interview", hebrew: "ראיון", hint: "appointment", withPerson: false),
        Topic(pattern: #"\bdentist\b|רופא שיניים|רופאת שיניים|שיננית"#, english: "Dentist", hebrew: "רופא שיניים", hint: "appointment", withPerson: false),
        Topic(pattern: #"\b(?:doctor|appointment)\b|רופא|תור ל"#, english: "Doctor", hebrew: "רופא", hint: "appointment", withPerson: false),
        Topic(pattern: #"\bbirthday\b|יום הולדת"#, english: "Birthday", hebrew: "יום הולדת", hint: "social", withPerson: false),
        Topic(pattern: #"\bparty\b|מסיבה"#, english: "Party", hebrew: "מסיבה", hint: "social", withPerson: false),
        Topic(pattern: #"\bcoffee\b|קפה"#, english: "Coffee", hebrew: "קפה", hint: "social"),
        Topic(pattern: #"\bbreakfast\b|ארוחת בוקר"#, english: "Breakfast", hebrew: "ארוחת בוקר", hint: "social"),
        Topic(pattern: #"\blunch\b|ארוחת צהריים"#, english: "Lunch", hebrew: "ארוחת צהריים", hint: "social"),
        Topic(pattern: #"\bdinner\b|ארוחת ערב"#, english: "Dinner", hebrew: "ארוחת ערב", hint: "social"),
        Topic(pattern: #"\b(?:movie|cinema)\b|סרט"#, english: "Movie", hebrew: "סרט", hint: "social"),
        Topic(pattern: #"\b(?:class|lesson|lecture)\b|שיעור|הרצאה"#, english: "Lesson", hebrew: "שיעור", hint: "meeting", withPerson: false),
        Topic(pattern: #"\bworkshop\b|סדנה|סדנא"#, english: "Workshop", hebrew: "סדנה", hint: "meeting", withPerson: false),
        Topic(pattern: #"\b(?:call|zoom|phone)\b|שיחה|זום|טלפון"#, english: "Call", hebrew: "שיחה", hint: "meeting"),
    ]
    static let meeting = Topic(pattern: "", english: "Meeting", hebrew: "פגישה", hint: "meeting")

    static func topic(of text: String) -> Topic { topics.first { has($0.pattern, text) } ?? meeting }

    // MARK: Days

    struct FoundDay { var location: Int; var key: String }

    private static let weekdays = ["sunday": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3, "wednesday": 4,
                                   "wed": 4, "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "friday": 6, "fri": 6, "saturday": 7,
                                   "ראשון": 1, "שני": 2, "שלישי": 3, "רביעי": 4, "חמישי": 5, "שישי": 6, "שבת": 7,
                                   "א": 1, "ב": 2, "ג": 3, "ד": 4, "ה": 5, "ו": 6]
    private static let englishMonths = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let hebrewMonths = ["ינואר", "פברואר", "מרץ", "אפריל", "מאי", "יוני", "יולי", "אוגוסט", "ספטמבר",
                                       "אוקטובר", "נובמבר", "דצמבר"]

    /// Every day named in the text, in order. Dates are blanked out so they aren't read again as times.
    private func days(in text: NSMutableString, sent: String) -> [FoundDay] {
        var found: [FoundDay] = []
        func date(_ year: Int?, _ month: Int, _ day: Int, at location: Int) {
            guard let key = resolve(year, month, day, sent: sent) else { return }
            found.append(FoundDay(location: location, key: key))
        }
        func ahead(_ days: Int, at location: Int) {
            if let key = WallClock.key(sent, plusDays: days, zoneID: zoneID) { found.append(FoundDay(location: location, key: key)) }
        }

        Self.each(#"(?<!\d)(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)"#, in: text) { g, at in date(Int(g[1]), Int(g[2])!, Int(g[3])!, at: at) }
        Self.each(#"(?<![\d./:])(\d{1,2})[/.](\d{1,2})(?:[/.](\d{4}|\d{2}))?(?![\d/:])"#, in: text) { g, at in
            date(Int(g[3]).map { $0 < 100 ? $0 + 2000 : $0 }, Int(g[2])!, Int(g[1])!, at: at)
        }
        let month = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
        func number(_ name: String) -> Int { (Self.englishMonths.firstIndex(of: String(name.prefix(3))) ?? -1) + 1 }
        Self.each(#"\b(\d{1,2})(?:st|nd|rd|th)?(?: of)? "# + month + #"\b\.?(?:,? (\d{4}))?"#, in: text) { g, at in
            date(Int(g[3]), number(g[2]), Int(g[1])!, at: at)
        }
        Self.each(#"\b"# + month + #"\.? (\d{1,2})(?:st|nd|rd|th)?\b(?![:.]\d)(?:,? (\d{4}))?"#, in: text) { g, at in
            date(Int(g[3]), number(g[1]), Int(g[2])!, at: at)
        }
        Self.each(#"(?<!\d)(\d{1,2}) [בל]?("# + Self.hebrewMonths.joined(separator: "|") + #")(?: (\d{4}))?"#, in: text) { g, at in
            date(Int(g[3]), (Self.hebrewMonths.firstIndex(of: g[2]) ?? -1) + 1, Int(g[1])!, at: at)
        }

        Self.each(#"\bday after tomorrow\b|מחרתיים"#, in: text) { _, at in ahead(2, at: at) }
        Self.each(#"\btomorrow\b|(?<!\p{L})[ולמ]?מחר(?!\p{L})"#, in: text) { _, at in ahead(1, at: at) }
        Self.each(#"\b(?:today|tonight|this evening)\b|(?<!\p{L})(?:היום|הערב|הלילה)(?!\p{L})"#, in: text) { _, at in ahead(0, at: at) }

        let today = WallClock.dayStart(sent, zoneID: zoneID)
            .map { WallClock.calendar(zoneID).component(.weekday, from: $0) } ?? 1
        func weekday(_ name: String, next: Bool, at location: Int) {
            guard let target = Self.weekdays[name] else { return }
            let days = (target - today + 7) % 7
            ahead(next && days == 0 ? 7 : days, at: location)
        }
        Self.each(#"\b(next )?(sunday|monday|tuesday|wednesday|thursday|friday|saturday|mon|tues?|wed|thu(?:rs?)?|fri)\b"#, in: text) { g, at in
            weekday(g[2], next: !g[1].isEmpty, at: at)
        }
        Self.each(#"(?<!\p{L})[בלמהו]?יום (ראשון|שני|שלישי|רביעי|חמישי|שישי|שבת|[אבגדהו](?=['׳]|\s|$|[?.,!]))['׳]?( הבא)?"#, in: text) { g, at in
            weekday(g[1], next: !g[2].isEmpty, at: at)
        }
        Self.each(#"(?<!\p{L})[בל](שלישי|רביעי|חמישי|שישי|שבת)(?!\p{L})( הבאה?)?"#, in: text) { g, at in
            weekday(g[1], next: !g[2].isEmpty, at: at)
        }
        return found.sorted { $0.location < $1.location }
    }

    /// No year said: the next time that date comes around.
    private func resolve(_ year: Int?, _ month: Int, _ day: Int, sent: String) -> String? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        if let year { return valid(String(format: "%04d-%02d-%02d", year, month, day)) }
        guard let this = Int(sent.prefix(4)) else { return nil }
        let key = String(format: "%04d-%02d-%02d", this, month, day)
        return valid(key < sent ? String(format: "%04d-%02d-%02d", this + 1, month, day) : key)
    }

    /// Nil for days that don't exist (31 February).
    private func valid(_ key: String) -> String? {
        WallClock.dayStart(key, zoneID: zoneID).flatMap { WallClock.key(for: $0, zoneID: zoneID) == key ? key : nil }
    }

    // MARK: Times

    struct FoundTime { var location: Int; var length: Int; var minute: Minute; var isAmbiguous: Bool }

    private static func dottedTimes(in text: NSMutableString) -> [FoundTime] {
        let context = dayPart(text as String)
        var found: [FoundTime] = []
        each(#"(?:\bat |בשעה )(\d{1,2})\.(\d{2})(?![\d./])"#, in: text, keepsLength: { found.append(contentsOf: time($0, $1, "", $2, context)) })
        return found
    }

    private static func times(in text: NSMutableString, isMove: Bool) -> [FoundTime] {
        let context = dayPart(text as String)
        var found: [FoundTime] = []
        // 16:00, 4:30 pm
        each(#"(?<![\d:./+])(\d{1,2}):(\d{2})(?![\d:]) ?(am\b|pm\b)?"#, in: text, keepsLength: {
            found.append(contentsOf: time($0, $1, $1.count > 3 ? $1[3] : "", $2, context))
        })
        // 8pm
        each(#"(?<![\d:./+])(\d{1,2})() ?(am|pm|a\.m\.|p\.m\.)(?!\p{L})"#, in: text, keepsLength: {
            found.append(contentsOf: time($0, $1, $1[3].replacingOccurrences(of: ".", with: ""), $2, context))
        })
        // at 5 — but not "at 5 people" or "at 50%"
        let notACount = #"(?![\d:/%]|\.\d| ?(?:people|persons|min|hour|day|week|month|k\b|\$|₪))"#
        each(#"\b(?:at|around|by"# + (isMove ? "|to" : "") + #") (\d{1,2})()()"# + notACount, in: text, keepsLength: {
            found.append(contentsOf: time($0, $1, "", $2, context))
        })
        each(#"(?<!\p{L})בשעה -?(\d{1,2})()()"# + notACount, in: text, keepsLength: { found.append(contentsOf: time($0, $1, "", $2, context)) })
        // ב-5 only at the end of a phrase or before "in the evening", so "ב-5 שקלים" isn't a time
        each(#"(?<!\p{L})[בל]-?(\d{1,2})()()(?![\d:/]|\.\d)(?= *(?:[?!.,\n]|$|בערב|בבוקר|אחה|אחר|בצהריים|בלילה))"#, in: text, keepsLength: {
            found.append(contentsOf: time($0, $1, "", $2, context))
        })
        return found
    }

    private enum DayPart { case morning, evening, unsaid }

    private static func dayPart(_ text: String) -> DayPart {
        if has(#"\b(?:tonight|evening|afternoon|night|dinner)\b|בערב|הערב|ארוחת ערב|אחה|אחר הצהריים|בלילה|הלילה"#, text) { return .evening }
        if has(#"\bmorning\b|בבוקר|breakfast"#, text) { return .morning }
        return .unsaid
    }

    /// Settles am/pm: said outright, "in the evening", or the likelier one (1–7 is usually after noon).
    private static func time(_ range: NSRange, _ g: [String], _ suffix: String, _ text: NSString, _ part: DayPart) -> [FoundTime] {
        guard var hour = Int(g[1]), hour < 24 else { return [] }
        let hasMinutes = !g[2].isEmpty
        let minute = Int(g[2]) ?? 0
        guard minute < 60 else { return [] }
        var ambiguous = false
        if suffix == "pm" { if hour < 12 { hour += 12 } }
        else if suffix == "am" { if hour == 12 { hour = 0 } }
        else if hour >= 1, hour <= 11, !(hasMinutes && g[1].hasPrefix("0")) {
            switch part {
            case .evening: hour += 12
            case .morning: break
            case .unsaid:
                if hour <= 7 { ambiguous = hour >= 6; hour += 12 }
                else { ambiguous = !hasMinutes }
            }
        }
        return [FoundTime(location: range.location, length: range.length, minute: hour * 60 + minute, isAmbiguous: ambiguous)]
    }

    /// "for 30 minutes", "for an hour", "half an hour", "חצי שעה", "שעתיים".
    private static func duration(in text: NSMutableString) -> Minute? {
        var minutes: Int?
        each(#"\bfor (?:an|one|1) hour and a half\b|שעה וחצי"#, in: text) { _, _ in minutes = minutes ?? 90 }
        each(#"\b(?:for )?half an hour\b|חצי שעה"#, in: text) { _, _ in minutes = minutes ?? 30 }
        each(#"שעתיים"#, in: text) { _, _ in minutes = minutes ?? 120 }
        each(#"\bfor (\d+(?:\.\d+)?|an|a|one|two|three) (?:hours?|hrs?)\b"#, in: text) { g, _ in
            let n = Double(g[1]) ?? ["two": 2.0, "three": 3.0][g[1]] ?? 1.0
            minutes = minutes ?? Int(n * 60)
        }
        each(#"\bfor (\d{1,3}) ?(?:minutes?|mins?)\b|(\d{1,3}) דקות"#, in: text) { g, _ in minutes = minutes ?? Int(g[1]) ?? Int(g[2]) }
        return minutes
    }

    // MARK: Text helpers

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Calls `body` for each match, then blanks the matches out (same length, so positions stay comparable).
    private static func each(_ pattern: String, in text: NSMutableString, _ body: ([String], Int) -> Void) {
        each(pattern, in: text, keepsLength: { range, groups, _ in body(groups, range.location) })
    }

    private static func each(_ pattern: String, in text: NSMutableString,
                             keepsLength body: (NSRange, [String], NSString) -> Void) {
        let matches = regex(pattern).matches(in: text as String, range: NSRange(location: 0, length: text.length))
        for m in matches {
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : text.substring(with: m.range(at: $0)) }
            body(m.range, groups, text)
        }
        for m in matches { text.replaceCharacters(in: m.range, with: String(repeating: " ", count: m.range.length)) }
    }
}
