import CoreLocation
import Foundation
import MapKit
import SwiftData
import SwapEngine
import UIKit

/// Drive times for tasks with a place, and the Start drive button.
///
/// Drive times come from Apple's MapKit, on this iPhone, for free. In Israel MapKit has no live traffic,
/// so Tradeoff also learns how long drives to each place really take (from Start drive to "I started").
/// iOS can't run code at a chosen time, so estimates are refreshed whenever Tradeoff runs:
/// opening the app, background refresh and the Sync Tradeoff action.
@MainActor
enum TravelService {
    static let settingKey = "leaveBy.on"
    static let bufferKey = "leaveBy.buffer"
    static let homeKey = "leaveBy.home"
    private static let factorsKey = "leaveBy.factors"
    private static var refreshing = false
    /// Location text the map couldn't find this session. Kept as text (so Google's copy isn't wiped), not searched again.
    private static var notFound: Set<String> = []

    static var isOn: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }
    static var bufferMinutes: Int {
        let value = UserDefaults.standard.integer(forKey: bufferKey)
        return value > 0 ? value : 10
    }

    /// Used as the starting point when the iPhone's location isn't available.
    static var home: Place? {
        get { UserDefaults.standard.data(forKey: homeKey).flatMap { try? JSONDecoder().decode(Place.self, from: $0) } }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: homeKey) }
    }

    // MARK: Drive time

    struct Drive {
        var minutes: Int
        /// The estimate is old (made over 2 hours ago, or offline): say so.
        var isEstimate: Bool
        var leaveAt: Date
    }

    /// The drive for a task, from its last estimate and what Tradeoff learned about the place.
    static func drive(for task: TaskItem, now: Date = .now) -> Drive? {
        guard let place = task.place, let estimate = task.driveEstimate, let start = task.startDate else { return nil }
        let minutes = LeaveBy.driveMinutes(estimate: estimate, learnedFactor: factor(for: place))
        let old = task.driveEstimatedAt.map { now.timeIntervalSince($0) > 2 * 3600 } ?? true
        return Drive(minutes: minutes, isEstimate: old,
                     leaveAt: LeaveBy.leaveAt(start: start, driveMinutes: minutes, bufferMinutes: bufferMinutes))
    }

    /// Re-estimates drives for tasks with a place in the next 24 hours. Calls `done` when finished.
    static func refresh(in context: ModelContext, now: Date = .now, done: @escaping () -> Void = {}) {
        guard isOn, !refreshing else { done(); return }
        let keys = [WallClock.key(for: now, zoneID: AppClock.zoneID),
                    WallClock.key(for: now.addingTimeInterval(86_400), zoneID: AppClock.zoneID)]
        let tasks = ((try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) }))) ?? [])
            .filter { task in
                guard task.placeLatitude != nil, !task.isDone, let start = task.startDate,
                      start > now, start < now.addingTimeInterval(86_400) else { return false }
                // Fresh enough: under 30 minutes old, or under 2 hours when the start is far off.
                guard let at = task.driveEstimatedAt else { return true }
                let age = now.timeIntervalSince(at)
                return age > (start.timeIntervalSince(now) > 3 * 3600 ? 2 * 3600 : 30 * 60)
            }
        // Places typed into Google come as text: find their coordinates first.
        let unplaced = ((try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) }))) ?? [])
            .filter { $0.placeLatitude == nil && !($0.placeAddress ?? "").isEmpty && !notFound.contains($0.placeAddress ?? "") }
        guard !tasks.isEmpty || !unplaced.isEmpty else { done(); return }
        refreshing = true
        Task {
            defer { refreshing = false }
            var changed = false
            for task in unplaced {
                if let place = await lookUp(task.placeAddress ?? "") {
                    task.place = place
                    changed = true
                } else {
                    notFound.insert(task.placeAddress ?? "")
                }
            }
            let origin = await startingPoint()
            for task in tasks + unplaced where task.placeLatitude != nil {
                guard let place = task.place, let start = task.startDate,
                      let minutes = await estimate(from: origin, to: place, arriving: start) else { continue }
                if task.driveEstimate != minutes { changed = true }
                task.driveEstimate = minutes
                task.driveEstimatedAt = .now
            }
            if changed { try? context.save() }   // the save schedules the leave-by alerts again
            done()
        }
    }

    private static func estimate(from origin: MKMapItem?, to place: Place, arriving: Date) async -> Int? {
        let request = MKDirections.Request()
        request.source = origin ?? MKMapItem.forCurrentLocation()
        request.destination = MKMapItem(location: CLLocation(latitude: place.latitude, longitude: place.longitude),
                                        address: nil)
        request.transportType = .automobile
        request.arrivalDate = arriving
        guard let eta = try? await MKDirections(request: request).calculateETA() else { return nil }
        return max(1, Int((eta.expectedTravelTime / 60).rounded(.up)))
    }

    /// Where the drive starts: this iPhone's location if Tradeoff may use it, otherwise Home.
    private static func startingPoint() async -> MKMapItem? {
        if let location = await LocationOnce.shared.current() {
            return MKMapItem(location: location, address: nil)
        }
        guard let home else { return nil }
        return MKMapItem(location: CLLocation(latitude: home.latitude, longitude: home.longitude), address: nil)
    }

    /// Finds a place from text (an address typed into Google Calendar).
    static func lookUp(_ text: String) async -> Place? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        return place(from: item, fallbackName: trimmed)
    }

    static func place(from item: MKMapItem, fallbackName: String) -> Place {
        let address = item.address?.fullAddress
            ?? item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true) ?? ""
        let coordinate = item.location.coordinate
        let name = item.name ?? fallbackName
        var street = address.replacingOccurrences(of: "\n", with: ", ")
        // Apple's full address often starts with the place's own name: don't say it twice.
        if street.hasPrefix(name + ", ") { street = String(street.dropFirst(name.count + 2)) }
        return Place(name: name, address: street, latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    // MARK: Learning

    private static func factor(for place: Place) -> Double {
        (UserDefaults.standard.dictionary(forKey: factorsKey) as? [String: Double])?[place.key] ?? 1
    }

    /// Called when a task with a place starts. If you tapped Start drive for it, the real drive teaches the factor.
    static func arrived(_ task: TaskItem, now: Date = .now) {
        guard let place = task.place, let left = task.driveStartedAt, let estimate = task.driveEstimate else { return }
        task.driveStartedAt = nil
        let actual = Int(now.timeIntervalSince(left) / 60)
        var factors = (UserDefaults.standard.dictionary(forKey: factorsKey) as? [String: Double]) ?? [:]
        let next = LeaveBy.learn(factor: factors[place.key] ?? 1, estimate: estimate, actual: actual)
        factors[place.key] = next
        UserDefaults.standard.set(factors, forKey: factorsKey)
        task.log("The drive took \(actual) min (MapKit said \(estimate)). Future drives here are adjusted.")
    }

    // MARK: Start drive

    /// Waze, navigating, if it's installed. Otherwise Apple Maps with driving directions.
    static func startDrive(to task: TaskItem) {
        guard let place = task.place else { return }
        task.driveStartedAt = .now
        if let waze = URL(string: "waze://"), UIApplication.shared.canOpenURL(waze),
           let url = URL(string: "https://waze.com/ul?ll=\(place.latitude),\(place.longitude)&navigate=yes") {
            UIApplication.shared.open(url)
            return
        }
        let item = MKMapItem(location: CLLocation(latitude: place.latitude, longitude: place.longitude), address: nil)
        item.name = place.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }
}

/// One location fix, asked for the first time a drive is estimated. "While using" only.
@MainActor
final class LocationOnce: NSObject, CLLocationManagerDelegate {
    static let shared = LocationOnce()
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<CLLocation?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func current() async -> CLLocation? {
        switch manager.authorizationStatus {
        case .denied, .restricted: return nil
        case .notDetermined:
            // Only ask while you're using the app; in the background, use Home instead.
            guard UIApplication.shared.applicationState == .active else { return nil }
            manager.requestWhenInUseAuthorization()
        default: break
        }
        if let recent = manager.location, recent.timestamp.timeIntervalSinceNow > -10 * 60 { return recent }
        return await withCheckedContinuation { continuation in
            waiting.append(continuation)
            if waiting.count == 1 { manager.requestLocation() }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                self?.finish(nil)
            }
        }
    }

    private func finish(_ location: CLLocation?) {
        let all = waiting
        waiting = []
        all.forEach { $0.resume(returning: location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        Task { @MainActor in self.finish(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let status = self.manager.authorizationStatus
            if status == .authorizedWhenInUse || status == .authorizedAlways, !self.waiting.isEmpty {
                self.manager.requestLocation()
            } else if status == .denied || status == .restricted {
                self.finish(nil)
            }
        }
    }
}
