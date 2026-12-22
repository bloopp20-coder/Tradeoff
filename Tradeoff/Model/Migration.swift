import Foundation
import SwiftData
import SwapEngine

/// One-time steps when a new version first opens the database.
@MainActor
enum Migration {
    private static let backupKey = "migration.backup.phase1"
    private static let importanceKey = "migration.importance.v1"

    /// Copies the database files aside before the first launch that changes them.
    /// Kept in Application Support/Backups; nothing is ever read from there automatically.
    static func backUpStoreOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: backupKey) else { return }
        let fm = FileManager.default
        // SwiftData keeps the store in the shared App Group (so the widget can follow along), else in the app's own folder.
        let candidates = [
            fm.containerURL(forSecurityApplicationGroupIdentifier: WidgetStore.groupID)?
                .appending(path: "Library/Application Support", directoryHint: .isDirectory),
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        ].compactMap { $0 }
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let folder = candidates.first(where: { fm.fileExists(atPath: $0.appending(path: "default.store").path(percentEncoded: false)) })
        else { defaults.set(true, forKey: backupKey); return }

        let stamp = Date.now.formatted(.iso8601.year().month().day())
        let target = support.appending(path: "Backups/before-phase1-\(stamp)", directoryHint: .isDirectory)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        for name in ["default.store", "default.store-wal", "default.store-shm"] {
            let source = folder.appending(path: name)
            guard fm.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            try? fm.copyItem(at: source, to: target.appending(path: name))
        }
        defaults.set(true, forKey: backupKey)
    }

    /// Priority "High" from the old editor becomes "Important", so nothing you marked loses its reminders.
    static func run(in context: ModelContext) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: importanceKey) else { return }
        for item in (try? context.fetch(FetchDescriptor<TaskItem>())) ?? [] where item.priority >= 8 {
            if item.importanceOverride == nil && item.calendarEventID == nil { item.importanceOverride = .important }
        }
        for routine in (try? context.fetch(FetchDescriptor<Routine>())) ?? [] {
            var blocks = routine.blocks
            var changed = false
            for i in blocks.indices where blocks[i].priority >= 8 && blocks[i].importanceOverride == nil {
                blocks[i].importanceOverride = .important
                changed = true
            }
            if changed { routine.blocks = blocks }
        }
        try? context.save()
        defaults.set(true, forKey: importanceKey)
    }
}
