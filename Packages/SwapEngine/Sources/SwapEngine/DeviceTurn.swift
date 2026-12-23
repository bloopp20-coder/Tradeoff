import Foundation

/// Which device shows an invitation: the one you used last, like AirPods.
///
/// The Mac knows when you last touched its keyboard or mouse. iOS doesn't tell an app when the iPhone is used, only when
/// the app itself is open. So the rule is: a Mac in use shows it, otherwise it's the iPhone's.
public struct DeviceTurn: Sendable, Hashable {
    public enum Device: String, Sendable { case mac, iphone }
    public var device: Device
    public var since: Date

    public init(_ device: Device, since: Date) { self.device = device; self.since = since }

    /// "mac 2026-12-23T18:30:00Z", as it's kept in the event.
    public init?(_ text: String) {
        let parts = text.split(separator: " ")
        guard parts.count == 2, let device = Device(rawValue: parts[0].lowercased()),
              let since = try? Date(String(parts[1]), strategy: .iso8601) else { return nil }
        self.init(device, since: since)
    }

    public var text: String { "\(device.rawValue) \(since.formatted(.iso8601))" }

    /// No typing or mouse for this long means you left the Mac.
    public static let away: TimeInterval = 120
    /// How long the iPhone stays quiet for a Mac that has the question. The Mac hands it over when you leave, but it
    /// can't if it was shut, so the iPhone rings anyway after this.
    public static let grace: TimeInterval = 300

    /// On the Mac: you're using it, and haven't opened Tradeoff on the iPhone since.
    public static func showsOnMac(lastInput: Date, turn: DeviceTurn?, now: Date) -> Bool {
        guard now.timeIntervalSince(lastInput) < away else { return false }
        return !(turn?.device == .iphone && turn!.since > lastInput)
    }

    /// On the iPhone: when to notify. Now, unless the Mac has the question.
    public static func iPhoneRings(turn: DeviceTurn?, now: Date) -> Date {
        guard let turn, turn.device == .mac else { return now }
        return max(now, turn.since + grace)
    }
}
