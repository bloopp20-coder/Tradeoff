// Compiled into both the app and the widget extension (the Shared folder belongs to both targets).
import Foundation
import ActivityKit

/// One block, as the widget sees it.
struct WidgetBlock: Codable, Hashable, Sendable {
    var id: String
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
        /// "Not yet" was pressed: when Tradeoff will ask again.
        var remindAt: Date?
    }

    var taskID: String
}

extension Array where Element == WidgetBlock {
    /// The block that's on at `date`. When tasks overlap, the one still waiting to be started wins
    /// (it's the one that needs an answer), then the one that started last. Same rule as the app's Now card.
    func current(at date: Date) -> WidgetBlock? {
        filter { $0.start <= date && date < $0.end && !$0.done }
            .min { ($0.started ? 1 : 0, -$0.start.timeIntervalSince1970) < ($1.started ? 1 : 0, -$1.start.timeIntervalSince1970) }
    }
}
