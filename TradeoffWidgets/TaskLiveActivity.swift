import SwiftUI
import WidgetKit
import ActivityKit

/// Lock Screen and Dynamic Island view of the block that's on now, with a live countdown.
struct TaskLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TaskActivityAttributes.self) { context in
            LockScreenActivityView(state: context.state, taskID: context.attributes.taskID)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.25))
        } dynamicIsland: { context in
            let state = context.state
            let taskID = context.attributes.taskID
            let tint = Color(hex: state.colorHex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: state.icon)
                        .font(.title3)
                        .foregroundStyle(tint)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(state.title).font(.headline).lineLimit(1)
                        Text(state.statusLine)
                            .font(.caption)
                            .foregroundStyle(state.started ? .secondary : tint)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: state.start...state.end, countsDown: true)
                        .font(.headline.monospacedDigit())
                        .frame(width: 64)
                        .multilineTextAlignment(.trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(timerInterval: state.start...state.end, countsDown: false) { EmptyView() }
                            currentValueLabel: { EmptyView() }
                            .tint(tint)
                        ActivityButtons(state: state, taskID: taskID)
                    }
                }
            } compactLeading: {
                Image(systemName: state.icon).foregroundStyle(tint)
            } compactTrailing: {
                Text(timerInterval: state.start...state.end, countsDown: true)
                    .monospacedDigit()
                    .frame(width: 44)
                    .multilineTextAlignment(.trailing)
            } minimal: {
                Image(systemName: state.icon).foregroundStyle(tint)
            }
        }
    }
}

private struct LockScreenActivityView: View {
    let state: TaskActivityAttributes.ContentState
    let taskID: String

    var body: some View {
        let tint = Color(hex: state.colorHex)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: state.icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(tint, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.headline).lineLimit(1)
                    Text(state.statusLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(timerInterval: state.start...state.end, countsDown: true)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .frame(width: 80)
                    .multilineTextAlignment(.trailing)
            }
            ProgressView(timerInterval: state.start...state.end, countsDown: false) { EmptyView() }
                currentValueLabel: { EmptyView() }
                .tint(tint)
            ActivityButtons(state: state, taskID: taskID)
        }
    }
}

/// Answer without opening the app. iOS runs the button's intent inside Tradeoff.
private struct ActivityButtons: View {
    let state: TaskActivityAttributes.ContentState
    let taskID: String

    var body: some View {
        let tint = Color(hex: state.colorHex)
        HStack(spacing: 8) {
            if state.started {
                Button(intent: CompleteTaskIntent(taskID: taskID)) {
                    Label("Done", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .tint(tint)
                if let next = state.nextTitle, let nextStart = state.nextStart {
                    Text("Next: \(next) at \(nextStart.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            } else {
                Button(intent: StartTaskIntent(taskID: taskID)) {
                    Label("Started", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(tint)
                Button(intent: SnoozeTaskIntent(taskID: taskID)) {
                    Label("10 more min", systemImage: "clock")
                        .frame(maxWidth: .infinity)
                }
                .tint(.gray)
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
}

extension TaskActivityAttributes.ContentState {
    var statusLine: String {
        let end = end.formatted(date: .omitted, time: .shortened)
        if started { return "In progress · until \(end)" }
        if let remindAt { return "Not started · asking again at \(remindAt.formatted(date: .omitted, time: .shortened))" }
        return "Not started yet · until \(end)"
    }
}
