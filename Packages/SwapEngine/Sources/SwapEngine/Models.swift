/// Minutes since local midnight. 16:30 is `16 * 60 + 30`.
/// Using plain integers keeps the engine deterministic and free of time-zone logic;
/// the app converts to and from `Date` at the edges.
public typealias Minute = Int

public enum BlockStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case planned, started, completed, missed, swapped
}

public struct Category: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// Words and phrases that mean this category when spoken ("video games", "PlayStation").
    public var aliases: [String]
    /// Flexible/leisure categories are the only ones the engine may pull forward.
    public var isFlexible: Bool

    public init(id: String, name: String, aliases: [String], isFlexible: Bool) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.isFlexible = isFlexible
    }
}

public struct Block: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var title: String
    public var categoryID: String
    public var start: Minute
    public var duration: Minute
    /// Hard blocks (class, formation, appointments) are never moved.
    public var isHard: Bool
    /// Higher number = more important. Higher-priority blocks keep their place when others get pushed.
    public var priority: Int
    public var status: BlockStatus

    public init(
        id: String,
        title: String,
        categoryID: String,
        start: Minute,
        duration: Minute,
        isHard: Bool = false,
        priority: Int = 5,
        status: BlockStatus = .planned
    ) {
        self.id = id
        self.title = title
        self.categoryID = categoryID
        self.start = start
        self.duration = duration
        self.isHard = isHard
        self.priority = priority
        self.status = status
    }

    public var end: Minute { start + duration }

    public func overlaps(_ other: Block) -> Bool {
        start < other.end && other.start < end
    }
}

public struct Day: Sendable, Hashable, Codable {
    /// Always sorted by start time, then id, so every result is deterministic.
    public private(set) var blocks: [Block]
    /// Nothing is scheduled past this minute.
    public var endOfDay: Minute
    /// Blocks the user chose to move to tomorrow after an overflow.
    public var tomorrow: [Block]

    public init(blocks: [Block], endOfDay: Minute = 23 * 60, tomorrow: [Block] = []) {
        self.blocks = Day.sorted(blocks)
        self.endOfDay = endOfDay
        self.tomorrow = tomorrow
    }

    public func block(id: String) -> Block? {
        blocks.first { $0.id == id }
    }

    /// Replaces the block with the same id (or adds it) and keeps the list sorted.
    public mutating func upsert(_ block: Block) {
        blocks.removeAll { $0.id == block.id }
        blocks = Day.sorted(blocks + [block])
    }

    public mutating func remove(id: String) {
        blocks.removeAll { $0.id == id }
    }

    static func sorted(_ blocks: [Block]) -> [Block] {
        blocks.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }
}
