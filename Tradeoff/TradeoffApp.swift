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
    }
}

/// Receives notification taps and actions. iOS calls this even when the app was not running.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static let container: ModelContainer = {
        do {
            return try ModelContainer(for: TaskItem.self, Routine.self, DayRecord.self, HistoryEvent.self)
        } catch {
            fatalError("Could not open the local database: \(error)")
        }
    }()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        MainActor.assumeIsolated { NotificationScheduler.registerCategories() }
        return true
    }

    /// App is open: show reminders as banners. Nudges are already on screen as the "do it now" card.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == "CHECK_IN" { return [] }
        return [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        guard let id = (content.userInfo["taskID"] as? String).flatMap(UUID.init) else { return }
        let isCheckIn = content.categoryIdentifier == "CHECK_IN"
        let action = response.actionIdentifier

        await MainActor.run {
            let context = AppDelegate.container.mainContext
            let descriptor = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })
            let item = try? context.fetch(descriptor).first
            switch action {
            case NotificationScheduler.doingItAction:
                // "Start now", straight from the notification. The app doesn't even need to open.
                if let item { CheckInService.start(item, in: context) }
            case NotificationScheduler.snoozeAction:
                if let item {
                    CheckInService.snooze(item)
                    NotificationScheduler.reschedule(in: context)
                }
            case NotificationScheduler.somethingElseAction:
                AppState.shared.checkInSkipsQuestion = true
                AppState.shared.checkInTaskID = id
            default:
                // Tapping the nudge opens the app straight into "Did you start?".
                if isCheckIn {
                    AppState.shared.checkInSkipsQuestion = false
                    AppState.shared.checkInTaskID = id
                }
            }
        }
    }
}
