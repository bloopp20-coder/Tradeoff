import Foundation

/// When to leave for something that has a place.
public enum LeaveBy {
    /// Minutes of drive time, corrected by what Tradeoff learned about this place.
    public static func driveMinutes(estimate: Int, learnedFactor: Double) -> Int {
        max(1, Int((Double(estimate) * learnedFactor).rounded(.up)))
    }

    /// start − drive − buffer.
    public static func leaveAt(start: Date, driveMinutes: Int, bufferMinutes: Int) -> Date {
        start.addingTimeInterval(-Double(driveMinutes + bufferMinutes) * 60)
    }

    /// The minutes before a task that are spent getting there, which count as busy.
    public static func busyBefore(driveMinutes: Int?, bufferMinutes: Int) -> Int {
        guard let driveMinutes, driveMinutes > 0 else { return 0 }
        return driveMinutes + bufferMinutes
    }

    /// Learns how long drives to a place really take, compared with the estimate.
    /// Each real drive moves the factor a third of the way, so one bad day doesn't swing it.
    /// Drives that can't be right (under a third or over three times the estimate) are ignored.
    public static func learn(factor: Double, estimate: Int, actual: Int) -> Double {
        guard estimate > 0, actual > 0 else { return factor }
        let ratio = Double(actual) / Double(estimate)
        guard ratio >= 1.0 / 3, ratio <= 3 else { return factor }
        let next = factor + (ratio - factor) / 3
        return min(2.5, max(0.6, next))
    }

    /// The spoken line: "Leave for Dentist now. About 25 minutes' drive."
    public static func line(title: String, driveMinutes: Int, isEstimate: Bool) -> String {
        let drive = isEstimate ? "about \(driveMinutes) minutes' drive, from the last estimate"
                               : "about \(driveMinutes) minutes' drive"
        return "Leave for \(title) now. \(drive.prefix(1).uppercased() + drive.dropFirst())."
    }
}
