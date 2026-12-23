import SwapEngine
import SwiftUI

/// What Tradeoff learned about drives to each place. Swipe to forget one.
struct DriveTimesScreen: View {
    @State private var places: [(key: String, drives: PlaceDrives)] = []

    var body: some View {
        List {
            Section {
                ForEach(places, id: \.key) { place in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(place.drives.name)
                        Text(summary(place.drives)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    offsets.map { places[$0].key }.forEach(DriveLog.forget)
                    load()
                }
            } footer: {
                Text(places.isEmpty
                     ? "Tap Start drive before you leave. Tradeoff notices when you arrive and learns how long that drive really takes."
                     : "Based on your last drives to each place, starting from Apple Maps' estimate. Rush hour is learned separately after three rush-hour drives. Stays on this iPhone.")
            }
        }
        .navigationTitle("Learned drive times")
        .onAppear(perform: load)
    }

    private func load() {
        places = DriveLog.all.map { ($0.key, $0.value) }.sorted { $0.1.name < $1.1.name }
    }

    private func summary(_ drives: PlaceDrives) -> String {
        guard let last = drives.trips.last else { return "No drives yet" }
        let count = "\(drives.trips.count) drive\(drives.trips.count == 1 ? "" : "s")"
        let percent = Int(((DriveLearning.factor(trips: drives.trips, weekday: last.weekday, hour: last.hour) - 1) * 100).rounded())
        let compared = percent == 0 ? "about what Apple Maps says"
            : "about \(abs(percent))% \(percent > 0 ? "longer" : "shorter") than Apple Maps says"
        return "\(count), \(compared). Last one: \(last.actual) min."
    }
}
