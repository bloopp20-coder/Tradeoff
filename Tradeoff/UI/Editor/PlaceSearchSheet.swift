import MapKit
import SwiftUI

/// Search for a place with Apple Maps' search, which gives the full street address.
/// Recent places and Home are one tap away.
struct PlaceSearchSheet: View {
    let onPick: (Place) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = PlaceCompleter()
    @State private var query = ""
    @State private var resolving = false
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    let saved = PlaceHistory.quickPicks
                    if !saved.isEmpty {
                        Section("Recent") {
                            ForEach(saved, id: \.key) { place in
                                Button { pick(place) } label: { row(place.name, place.address, icon: place.key == TravelService.home?.key ? "house.fill" : "clock") }
                            }
                        }
                    }
                } else {
                    Section {
                        ForEach(search.results, id: \.self) { completion in
                            Button { resolve(completion) } label: { row(completion.title, completion.subtitle, icon: "mappin.circle.fill") }
                        }
                        if search.results.isEmpty && !search.isSearching {
                            Text("No places found").foregroundStyle(.secondary)
                        }
                    } footer: {
                        if failed { Text("Couldn't get that place. Check the internet connection and try again.") }
                    }
                }
            }
            .overlay { if resolving { ProgressView() } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search places or addresses")
            .searchFocused($focused)
            .onChange(of: query) { search.update(query) }
            .navigationTitle("Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { focused = true }
        }
    }

    private func row(_ title: String, _ subtitle: String, icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: icon).foregroundStyle(Color.brand) }
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        resolving = true
        failed = false
        Task {
            defer { resolving = false }
            let request = MKLocalSearch.Request(completion: completion)
            guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else {
                failed = true
                return
            }
            pick(TravelService.place(from: item, fallbackName: completion.title))
        }
    }

    private func pick(_ place: Place) {
        PlaceHistory.remember(place)
        onPick(place)
        dismiss()
    }
}

@MainActor @Observable
final class PlaceCompleter: NSObject, MKLocalSearchCompleterDelegate {
    var results: [MKLocalSearchCompletion] = []
    var isSearching = false
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func update(_ text: String) {
        isSearching = true
        completer.queryFragment = text
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        // The completer calls back on the main thread.
        MainActor.assumeIsolated {
            self.results = self.completer.results
            self.isSearching = false
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            self.results = []
            self.isSearching = false
        }
    }
}

/// The last few places you picked, with Home first.
enum PlaceHistory {
    private static let key = "places.recent"

    static var recent: [Place] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Place].self, from: $0) } ?? []
    }

    @MainActor static var quickPicks: [Place] {
        var list = recent
        if let home = TravelService.home {
            list.removeAll { $0.key == home.key }
            list.insert(home, at: 0)
        }
        return list
    }

    static func remember(_ place: Place) {
        var list = recent.filter { $0.key != place.key }
        list.insert(place, at: 0)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(list.prefix(8))), forKey: key)
    }
}
