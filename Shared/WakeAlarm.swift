import AlarmKit

/// What a Tradeoff alarm carries, so the Lock Screen countdown (while snoozing) can show the task's name.
/// Shared by the app (which schedules alarms) and the widget extension (which draws the snooze countdown).
nonisolated struct WakeAlarmData: AlarmMetadata {
    var title: String
}
