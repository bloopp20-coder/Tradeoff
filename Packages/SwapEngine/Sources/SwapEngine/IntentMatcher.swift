/// What a spoken or typed check-in answer means.
public enum CheckInIntent: Sendable, Hashable {
    case doingIt
    case doingSomethingElse(categoryID: String)
    case snooze
    case unknown
}

/// Layer 1 of understanding: fast keyword/alias matching, always available offline.
public struct IntentMatcher: Sendable {
    public var library: CategoryLibrary

    public static let doingItPhrases = [
        "doing it", "on it", "starting now", "start now", "starting it", "i'm starting",
        "im starting", "about to start", "working on it", "getting started"
    ]
    public static let snoozePhrases = [
        "snooze", "five minutes", "5 minutes", "a minute", "one minute", "few minutes", "later"
    ]

    public init(library: CategoryLibrary = .standard) {
        self.library = library
    }

    /// - Parameter missedCategoryID: category of the block that was missed. Naming it means "I'm doing it".
    public func interpret(_ text: String, missedCategoryID: String?) -> CheckInIntent {
        let normalized = " " + IntentMatcher.normalize(text) + " "
        let found = categoryMatches(in: normalized)

        // If the answer names something other than the missed task, that wins
        // ("I should be doing homework but I'm watching YouTube" → Free time).
        if let other = found.first(where: { $0 != missedCategoryID }) {
            return .doingSomethingElse(categoryID: other)
        }
        if found.first != nil { return .doingIt }
        if IntentMatcher.doingItPhrases.contains(where: { normalized.contains(" \($0) ") }) { return .doingIt }
        if IntentMatcher.snoozePhrases.contains(where: { normalized.contains(" \($0) ") }) { return .snooze }
        return .unknown
    }

    /// Category ids found in the text, best match first (longest alias, then earliest in the sentence).
    func categoryMatches(in padded: String) -> [String] {
        var best: [String: (length: Int, position: Int)] = [:]
        for category in library.categories {
            for alias in category.aliases {
                let needle = " " + IntentMatcher.normalize(alias) + " "
                guard let range = padded.firstRange(of: needle) else { continue }
                let position = padded.distance(from: padded.startIndex, to: range.lowerBound)
                let length = needle.count
                if let current = best[category.id], (current.length, -current.position) >= (length, -position) { continue }
                best[category.id] = (length, position)
            }
        }
        return best.sorted { a, b in
            (-a.value.length, a.value.position, a.key) < (-b.value.length, b.value.position, b.key)
        }.map(\.key)
    }

    /// Lowercases, unifies apostrophes, drops punctuation, collapses spaces.
    static func normalize(_ text: String) -> String {
        var out = ""
        var lastWasSpace = true
        for ch in text.lowercased() {
            let c: Character = (ch == "’" || ch == "‘") ? "'" : ch
            if c.isLetter || c.isNumber || c == "'" {
                out.append(c)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        if out.hasSuffix(" ") { out.removeLast() }
        return out
    }
}
