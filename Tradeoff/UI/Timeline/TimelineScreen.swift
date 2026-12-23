import SwiftUI
import SwiftData

struct TimelineScreen: View {
    @Binding var selectedDate: Date
    @Environment(\.modelContext) private var context
    @State private var showCalendar = false
    @State private var showWeek = false

    private var calendar: Calendar { .current }

    private var week: [Date] {
        let start = calendar.dateInterval(of: .weekOfYear, for: selectedDate)?.start ?? selectedDate
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showWeek {
                WeekOverview(days: week, selectedDate: $selectedDate) { setWeek(false) }
                    .gesture(swipeGesture(vertical: true))
                    .transition(.move(edge: .top).combined(with: .opacity))
                grabber(up: true)
            } else {
                WeekStrip(days: week, selectedDate: $selectedDate)
                    .gesture(swipeGesture(vertical: false))
                grabber(up: false)
                DayTimelineView(date: selectedDate) { setWeek(true) }
                    .id(DayKey.key(for: selectedDate))
                    .transition(.opacity)
            }
        }
        .background(Color.canvas)
        .sensoryFeedback(.impact(weight: .light), trigger: showWeek)
        .task(id: DayKey.key(for: week[0])) {
            RoutineApplier.seedIfNeeded(in: context)
            RoutineApplier.migrateIfNeeded(in: context)
            for day in week { RoutineApplier.ensureMaterialized(day, in: context) }
            // The next 7 days too, whichever week is showing: reply times are offered from them.
            let today = calendar.startOfDay(for: .now)
            let ahead = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            CalendarSync.sync(days: week + ahead.filter { !week.contains($0) }, in: context)
        }
        .sheet(isPresented: $showCalendar) {
            NavigationStack {
                DatePicker("Go to day", selection: $selectedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding()
                    .navigationTitle("Go to day")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showCalendar = false } }
                    }
                Spacer()
            }
            .presentationDetents([.medium])
        }
    }

    private func setWeek(_ open: Bool) {
        withAnimation(.spring(duration: 0.4, bounce: 0.15)) { showWeek = open }
    }

    /// Left/right changes week. Down opens the overview, up closes it.
    private func swipeGesture(vertical isOpen: Bool) -> some Gesture {
        DragGesture(minimumDistance: 24).onEnded { value in
            let dx = value.translation.width, dy = value.translation.height
            if abs(dx) > abs(dy) {
                guard abs(dx) > 40, let next = calendar.date(byAdding: .day, value: dx < 0 ? 7 : -7, to: selectedDate) else { return }
                withAnimation(.snappy) { selectedDate = next }
            } else if dy > 40, !isOpen {
                setWeek(true)
            } else if dy < -40, isOpen {
                setWeek(false)
            }
        }
    }

    private func grabber(up: Bool) -> some View {
        Button { setWeek(!up) } label: {
            Image(systemName: up ? "chevron.compact.up" : "chevron.compact.down")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.quaternary)
                .frame(maxWidth: .infinity)
                .frame(height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(up ? "Show day" : "Show week")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Button { showCalendar = true } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(showWeek ? selectedDate.formatted(.dateTime.month(.wide))
                                  : selectedDate.formatted(.dateTime.day().month(.wide)))
                        .fontWeight(.bold)
                        .foregroundStyle(.primary)
                    Text(selectedDate.formatted(.dateTime.year()))
                        .fontWeight(.light)
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 30))
                .tracking(-0.6)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            }
            .buttonStyle(.plain)
            Spacer()
            if AppState.shared.overloadedDays.contains(DayKey.key(for: selectedDate)) {
                Button {
                    if let found = OverloadService.report(in: context) { AppState.shared.overload = found.0 }
                } label: {
                    Label("Overloaded", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .accessibilityHint("Shows what could give today")
            }
            if !calendar.isDateInToday(selectedDate) {
                Button("Today") {
                    withAnimation(.snappy) { selectedDate = calendar.startOfDay(for: .now) }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.brand)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.brand.opacity(0.1), in: Capsule())
            }
            Button {
                AppState.shared.commandListens = true
                AppState.shared.showCommands = true
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .frame(width: 36, height: 36)
                    .background(Color.brand.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("Ask or tell Tradeoff")
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 14)
    }
}

/// Sun–Sat strip with the selected day highlighted and a dot per task.
struct WeekStrip: View {
    let days: [Date]
    @Binding var selectedDate: Date
    @Query private var items: [TaskItem]

    init(days: [Date], selectedDate: Binding<Date>) {
        self.days = days
        _selectedDate = selectedDate
        let keys = days.map(DayKey.key(for:))
        _items = Query(filter: #Predicate<TaskItem> { keys.contains($0.dayKey) }, sort: \TaskItem.start)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                dayCell(day)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy) { selectedDate = day } }
            }
        }
        .padding(.horizontal, 12)
        .sensoryFeedback(.selection, trigger: selectedDate)
    }

    private func dayCell(_ day: Date) -> some View {
        let cal = AppClock.calendar
        let isSelected = cal.isDate(day, inSameDayAs: selectedDate)
        let isToday = cal.isDateInToday(day)
        let key = DayKey.key(for: day)
        let dots = items.filter { $0.dayKey == key }.prefix(3)
        return VStack(spacing: 6) {
            Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(.tertiary)
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.onBrand : (isToday ? Color.brand : .primary))
                .frame(width: 36, height: 36)
                .background { if isSelected { Circle().fill(Color.brand) } }
            HStack(spacing: 3) {
                ForEach(Array(dots)) { item in
                    Circle().fill(item.color.color).frame(width: 5, height: 5)
                }
            }
            .frame(height: 5)
        }
    }
}
