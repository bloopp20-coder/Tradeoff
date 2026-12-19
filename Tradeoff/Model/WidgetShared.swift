// Keep in sync with TradeoffWidgets/WidgetShared.swift: the app and the widget extension
// are separate programs, so each compiles its own copy of these types.
import Foundation
import ActivityKit

/// One block, as the widget sees it.
struct WidgetBlock: Codable, Hashable, Sendable {
    var title: String
    var icon: String
    var colorHex: UInt32
    var start: Date
    var end: Date
    var started: Bool
    var done: Bool
}

enum WidgetStore {
    static let groupID = "group.com.tradeoff.planner"

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent("widget-blocks.json")
    }
}

/// The Live Activity for the block that's on now.
struct TaskActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var icon: String
        var colorHex: UInt32
        var start: Date
        var end: Date
        var started: Bool
        var nextTitle: String?
        var nextStart: Date?
    }

    var taskID: String
}
