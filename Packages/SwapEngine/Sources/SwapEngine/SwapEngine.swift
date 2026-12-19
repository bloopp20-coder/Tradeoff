/// What the user said they are doing when checked in on a missed block.
public enum CheckInAnswer: Sendable, Hashable {
    /// "I'm doing it", "starting now": just mark the block started.
    case doingIt
    /// "I'm playing video games": trade time with a matching later block.
    case doingSomethingElse(categoryID: String)
}

public enum SwapError: Error, Equatable, Sendable {
    case blockNotFound(String)
    case unknownCategory(String)
    /// Hard blocks (class, appointments) are never moved.
    case hardBlockCannotMove(String)
    /// The block is already started or completed.
    case blockNotPending(String)
    /// `commit` got an outcome computed from a different day than the current one.
    case staleOutcome
    /// `commit` got an outcome whose overflow blocks still need a drop/tomorrow decision.
    case unresolvedOverflow
}

public enum SwapKind: Sendable, Hashable {
    case markedStarted
    /// The activity's later block moved up; the missed block took its slot.
    case swapped(partnerID: String)
    /// No matching block: time was taken from the lowest-priority flexible block.
    case tookTimeFrom(blockID: String)
    /// No flexible time left: the missed block went to the first free slot.
    case noFlexibleTime
}

public enum OverflowDecision: Sendable, Hashable {
    case drop
    case moveToTomorrow
}

public struct SwapEvent: Sendable, Hashable, Codable {
    public var missedBlockID: String
    public var missedTitle: String
    public var missedStart: Minute
    public var activityCategoryID: String
    public var partnerBlockID: String?
    public var atMinute: Minute
    public var summary: String
}

public struct SwapOutcome: Sendable, Hashable {
    public var kind: SwapKind
    public var before: Day
    public var after: Day
    /// Plain-language notes on everything that moved, was trimmed, split or taken.
    public var notes: [String]
    /// Blocks that no longer fit before end of day. Not in `after`; need a decision.
    public var overflow: [Block]
    public var event: SwapEvent?

    public var needsDecision: Bool { !overflow.isEmpty }
    public var changes: [BlockChange] { BlockChange.diff(from: before, to: after) }
}

public struct SwapEngine: Sendable {
    public var library: CategoryLibrary
    /// Smallest piece a block may be split into.
    public var minimumChunk: Minute

    public init(library: CategoryLibrary = .standard, minimumChunk: Minute = 10) {
        self.library = library
        self.minimumChunk = minimumChunk
    }

    // MARK: - Check-in

    public func checkIn(day: Day, missedID: String, answer: CheckInAnswer, now: Minute) throws(SwapError) -> SwapOutcome {
        guard let missed = day.block(id: missedID) else { throw .blockNotFound(missedID) }
        guard [.planned, .missed, .swapped].contains(missed.status) else { throw .blockNotPending(missedID) }

        switch answer {
        case .doingIt:
            return markStarted(day: day, missed: missed)
        case .doingSomethingElse(let categoryID):
            guard let category = library.category(id: categoryID) else { throw .unknownCategory(categoryID) }
            if categoryID == missed.categoryID { return markStarted(day: day, missed: missed) }
            guard !missed.isHard else { throw .hardBlockCannotMove(missedID) }
            return reschedule(day: day, missed: missed, activity: category, now: now)
        }
    }

    /// Applies the user's choice for each overflow block. Blocks without a decision move to tomorrow.
    public func resolve(_ outcome: SwapOutcome, decisions: [String: OverflowDecision]) -> SwapOutcome {
        var result = outcome
        for block in outcome.overflow {
            switch decisions[block.id] ?? .moveToTomorrow {
            case .drop:
                result.notes.append("Dropped \(block.title) for today.")
            case .moveToTomorrow:
                var moved = block
                moved.status = .planned
                result.after.tomorrow.append(moved)
                result.notes.append("Moved \(block.title) (\(block.duration) min) to tomorrow.")
            }
        }
        result.overflow = []
        return result
    }

    // MARK: - Internals

    private func markStarted(day: Day, missed: Block) -> SwapOutcome {
        var after = day
        var started = missed
        started.status = .started
        after.upsert(started)
        return SwapOutcome(kind: .markedStarted, before: day, after: after,
                           notes: ["\(missed.title) marked as started."], overflow: [], event: nil)
    }

    private func isMovable(_ block: Block, now: Minute) -> Bool {
        !block.isHard && block.start >= now && (block.status == .planned || block.status == .swapped)
    }

    private func reschedule(day: Day, missed: Block, activity: Category, now: Minute) -> SwapOutcome {
        var notes: [String] = []
        let others = day.blocks.filter { $0.id != missed.id }
        var pool = others.filter { isMovable($0, now: now) }
        let frozen = others.filter { !isMovable($0, now: now) }

        var placer = Placer(endOfDay: day.endOfDay)
        for block in frozen { placer.occupy(block.start..<block.end) }
        var placed = frozen
        var overflow: [Block] = []

        // 1. Find the matching later block: same category, flexible; closest in time, then closest duration.
        let partner: Block? = activity.isFlexible
            ? pool.filter { $0.categoryID == activity.id }.min { a, b in
                (a.start - now, abs(a.duration - missed.duration), a.id)
                    < (b.start - now, abs(b.duration - missed.duration), b.id)
            }
            : nil
        if let partner { pool.removeAll { $0.id == partner.id } }

        // 2. The activity fills the rest of the missed slot, starting now
        //    (never longer than its own planned block, never into a hard block or past end of day).
        var activityBlock: Block?
        var wanted = missed.end - now
        if let partner { wanted = min(wanted, partner.duration) }
        let room = min(placer.freeUntil(now), day.endOfDay) - now
        let length = min(wanted, room)
        if length > 0 {
            let block = Block(
                id: partner?.id ?? "\(missed.id)~\(activity.id)",
                title: partner?.title ?? activity.name,
                categoryID: activity.id,
                start: now,
                duration: length,
                isHard: false,
                priority: partner?.priority ?? 0,
                status: .started
            )
            placer.occupy(block.start..<block.end)
            placed.append(block)
            activityBlock = block
            if let partner, length < partner.duration {
                notes.append("\(partner.title) runs \(length) min now instead of \(partner.duration) (it fills the rest of the \(missed.title) slot).")
            }
        }

        // 3. Decide where the missed block goes.
        let kind: SwapKind
        var target: Minute
        if let partner {
            kind = .swapped(partnerID: partner.id)
            target = partner.start
        } else if let donor = pool.filter({ library.isFlexible($0.categoryID) }).min(by: { a, b in
            (a.priority, a.start, a.id) < (b.priority, b.start, b.id)
        }) {
            kind = .tookTimeFrom(blockID: donor.id)
            target = donor.start
            pool.removeAll { $0.id == donor.id }
            let remaining = donor.duration - missed.duration
            if remaining >= minimumChunk {
                var shortened = donor
                shortened.start = donor.start + missed.duration
                shortened.duration = remaining
                pool.append(shortened)
                notes.append("Took \(missed.duration) min from \(donor.title) at \(Clock.format(donor.start)).")
            } else {
                notes.append("Took all of \(donor.title) at \(Clock.format(donor.start)) (\(donor.duration) min).")
            }
        } else {
            kind = .noFlexibleTime
            target = activityBlock?.end ?? now
            notes.append("No flexible time left today, so \(missed.title) goes in the first free slot.")
        }
        target = max(target, now)

        // 4. Place the missed block; it may be split around hard blocks.
        var moved = missed
        moved.status = .swapped
        let (parts, rest) = placeSplittable(moved, from: target, placer: &placer)
        placed += parts
        if let rest { overflow.append(rest) }
        if parts.count > 1 {
            let times = parts.map { "\(Clock.format($0.start)) (\($0.duration) min)" }.joined(separator: " + ")
            notes.append("Split \(missed.title) around fixed blocks: \(times).")
        }

        // 5. Everything else keeps its time if it can; otherwise it is pushed later.
        //    Higher priority is placed first, so it keeps its spot.
        pool.sort { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            return (a.start, a.id) < (b.start, b.id)
        }
        for block in pool {
            let t = placer.firstFit(from: block.start, duration: block.duration)
            if t >= day.endOfDay {
                overflow.append(block)
                continue
            }
            var shifted = block
            shifted.start = t
            placer.occupy(shifted.start..<shifted.end)
            placed.append(shifted)
            if let original = day.block(id: block.id), original.start != t, original.duration == block.duration {
                notes.append("Pushed \(block.title) to \(Clock.format(t)).")
            }
        }

        if !overflow.isEmpty {
            let names = overflow.map(\.title).joined(separator: ", ")
            notes.append("Doesn't fit before \(Clock.format(day.endOfDay)): \(names). Drop or move to tomorrow?")
        }

        let after = Day(blocks: placed, endOfDay: day.endOfDay, tomorrow: day.tomorrow)
        let summary = makeSummary(kind: kind, missed: missed, activityBlock: activityBlock,
                                  parts: parts, day: day)
        let event = SwapEvent(
            missedBlockID: missed.id,
            missedTitle: missed.title,
            missedStart: missed.start,
            activityCategoryID: activity.id,
            partnerBlockID: partner?.id,
            atMinute: now,
            summary: summary
        )
        return SwapOutcome(kind: kind, before: day, after: after, notes: notes, overflow: overflow, event: event)
    }

    /// Places `block` at the first free time `>= from`, splitting it into pieces of at least
    /// `minimumChunk` minutes where hard blocks are in the way. Returns the placed pieces and
    /// whatever did not fit before end of day.
    private func placeSplittable(_ block: Block, from: Minute, placer: inout Placer) -> ([Block], Block?) {
        var parts: [Block] = []
        var remaining = block.duration
        var t = from
        while remaining > 0 {
            t = placer.firstFit(from: t, duration: min(remaining, minimumChunk))
            let part = parts.count
            var piece = block
            piece.id = part == 0 ? block.id : "\(block.id)#\(part + 1)"
            piece.title = part == 0 ? block.title : "\(block.title) (cont.)"
            if t >= placer.endOfDay {
                piece.start = from
                piece.duration = remaining
                return (parts, piece)
            }
            let runEnd = min(placer.freeUntil(t), t + remaining)
            piece.start = t
            piece.duration = runEnd - t
            placer.occupy(t..<runEnd)
            parts.append(piece)
            remaining -= piece.duration
            t = runEnd
        }
        return (parts, nil)
    }

    private func makeSummary(kind: SwapKind, missed: Block, activityBlock: Block?, parts: [Block], day: Day) -> String {
        let destination = parts.first.map { "moves to \(Clock.format($0.start))" } ?? "doesn't fit today"
        switch kind {
        case .markedStarted:
            return "\(missed.title) started."
        case .swapped:
            let lead = activityBlock.map { "\($0.title) moves up to now. " } ?? ""
            return "\(lead)\(missed.title) \(destination)."
        case .tookTimeFrom(let donorID):
            let donor = day.block(id: donorID)?.title ?? "free time"
            return "\(missed.title) \(destination), taking time from \(donor)."
        case .noFlexibleTime:
            return "\(missed.title) \(destination)."
        }
    }
}
