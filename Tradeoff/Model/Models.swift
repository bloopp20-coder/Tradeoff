import Foundation
import SwiftData
import SwapEngine

/// One checklist step inside a task.
struct Subtask: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var isDone = false
}

/// Somewhere you have to get to: a name, the full street address and its coordinates.
struct Place: Codable, Hashable {
    var name: String
    var address: String
    var latitude: Double
    var longitude: Double

    /// For learning drive times per place: about 100 m precision, so the same place matches.
    var key: String { String(format: "%.3f,%.3f", latitude, longitude) }
    /// What the calendar shows (and Google and Waze read).
    var calendarText: String { address.isEmpty || address == name ? name : "\(name), \(address)" }
}

/// The editable fields of a task. Used by the editor, and stored as-is inside routines.
struct TaskDraft: Codable, Hashable, Identifiable {
    var id = UUID()
    var title = ""
    var icon = "circle.fill"
    var colorName = TaskColor.coral.rawValue
    var start: Minute = 9 * 60
    var duration: Minute = 30
    var categoryID = "other"
    var isHard = false
    var priority = 5
    var notes = ""
    var subtasks: [Subtask] = []
    /// Minutes before start for each alert (0 = at start).
    var alerts: [Int] = [5, 0]
    var dueDate: Date?
    /// Let the app raise priority when a task keeps slipping or its due date gets close.
    var autoPriority = true
    /// Your choice of reminder level. Nil = Tradeoff decides (see `ImportanceService`).
    var importanceOverride: ImportanceLevel?
    /// Where it is. Gives a leave-by alert and a Start drive button.
    var place: Place?

    var end: Minute { start + duration }
    var color: TaskColor { TaskColor(rawValue: colorName) ?? .coral }

    init(id: UUID = UUID(), title: String = "", icon: String = "circle.fill",
         colorName: String = TaskColor.coral.rawValue, start: Minute = 9 * 60, duration: Minute = 30,
         categoryID: String = "other", isHard: Bool = false, priority: Int = 5, notes: String = "",
         subtasks: [Subtask] = [], alerts: [Int] = [5, 0], dueDate: Date? = nil, autoPriority: Bool = true,
         importanceOverride: ImportanceLevel? = nil, place: Place? = nil) {
        self.place = place
        self.id = id; self.title = title; self.icon = icon; self.colorName = colorName
        self.start = start; self.duration = duration; self.categoryID = categoryID; self.isHard = isHard
        self.priority = priority; self.notes = notes; self.subtasks = subtasks; self.alerts = alerts
        self.dueDate = dueDate; self.autoPriority = autoPriority; self.importanceOverride = importanceOverride
    }

    // Routines saved by older versions lack the newer fields: fill in defaults instead of failing.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "circle.fill"
        colorName = try c.decodeIfPresent(String.self, forKey: .colorName) ?? TaskColor.coral.rawValue
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? 9 * 60
        duration = try c.decodeIfPresent(Int.self, forKey: .duration) ?? 30
        categoryID = try c.decodeIfPresent(String.self, forKey: .categoryID) ?? "other"
        isHard = try c.decodeIfPresent(Bool.self, forKey: .isHard) ?? false
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 5
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        subtasks = try c.decodeIfPresent([Subtask].self, forKey: .subtasks) ?? []
        alerts = try c.decodeIfPresent([Int].self, forKey: .alerts) ?? [5, 0]
        dueDate = try c.decodeIfPresent(Date.self, forKey: .dueDate)
        autoPriority = try c.decodeIfPresent(Bool.self, forKey: .autoPriority) ?? true
        importanceOverride = try c.decodeIfPresent(ImportanceLevel.self, forKey: .importanceOverride)
        place = try c.decodeIfPresent(Place.self, forKey: .place)
    }
}

/// One block on one day.
@Model
final class TaskItem {
    var id: UUID = UUID()
    /// "yyyy-MM-dd" in the phone's calendar.
    var dayKey: String = ""
    var title: String = ""
    var icon: String = "circle.fill"
    var colorName: String = TaskColor.coral.rawValue
    var start: Int = 540
    var duration: Int = 30
    var categoryID: String = "other"
    var isHard: Bool = false
    var priority: Int = 5
    var statusRaw: String = BlockStatus.planned.rawValue
    /// Set when the task came from a routine.
    var routineID: UUID?
    var routineBlockID: UUID?
    /// True once the user edited a routine task on this day; routine changes then leave it alone.
    var isCustomized: Bool = false
    /// Minutes before start for each alert (0 = at start).
    var reminderOffsets: [Int] = [5, 0]
    var createdAt: Date = Date()
    var notes: String = ""
    var subtasksData: Data = Data()
    var dueDate: Date?
    var autoPriority: Bool = true
    /// How many times this task was missed, skipped or moved by a check-in or replan.
    var postponeCount: Int = 0
    /// Lines the app wrote about what it changed and why, newest last.
    var activityLog: [String] = []
    /// Set for tasks shown from the iPhone's Calendar.
    var calendarEventID: String?
    /// The zone `dayKey` and `start` are clock times in.
    var timeZoneID: String = WallClock.defaultZoneID
    /// Your choice of reminder level (an `ImportanceLevel` raw value). Nil = Tradeoff decides.
    var importanceOverrideRaw: String?
    /// The level in effect and why, refreshed by `ImportanceService` before reminders are scheduled.
    var levelRaw: String = ImportanceLevel.normal.rawValue
    var levelReason: String = ""
    /// A calendar event with other people in it. Questions during it are held until it ends.
    var hasAttendees: Bool = false
    /// When this task was last saved, for "the newer edit wins" against the calendar.
    var modifiedAt: Date = Date()
    /// Where it is (see `place`).
    var placeName: String?
    var placeAddress: String?
    var placeLatitude: Double?
    var placeLongitude: Double?
    /// MapKit's drive estimate in minutes, before what Tradeoff learned about the place, and when it was made.
    var driveEstimate: Int?
    var driveEstimatedAt: Date?
    /// Set when you tap Start drive, to learn how long the drive really took.
    var driveStartedAt: Date?
    /// The message it came from: which app (a `MessageApp`), who sent it, and the message's id.
    var sourceApp: String?
    var sourceSender: String?
    var sourceMessageID: String?
    var sourceContactID: UUID?

    init(dayKey: String, draft: TaskDraft, routineID: UUID? = nil) {
        self.dayKey = dayKey
        self.routineID = routineID
        self.timeZoneID = AppClock.zoneID
        self.routineBlockID = routineID == nil ? nil : draft.id
        apply(draft)
    }

    var end: Int { start + duration }
    var color: TaskColor { TaskColor(rawValue: colorName) ?? .coral }

    /// The real moment the task starts. Calendar math, so it stays right on daylight-saving days.
    var startDate: Date? { WallClock.date(dayKey: dayKey, minute: start, zoneID: timeZoneID) }
    var endDate: Date? { startDate?.addingTimeInterval(TimeInterval(duration * 60)) }

    var level: ImportanceLevel { ImportanceLevel(rawValue: levelRaw) ?? .normal }

    var place: Place? {
        get {
            guard let placeName, let placeLatitude, let placeLongitude else { return nil }
            return Place(name: placeName, address: placeAddress ?? "", latitude: placeLatitude, longitude: placeLongitude)
        }
        set {
            if newValue?.key != place?.key { driveEstimate = nil; driveEstimatedAt = nil }
            placeName = newValue?.name
            placeAddress = newValue?.address
            placeLatitude = newValue?.latitude
            placeLongitude = newValue?.longitude
        }
    }
    var importanceOverride: ImportanceLevel? {
        get { importanceOverrideRaw.flatMap(ImportanceLevel.init(rawValue:)) }
        set { importanceOverrideRaw = newValue?.rawValue }
    }

    var status: BlockStatus {
        get { BlockStatus(rawValue: statusRaw) ?? .planned }
        set { statusRaw = newValue.rawValue }
    }

    var isDone: Bool { status == .completed }

    var subtasks: [Subtask] {
        get { subtasksData.count <= 2 ? [] : (try? JSONDecoder().decode([Subtask].self, from: subtasksData)) ?? [] }   // "[]"
        set { subtasksData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var draft: TaskDraft {
        TaskDraft(id: routineBlockID ?? id, title: title, icon: icon, colorName: colorName, start: start,
                  duration: duration, categoryID: categoryID, isHard: isHard, priority: priority, notes: notes,
                  subtasks: subtasks, alerts: reminderOffsets, dueDate: dueDate, autoPriority: autoPriority,
                  importanceOverride: importanceOverride, place: place)
    }

    func apply(_ draft: TaskDraft) {
        title = draft.title
        icon = draft.icon
        colorName = draft.colorName
        start = draft.start
        duration = draft.duration
        categoryID = draft.categoryID
        isHard = draft.isHard
        priority = draft.priority
        notes = draft.notes
        subtasks = draft.subtasks
        reminderOffsets = draft.alerts
        dueDate = draft.dueDate
        autoPriority = draft.autoPriority
        importanceOverride = draft.importanceOverride
        place = draft.place
    }

    /// Priority the swap engine uses: what you set, raised when the task keeps slipping
    /// or its due date is close (if auto priority is on).
    var effectivePriority: Int {
        AutoPriority.effective(base: level.enginePriority, auto: true, postponed: postponeCount, due: dueDate)
    }

    /// Writes a dated line into the task's activity log.
    func log(_ text: String, at date: Date = .now) {
        let stamp = date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        activityLog.append("\(stamp): \(text)")
        if activityLog.count > 30 { activityLog.removeFirst(activityLog.count - 30) }
    }

    /// The engine's view of this task.
    var block: Block {
        Block(id: id.uuidString, title: title, categoryID: categoryID, start: start, duration: duration,
              isHard: isHard, priority: effectivePriority, status: status)
    }
}

/// A reusable day layout for the fixed-schedule mode.
@Model
final class Routine {
    var id: UUID = UUID()
    var name: String = ""
    /// 1 = Sunday … 7 = Saturday.
    var weekdays: [Int] = []
    var isActive: Bool = true
    var blocksData: Data = Data()
    var createdAt: Date = Date()

    init(name: String, weekdays: [Int], blocks: [TaskDraft] = []) {
        self.name = name
        self.weekdays = weekdays
        self.blocks = blocks
    }

    var blocks: [TaskDraft] {
        get { (try? JSONDecoder().decode([TaskDraft].self, from: blocksData)) ?? [] }
        set { blocksData = (try? JSONEncoder().encode(newValue.sorted { $0.start < $1.start })) ?? Data() }
    }
}

/// A reminder level you taught Tradeoff ("stop reminding me about this").
/// `scope` is "slot" (one routine task), "title" (tasks with this name) or "category".
@Model
final class ReminderRule {
    var id: UUID = UUID()
    var scope: String = "title"
    var key: String = ""
    var categoryID: String = "other"
    var levelRaw: String = ImportanceLevel.quiet.rawValue
    /// What it's about, for Settings ("Gym", "Exercise").
    var label: String = ""
    var createdAt: Date = Date()

    init(scope: String, key: String, categoryID: String, level: ImportanceLevel, label: String) {
        self.scope = scope
        self.key = key
        self.categoryID = categoryID
        self.levelRaw = level.rawValue
        self.label = label
    }

    var level: ImportanceLevel { ImportanceLevel(rawValue: levelRaw) ?? .quiet }
}

/// Marks a day whose routine tasks were already created, so they are created only once.
@Model
final class DayRecord {
    var dayKey: String = ""

    init(dayKey: String) {
        self.dayKey = dayKey
    }
}

/// How the app raises priority on its own.
enum AutoPriority {
    static func boost(postponed: Int, due: Date?, now: Date = .now) -> Int {
        var boost = min(postponed, 3)
        if let due {
            let hours = due.timeIntervalSince(now) / 3600
            if hours <= 24 { boost += 3 } else if hours <= 72 { boost += 2 } else if hours <= 168 { boost += 1 }
        }
        return boost
    }

    static func effective(base: Int, auto: Bool, postponed: Int, due: Date?, now: Date = .now) -> Int {
        guard auto else { return base }
        return min(10, base + boost(postponed: postponed, due: due, now: now))
    }

    /// Why the priority went up, for the editor. Nil when nothing was added.
    static func reason(postponed: Int, due: Date?, now: Date = .now) -> String? {
        var parts: [String] = []
        if postponed > 0 { parts.append(postponed == 1 ? "slipped once" : "slipped \(postponed) times") }
        if let due {
            let hours = due.timeIntervalSince(now) / 3600
            if hours <= 24 { parts.append(hours < 0 ? "overdue" : "due within a day") }
            else if hours <= 72 { parts.append("due in 3 days") }
            else if hours <= 168 { parts.append("due this week") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

extension TaskDraft {
    /// A new task with the alert setting from Settings.
    static func fresh(start: Minute) -> TaskDraft {
        let before = UserDefaults.standard.object(forKey: "remindBefore") as? Int ?? 5
        return TaskDraft(start: start, alerts: before > 0 ? [before, 0] : [0])
    }
}
