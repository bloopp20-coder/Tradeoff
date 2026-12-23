import Foundation

/// One real drive to a place: what Apple Maps said, and what it took.
public struct DriveTrip: Codable, Hashable, Sendable {
    public var estimate: Int
    public var actual: Int
    /// 1 = Sunday … 7 = Saturday, and the hour, of leaving.
    public var weekday: Int
    public var hour: Int
    public var date: Date

    public init(estimate: Int, actual: Int, weekday: Int, hour: Int, date: Date) {
        self.estimate = estimate; self.actual = actual; self.weekday = weekday; self.hour = hour; self.date = date
    }
    var ratio: Double { Double(actual) / Double(estimate) }
}

/// Learns how long drives to one place really take.
///
/// Uses the middle (median) drive, so one jam doesn't swing it, and starts out trusting the map:
/// one drive moves the prediction halfway, five almost all the way. Rush hour is learned on its own
/// once there are three rush-hour drives, because the map has no live traffic in Israel.
public enum DriveLearning {
    /// Drives with a long stop on the way, or a wrong reading, teach nothing.
    public static func isPlausible(estimate: Int, actual: Int) -> Bool {
        guard estimate > 0, actual > 0 else { return false }
        let ratio = Double(actual) / Double(estimate)
        return ratio >= 1.0 / 3 && ratio <= 3
    }

    /// Israeli work days (Sunday to Thursday), 7–10 and 15–19.
    public static func isRushHour(weekday: Int, hour: Int) -> Bool {
        (1...5).contains(weekday) && ((7..<10).contains(hour) || (15..<19).contains(hour))
    }

    /// - Parameter earlierFactor: what older versions learned for this place, kept as the starting point.
    public static func factor(trips: [DriveTrip], weekday: Int, hour: Int, earlierFactor: Double = 1) -> Double {
        let real = trips.filter { isPlausible(estimate: $0.estimate, actual: $0.actual) }
        let rush = isRushHour(weekday: weekday, hour: hour)
        let alike = real.filter { isRushHour(weekday: $0.weekday, hour: $0.hour) == rush }
        let used = (alike.count >= 3 ? alike : real).suffix(12)
        guard !used.isEmpty else { return earlierFactor }
        let sorted = used.map(\.ratio).sorted()
        let middle = sorted.count % 2 == 1 ? sorted[sorted.count / 2]
            : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        let count = Double(used.count)
        return min(2.5, max(0.6, (middle * count + earlierFactor) / (count + 1)))
    }

    public static func minutes(estimate: Int, trips: [DriveTrip], weekday: Int, hour: Int, earlierFactor: Double = 1) -> Int {
        LeaveBy.driveMinutes(estimate: estimate,
                             learnedFactor: factor(trips: trips, weekday: weekday, hour: hour, earlierFactor: earlierFactor))
    }

    /// "I started" only tells when you arrived if you were late: people who arrive early wait for the start.
    public static func startMeansArrival(startedAt: Date, taskStart: Date) -> Bool {
        startedAt.timeIntervalSince(taskStart) > 60
    }
}
