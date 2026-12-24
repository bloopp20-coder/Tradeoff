import Foundation

public enum PhoneNumber {
    /// Digits with the country code and no "+", the form wa.me needs. A local number ("050-…") gets `country`.
    /// Nil when it can't be a full phone number, so a reply never opens a stranger's chat.
    public static func international(_ raw: String, country: String = "972") -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        var digits = trimmed.replacingOccurrences(of: "(0)", with: "").filter { ("0"..."9").contains($0) }
        if trimmed.hasPrefix("+") {
            // already international
        } else if digits.hasPrefix("00") {
            digits = String(digits.dropFirst(2))
        } else if digits.hasPrefix("0") {
            digits = country + digits.dropFirst()
        } else if digits.count < 11 {
            return nil   // no country code and no leading 0: can't tell whose number it is
        }
        return (10...15).contains(digits.count) ? digits : nil
    }
}

/// How a send through Shortcuts reported back.
public enum SendOutcome: String, Codable, Sendable { case success, error, cancel }

/// Links that open another app with the reply filled in. None of them sends anything by itself, except
/// `shortcut`, which runs a shortcut you made and only after you tap Send.
public enum ReplyLinks {
    /// Everything but plain letters, digits and "-._~" is escaped, so "&", "+" and line breaks survive.
    static func escape(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }

    private static func link(_ base: String, _ query: [(String, String)]) -> URL? {
        URL(string: base + "?" + query.map { "\($0.0)=\(escape($0.1))" }.joined(separator: "&"))
    }

    public static func whatsApp(phone: String, text: String) -> URL? { link("https://wa.me/\(phone)", [("text", text)]) }

    /// No number: WhatsApp opens with the text and you choose the chat.
    public static func whatsApp(text: String) -> URL? { link("https://wa.me/", [("text", text)]) }
    /// The same in the Mac app, without a browser in between.
    public static func whatsAppOnMac(text: String) -> URL? { link("whatsapp://send", [("text", text)]) }

    public static func teams(email: String, text: String) -> URL? {
        link("https://teams.microsoft.com/l/chat/0/0", [("users", email), ("message", text)])
    }

    public static func outlook(to: String, subject: String, text: String) -> URL? {
        link("ms-outlook://compose", [("to", to), ("subject", subject), ("body", text)])
    }

    /// Runs one named shortcut with the reply as its input, and asks Shortcuts to report back to Tradeoff.
    public static func shortcut(name: String, text: String, attempt: UUID) -> URL? {
        func back(_ outcome: SendOutcome) -> String { "tradeoff://reply/\(attempt.uuidString)/\(outcome.rawValue)" }
        return link("shortcuts://x-callback-url/run-shortcut",
                    [("name", name), ("input", "text"), ("text", text), ("x-success", back(.success)),
                     ("x-error", back(.error)), ("x-cancel", back(.cancel))])
    }

    /// Reads "tradeoff://reply/<attempt>/<outcome>". Anything else is ignored.
    public static func callback(_ url: URL) -> (attempt: UUID, outcome: SendOutcome)? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.scheme?.lowercased() == "tradeoff", url.host()?.lowercased() == "reply", parts.count == 2,
              let id = UUID(uuidString: parts[0]), let outcome = SendOutcome(rawValue: parts[1]) else { return nil }
        return (id, outcome)
    }
}

/// One run of a "send it for me" shortcut. It runs at most once per reply: when the result isn't known,
/// the message may already be out, so you're asked to check instead of it being sent again.
public struct SendAttempt: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case running, confirmed, unsure }

    public static let patience: TimeInterval = 20
    public var id = UUID()
    public var startedAt: Date
    public private(set) var state: State = .running

    public init(startedAt: Date) { self.startedAt = startedAt }

    /// Only a success for this very attempt confirms it. A late success still counts; nothing undoes one.
    public mutating func receive(_ outcome: SendOutcome, for attempt: UUID, at now: Date) {
        guard attempt == id, state != .confirmed else { return }
        state = outcome == .success ? .confirmed : .unsure
    }

    /// No answer from Shortcuts for 20 seconds: unsure.
    public mutating func tick(_ now: Date) {
        if state == .running, now.timeIntervalSince(startedAt) >= Self.patience { state = .unsure }
    }

    public static func mayRun(previous: SendAttempt?) -> Bool { previous == nil }
}
