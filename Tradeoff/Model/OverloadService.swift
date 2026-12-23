import Foundation
import SwiftData
import SwapEngine

/// Notices when the rest of today needs more time than it has, and asks what should give.
/// It recommends but never moves anything until you answer. No answer: an "Overloaded" badge,
/// and one more ask at the next check-in or an hour later.
@MainActor
enum OverloadService {
    private static let preferenceKey = "overload.preference"
    private static let breakKey = "overload.breakMinutes"
    private static var endOfDay: Int { UserDefaults.standard.object(forKey: "endOfDay") as? Int ?? 23 * 60 }

    /// What we already asked about, so the same overload isn't asked about again and again.
    private static var askedSignature: String?
    private static var asksLeft = 0
    private static var nextAsk: Date?

    static func report(in context: ModelContext, now: Date = .now) -> (OverloadAdvisor.Report, [String: TaskItem])? {
        let todayKey = DayKey.key(for: now)
        let today = CheckInService.items(on: todayKey, in: context)
        let later = (1...3).map { offset -> [TaskItem] in
            guard let key = WallClock.key(todayKey, plusDays: offset, zoneID: AppClock.zoneID) else { return [] }
            return CheckInService.items(on: key, in: context)
        }
        let all = today + later.flatMap { $0 }
        let dueDays = Dictionary(uniqueKeysWithValues: today.compactMap { item -> (String, Int)? in
            guard let due = item.dueDate,
                  let days = AppClock.calendar.dateComponents([.day], from: AppClock.calendar.startOfDay(for: now),
                                                              to: due).day else { return nil }
            return (item.id.uuidString, max(0, days))
        })
        let input = OverloadAdvisor.Input(
            today: Day(blocks: today.map(busy), endOfDay: endOfDay),
            now: TimeFormat.minuteOfDay(now),
            breakMinutes: UserDefaults.standard.object(forKey: breakKey) as? Int ?? 10,
            // Places you drive to keep their time: their block includes the drive, so it can't be shortened or moved here.
            protectedIDs: Set(all.filter { $0.level >= .critical || $0.calendarEventID != nil || $0.placeLatitude != nil }
                .map(\.id.uuidString)),
            laterDays: later.map { Day(blocks: $0.map(busy), endOfDay: endOfDay) },
            timesMoved: Dictionary(uniqueKeysWithValues: today.map { ($0.id.uuidString, $0.postponeCount) }),
            dueInDays: dueDays,
            preference: UserDefaults.standard.dictionary(forKey: preferenceKey) as? [String: Int] ?? [:])
        guard let report = OverloadAdvisor.check(input) else { return nil }
        return (report, Dictionary(uniqueKeysWithValues: today.map { ($0.id.uuidString, $0) }))
    }

    /// The task as the day sees it: the drive there (plus the buffer) counts as busy too.
    private static func busy(_ item: TaskItem) -> Block {
        var block = item.block
        let before = LeaveBy.busyBefore(driveMinutes: TravelService.drive(for: item)?.minutes,
                                        bufferMinutes: TravelService.bufferMinutes)
        guard before > 0 else { return block }
        let start = max(0, block.start - before)
        block.duration += block.start - start
        block.start = start
        return block
    }

    /// Call after changes and from the app's 30-second loop. Opens the sheet when it's time to ask.
    static func check(in context: ModelContext, now: Date = .now, canAsk: Bool) {
        let state = AppState.shared
        let todayKey = DayKey.key(for: now)
        guard let (report, _) = report(in: context, now: now) else {
            if state.overloadedDays.contains(todayKey) { state.overloadedDays.remove(todayKey) }   // a change redraws the timeline
            askedSignature = nil
            return
        }
        if !state.overloadedDays.contains(todayKey) { state.overloadedDays.insert(todayKey) }
        let signature = report.options.map(\.blockID).sorted().joined() + "|\(report.excess / 15)"
        if signature != askedSignature {
            // Something new (a task added, a swap): ask afresh, up to twice.
            askedSignature = signature
            asksLeft = 2
            nextAsk = nil
        }
        guard canAsk, state.overload == nil, asksLeft > 0, nextAsk.map({ now >= $0 }) ?? true,
              !report.options.isEmpty else { return }
        asksLeft -= 1
        nextAsk = now.addingTimeInterval(3600)
        state.overload = report
    }

    /// "Not now": nothing moves, the badge stays, and it asks once more later.
    static func notNow() {
        AppState.shared.overload = nil
    }

    /// The next natural moment after a check-in closes: ask the one remaining time, even before the hour is up.
    static func checkInClosed(in context: ModelContext) {
        nextAsk = nil
        check(in: context, canAsk: true)
    }

    static func describe(_ option: OverloadAdvisor.Option, now: Date = .now) -> String {
        switch option.kind {
        case .move(let offset, let start):
            return "Move \(option.title) to \(CommandService.dayWord(offset, now: now)) at \(TimeFormat.time(start))"
        case .shorten(let minutes):
            return "Shorten \(option.title) to \(TimeFormat.duration(minutes))"
        case .drop:
            return "Drop \(option.title) for today"
        }
    }

    /// Words for speaking: "18:00" reads fine, "1h" does not.
    static func spoken(_ option: OverloadAdvisor.Option, now: Date = .now) -> String {
        switch option.kind {
        case .move(let offset, let start):
            return "move \(option.title) to \(CommandService.dayWord(offset, now: now)) at \(TimeFormat.time(start))"
        case .shorten(let minutes): return "shorten \(option.title) to \(minutes) minutes"
        case .drop: return "drop \(option.title) for today"
        }
    }

    static func apply(_ option: OverloadAdvisor.Option, in context: ModelContext, now: Date = .now) -> String {
        defer { AppState.shared.overload = nil }
        guard let id = UUID(uuidString: option.blockID),
              let item = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })).first
        else { return "That task is gone." }
        learn(option)
        let message = describe(option, now: now).replacingOccurrences(of: "Move ", with: "Moved ")
            .replacingOccurrences(of: "Shorten ", with: "Shortened ").replacingOccurrences(of: "Drop ", with: "Dropped ")
        switch option.kind {
        case .move(let offset, let start):
            guard let key = WallClock.key(DayKey.key(for: now), plusDays: offset, zoneID: AppClock.zoneID) else { break }
            if let date = DayKey.date(from: key) { RoutineApplier.ensureMaterialized(date, in: context) }
            item.dayKey = key
            item.start = start
            item.postponeCount += 1
            if item.routineID != nil { item.isCustomized = true }
            item.log("Moved to \(key) \(TimeFormat.time(start)): today didn't fit, and you chose this.")
        case .shorten(let minutes):
            item.duration = minutes
            if item.routineID != nil { item.isCustomized = true }
            item.log("Shortened to \(TimeFormat.duration(minutes)): today didn't fit, and you chose this.")
        case .drop:
            context.delete(item)
        }
        try? context.save()
        askedSignature = nil
        return message + "."
    }

    /// Options you keep picking rank higher next time.
    private static func learn(_ option: OverloadAdvisor.Option) {
        var counts = UserDefaults.standard.dictionary(forKey: preferenceKey) as? [String: Int] ?? [:]
        counts["\(option.categoryID)|\(option.kind.key)", default: 0] += 1
        UserDefaults.standard.set(counts, forKey: preferenceKey)
    }
}
