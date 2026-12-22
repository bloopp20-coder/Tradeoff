import SwiftUI
import SwiftData

/// The whole week at a glance: one vertical track per day, tasks drawn to scale.
/// Opens when you pull down on the day timeline. Tap a day to jump into it.
struct WeekOverview: View {
    let days: [Date]
    @Binding var selectedDate: Date
    let onPick: () -> Void

    @Query private var items: [TaskItem]
    @AppStorage("endOfDay") private var endOfDay = 23 * 60

    init(days: [Date], selectedDate: Binding<Date>, onPick: @escaping () -> Void) {
        self.days = days
        _selectedDate = selectedDate
        self.onPick = onPick
        let keys = days.map(DayKey.key(for:))
        _items = Query(filter: #Predicate<TaskItem> { keys.contains($0.dayKey) }, sort: \TaskItem.start)
    }

    private let labelWidth: CGFloat = 30

    /// Visible hours: 7:00 to the end of day, widened to fit anything outside that.
    private var range: (start: Int, end: Int) {
        let earliest = items.map(\.start).min() ?? 7 * 60
        let latest = items.map(\.end).max() ?? endOfDay
        let start = min(7 * 60, earliest) / 60 * 60
        let end = min(24 * 60, (max(endOfDay, latest) + 59) / 60 * 60)
        return (start, max(end, start + 60))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 10) {
                dayHeaders
                GeometryReader { geo in
                    let r = range
                    let scale = geo.size.height / CGFloat(r.end - r.start)
                    HStack(alignment: .top, spacing: 0) {
                        hourLabels(range: r, scale: scale)
                            .frame(width: labelWidth)
                        ForEach(days, id: \.self) { day in
                            column(day, range: r, scale: scale, now: context.date)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.bottom, 4)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
    }

    // MARK: Parts

    private var dayHeaders: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: labelWidth, height: 1)
            ForEach(days, id: \.self) { day in
                let cal = AppClock.calendar
                let selected = cal.isDate(day, inSameDayAs: selectedDate)
                let today = cal.isDateInToday(day)
                VStack(spacing: 4) {
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                    Text(day.formatted(.dateTime.day()))
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.onBrand : (today ? Color.brand : .primary))
                        .frame(width: 30, height: 30)
                        .background { if selected { Circle().fill(Color.brand) } }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { pick(day) }
            }
        }
    }

    private func hourLabels(range r: (start: Int, end: Int), scale: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(stride(from: r.start, through: r.end, by: 180)), id: \.self) { minute in
                Text(hourText(minute))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .offset(y: CGFloat(minute - r.start) * scale - 6)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func column(_ day: Date, range r: (start: Int, end: Int), scale: CGFloat, now: Date) -> some View {
        let key = DayKey.key(for: day)
        let dayItems = items.filter { $0.dayKey == key }
        let selected = AppClock.calendar.isDate(day, inSameDayAs: selectedDate)
        let width: CGFloat = 26

        return ZStack(alignment: .top) {
            Capsule()
                .fill(selected ? Color.brand.opacity(0.09) : Color.primary.opacity(0.045))
                .frame(width: width)

            ForEach(dayItems) { item in
                let top = CGFloat(max(item.start, r.start) - r.start) * scale
                let height = max(CGFloat(min(item.end, r.end) - max(item.start, r.start)) * scale, 6)
                RoundedRectangle(cornerRadius: min(width / 2, height / 2), style: .continuous)
                    .fill(item.color.color.opacity(item.isDone ? 0.45 : 1))
                    .frame(width: width - 4, height: height)
                    .overlay {
                        if height >= 22 {
                            Image(systemName: item.icon)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .offset(y: top)
            }

            if AppClock.calendar.isDate(day, inSameDayAs: now) {
                let minute = TimeFormat.minuteOfDay(now)
                if minute >= r.start, minute <= r.end {
                    Capsule()
                        .fill(Color.brand)
                        .frame(width: width + 8, height: 2.5)
                        .offset(y: CGFloat(minute - r.start) * scale - 1)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { pick(day) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide).day())), \(dayItems.count) tasks")
        .accessibilityAddTraits(.isButton)
    }

    private func pick(_ day: Date) {
        selectedDate = day
        onPick()
    }

    private func hourText(_ minute: Int) -> String {
        let base = Calendar.current.startOfDay(for: .now).addingTimeInterval(TimeInterval(minute % 1440 * 60))
        return base.formatted(.dateTime.hour(.defaultDigits(amPM: .narrow)))
    }
}
