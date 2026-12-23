import ServiceManagement
import SwiftUI

/// Tradeoff on the Mac: a menu bar icon, and a card in the corner of the screen when someone emails you a time.
/// It has no plans of its own. It reads the Tradeoff calendar this Mac syncs with Google, and writes your answer there.
@main
struct TradeoffMacApp: App {
    @State private var store = InviteStore.shared

    init() { InviteStore.shared.start() }

    var body: some Scene {
        MenuBarExtra("Tradeoff", systemImage: store.invites.isEmpty ? "calendar" : "calendar.badge.exclamationmark") {
            Text(store.status)
            if !store.invites.isEmpty { Button("Show invitations") { store.showAll() } }
            Button("Check now") { store.check(); store.askScript() }
            Divider()
            Toggle("Open when I log in", isOn: Binding(
                get: { SMAppService.mainApp.status == .enabled },
                set: { on in try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }))
            Button("Quit Tradeoff") { NSApp.terminate(nil) }
        }
    }
}
