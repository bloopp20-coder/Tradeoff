import Foundation

/// How hard Tradeoff works to make sure you don't miss something.
public enum ImportanceLevel: String, CaseIterable, Codable, Sendable, Comparable {
    /// Timeline only. No notifications.
    case quiet
    /// One notification at the start.
    case normal
    /// At the start, plus one follow-up if you haven't started.
    case important
    /// 30 and 10 minutes before, at the start, and follow-ups until you answer. Breaks through Focus.
    case critical
    /// A real alarm that rings in silent mode and Focus.
    case alarm

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }

    /// The number the swap engine uses to decide what keeps its place.
    public var enginePriority: Int {
        switch self {
        case .quiet: 3
        case .normal: 5
        case .important: 7
        case .critical, .alarm: 9
        }
    }

    /// Short name for lists ("Critical").
    public var name: String {
        switch self {
        case .quiet: "Quiet"
        case .normal: "Normal"
        case .important: "Important"
        case .critical: "Critical"
        case .alarm: "Alarm"
        }
    }

    /// What the level does, in the user's words.
    public var promise: String {
        switch self {
        case .quiet: "Don't remind me"
        case .normal: "Remind me once"
        case .important: "Remind me at the start, and once more"
        case .critical: "Remind me until I answer"
        case .alarm: "Wake me with an alarm"
        }
    }

    /// Minutes before the start for each reminder (0 = at the start).
    public var leadMinutes: [Int] {
        switch self {
        case .quiet, .alarm: []
        case .normal, .important: [0]
        case .critical: [30, 10, 0]
        }
    }

    /// How many "did you start?" follow-ups to send.
    public var followUps: Int {
        switch self {
        case .quiet, .normal, .alarm: 0
        case .important: 1
        case .critical: 3
        }
    }
}

/// What the rules look at. Plain values, so the rules stay testable.
public struct ImportanceSignals: Sendable {
    public var title: String
    public var categoryID: String
    public var isFixed: Bool
    public var hasOtherPeople: Bool
    /// Hours until the due date (negative = overdue). Nil when there's no due date.
    public var hoursUntilDue: Double?
    public var timesPostponed: Int
    /// It has a place you have to get to.
    public var hasLocation: Bool

    public init(title: String, categoryID: String, isFixed: Bool = false, hasOtherPeople: Bool = false,
                hoursUntilDue: Double? = nil, timesPostponed: Int = 0, hasLocation: Bool = false) {
        self.hasLocation = hasLocation
        self.title = title
        self.categoryID = categoryID
        self.isFixed = isFixed
        self.hasOtherPeople = hasOtherPeople
        self.hoursUntilDue = hoursUntilDue
        self.timesPostponed = timesPostponed
    }
}

public struct ImportanceDecision: Sendable, Equatable {
    public var level: ImportanceLevel
    /// Why, as a phrase that completes "Critical, because …".
    public var reason: String
    /// False only for the "nothing marks it" default, where a model may break the tie.
    public var isSignalled: Bool = true

    public init(level: ImportanceLevel, reason: String) {
        self.level = level
        self.reason = reason
    }
}

/// The automatic part of the decision. Your own choices and learned rules are applied on top of this by the app.
public enum ImportanceRules {
    static let wakeWords = ["wake up", "wake-up", "wakeup", "get up", "קימה", "השכמה", "להתעורר"]
    static let criticalWords = [
        "exam", "test", "quiz", "midterm", "final", "interview", "doctor", "dentist", "flight", "deadline",
        "מבחן", "בוחן", "בגרות", "ראיון", "רופא", "רופאה", "טיסה", "הגשה",
    ]
    static let quietWords = ["go to sleep", "bedtime", "wind down", "sleep", "nap", "relax", "לישון", "שינה"]
    static let quietCategories: Set<String> = ["sleep", "free", "gaming", "meals"]
    static let importantCategories: Set<String> = ["class", "work"]

    /// The word in `title` that matches one of `words`, compared as whole words (so "latest" isn't "test").
    static func match(_ title: String, _ words: [String]) -> String? {
        let text = " " + title.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : " " }
            .reduce(into: "") { $0.append($1) } + " "
        return words.first { text.contains(" \($0) ") }
    }

    public static func isWakeUp(_ title: String) -> Bool { match(title, wakeWords) != nil }

    public static func evaluate(_ s: ImportanceSignals) -> ImportanceDecision {
        if isWakeUp(s.title) {
            return ImportanceDecision(level: .alarm, reason: "it's your wake-up")
        }
        if let word = match(s.title, criticalWords) {
            return ImportanceDecision(level: .critical, reason: "the title says “\(word)”")
        }
        if match(s.title, quietWords) != nil || quietCategories.contains(s.categoryID) {
            return ImportanceDecision(level: .quiet, reason: "it's low-stakes, so it stays on your timeline without reminders")
        }

        // Start at Normal and raise to Important at most. Only words (or you) make something Critical.
        var raises: [String] = []
        if importantCategories.contains(s.categoryID) { raises.append("it's a \(s.categoryID == "class" ? "class" : "work block")") }
        if s.hasOtherPeople { raises.append("other people are involved") }
        if s.isFixed { raises.append("it's at a fixed time") }
        if s.hasLocation { raises.append("you have to get there") }
        if let hours = s.hoursUntilDue, hours <= 24 { raises.append(hours < 0 ? "it's overdue" : "it's due within a day") }
        if s.timesPostponed >= 3 { raises.append("it slipped \(s.timesPostponed) times") }

        if raises.isEmpty {
            var plain = ImportanceDecision(level: .normal, reason: "nothing marks it as urgent, so one reminder at the start")
            plain.isSignalled = false
            return plain
        }
        return ImportanceDecision(level: .important, reason: list(raises))
    }

    /// Tests, exams and classes start as Fixed when you create them. You can switch it off.
    public static func suggestsFixed(title: String, categoryID: String) -> Bool {
        isWakeUp(title) || match(title, criticalWords) != nil || categoryID == "class"
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
}
