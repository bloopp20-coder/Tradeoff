// The widget never runs these: iOS performs the shared intents inside the app, which has the real
// `TaskActions`. This stand-in only lets Shared/TaskIntents.swift compile in the widget.
enum TaskActions {
    static func start(taskID: String) async -> String { "" }
    static func snooze(taskID: String) async -> String { "" }
    static func complete(taskID: String) async -> String { "" }
    static func startCurrent() async -> String { "" }
    static func snoozeCurrent() async -> String { "" }
}
