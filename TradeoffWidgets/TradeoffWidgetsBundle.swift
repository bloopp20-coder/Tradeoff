import SwiftUI
import WidgetKit

@main
struct TradeoffWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        TaskLiveActivity()
        if #available(iOS 18.0, *) {
            StartTaskControl()
        }
    }
}

/// Control Center / Lock Screen / Action button: one press marks the task that's on now as started.
@available(iOS 18.0, *)
struct StartTaskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "StartTaskControl") {
            ControlWidgetButton(action: StartCurrentTaskIntent()) {
                Label("I started", systemImage: "play.fill")
            }
        }
        .displayName("I started my task")
        .description("Marks the task that's on now as started.")
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    static let brand = Color(light: 0x4C56C9, dark: 0x9AA1F2)

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}
