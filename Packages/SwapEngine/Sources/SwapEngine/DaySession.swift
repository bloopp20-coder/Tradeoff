/// A day plus its swap history. Every committed outcome can be undone, newest first.
public struct DaySession: Sendable, Hashable {
    public private(set) var day: Day
    /// Every swap committed and not undone, oldest first ("marked started" is not a swap).
    public var log: [SwapEvent] { undoStack.compactMap(\.event) }
    private var undoStack: [Entry] = []

    private struct Entry: Sendable, Hashable {
        var dayBefore: Day
        var event: SwapEvent?
    }

    public init(day: Day) {
        self.day = day
    }

    public var canUndo: Bool { !undoStack.isEmpty }

    public mutating func commit(_ outcome: SwapOutcome) throws(SwapError) {
        guard outcome.before == day else { throw .staleOutcome }
        guard !outcome.needsDecision else { throw .unresolvedOverflow }
        undoStack.append(Entry(dayBefore: day, event: outcome.event))
        day = outcome.after
    }

    /// Restores the day exactly as it was before the last commit. Returns false if there is nothing to undo.
    @discardableResult
    public mutating func undo() -> Bool {
        guard let entry = undoStack.popLast() else { return false }
        day = entry.dayBefore
        return true
    }
}
