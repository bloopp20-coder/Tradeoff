import Foundation

/// "You're booked then. Do these three times work?" The same rules on the iPhone, in its notification and on the Mac.
///
/// Every time starts switched on. Send with all of them on sends them. Send with some off keeps the ones that are on,
/// swaps the others for another free day or hour, and shows the new ones first: nothing is sent that you haven't seen.
public struct ClashOffer: Codable, Hashable, Sendable {
    public struct Time: Codable, Hashable, Sendable, Identifiable {
        public var key: String
        public var start: Minute
        public var isOn = true
        public var id: String { "\(key) \(start)" }
    }

    public var times: [Time] = []
    public private(set) var refused: [Time] = []
    /// Some times were switched off and there was nothing else free to replace them with.
    public private(set) var ranOut = false
    public let windows: [ReplyTimes.Window]
    public let length: Minute
    public let language: MessageEvent.Language
    public let zoneID: String
    /// The reply opens in WhatsApp for you to send, instead of being emailed. Optional so older notifications still open.
    public var inWhatsApp: Bool?

    /// - Parameter acceptText: the yes the mail script wrote. The reply is in the same language.
    public init(windows: [ReplyTimes.Window], length: Minute, acceptText: String?, zoneID: String, inWhatsApp: Bool = false) {
        self.inWhatsApp = inWhatsApp
        self.windows = windows
        self.length = length
        self.zoneID = zoneID
        language = (acceptText ?? "").contains { ("א"..."ת").contains($0) } ? .hebrew : .english
        times = ReplyTimes.pickThree(windows, length: length).map { Time(key: $0.key, start: $0.start) }
    }

    public var kept: [(key: String, start: Minute)] { times.filter(\.isOn).map { ($0.key, $0.start) } }
    public var isReady: Bool { times.allSatisfy(\.isOn) }
    public var buttonTitle: String {
        !isReady ? "Show other times" : inWhatsApp == true ? "Open WhatsApp" : times.isEmpty ? "Ask for another time" : "Send"
    }
    /// Exactly what is emailed when you send, or filled in for you in WhatsApp.
    public var message: String { message(for: kept) }
    public func message(for times: [(key: String, start: Minute)]) -> String {
        ReplyWriter.text(.booked, times: times, language: language, zoneID: zoneID)
    }

    /// The Send button. True means send `kept`; false means times were swapped and need another look.
    public mutating func press() -> Bool {
        if isReady { return true }
        let off = times.filter { !$0.isOn }
        refused += off
        times.removeAll { !$0.isOn }
        for _ in off {
            guard let new = replacement() else { ranOut = true; break }
            times.append(new)
        }
        times.sort { ($0.key, $0.start) < ($1.key, $1.start) }
        return false
    }

    /// Another day if there is one, otherwise a clearly different hour, otherwise any hour that doesn't overlap.
    private func replacement() -> Time? {
        let all = windows.flatMap { window in
            stride(from: window.start, through: window.end - length, by: 30).map { Time(key: window.key, start: $0) }
        }
        func apart(_ minutes: Minute) -> [Time] {
            all.filter { slot in !(times + refused).contains { $0.key == slot.key && abs($0.start - slot.start) < minutes } }
        }
        let clear = apart(max(length, 120))
        func newDay(comparedTo used: [Time]) -> Time? { clear.first { slot in !used.contains { $0.key == slot.key } } }
        return newDay(comparedTo: times + refused) ?? newDay(comparedTo: times) ?? clear.first ?? apart(length).first
    }
}

/// What the iPhone app writes into the "Tradeoff · Preferences" event, read by the Mac app: when you're busy
/// (never with what) and which times are free to offer.
public struct PublishedWeek: Sendable {
    public static let title = "Tradeoff · Preferences"
    public let updated: Date
    public let zoneID: String
    private let busy: [String: String]
    private let slots: [ReplyTimes.Window]

    private struct Payload: Decodable {
        struct Slot: Decodable { var date: String; var from: String; var to: String }
        var updated: Date
        var timeZone: String
        var busy: [String: String]?
        var freeSlots: [Slot]
    }

    public init?(notes: String?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = notes?.data(using: .utf8), let payload = try? decoder.decode(Payload.self, from: data) else { return nil }
        updated = payload.updated
        zoneID = payload.timeZone
        busy = payload.busy ?? [:]
        slots = payload.freeSlots.compactMap { slot in
            guard let from = Self.minute(slot.from), let to = Self.minute(slot.to) else { return nil }
            return .init(key: slot.date, start: from, end: to)
        }
    }

    private static func minute(_ text: some StringProtocol) -> Minute? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
    }

    /// Older than two days, your plans may have changed too much to offer times from it.
    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(updated) > 2 * 86_400 }

    /// Free windows still ahead: from 2 hours from now, like the iPhone app.
    public func windows(now: Date) -> [ReplyTimes.Window] {
        guard !isStale(at: now) else { return [] }
        let today = WallClock.key(for: now, zoneID: zoneID)
        let soon = (WallClock.minute(of: now, zoneID: zoneID) + 120 + 29) / 30 * 30
        return slots.compactMap { slot in
            guard slot.key >= today else { return nil }
            let start = slot.key == today ? max(slot.start, soon) : slot.start
            return start < slot.end ? .init(key: slot.key, start: start, end: slot.end) : nil
        }
    }

    public func isBusy(from start: Date, to end: Date) -> Bool {
        let from = WallClock.minute(of: start, zoneID: zoneID), to = from + Int(end.timeIntervalSince(start) / 60)
        return (busy[WallClock.key(for: start, zoneID: zoneID)] ?? "").split(separator: ",").contains { range in
            let ends = range.split(separator: "-").compactMap { Self.minute($0) }
            return ends.count == 2 && ends[0] < to && from < ends[1]
        }
    }
}
