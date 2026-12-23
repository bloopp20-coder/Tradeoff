import SwiftUI
import SwiftData

/// Layout shared by rows so the vertical line lines up.
enum TimelineMetrics {
    static let timeColumn: CGFloat = 44
    static let pillWidth: CGFloat = 44
    static let spacing: CGFloat = 14
    /// How far an overlapping pill tucks up into the one above it.
    static let overlapTuck: CGFloat = 16

    /// Taller pills for longer tasks.
    static func pillHeight(_ duration: Int) -> CGFloat {
        min(max(48, 34 + CGFloat(duration) * 0.6), 200)
    }
}

struct DayTimelineView: View {
    let date: Date
    /// Called when the user pulls the list down past the top.
    var onPullDown: () -> Void = {}
    @Query private var items: [TaskItem]
    @Environment(EditorRouter.self) private var router
    @AppStorage("endOfDay") private var endOfDay = 23 * 60
    @AppStorage("graceMinutes") private var grace = 10
    @AppStorage(EveningReview.reviewedKey) private var reviewedDay = ""
    @Environment(\.modelContext) private var context

    init(date: Date, onPullDown: @escaping () -> Void = {}) {
        self.date = date
        self.onPullDown = onPullDown
        let key = DayKey.key(for: date)
        _items = Query(filter: #Predicate<TaskItem> { $0.dayKey == key },
                       sort: [SortDescriptor(\TaskItem.start), SortDescriptor(\TaskItem.createdAt)])
    }

    private enum Entry: Identifiable {
        case task(TaskItem, overlaps: Bool)
        case gap(start: Int, end: Int?, next: TaskItem?)

        var id: String {
            switch self {
            case .task(let item, _): item.id.uuidString
            case .gap(let start, _, let next): "gap-\(start)-\(next?.id.uuidString ?? "end")"
            }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = AppClock.calendar.isDate(context.date, inSameDayAs: date)
                ? TimeFormat.minuteOfDay(context.date) : nil
            ScrollView {
                Group {
                    if items.isEmpty {
                        emptyState
                    } else {
                        VStack(spacing: 0) {
                            if let now {
                                if let current = nudgeTarget(now: now) { NowCard(item: current, now: now, grace: grace) }
                                if reviewedDay != DayKey.key(for: date),
                                   EveningReview.isDue(items, dayKey: DayKey.key(for: date), now: now) {
                                    ReviewCard(missed: EveningReview.unfinished(items).count) {
                                        AppState.shared.reviewDayKey = DayKey.key(for: date)
                                    }
                                }
                                replanBar(now: now)
                            }
                            let nowOwner = now.flatMap { n in items.first { $0.start <= n && n < $0.end }?.id }
                            ForEach(entries(now: now)) { entry in
                                row(entry, now: now, nowOwner: nowOwner)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                        .padding(.bottom, 40)
                    }
                }
            }
            .scrollBounceBehavior(.always)
            .scrollIndicators(.hidden)
            .onPullDown(threshold: 60, perform: onPullDown)
        }
    }

    @ViewBuilder
    private func row(_ entry: Entry, now: Int?, nowOwner: UUID?) -> some View {
        switch entry {
        case .task(let item, let overlaps):
            TaskRow(item: item, now: now, overlapsPrevious: overlaps, showsNowMarker: nowOwner == item.id) {
                router.request = .edit(item)
            }
        case .gap(let start, let end, let next):
            GapRow(start: start, end: end, now: now, next: next) { minute in
                router.request = .new(date: date, start: minute)
            }
        }
    }

    /// "2 tasks didn't happen — Replan": moves them into the free time left today.
    @ViewBuilder
    private func replanBar(now: Int) -> some View {
        // Only tasks whose time is over. One that's on right now gets the nudge card instead.
        let overdue = items.filter { item in
            !item.isHard && item.calendarEventID == nil && item.end <= now
                && (item.status == .missed || item.status == .planned)
        }
        if !overdue.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "arrow.uturn.forward.circle")
                    .foregroundStyle(Color.brand)
                Text(overdue.count == 1 ? "1 task didn't happen" : "\(overdue.count) tasks didn't happen")
                    .font(.subheadline)
                Spacer()
                Button("Replan") {
                    withAnimation(.snappy) {
                        _ = CheckInService.replan(dayKey: DayKey.key(for: date), in: context)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.onBrand)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.brand, in: Capsule())
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(Color.surface, in: Capsule())
            .padding(.bottom, 12)
            .sensoryFeedback(.success, trigger: overdue.count) { old, new in new < old }
        }
    }

    /// The task that should be happening right now but hasn't been started.
    private func nudgeTarget(now: Int) -> TaskItem? {
        items.first { item in
            item.status == .planned && item.calendarEventID == nil
                && item.start <= now && now < item.end && item.end - now >= 5
        }
    }

    private func entries(now: Int?) -> [Entry] {
        var result: [Entry] = []
        if let now, let first = items.first, now < first.start {
            result.append(.gap(start: now, end: first.start, next: first))
        }
        var runningEnd = Int.min
        for (index, item) in items.enumerated() {
            let overlaps = index > 0 && item.start < runningEnd
            if index > 0, item.start > runningEnd {
                result.append(.gap(start: runningEnd, end: item.start, next: item))
            }
            result.append(.task(item, overlaps: overlaps))
            runningEnd = max(runningEnd, item.end)
        }
        if runningEnd < endOfDay {
            result.append(.gap(start: runningEnd, end: nil, next: nil))
        }
        return result
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("A clear day")
                .font(.title3.weight(.semibold))
            Text("Add a task, or set up a routine.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                router.request = .new(date: date, start: 9 * 60)
            } label: {
                Label("Add task", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.brand.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.brand)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }
}

/// Calls `perform` once each time the user drags a scroll view down past its top by `threshold` points.
private struct PullDownModifier: ViewModifier {
    let threshold: CGFloat
    let perform: () -> Void
    @State private var armed = true

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geo in
                -(geo.contentOffset.y + geo.contentInsets.top)
            } action: { _, pull in
                if pull > threshold, armed {
                    armed = false
                    perform()
                } else if pull < 8 {
                    armed = true
                }
            }
        } else {
            // iOS 17 has no scroll-offset API; the grabber and swipe-down on the week strip still work.
            content
        }
    }
}

extension View {
    func onPullDown(threshold: CGFloat, perform: @escaping () -> Void) -> some View {
        modifier(PullDownModifier(threshold: threshold, perform: perform))
    }
}

/// A vertical line through the middle of the pill column.
struct VLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}

/// Free time between tasks: dashed line, how long it is, and an Add Task button.
struct GapRow: View {
    let start: Int
    let end: Int?
    let now: Int?
    let next: TaskItem?
    let onAdd: (Int) -> Void

    private var length: Int? { end.map { $0 - start } }
    private var nowInside: Bool {
        guard let now else { return false }
        return now >= start && now < (end ?? 24 * 60)
    }

    var body: some View {
        if let length, length < 15, !nowInside {
            // Short gap: just a short dashed connector.
            HStack(spacing: TimelineMetrics.spacing) {
                Color.clear.frame(width: TimelineMetrics.timeColumn)
                dashedLine.frame(width: TimelineMetrics.pillWidth, height: 12)
                Spacer()
            }
        } else {
            HStack(alignment: .center, spacing: TimelineMetrics.spacing) {
                VStack {
                    if nowInside, let now {
                        Text(TimeFormat.time(now))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.brand)
                    }
                }
                .frame(width: TimelineMetrics.timeColumn, alignment: .trailing)

                ZStack {
                    dashedLine
                    if nowInside {
                        Circle().fill(Color.brand).frame(width: 9, height: 9)
                            .background(Circle().fill(Color.brand.opacity(0.18)).frame(width: 20, height: 20))
                    }
                }
                .frame(width: TimelineMetrics.pillWidth)

                VStack(alignment: .leading, spacing: 6) {
                    message
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        let suggested = nowInside ? ((now ?? start) + 4) / 5 * 5 : start
                        onAdd(min(suggested, 23 * 60 + 55))
                    } label: {
                        Label("Add task", systemImage: "plus")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.brand)
                }
                .padding(.vertical, 16)
                Spacer(minLength: 0)
            }
        }
    }

    private var message: Text {
        if nowInside, let now {
            if let next {
                return Text("Next up in \(Text(TimeFormat.duration(next.start - now)).foregroundStyle(.primary))")
            }
            return Text("Free for the rest of the day")
        }
        if let length {
            return Text("Free for \(Text(TimeFormat.duration(length)).foregroundStyle(.primary))")
        }
        return Text("Free until the end of the day")
    }

    private var dashedLine: some View {
        VLine()
            .stroke(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 6]))
    }
}
