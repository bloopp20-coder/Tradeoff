import CoreLocation
import Foundation
import MapKit
import SwapEngine
import SwiftData

/// A drive you started with Start drive, until you get there.
struct ActiveDrive: Codable, Hashable {
    var taskID: UUID
    var title: String
    var place: Place
    var leftAt: Date
    /// The map's drive time from where you really left, in minutes.
    var estimate: Int?
    /// When the last location came in. A long gap means the arrival itself was missed.
    var lastSeen: Date?
    /// Location is off: ask "Are you there yet?" at this time instead.
    var askAt: Date?
}

/// Real drives to one place.
struct PlaceDrives: Codable, Hashable {
    var name: String
    var trips: [DriveTrip]
}

/// Remembers how long drives really take, per place. Kept on this iPhone.
@MainActor
enum DriveLog {
    private static let key = "leaveBy.trips"
    /// The single number per place that older versions learned.
    private static let earlierKey = "leaveBy.factors"

    static var all: [String: PlaceDrives] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: PlaceDrives].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    private static func earlier(_ place: String) -> Double {
        (UserDefaults.standard.dictionary(forKey: earlierKey) as? [String: Double])?[place] ?? 1
    }

    static func minutes(estimate: Int, to place: Place, leaving: Date) -> Int {
        let c = AppClock.calendar.dateComponents([.weekday, .hour], from: leaving)
        return DriveLearning.minutes(estimate: estimate, trips: all[place.key]?.trips ?? [], weekday: c.weekday ?? 1,
                                     hour: c.hour ?? 12, earlierFactor: earlier(place.key))
    }

    /// Saves a real drive. Returns false for one that can't be right (a long stop on the way).
    @discardableResult
    static func record(_ drive: ActiveDrive, arrived: Date) -> Bool {
        let actual = Int((arrived.timeIntervalSince(drive.leftAt) / 60).rounded())
        guard let estimate = drive.estimate, DriveLearning.isPlausible(estimate: estimate, actual: actual) else { return false }
        let c = AppClock.calendar.dateComponents([.weekday, .hour], from: drive.leftAt)
        var places = all
        var entry = places[drive.place.key] ?? PlaceDrives(name: drive.place.name, trips: [])
        entry.name = drive.place.name
        entry.trips.append(DriveTrip(estimate: estimate, actual: actual, weekday: c.weekday ?? 1, hour: c.hour ?? 12, date: drive.leftAt))
        entry.trips = Array(entry.trips.suffix(40))
        places[drive.place.key] = entry
        all = places
        return true
    }

    static func forget(_ place: String) {
        all[place] = nil
        var old = UserDefaults.standard.dictionary(forKey: earlierKey) as? [String: Double] ?? [:]
        old[place] = nil
        UserDefaults.standard.set(old, forKey: earlierKey)
    }
}

/// Notices when you arrive, so Tradeoff learns the real drive time.
///
/// It follows your location only between Start drive and arriving (or 3 hours), with the blue location
/// indicator showing, and needs no more than "While Using" permission. Positions are compared with the
/// destination and thrown away; only the number of minutes is kept.
@MainActor
final class DriveTracker {
    static let shared = DriveTracker()
    private static let key = "leaveBy.activeDrive"
    private static let arriveWithin: CLLocationDistance = 150
    /// Parked near it (a parking lot, a big building) also counts, once you've stopped moving.
    private static let parkedWithin: CLLocationDistance = 300
    private static let limit: TimeInterval = 3 * 3600

    private var session: CLBackgroundActivitySession?
    private var updates: Task<Void, Never>?
    private var timeout: Task<Void, Never>?

    var active: ActiveDrive? {
        get { UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ActiveDrive.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key) }
    }

    private var canFollow: Bool {
        [.authorizedWhenInUse, .authorizedAlways].contains(CLLocationManager().authorizationStatus)
    }

    func start(_ task: TaskItem, to place: Place, now: Date = .now) {
        stop()
        var drive = ActiveDrive(taskID: task.id, title: task.title, place: place, leftAt: now, estimate: task.driveEstimate)
        if !canFollow {
            let expected = drive.estimate.map { DriveLog.minutes(estimate: $0, to: place, leaving: now) } ?? 30
            drive.askAt = now.addingTimeInterval(Double(expected) * 60)
        }
        active = drive
        guard canFollow else { return }
        follow()
        // The saved estimate may be from somewhere else (home, or this morning): measure from where you left.
        Task {
            guard let minutes = await TravelService.minutesFromHere(to: place) else { return }
            if var current = active, current.taskID == drive.taskID, current.leftAt == drive.leftAt {
                current.estimate = minutes
                active = current
            }
        }
    }

    /// After a relaunch, or on coming back to the app: keep following a drive that's still going, end an old one.
    func resume(now: Date = .now) {
        guard let drive = active else { return }
        guard now.timeIntervalSince(drive.leftAt) < Self.limit else { stop(); return }
        if updates == nil, canFollow, drive.askAt == nil { follow() }
    }

    private func follow() {
        session = CLBackgroundActivitySession()
        // Updates pause while you stand still, so the time limit can't depend on one arriving.
        let left = Self.limit - Date.now.timeIntervalSince(active?.leftAt ?? .now)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, left)))
            if !Task.isCancelled { self?.stop() }
        }
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.automotiveNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    guard let location = update.location else { continue }
                    if self.handle(location, parked: update.stationary) { return }
                }
            } catch {
                self?.stop()
            }
        }
    }

    /// Returns true when the drive is over.
    private func handle(_ location: CLLocation, parked: Bool, now: Date = .now) -> Bool {
        guard var drive = active else { stop(); return true }
        guard now.timeIntervalSince(drive.leftAt) < Self.limit else { stop(); return true }
        let goal = CLLocation(latitude: drive.place.latitude, longitude: drive.place.longitude)
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100,
              location.distance(from: goal) <= (parked ? Self.parkedWithin : Self.arriveWithin) else {
            // Written at most every 30 seconds, so a drive doesn't mean thousands of saves.
            if drive.lastSeen.map({ now.timeIntervalSince($0) > 30 }) ?? true { drive.lastSeen = now; active = drive }
            return false
        }
        // Tradeoff was closed for the last stretch, so you may have been here a while: don't learn from it.
        let missed = now.timeIntervalSince(drive.lastSeen ?? drive.leftAt) > 5 * 60
        finish(learn: !missed, at: now)
        return true
    }

    /// "I started": only says when you arrived if you were late.
    func taskStarted(_ task: TaskItem, now: Date = .now) {
        guard let drive = active, drive.taskID == task.id else { return }
        finish(learn: task.startDate.map { DriveLearning.startMeansArrival(startedAt: now, taskStart: $0) } ?? false, at: now)
    }

    /// "I'm here", from the notification.
    func confirmArrival(now: Date = .now) { finish(learn: true, at: now) }

    func askAgain(now: Date = .now) {
        guard var drive = active else { return }
        guard now.timeIntervalSince(drive.leftAt) < Self.limit else { stop(); return }
        drive.askAt = now.addingTimeInterval(10 * 60)
        active = drive
    }

    private func finish(learn: Bool, at now: Date) {
        guard let drive = active else { return }
        if learn, DriveLog.record(drive, arrived: now), let estimate = drive.estimate {
            let actual = Int((now.timeIntervalSince(drive.leftAt) / 60).rounded())
            let context = AppDelegate.container.mainContext
            let id = drive.taskID
            if let task = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })).first {
                task.log("The drive took \(actual) min (Apple Maps said \(estimate)). Future drives here are adjusted.")
                try? context.save()
            }
        }
        stop()
    }

    func stop() {
        updates?.cancel()
        updates = nil
        timeout?.cancel()
        timeout = nil
        session?.invalidate()
        session = nil
        active = nil
    }
}
