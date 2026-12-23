import Foundation
import SwiftData

/// Everything that has to follow a change (calendar sync, drive times, reminders, the overload check), done once
/// however many things ask for it: a save, a change in the calendar, coming back to the app.
@MainActor
enum Upkeep {
    /// Set by the main screen: nothing else is showing, so an overloaded day may be asked about.
    static var canAsk: () -> Bool = { false }
    private static var waiting: Task<Void, Never>?
    private static var isSyncing = false
    private static var hasRun = false
    private static var context: ModelContext { AppDelegate.container.mainContext }

    /// Call once. Follows every save.
    static func start() {
        NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) { _ in
            // The main context saves on the main thread. What a sync saves is handled right after it, in the same round.
            MainActor.assumeIsolated { if !isSyncing { soon() } }
        }
    }

    /// Changes can come in bursts (dragging, typing, several from the calendar): waits until things settle.
    static func soon(_ delay: Duration = .seconds(1)) {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            run()
        }
    }

    /// The first set of reminders after opening, unless returning to the app already made it.
    static func runIfNeeded() {
        if !hasRun { run() }
    }

    static func run() {
        waiting?.cancel()
        waiting = nil
        hasRun = true
        isSyncing = true
        HubSync.sync(in: context)
        isSyncing = false
        TravelService.refresh(in: context)   // drive times for tasks with a place
        // Saves here do ask for another round: a level that changed belongs in the calendar too.
        NotificationScheduler.reschedule(in: context)
        ReplyService.warnAboutReplies(in: context)
        OverloadService.check(in: context, canAsk: canAsk())
    }

    /// Leaving the app: a change that was still waiting is handled now, because iOS may stop the app any moment.
    static func leaving() {
        if waiting != nil { run() } else { NotificationScheduler.reschedule(in: context) }
    }
}
