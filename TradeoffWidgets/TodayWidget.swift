import SwiftUI
import WidgetKit

/// Home Screen and Lock Screen widget: the block that's on now and what's next.
struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TodayWidget", provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Now & next")
        .description("The block you're in and what comes after it.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    let current: WidgetBlock?
    let upcoming: [WidgetBlock]
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry {
        let now = Date.now
        return TodayEntry(date: now,
                          current: WidgetBlock(id: "", title: "Homework", icon: "book.fill", colorHex: 0x6AAFAA,
                                               start: now.addingTimeInterval(-900), end: now.addingTimeInterval(2700),
                                               started: true, done: false),
                          upcoming: [WidgetBlock(id: "", title: "Gym", icon: "figure.run", colorHex: 0xEBA25E,
                                                 start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200),
                                                 started: false, done: false)])
    }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        let blocks = Self.load()
        completion(blocks.isEmpty && context.isPreview ? placeholder(in: context) : Self.entry(at: .now, blocks: blocks))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let blocks = Self.load()
        let now = Date.now
        // A new entry at every start and end today, so the widget moves on without the app running.
        let horizon = now.addingTimeInterval(36 * 3600)
        let changes = Set(blocks.flatMap { [$0.start, $0.end] }.filter { $0 > now && $0 < horizon })
        let dates = [now] + changes.sorted().prefix(40)
        let entries = dates.map { Self.entry(at: $0, blocks: blocks) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }

    static func entry(at date: Date, blocks: [WidgetBlock]) -> TodayEntry {
        let current = blocks.current(at: date)
        let upcoming = blocks.filter { $0.start > date && !$0.done }.prefix(4)
        return TodayEntry(date: date, current: current, upcoming: Array(upcoming))
    }

    static func load() -> [WidgetBlock] {
        guard let url = WidgetStore.fileURL, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([WidgetBlock].self, from: data)) ?? []
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline: inline
        case .accessoryRectangular: rectangular
        case .systemMedium: medium
        default: small
        }
    }

    private var next: WidgetBlock? { entry.upcoming.first }
    /// The medium widget's right column: what comes after "Next".
    private var later: [WidgetBlock] {
        // With a current block, the small layout shows its button instead of "Next", so list next here too.
        Array(entry.upcoming.dropFirst(entry.current == nil ? 1 : 0).prefix(3))
    }

    // MARK: Small

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let current = entry.current {
                icon(current, size: 30)
                Text(current.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(timerInterval: entry.date...current.end, countsDown: true)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                + Text(" left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Free now")
                    .font(.headline)
            }
            Spacer(minLength: 0)
            if let current = entry.current, family == .systemSmall || family == .systemMedium {
                widgetButton(for: current)
            } else if let next {
                Text("Next · \(when(next.start))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(next.title)
                    .font(.caption)
                    .lineLimit(1)
            } else if entry.current == nil {
                Text("Nothing else planned")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Medium

    private var medium: some View {
        HStack(alignment: .top, spacing: 14) {
            small
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.current == nil ? "LATER" : "NEXT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(later.enumerated()), id: \.offset) { _, block in
                    HStack(spacing: 8) {
                        Capsule().fill(Color(hex: block.colorHex)).frame(width: 4, height: 26)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(block.title).font(.caption.weight(.medium)).lineLimit(1)
                            Text(when(block.start))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if later.isEmpty {
                    Text("Nothing after that").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Lock Screen

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let current = entry.current {
                Label(current.title, systemImage: current.icon)
                    .font(.headline)
                    .lineLimit(1)
                Text(timerInterval: entry.date...current.end, countsDown: true)
                    .font(.caption.monospacedDigit())
            } else {
                Text("Free now").font(.headline)
            }
            if let next {
                Text("Next: \(next.title) \(when(next.start))")
                    .font(.caption)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inline: some View {
        if let current = entry.current {
            Label("\(current.title) until \(current.end.formatted(date: .omitted, time: .shortened))",
                  systemImage: current.icon)
        } else if let next {
            Label("Next: \(next.title) \(when(next.start))",
                  systemImage: next.icon)
        } else {
            Label("Free", systemImage: "sun.max")
        }
    }

    /// "Started" while it hasn't begun, "Done" once it has. Runs in the app; the widget refreshes after.
    private func widgetButton(for block: WidgetBlock) -> some View {
        Group {
            if block.started {
                Button(intent: CompleteTaskIntent(taskID: block.id)) {
                    Label("Done", systemImage: "checkmark")
                }
            } else {
                Button(intent: StartTaskIntent(taskID: block.id)) {
                    Label("Started", systemImage: "play.fill")
                }
            }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(Color(hex: block.colorHex))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "22:30", or "Tomorrow 7:00" once it's on the next day.
    private func when(_ start: Date) -> String {
        let time = start.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(start, inSameDayAs: entry.date) ? time : "Tomorrow \(time)"
    }

    private func icon(_ block: WidgetBlock, size: CGFloat) -> some View {
        Image(systemName: block.icon)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: block.colorHex), in: Circle())
    }
}
