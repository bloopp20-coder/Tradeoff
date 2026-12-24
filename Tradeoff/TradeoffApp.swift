import SwiftUI
import SwiftData
import UserNotifications

@main
struct TradeoffApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(.brand)
        }
        // Everything is stored on this iPhone only.
        .modelContainer(AppDelegate.container)
        .backgroundTask(.appRefresh(HubSync.refreshTaskID)) {
            await HubSync.backgroundSync()
        }
    }
}

/// Receives notification taps and actions. iOS calls this even when the app was not running.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static let container: ModelContainer = {
        Migration.backUpStoreOnce()
        do {
            let container = try ModelContainer(for: TaskItem.self, Routine.self, DayRecord.self, HistoryEvent.self,
                                               ReminderRule.self, SyncLink.self)
            Migration.run(in: container.mainContext)
            // Stamp every saved task, so calendar sync can tell which side changed last.
            NotificationCenter.default.addObserver(forName: ModelContext.willSave, object: container.mainContext,
                                                   queue: .main) { _ in
                MainActor.assumeIsolated {
                    let context = AppDelegate.container.mainContext
                    let now = Date.now
                    for case let task as TaskItem in context.insertedModelsArray + context.changedModelsArray {
                        task.modifiedAt = now
                    }
                }
            }
            return container
        } catch {
            fatalError("Could not open the local database: \(error)")
        }
    }()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        MainActor.assumeIsolated {
            NotificationScheduler.registerCategories()
            Upkeep.start()
            DriveTracker.shared.resume()
        }
        return true
    }

    /// App is open: show reminders as banners. Nudges are already on screen as the "do it now" card.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler:
                                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.categoryIdentifier == "CHECK_IN" ? [] : [.banner, .list, .sound])
    }

    /// Uses the completion-handler form on purpose: with the `async` form, iOS finishes the callback on a
    /// background thread and UIKit aborts the app (it must be the main thread). Here the work runs on the
    /// main actor and the handler is called there, after it's done.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let content = response.notification.request.content
        let category = content.categoryIdentifier
        let reviewDay = content.userInfo[EveningReview.dayKeyInfo] as? String
        let taskID = (content.userInfo["taskID"] as? String).flatMap(UUID.init)
        let action = response.actionIdentifier
        let eventKey = content.userInfo[NotificationScheduler.eventKeyInfo] as? String
        let replyID = (content.userInfo[NotificationScheduler.replyInfo] as? String).flatMap(UUID.init)
        Task { @MainActor in
            if let replyID {
                if action == UNNotificationDefaultActionIdentifier { ReplyService.openWhatsApp(replyID) }
                completionHandler()
                return
            }
            if let eventKey {
                AppDelegate.handleInvite(eventKey, action: action)
                completionHandler()
                return
            }
            AppDelegate.handle(category: category, action: action, taskID: taskID, reviewDay: reviewDay)
            completionHandler()
        }
    }

    /// Accept or Decline from the notification itself. A plain tap opens the app, which shows the invite.
    @MainActor
    private static func handleInvite(_ eventKey: String, action: String) {
        guard let review = HubSync.invites.first(where: { $0.eventKey == eventKey }) else { return }
        let context = AppDelegate.container.mainContext
        switch action {
        case NotificationScheduler.acceptAction: HubSync.resolve(review, .yes, in: context)
        case NotificationScheduler.declineAction: HubSync.resolve(review, .no, in: context)
        case ClashNotice.sendAction:
            guard let offer = ClashNotice.take(for: eventKey) else { return }
            if !HubSync.offer(offer.kept, for: review, in: context) {
                // One was taken since the notification arrived: nothing was sent, so ask again with fresh times.
                NotificationScheduler.invite(review, offer: HubSync.clashOffer(for: review, in: context))
            }
        case _ where action.hasPrefix(NotificationScheduler.pickPrefix):
            guard let stamp = Double(action.dropFirst(NotificationScheduler.pickPrefix.count)) else { return }
            HubSync.pick(Date(timeIntervalSince1970: stamp), for: review, in: context)
        default: AppState.shared.laterInvites.remove(review.id); return
        }
        NotificationScheduler.reschedule(in: context)
    }

    @MainActor
    private static func handle(category: String, action: String, taskID: UUID?, reviewDay: String?) {
        if category == EveningReview.category {
            AppState.shared.reviewDayKey = reviewDay
            return
        }
        if category == NotificationScheduler.arrivedCategory {
            if action == NotificationScheduler.arrivedAction { DriveTracker.shared.confirmArrival() }
            if action == NotificationScheduler.stillDrivingAction { DriveTracker.shared.askAgain() }
            NotificationScheduler.reschedule(in: AppDelegate.container.mainContext)
            return
        }
        guard let id = taskID else { return }
        let context = AppDelegate.container.mainContext
        let item = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })).first
        switch action {
        case NotificationScheduler.doingItAction:
            // "Start now", straight from the notification. The app doesn't even need to open.
            if let item { CheckInService.start(item, in: context) }
        case NotificationScheduler.snoozeAction:
            if let item {
                CheckInService.snooze(item)
                NotificationScheduler.reschedule(in: context)
            }
        case NotificationScheduler.stopRemindingAction:
            if let item {
                let message = ImportanceService.stopReminding(item, in: context)
                NotificationScheduler.clearDelivered(for: item.id)
                NotificationScheduler.reschedule(in: context)
                NotificationScheduler.confirm(message)
            }
        case NotificationScheduler.startDriveAction:
            if let item {
                TravelService.startDrive(to: item)
                try? context.save()
                NotificationScheduler.reschedule(in: context)
            }
        case NotificationScheduler.somethingElseAction:
            AppState.shared.checkInSkipsQuestion = true
            AppState.shared.checkInListensAtOnce = false
            AppState.shared.checkInTaskID = id
        default:
            // Tapping the nudge opens the app straight into "Did you start?".
            // The notification already asked out loud, so the app opens listening: one tap, no second one.
            if category == NotificationScheduler.checkInCategory {
                AppState.shared.checkInSkipsQuestion = false
                AppState.shared.checkInListensAtOnce = true
                AppState.shared.checkInTaskID = id
            }
        }
    }
}
