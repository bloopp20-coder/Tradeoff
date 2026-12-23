import Foundation
import SwapEngine
import UIKit

/// Where a message came from, and so where its reply goes. Tradeoff never switches apps on its own.
enum MessageApp: String, Codable, CaseIterable, Identifiable {
    case whatsapp, imessage, slack, outlook, teams, gmail, other

    var id: String { rawValue }

    var name: String {
        switch self {
        case .whatsapp: "WhatsApp"
        case .imessage: "Messages"
        case .slack: "Slack"
        case .outlook: "Outlook"
        case .teams: "Teams"
        case .gmail: "Gmail"
        case .other: "Another app"
        }
    }

    var icon: String {
        switch self {
        case .whatsapp: "phone.bubble.fill"
        case .imessage: "message.fill"
        case .slack: "number"
        case .outlook: "envelope.fill"
        case .teams: "person.3.fill"
        case .gmail: "envelope.badge.fill"
        case .other: "square.and.arrow.up"
        }
    }

    /// Opens the app itself. Nil: there's nothing to open.
    var appURL: URL? {
        switch self {
        case .whatsapp: URL(string: "whatsapp://")
        case .slack: URL(string: "slack://open")
        case .outlook: URL(string: "ms-outlook://")
        case .teams: URL(string: "msteams://")
        case .gmail: URL(string: "googlegmail://")
        case .imessage, .other: nil
        }
    }

    @MainActor var isInstalled: Bool {
        guard let appURL else { return true }
        return UIApplication.shared.canOpenURL(appURL)
    }

    /// Replies there need a phone number (or an email address) to open the right chat.
    var needsPhone: Bool { self == .whatsapp || self == .imessage }
    var needsEmail: Bool { self == .outlook || self == .teams }

    /// What Tradeoff can do there, for the Connections screen.
    var ability: String {
        switch self {
        case .whatsapp: "Opens the chat with the reply filled in. Groups: the reply is copied, you paste it."
        case .imessage: "Opens a message with the reply filled in."
        case .slack: "Copies the reply and opens Slack. You paste it in the chat."
        case .outlook: "Opens a new email with the reply filled in, not inside the thread."
        case .teams: "Work accounts: opens the chat with the reply filled in. Personal: copies it."
        case .gmail: "The hourly Gmail task drafts replies inside the thread."
        case .other: "Copies the reply for you to paste."
        }
    }
}

/// Someone you reply to, as you picked them. Kept on this iPhone.
struct ReplyContact: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var phone: String?
    var email: String?
    /// Your own shortcut that sends a WhatsApp message to exactly this person.
    var shortcutName: String
    /// Off until you say the shortcut is made.
    var sendsForMe = false

    init(name: String, phone: String? = nil, email: String? = nil, shortcutName: String) {
        self.name = name; self.phone = phone; self.email = email; self.shortcutName = shortcutName
    }
}

/// A reply Tradeoff wrote. It goes out only when you send it.
struct PendingReply: Codable, Hashable, Identifiable {
    enum State: String, Codable { case draft, opened, sent }
    struct Offer: Codable, Hashable { var key: String; var start: Int }

    var id = UUID()
    var app: MessageApp
    var contactID: UUID?
    /// Who it's for, when there's no contact ("Dana", "WhatsApp chat").
    var name: String
    var text: String
    var offers: [Offer] = []
    /// What it's about, for you only. Never put in the text.
    var about: String
    var createdAt = Date()
    var state: State = .draft
    var attempt: SendAttempt?
    var warnedTaken: Bool?

    var times: [(key: String, start: Minute)] { offers.map { ($0.key, $0.start) } }
}

/// Replies waiting to be sent, and the people they go to.
@MainActor @Observable
final class ReplyOutbox {
    static let shared = ReplyOutbox()

    private static let repliesKey = "replies.pending"
    private static let contactsKey = "replies.contacts"

    private(set) var replies: [PendingReply]
    private(set) var contacts: [ReplyContact]

    var waiting: [PendingReply] { replies.filter { $0.state != .sent } }

    private init() {
        func load<T: Decodable>(_ key: String) -> [T] {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
        }
        replies = load(Self.repliesKey)
        contacts = load(Self.contactsKey)
        // Sent replies are only kept for a day; drafts for two weeks (their times are long past by then).
        replies.removeAll { $0.createdAt.timeIntervalSinceNow < ($0.state == .sent ? -86_400 : -14 * 86_400) }
        for i in replies.indices { replies[i].attempt?.tick(.now) }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(replies), forKey: Self.repliesKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(contacts), forKey: Self.contactsKey)
    }

    // MARK: Replies

    func reply(_ id: UUID) -> PendingReply? { replies.first { $0.id == id } }

    func add(_ reply: PendingReply) { replies.append(reply); save() }

    func update(_ id: UUID, _ change: (inout PendingReply) -> Void) {
        guard let i = replies.firstIndex(where: { $0.id == id }) else { return }
        change(&replies[i])
        save()
    }

    func remove(_ id: UUID) { replies.removeAll { $0.id == id }; save() }

    func markSent(_ id: UUID) { update(id) { $0.state = .sent } }

    // MARK: Contacts

    func contact(_ id: UUID?) -> ReplyContact? { contacts.first { $0.id == id } }

    /// Someone with exactly this name, or nothing. Close isn't good enough to send to.
    func contact(named name: String?) -> ReplyContact? {
        guard let name else { return nil }
        let matches = contacts.filter { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Adds the person, or updates the one with the same number or address.
    func remember(name: String, phone: String?, email: String?) -> ReplyContact {
        let digits = phone.flatMap { PhoneNumber.international($0) }
        if let i = contacts.firstIndex(where: {
            (digits != nil && $0.phone.flatMap { PhoneNumber.international($0) } == digits)
                || (email != nil && $0.email?.lowercased() == email?.lowercased())
        }) {
            contacts[i].name = name
            save()
            return contacts[i]
        }
        // A second address for someone already here ("Dana" with a phone, now her email).
        if let i = contacts.firstIndex(where: { $0.name == name && (phone == nil ? $0.email == nil : $0.phone == nil) }) {
            if let phone { contacts[i].phone = phone }
            if let email { contacts[i].email = email }
            save()
            return contacts[i]
        }
        // Each person needs their own shortcut, so two Danas get different names.
        var shortcut = "Tradeoff → \(name)", number = 2
        while contacts.contains(where: { $0.shortcutName == shortcut }) { shortcut = "Tradeoff → \(name) \(number)"; number += 1 }
        let contact = ReplyContact(name: name, phone: phone, email: email, shortcutName: shortcut)
        contacts.append(contact)
        save()
        return contact
    }

    func setSendsForMe(_ id: UUID, _ on: Bool) {
        guard let i = contacts.firstIndex(where: { $0.id == id }) else { return }
        contacts[i].sendsForMe = on
        save()
    }

    func removeContact(_ id: UUID) { contacts.removeAll { $0.id == id }; save() }

    // MARK: Sending

    enum Route: Equatable {
        /// Your shortcut sends it.
        case shortcut
        /// Another app opens with the text filled in.
        case link(URL)
        /// Apple's message window, inside Tradeoff.
        case messages(phone: String?)
        /// The text is copied; paste it there.
        case copy(URL?)
        case notInstalled
    }

    /// How this reply will go out, decided before you tap so the button can say it.
    func route(for reply: PendingReply) -> Route {
        guard reply.app.isInstalled else { return .notInstalled }
        let contact = contact(reply.contactID)
        switch reply.app {
        case .whatsapp:
            if canSendForMe(reply) { return .shortcut }
            if let phone = contact?.phone.flatMap({ PhoneNumber.international($0) }),
               let url = ReplyLinks.whatsApp(phone: phone, text: reply.text) { return .link(url) }
        case .imessage:
            return .messages(phone: contact?.phone)
        case .teams:
            if let email = contact?.email, let url = ReplyLinks.teams(email: email, text: reply.text) { return .link(url) }
        case .outlook:
            if let email = contact?.email,
               let url = ReplyLinks.outlook(to: email, subject: "Our meeting", text: reply.text) { return .link(url) }
        case .slack, .gmail, .other:
            break
        }
        return .copy(reply.app.appURL)
    }

    /// Only a person whose own shortcut you turned on, and only if this reply never ran before.
    func canSendForMe(_ reply: PendingReply) -> Bool {
        guard reply.app == .whatsapp, let contact = contact(reply.contactID), contact.sendsForMe else { return false }
        return SendAttempt.mayRun(previous: reply.attempt)
    }

    /// Runs the person's shortcut. The attempt is saved before Shortcuts opens, so even if Tradeoff is closed
    /// in the middle it knows the message may already be out.
    func runShortcut(_ id: UUID) {
        guard let reply = reply(id), canSendForMe(reply), let contact = contact(reply.contactID) else { return }
        let attempt = SendAttempt(startedAt: .now)
        guard let url = ReplyLinks.shortcut(name: contact.shortcutName, text: reply.text, attempt: attempt.id) else { return }
        update(id) { $0.attempt = attempt; $0.state = .opened }
        UIApplication.shared.open(url) { opened in
            if !opened { Task { @MainActor in self.receive(.error, attempt: attempt.id) } }
        }
    }

    /// Shortcuts reported back. Returns the reply it was about.
    @discardableResult
    func receive(_ outcome: SendOutcome, attempt: UUID, now: Date = .now) -> UUID? {
        guard let reply = replies.first(where: { $0.attempt?.id == attempt }) else { return nil }
        update(reply.id) {
            $0.attempt?.receive(outcome, for: attempt, at: now)
            if $0.attempt?.state == .confirmed { $0.state = .sent }
        }
        return reply.id
    }

    /// No answer from Shortcuts in time.
    func tick(_ id: UUID, now: Date = .now) {
        guard let attempt = reply(id)?.attempt, attempt.state == .running else { return }
        update(id) { $0.attempt?.tick(now) }
    }
}
