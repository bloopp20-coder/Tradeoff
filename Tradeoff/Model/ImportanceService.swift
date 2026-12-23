import Foundation
import SwiftData
import SwapEngine

/// Decides each task's reminder level: your choice first, then what you taught it, then the automatic rules.
@MainActor
enum ImportanceService {
    struct Decision: Equatable {
        var level: ImportanceLevel
        /// Completes "Critical, because …".
        var reason: String
        /// True when nothing you chose or taught decided it.
        var isAutomatic: Bool
    }

    static func rules(in context: ModelContext) -> [ReminderRule] {
        (try? context.fetch(FetchDescriptor<ReminderRule>())) ?? []
    }

    static func normalized(_ title: String) -> String {
        title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func decide(title: String, categoryID: String, isFixed: Bool, dueDate: Date?, postponed: Int,
                       override: ImportanceLevel?, routineBlockID: UUID?, rules: [ReminderRule],
                       hasPlace: Bool = false, hasPeople: Bool = false, now: Date = .now) -> Decision {
        if let override {
            return Decision(level: override, reason: "you chose “\(override.promise.lowercased())”", isAutomatic: false)
        }
        let titleKey = normalized(title)
        if let id = routineBlockID?.uuidString, let rule = rules.first(where: { $0.scope == "slot" && $0.key == id }) {
            return Decision(level: rule.level, reason: "you asked: \(rule.level.promise.lowercased())", isAutomatic: false)
        }
        if let rule = rules.first(where: { $0.scope == "title" && $0.key == titleKey }) {
            return Decision(level: rule.level, reason: "you asked: \(rule.level.promise.lowercased()) for “\(rule.label)”",
                            isAutomatic: false)
        }

        let hours = dueDate.map { $0.timeIntervalSince(now) / 3600 }
        let auto = ImportanceRules.evaluate(ImportanceSignals(title: title, categoryID: categoryID, isFixed: isFixed,
                                                              hasOtherPeople: hasPeople, hoursUntilDue: hours, timesPostponed: postponed,
                                                              hasLocation: hasPlace))
        // A wake-up or an exam isn't silenced by a rule about its whole category.
        if auto.level >= .critical {
            return Decision(level: auto.level, reason: auto.reason, isAutomatic: true)
        }
        if let rule = rules.first(where: { $0.scope == "category" && $0.key == categoryID }) {
            return Decision(level: rule.level, reason: "you asked: \(rule.level.promise.lowercased()) for \(rule.label)",
                            isAutomatic: false)
        }
        // Nothing in the rules marks it either way: the on-device model's earlier answer, if any.
        if auto.level == .normal, !auto.isSignalled, let guess = ImportanceTieBreaker.level(for: titleKey) {
            return Decision(level: guess, reason: guess == .important ? "it sounds like something that matters"
                                                                      : "it sounds low-stakes", isAutomatic: true)
        }
        return Decision(level: auto.level, reason: auto.reason, isAutomatic: true)
    }

    static func decide(for item: TaskItem, rules: [ReminderRule], now: Date = .now) -> Decision {
        decide(title: item.title, categoryID: item.categoryID, isFixed: item.isHard, dueDate: item.dueDate,
               postponed: item.postponeCount, override: item.importanceOverride, routineBlockID: item.routineBlockID,
               rules: rules, hasPlace: item.placeLatitude != nil, hasPeople: item.hasAttendees, now: now)
    }

    /// Writes each task's level and reason, only where they changed (so saving doesn't loop).
    static func refresh(_ items: [TaskItem], in context: ModelContext, now: Date = .now) {
        let rules = rules(in: context)
        var changed = false
        for item in items {
            let d = decide(for: item, rules: rules, now: now)
            if d.isAutomatic, d.level == .normal, item.calendarEventID == nil {
                ImportanceTieBreaker.enqueue(normalized(item.title))
            }
            if item.levelRaw != d.level.rawValue { item.levelRaw = d.level.rawValue; changed = true }
            if item.levelReason != d.reason { item.levelReason = d.reason; changed = true }
            if item.priority != d.level.enginePriority { item.priority = d.level.enginePriority; changed = true }
        }
        // The next pass finds nothing to change, so this save can't start a loop.
        if changed { try? context.save() }
    }

    /// "Stop reminding me about this." Returns what was learned, to show or say.
    @discardableResult
    static func stopReminding(_ item: TaskItem, in context: ModelContext) -> String {
        let all = rules(in: context)
        let scope = item.routineBlockID == nil ? "title" : "slot"
        let key = item.routineBlockID?.uuidString ?? normalized(item.title)
        item.importanceOverride = nil
        if !all.contains(where: { $0.scope == scope && $0.key == key }) {
            context.insert(ReminderRule(scope: scope, key: key, categoryID: item.categoryID, level: .quiet,
                                        label: item.title))
        }
        item.log("You asked not to be reminded about it.")

        // Two silenced tasks in the same category: quiet the category.
        let category = item.categoryID
        let silenced = Set(all.filter { $0.scope != "category" && $0.categoryID == category && $0.level == .quiet }
            .map(\.key)).union([key])
        let name = CategoryLibrary.app.categories.first { $0.id == category }?.name ?? category.capitalized
        if silenced.count >= 2, category != "other",
           !all.contains(where: { $0.scope == "category" && $0.key == category }) {
            context.insert(ReminderRule(scope: "category", key: category, categoryID: category, level: .quiet,
                                        label: name))
            try? context.save()
            return "Got it. That's two \(name) tasks, so \(name) won't remind you from now on. Exams still will."
        }
        try? context.save()
        return "Got it. No more reminders for \(item.title)."
    }
}
