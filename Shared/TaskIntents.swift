import AppIntents

// Buttons on the Lock Screen, Dynamic Island, widget and Control Center, and the Siri / Shortcuts /
// Action button commands. They're LiveActivityIntents so iOS always runs them inside the app, where
// the tasks are stored, without opening it, even when the button is in the widget.
// `TaskActions` does the work: the real one is in the app; the widget has an empty stand-in.

struct StartTaskIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark a task as started"
    static let isDiscoverable = false

    @Parameter(title: "Task") var taskID: String

    init() {}
    init(taskID: String) { self.taskID = taskID }

    func perform() async throws -> some IntentResult {
        _ = await TaskActions.start(taskID: taskID)
        return .result()
    }
}

struct SnoozeTaskIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Ask again in 10 minutes"
    static let isDiscoverable = false

    @Parameter(title: "Task") var taskID: String

    init() {}
    init(taskID: String) { self.taskID = taskID }

    func perform() async throws -> some IntentResult {
        _ = await TaskActions.snooze(taskID: taskID)
        return .result()
    }
}

struct CompleteTaskIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark a task as done"
    static let isDiscoverable = false

    @Parameter(title: "Task") var taskID: String

    init() {}
    init(taskID: String) { self.taskID = taskID }

    func perform() async throws -> some IntentResult {
        _ = await TaskActions.complete(taskID: taskID)
        return .result()
    }
}

struct StartCurrentTaskIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "I started my task"
    static let description = IntentDescription("Marks the task that's on now as started.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await TaskActions.startCurrent()
        return .result(dialog: "\(message)")
    }
}

struct SnoozeCurrentTaskIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Not yet"
    static let description = IntentDescription("Asks about the task that's on now again in 10 minutes.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await TaskActions.snoozeCurrent()
        return .result(dialog: "\(message)")
    }
}
