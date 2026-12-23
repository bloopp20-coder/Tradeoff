import Foundation

/// Which of two clashing events should keep the time.
public enum ConflictRules {
    public enum Winner: Sendable { case keepExisting, keepNew, ask }

    /// - Parameter newHint: "test", "appointment", "meeting" or "social", from the message.
    public static func decide(existingLevel: ImportanceLevel, existingFixed: Bool, newHint: String) -> Winner {
        if existingLevel >= .critical || existingFixed || newHint == "social" { return .keepExisting }
        if newHint == "test" || newHint == "appointment" { return .keepNew }
        return .ask
    }
}

/// Short replies in the language of the message. They never name, or hint at, what else is in your calendar.
public enum ReplyWriter {
    public enum Purpose: String, Codable, Sendable {
        /// "I'm already booked then."
        case booked
        /// "I need to move our meeting."
        case moveOurs
        /// "Works for me."
        case accept
    }

    public static func text(_ purpose: Purpose, times: [(key: String, start: Minute)],
                            language: MessageEvent.Language, zoneID: String = WallClock.defaultZoneID) -> String {
        let offers = times.map { describe($0, language: language, zoneID: zoneID) }
        switch (language, purpose) {
        case (.english, .accept):
            return offers.first.map { "Works for me, see you \($0)." } ?? "Works for me."
        case (.hebrew, .accept):
            return offers.first.map { "מעולה, נתראה \($0)." } ?? "מעולה, מתאים לי."
        case (.english, _):
            let opening = purpose == .booked ? "Thanks! I'm already booked then." : "Hi! I need to move our meeting."
            guard !offers.isEmpty else { return opening + " Could we find another time?" }
            return opening + " Would one of these work: \(list(offers, "or"))?"
        case (.hebrew, _):
            let opening = purpose == .booked ? "תודה! לצערי השעה הזאת כבר תפוסה אצלי." : "היי! יש אפשרות להזיז את הפגישה שלנו?"
            guard !offers.isEmpty else { return opening + " אפשר למצוא זמן אחר?" }
            return opening + " אולי אחד מאלה מתאים: \(list(offers, "או"))?"
        }
    }

    static func describe(_ time: (key: String, start: Minute), language: MessageEvent.Language, zoneID: String) -> String {
        let clock = String(format: "%d:%02d", time.start / 60, time.start % 60)
        guard let day = WallClock.dayStart(time.key, zoneID: zoneID) else { return clock }
        let c = WallClock.calendar(zoneID).dateComponents([.weekday, .day, .month], from: day)
        let names = language == .hebrew
            ? ["יום ראשון", "יום שני", "יום שלישי", "יום רביעי", "יום חמישי", "יום שישי", "שבת"]
            : ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let date = "\(names[(c.weekday ?? 1) - 1]) \(c.day ?? 0)/\(c.month ?? 0)"
        return language == .hebrew ? "\(date) ב-\(clock)" : "\(date) at \(clock)"
    }

    private static func list(_ parts: [String], _ word: String) -> String {
        parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " \(word) " + parts.last!
    }
}
