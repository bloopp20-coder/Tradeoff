import Foundation

/// The small block Tradeoff keeps at the end of a calendar event's notes (Google keeps it as the description):
///
///     — tradeoff —
///     id: 6F1C…
///     level: important
///     fixed: yes
///     v: 1
///
/// The id ties the event to its task for good. Level and Fixed are mirrored so other tools can read them.
/// Events made elsewhere (the Gmail task) carry the block without an id; Tradeoff adds one.
public enum SyncNotes {
    public static let marker = "— tradeoff —"
    public static let version = 1

    public struct Parsed: Sendable, Hashable {
        /// The notes without the block, as the user wrote them.
        public var userNotes: String
        public var id: UUID?
        public var level: ImportanceLevel?
        public var fixed: Bool?
        /// The block was there (with or without an id).
        public var hasBlock: Bool
        /// Every other line of the block, in order (source, thread, message, from, pending: …).
        /// Tradeoff keeps them when it rewrites the block.
        public var extra: [String] = []

        /// The value of `key:` among the extra lines ("source" → "gmail").
        public func value(_ key: String) -> String? {
            extra.lazy.compactMap { line -> String? in
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return parts.count == 2 && parts[0].lowercased() == key ? parts[1] : nil
            }.first
        }

        /// Every `pending:` line's text, for the questions Tradeoff asks you.
        public var pending: [String] {
            extra.compactMap { line in
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return parts.count == 2 && parts[0].lowercased() == "pending" ? parts[1] : nil
            }
        }

        /// An emailed event you haven't said yes or no to.
        public var isOpenInvite: Bool {
            value("answer") == nil && pending.contains { $0.lowercased().hasPrefix("accept") }
        }

        /// It came from WhatsApp, so Tradeoff opens WhatsApp with the reply and you send it. Emails are answered by the mail script.
        public var isFromWhatsApp: Bool { value("source")?.lowercased() == "whatsapp" }

        /// They agreed to more than one of the times you offered: you choose which.
        public var choices: [(key: String, start: Minute)] {
            (value("choices") ?? "").split(separator: ";").compactMap { item in
                let parts = item.split(separator: " ")
                let clock = parts.last?.split(separator: ":").compactMap { Int($0) } ?? []
                return parts.count == 2 && clock.count == 2 ? (String(parts[0]), clock[0] * 60 + clock[1]) : nil
            }
        }

        /// The device showing this question, and since when.
        public var turn: DeviceTurn? { value("on").flatMap(DeviceTurn.init) }

        /// You said no, or offered other times: either way it's not on your timeline.
        public var isDeclined: Bool { value("answer") == "decline" || value("answer")?.hasPrefix("times") == true }

        /// A level from the Gmail task's hint. Never above Critical: only you set alarms.
        public var hintedLevel: ImportanceLevel? {
            switch value("importance-hint")?.lowercased() {
            case "test": .critical
            case "appointment", "meeting": .important
            default: nil
            }
        }
    }

    public static func parse(_ notes: String?) -> Parsed {
        let text = notes ?? ""
        guard let range = text.range(of: marker, options: .backwards) else {
            return Parsed(userNotes: text.trimmingCharacters(in: .whitespacesAndNewlines), id: nil, level: nil,
                          fixed: nil, hasBlock: false)
        }
        let user = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        var parsed = Parsed(userNotes: user, id: nil, level: nil, fixed: nil, hasBlock: true)
        for line in text[range.upperBound...].split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "id": parsed.id = UUID(uuidString: parts[1])
            case "level": parsed.level = ImportanceLevel(rawValue: parts[1].lowercased())
            case "fixed": parsed.fixed = ["yes", "true", "1"].contains(parts[1].lowercased())
            case "v": break
            default: parsed.extra.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        return parsed
    }

    /// What you said to an emailed event.
    public enum InviteAnswer: Sendable {
        case accept, decline
        /// "I'm booked then, how about …": the times you approved. None asks them for another time.
        case times([(key: String, start: Minute)])
        /// One of `choices`.
        case pick(key: String, start: Minute)

        var line: String { "answer: " + text }

        public var text: String {
            switch self {
            case .accept: "accept"
            case .decline: "decline"
            case .times(let times):
                "times " + times.map(Self.text).joined(separator: "; ")
            case .pick(let key, let start): "pick " + Self.text((key, start))
            }
        }

        private static func text(_ time: (key: String, start: Minute)) -> String {
            String(format: "%@ %02d:%02d", time.key, time.start / 60, time.start % 60)
        }
    }

    /// Your answer to an emailed event. The mail script in your Google account reads this line and sends the reply.
    public static func answerInvite(_ notes: String?, _ answer: InviteAnswer) -> String {
        guard let notes, let block = notes.range(of: marker, options: .backwards) else { return notes ?? "" }
        let lines = notes[block.lowerBound...].components(separatedBy: "\n").map { line in
            line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("pending: accept")
                ? answer.line : line
        }
        return notes[..<block.lowerBound] + lines.joined(separator: "\n")
    }

    /// Notes which device is showing the question. Nil when there's no open question to show.
    public static func handing(_ notes: String?, to turn: DeviceTurn) -> String? {
        guard let notes, parse(notes).isOpenInvite, let block = notes.range(of: marker, options: .backwards) else { return nil }
        let lines = notes[block.lowerBound...].components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("on:") }
        return notes[..<block.lowerBound] + (lines + ["on: \(turn.text)"]).joined(separator: "\n")
    }

    public static func compose(userNotes: String, id: UUID, level: ImportanceLevel, fixed: Bool,
                               extra: [String] = []) -> String {
        let block = ([marker, "id: \(id.uuidString)", "level: \(level.rawValue)", "fixed: \(fixed ? "yes" : "no")",
                      "v: \(version)"] + extra).joined(separator: "\n")
        let user = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? block : user + "\n\n" + block
    }
}

/// A short, stable summary of an event's synced fields. Equal fingerprints mean "nothing changed",
/// which is how Tradeoff ignores its own writes coming back.
public enum SyncFingerprint {
    public static func of(_ parts: [String]) -> String {
        var hash: UInt64 = 1469598103934665603   // FNV-1a, stable between launches
        for byte in parts.joined(separator: "\u{1F}").utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(hash, radix: 16)
    }

    /// Both sides are compared on what they share: title, real start and end, and the user's notes.
    /// The location is only included when there is one, so events synced before locations existed keep their fingerprint.
    public static func event(title: String, start: Date, end: Date, userNotes: String, location: String = "") -> String {
        var parts = [title.trimmingCharacters(in: .whitespaces), String(Int(start.timeIntervalSince1970)),
                     String(Int(end.timeIntervalSince1970)), userNotes.trimmingCharacters(in: .whitespacesAndNewlines)]
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !place.isEmpty { parts.append(place) }
        return of(parts)
    }
}

/// What to do with one linked task and event after comparing both to the last sync.
public enum SyncAction: Sendable, Hashable {
    case nothing
    /// Tradeoff changed: write it to the calendar.
    case push
    /// The calendar changed: bring it into Tradeoff.
    case pull
    /// Both changed: the newer one wins, and the user is told which.
    case pushNewer
    case pullNewer
    /// Both changed on a Fixed or Critical task: the user picks.
    case ask
}

public enum SyncRules {
    public static func decide(localChanged: Bool, remoteChanged: Bool, localModified: Date, remoteModified: Date,
                              isProtected: Bool) -> SyncAction {
        switch (localChanged, remoteChanged) {
        case (false, false): return .nothing
        case (true, false): return .push
        case (false, true): return .pull
        case (true, true):
            if isProtected { return .ask }
            return localModified >= remoteModified ? .pushNewer : .pullNewer
        }
    }

    /// "These look like the same event": same title (ignoring case and spaces) and starts within 5 minutes.
    public static func looksSame(_ titleA: String, _ startA: Date, _ titleB: String, _ startB: Date) -> Bool {
        func clean(_ s: String) -> String {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        return clean(titleA) == clean(titleB) && abs(startA.timeIntervalSince(startB)) <= 5 * 60
    }
}
