import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

/// What the Lock Screen and Dynamic Island show while a Tradeoff alarm is snoozed.
/// (The ringing alarm itself is drawn by iOS.)
struct WakeAlarmLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<WakeAlarmData>.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "alarm.fill")
                    .font(.title2)
                    .foregroundStyle(context.attributes.tintColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.metadata?.title ?? "Alarm").font(.headline)
                    Text(status(context.state)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                countdown(context.state)
                    .font(.title2.monospacedDigit().weight(.semibold))
            }
            .padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.metadata?.title ?? "Alarm", systemImage: "alarm.fill")
                        .foregroundStyle(context.attributes.tintColor)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context.state).font(.title3.monospacedDigit())
                }
            } compactLeading: {
                Image(systemName: "alarm.fill").foregroundStyle(context.attributes.tintColor)
            } compactTrailing: {
                countdown(context.state).monospacedDigit().frame(maxWidth: 44)
            } minimal: {
                Image(systemName: "alarm.fill").foregroundStyle(context.attributes.tintColor)
            }
        }
    }

    private func status(_ state: AlarmPresentationState) -> String {
        switch state.mode {
        case .countdown: "Snoozing"
        case .paused: "Paused"
        case .alert: "Ringing"
        @unknown default: ""
        }
    }

    @ViewBuilder
    private func countdown(_ state: AlarmPresentationState) -> some View {
        if case .countdown(let c) = state.mode {
            Text(timerInterval: Date.now...max(Date.now, c.fireDate), countsDown: true)
        } else {
            Text("")
        }
    }
}
