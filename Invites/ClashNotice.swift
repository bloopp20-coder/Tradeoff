// Compiled into the app and its notification.
import Foundation
import SwapEngine

/// What the notification and the app tell each other: the times to show, and the ones you sent.
enum ClashNotice {
    static let category = "INVITE_CLASH"
    static let sendAction = "SEND_TIMES"
    static let declineAction = "DECLINE_INVITE"
    static let offerInfo = "clashOffer"
    static let eventKeyInfo = "eventKey"

    private static let answersKey = "clash.answers"
    private static var shared: UserDefaults? { UserDefaults(suiteName: "group.com.tradeoff.planner") }

    /// The notification saves the times you sent; the app picks them up right after and emails them.
    static func save(_ offer: ClashOffer, for eventKey: String) {
        var all = shared?.dictionary(forKey: answersKey) as? [String: Data] ?? [:]
        all[eventKey] = try? JSONEncoder().encode(offer)
        shared?.set(all, forKey: answersKey)
    }

    /// Read once: an answer can't be used twice.
    static func take(for eventKey: String) -> ClashOffer? {
        var all = shared?.dictionary(forKey: answersKey) as? [String: Data] ?? [:]
        guard let data = all.removeValue(forKey: eventKey) else { return nil }
        shared?.set(all, forKey: answersKey)
        return try? JSONDecoder().decode(ClashOffer.self, from: data)
    }
}
