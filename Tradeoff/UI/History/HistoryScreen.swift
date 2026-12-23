import SwiftUI
import SwiftData
import SwapEngine

/// What happened to your plan, week by week: what you did, what you missed, and which categories slip most.
struct HistoryScreen: View {
    @State private var weekOffset = 0
    @State private var fixed: [String: String] = [:]

    var body: some View { HistoryWeek(weekOffset: $weekOffset, fixed: $fixed) }
}

/// Reads only the week on screen, and the four weeks the patterns look at.
private struct HistoryWeek: View {
    @Binding var weekOffset: Int
    @Binding var fixed: [String: String]
    @Query private var weekEvents: [HistoryEvent]
    @Query private var recentEvents: [HistoryEvent]
    /// The week's tasks, for the category bars, and tomorrow's, which the fixes move.
    @Query private var tasks: [TaskItem]
    @Environment(\.modelContext) private var context

    private let calendar = AppClock.calendar
    private let week: DateInterval
    private let weekKeys: Set<String>

    init(weekOffset: Binding<Int>, fixed: Binding<[String: String]>) {
        _weekOffset = weekOffset
        _fixed = fixed
        let calendar = AppClock.calendar
        let base = calendar.date(byAdding: .weekOfYear, value: weekOffset.wrappedValue, to: .now) ?? .now
        let week = calendar.dateInterval(of: .weekOfYear, for: base) ?? DateInterval(start: base, duration: 7 * 86_400)
        self.week = week
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }.map(DayKey.key(for:))
        weekKeys = Set(days)
        let start = week.start, end = week.end
        _weekEvents = Query(filter: #Predicate { $0.date >= start && $0.date < end }, sort: \.date, order: .reverse)
        // From the start of that day, so the query stays the same all day.
        let today = calendar.startOfDay(for: .now)
        let since = calendar.date(byAdding: .day, value: -Patterns.lookbackDays, to: today) ?? today
        _recentEvents = Query(filter: #Predicate { $0.date >= since }, sort: \.date, order: .reverse)
        let tomorrow = DayKey.key(for: calendar.date(byAdding: .day, value: 1, to: today) ?? today)
        let keys = days + [tomorrow]
        _tasks = Query(filter: #Predicate { keys.contains($0.dayKey) })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    weekPicker
                    tiles
                    patterns
                    categoryStats
                    swapsFor
                    timeline
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 110)
            }
            .background(Color.canvas)
            .navigationTitle("History")
            // Pattern fixes plan around tomorrow's routine tasks, so make sure they exist.
            .task {
                if let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now) {
                    RoutineApplier.ensureMaterialized(tomorrow, in: context)
                }
            }
        }
    }

    // MARK: Week

    private var weekPicker: some View {
        HStack {
            Button { weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous week")
            Spacer()
            VStack(spacing: 2) {
                Text(weekOffset == 0 ? "This week" : weekOffset == -1 ? "Last week" : "Week of \(week.start.formatted(.dateTime.day().month()))")
                    .font(.headline)
                Text("\(week.start.formatted(.dateTime.day().month())) – \(week.end.addingTimeInterval(-1).formatted(.dateTime.day().month()))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { weekOffset += 1 } label: { Image(systemName: "chevron.right") }
                .disabled(weekOffset >= 0)
                .accessibilityLabel("Next week")
        }
        .font(.body.weight(.semibold))
        .padding(.top, 4)
    }

    // MARK: Headline numbers

    // MARK: Patterns

    /// What keeps happening over the last four weeks, with a one-tap fix where there's a clear one.
    @ViewBuilder
    private var patterns: some View {
        let cards = Patterns.cards(events: recentEvents, in: context)
        VStack(alignment: .leading, spacing: 10) {
            Text("Patterns")
                .font(.title3.weight(.semibold))
            if cards.isEmpty {
                Text("After a couple of weeks of check-ins, Tradeoff points out what keeps slipping and offers a fix.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            ForEach(cards) { card in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: card.icon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.brand)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.title).font(.headline)
                            Text(card.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let result = fixed[card.id] {
                        Label(result, systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.brand)
                            .padding(.leading, 40)
                    } else if let fix = card.fix {
                        Button {
                            let result = withAnimation(.snappy) { fix.apply(context) }
                            withAnimation(.snappy) { fixed[card.id] = result }
                        } label: {
                            Text(fix.label)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Color.brand, in: Capsule())
                                .foregroundStyle(Color.onBrand)
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 40)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private var tiles: some View {
        let done = Set(weekEvents.filter { $0.kind.isHit }.compactMap(\.taskID)).count
        let missed = Set(weekEvents.filter { $0.kind.isMiss }.compactMap(\.taskID)).count
        let swaps = weekEvents.filter { $0.kind == .swapped }.count
        return HStack(spacing: 10) {
            tile("\(done)", "Done or started", "checkmark")
            tile("\(missed)", "Missed", "xmark")
            tile("\(swaps)", "Swaps", "arrow.left.arrow.right")
        }
    }

    private func tile(_ value: String, _ label: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Which categories slip

    private struct CategoryRow: Identifiable {
        let id: String
        let missed: Int
        let total: Int
        var rate: Double { total == 0 ? 0 : Double(missed) / Double(total) }
    }

    private var categoryRows: [CategoryRow] {
        let keys = weekKeys
        // Only flexible tasks whose time has come: fixed ones can't be traded, and future ones can't be missed yet.
        let todayKey = DayKey.key(for: .now)
        let nowMinute = TimeFormat.minuteOfDay(.now)
        let planned = tasks.filter { item in
            keys.contains(item.dayKey) && item.calendarEventID == nil && !item.isHard
                && (item.dayKey < todayKey || (item.dayKey == todayKey && item.start <= nowMinute))
        }
        let totals = Dictionary(grouping: planned, by: \.categoryID).mapValues(\.count)
        let missedByCategory = Dictionary(grouping: weekEvents.filter { $0.kind.isMiss }, by: \.categoryID)
            .mapValues { Set($0.compactMap(\.taskID)).count }
        let ids = Set(totals.keys).union(missedByCategory.keys)
        return ids.map { id in
            let missed = missedByCategory[id] ?? 0
            return CategoryRow(id: id, missed: missed, total: max(totals[id] ?? 0, missed))
        }
        .filter { $0.total > 0 }
        .sorted { ($0.rate, $0.missed, $1.id) > ($1.rate, $1.missed, $0.id) }
    }

    private var categoryStats: some View {
        section("How often you miss each category") {
            if categoryRows.isEmpty {
                empty("No tasks this week yet.")
            } else {
                VStack(spacing: 14) {
                    ForEach(categoryRows) { row in categoryBar(row) }
                }
                .padding(16)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private func categoryBar(_ row: CategoryRow) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: CategoryStyle.icon(for: row.id))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(CategoryStyle.color(for: row.id).color, in: Circle())
                Text(CategoryLibrary.app.name(of: row.id))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(row.missed == 0 ? "Never missed · \(row.total)" : "\(row.missed) of \(row.total) missed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            // One hue for magnitude; the icon carries the category.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.hairline)
                    Capsule()
                        .fill(Color.brand)
                        .frame(width: row.missed == 0 ? 0 : max(6, proxy.size.width * row.rate))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: What you did instead

    @ViewBuilder
    private var swapsFor: some View {
        let instead = Dictionary(grouping: weekEvents.compactMap(\.otherCategoryID), by: { $0 })
            .mapValues(\.count)
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        if !instead.isEmpty {
            section("What you did instead") {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(instead, id: \.key) { id, count in
                            Label("\(CategoryLibrary.app.name(of: id)) · \(count)", systemImage: CategoryStyle.icon(for: id))
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.surface, in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    // MARK: Event list

    private var timeline: some View {
        let byDay = Dictionary(grouping: weekEvents, by: { calendar.startOfDay(for: $0.date) })
            .sorted { $0.key > $1.key }
        return section("What happened") {
            if byDay.isEmpty {
                empty("Nothing yet. Swaps, starts and misses show up here.")
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(byDay, id: \.key) { day, list in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(dayTitle(day))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 8)
                            VStack(spacing: 0) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { index, event in
                                    if index > 0 { Divider().padding(.leading, 50) }
                                    eventRow(event)
                                }
                            }
                            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private func eventRow(_ event: HistoryEvent) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: event.kind.icon)
                .font(.system(size: 20))
                .foregroundStyle(event.kind.isMiss ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.brand))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(event.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func dayTitle(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "TODAY" }
        if calendar.isDateInYesterday(day) { return "YESTERDAY" }
        return day.formatted(.dateTime.weekday(.wide).day().month()).uppercased()
    }

    // MARK: Helpers

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.tertiary)
            content()
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
