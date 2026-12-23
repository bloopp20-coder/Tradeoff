import Testing
@testable import SwapEngine

// MARK: - Helpers

private let engine = SwapEngine()

private func at(_ h: Int, _ m: Int = 0) -> Minute { Clock.at(h, m) }

private func block(_ id: String, _ category: String, _ start: Minute, _ duration: Minute,
                   hard: Bool = false, priority: Int = 5) -> Block {
    Block(id: id, title: id, categoryID: category, start: start, duration: duration, isHard: hard, priority: priority)
}

private func swap(_ day: Day, missed: String, doing category: String, now: Minute) throws -> SwapOutcome {
    try engine.checkIn(day: day, missedID: missed, answer: .doingSomethingElse(categoryID: category), now: now)
}

/// Rules every outcome must follow.
private func expectSane(_ outcome: SwapOutcome, sourceLocation: SourceLocation = #_sourceLocation) {
    let after = outcome.after
    // No two blocks overlap.
    for (i, a) in after.blocks.enumerated() {
        for b in after.blocks[(i + 1)...] {
            #expect(!a.overlaps(b), "\(a.id) overlaps \(b.id)", sourceLocation: sourceLocation)
        }
    }
    // Hard blocks never move or change.
    for hard in outcome.before.blocks where hard.isHard {
        #expect(after.block(id: hard.id) == hard, "hard block \(hard.id) changed", sourceLocation: sourceLocation)
    }
    // Anything the engine placed or moved ends by end of day.
    for change in outcome.changes {
        if let moved = change.after, change.kind != .statusChanged {
            #expect(moved.end <= after.endOfDay, "\(moved.id) ends after end of day", sourceLocation: sourceLocation)
        }
    }
}

// MARK: - The classic case

@Suite("Classic swap")
struct ClassicSwapTests {
    @Test("Homework missed, playing games: gaming moves up, homework moves to tonight")
    func homeworkAndGaming() throws {
        let day = SampleDays.schoolDay
        let outcome = try swap(day, missed: "homework", doing: "gaming", now: at(16, 10))

        #expect(outcome.kind == .swapped(partnerID: "gaming"))
        let gaming = try #require(outcome.after.block(id: "gaming"))
        #expect(gaming.start == at(16, 10))
        #expect(gaming.end == at(17))          // fills the rest of the homework slot
        #expect(gaming.status == .started)

        let homework = try #require(outcome.after.block(id: "homework"))
        #expect(homework.start == at(20))
        #expect(homework.duration == 60)
        #expect(homework.status == .swapped)

        // Nothing else moved.
        for id in ["breakfast", "school", "snack", "exercise", "dinner", "free", "sleep"] {
            #expect(outcome.after.block(id: id) == day.block(id: id), "\(id) changed")
        }
        #expect(!outcome.needsDecision)
        #expect(outcome.event?.summary == "Gaming moves up to now. Homework moves to 8:00 PM.")
        expectSane(outcome)
    }

    @Test("\"I'm doing it\" only marks the block started")
    func doingIt() throws {
        let day = SampleDays.schoolDay
        let outcome = try engine.checkIn(day: day, missedID: "homework", answer: .doingIt, now: at(16, 10))
        #expect(outcome.kind == .markedStarted)
        #expect(outcome.after.block(id: "homework")?.status == .started)
        #expect(outcome.changes.count == 1)
        #expect(outcome.changes.first?.kind == .statusChanged)
        #expect(outcome.event == nil)
    }

    @Test("Answering with the missed block's own category counts as doing it")
    func sameCategoryIsDoingIt() throws {
        let outcome = try swap(SampleDays.schoolDay, missed: "homework", doing: "homework", now: at(16, 10))
        #expect(outcome.kind == .markedStarted)
    }
}

// MARK: - Matching

@Suite("Matching the later block")
struct MatchingTests {
    @Test("Picks the closest later block of the same category")
    func closestInTime() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60),
            block("game-late", "gaming", at(21), 60),
            block("game-soon", "gaming", at(19), 60),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.kind == .swapped(partnerID: "game-soon"))
    }

    @Test("Ignores blocks earlier than now")
    func ignoresEarlier() throws {
        let day = Day(blocks: [
            block("game-morning", "gaming", at(9), 60),
            block("hw", "homework", at(16), 60),
            block("game-night", "gaming", at(21), 60),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.kind == .swapped(partnerID: "game-night"))
        #expect(outcome.after.block(id: "game-morning") == day.block(id: "game-morning"))
    }

    @Test("Same distance: picks the duration closest to the missed block")
    func durationTieBreak() throws {
        // Two gaming blocks can't share a start, so compare via a category with equal distance is impossible;
        // instead check the duration rule between equally-distant candidates in different days of the sort.
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60),
            block("game-a", "gaming", at(20), 120),
            block("game-b", "gaming", at(20), 60),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.kind == .swapped(partnerID: "game-b"))
    }

    @Test("Never picks a hard block, even in a matching category")
    func neverHard() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60),
            block("tournament", "gaming", at(19), 60, hard: true),
            block("game", "gaming", at(21), 60),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.kind == .swapped(partnerID: "game"))
        #expect(outcome.after.block(id: "tournament") == day.block(id: "tournament"))
    }

    @Test("Non-flexible categories are never pulled forward")
    func onlyFlexible() throws {
        // Exercise exists later, but Exercise is not a leisure category → fallback.
        let outcome = try swap(SampleDays.schoolDay, missed: "homework", doing: "exercise", now: at(16, 10))
        #expect(outcome.kind == .tookTimeFrom(blockID: "free"))
        #expect(outcome.after.block(id: "exercise") == SampleDays.schoolDay.block(id: "exercise"))
    }
}

// MARK: - Duration mismatches and collisions

@Suite("Fitting the day")
struct FittingTests {
    @Test("Missed block longer than the slot pushes later flexible blocks")
    func longerPushes() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 90, priority: 8),
            block("game", "gaming", at(20), 60, priority: 2),
            block("free", "free", at(21), 60, priority: 1),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.after.block(id: "game")?.start == at(16, 10))
        #expect(outcome.after.block(id: "game")?.duration == 60)   // never longer than its own block
        #expect(outcome.after.block(id: "hw")?.start == at(20))
        #expect(outcome.after.block(id: "hw")?.end == at(21, 30))
        #expect(outcome.after.block(id: "free")?.start == at(21, 30))
        #expect(outcome.notes.contains("Pushed free to 9:30 PM."))
        expectSane(outcome)
    }

    @Test("Missed block shorter than the slot leaves the rest free and moves nothing else")
    func shorterLeavesGap() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 30),
            block("game", "gaming", at(20), 120),
            block("free", "free", at(22), 60),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.after.block(id: "game")?.duration == 20)     // trimmed to the missed slot
        #expect(outcome.after.block(id: "hw")?.start == at(20))
        #expect(outcome.after.block(id: "hw")?.duration == 30)
        #expect(outcome.after.block(id: "free") == day.block(id: "free"))
        expectSane(outcome)
    }

    @Test("Missed block is split around a hard block, never overlapping it")
    func splitAroundHard() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60, priority: 8),
            block("game", "gaming", at(18), 30, priority: 2),
            block("dinner", "meals", at(18, 30), 45, hard: true),
            block("free", "free", at(19, 15), 60, priority: 1),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        let first = try #require(outcome.after.block(id: "hw"))
        let second = try #require(outcome.after.block(id: "hw#2"))
        #expect(first.start == at(18) && first.duration == 30)
        #expect(second.start == at(19, 15) && second.duration == 30)
        #expect(second.title == "hw (cont.)")
        #expect(outcome.after.block(id: "free")?.start == at(19, 45))
        #expect(outcome.after.block(id: "dinner") == day.block(id: "dinner"))
        expectSane(outcome)
    }

    @Test("The activity block is trimmed so it stops before a hard block")
    func activityStopsAtHard() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60),
            block("call", "class", at(16, 30), 30, hard: true),   // overlapping hard block
            block("game", "gaming", at(20), 60),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.after.block(id: "game")?.end == at(16, 30))
        expectSane(outcome)
    }

    @Test("Higher priority keeps its spot; lower priority gets pushed")
    func priorityOrder() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60, priority: 8),
            block("game", "gaming", at(18), 30, priority: 2),
            block("low", "free", at(18, 30), 30, priority: 1),
            block("high", "study", at(19), 30, priority: 9),
        ])
        let outcome = try swap(day, missed: "hw", doing: "gaming", now: at(16, 10))
        #expect(outcome.after.block(id: "hw")?.start == at(18))
        #expect(outcome.after.block(id: "high")?.start == at(19))
        #expect(outcome.after.block(id: "low")?.start == at(19, 30))
        expectSane(outcome)
    }
}

// MARK: - End of day

@Suite("End-of-day overflow")
struct OverflowTests {
    @Test("Blocks that don't fit are listed for a decision instead of scheduled late")
    func overflowNeedsDecision() throws {
        let day = SampleDays.tightEvening
        let outcome = try swap(day, missed: "t-homework", doing: "gaming", now: at(18, 10))
        #expect(outcome.needsDecision)
        #expect(outcome.overflow.map(\.id) == ["t-homework#2", "t-free"])
        #expect(outcome.overflow.first?.duration == 60)
        #expect(outcome.after.block(id: "t-homework")?.start == at(21))
        #expect(outcome.after.block(id: "t-homework")?.duration == 60)
        #expect(outcome.after.block(id: "t-free") == nil)
        expectSane(outcome)
    }

    @Test("Resolve: drop one, move the other to tomorrow")
    func resolve() throws {
        let outcome = try swap(SampleDays.tightEvening, missed: "t-homework", doing: "gaming", now: at(18, 10))
        let resolved = engine.resolve(outcome, decisions: ["t-homework#2": .moveToTomorrow, "t-free": .drop])
        #expect(!resolved.needsDecision)
        #expect(resolved.after.tomorrow.map(\.id) == ["t-homework#2"])
        #expect(resolved.after.tomorrow.first?.duration == 60)
        #expect(resolved.after.block(id: "t-free") == nil)
    }

    @Test("Resolve without decisions moves everything to tomorrow")
    func resolveDefault() throws {
        let outcome = try swap(SampleDays.tightEvening, missed: "t-homework", doing: "gaming", now: at(18, 10))
        let resolved = engine.resolve(outcome, decisions: [:])
        #expect(resolved.after.tomorrow.count == 2)
    }
}

// MARK: - Fallback

@Suite("No matching block")
struct FallbackTests {
    @Test("Takes all of the lowest-priority flexible block when it's not longer than the missed block")
    func takesWholeBlock() throws {
        let day = SampleDays.schoolDay
        let outcome = try swap(day, missed: "homework", doing: "exercise", now: at(16, 10))
        #expect(outcome.kind == .tookTimeFrom(blockID: "free"))
        #expect(outcome.after.block(id: "free") == nil)
        #expect(outcome.after.block(id: "homework")?.start == at(21))
        let activity = try #require(outcome.after.block(id: "homework~exercise"))
        #expect(activity.start == at(16, 10) && activity.end == at(17))
        #expect(activity.status == .started)
        #expect(outcome.notes.contains { $0.hasPrefix("Took all of Free time") })
        #expect(outcome.event?.summary == "Homework moves to 9:00 PM, taking time from Free time.")
        expectSane(outcome)
    }

    @Test("Shortens the donor block when it's longer, and says what was taken")
    func shortensDonor() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 30),
            block("free", "free", at(20), 90, priority: 1),
            block("game", "gaming", at(22), 30, priority: 2),
        ])
        let outcome = try swap(day, missed: "hw", doing: "exercise", now: at(16, 10))
        #expect(outcome.after.block(id: "hw")?.start == at(20))
        let free = try #require(outcome.after.block(id: "free"))
        #expect(free.start == at(20, 30) && free.duration == 60)
        #expect(outcome.after.block(id: "game") == day.block(id: "game"))
        #expect(outcome.notes.contains("Took 30 min from free at 8:00 PM."))
        expectSane(outcome)
    }

    @Test("No flexible time at all: first free slot")
    func noFlexibleTime() throws {
        let day = Day(blocks: [
            block("hw", "homework", at(16), 60),
            block("dinner", "meals", at(18), 60, hard: true),
            block("reading", "study", at(19), 30),
        ])
        let outcome = try swap(day, missed: "hw", doing: "exercise", now: at(16, 10))
        #expect(outcome.kind == .noFlexibleTime)
        #expect(outcome.after.block(id: "hw")?.start == at(17))
        #expect(outcome.after.block(id: "reading") == day.block(id: "reading"))
        expectSane(outcome)
    }
}

// MARK: - Errors

@Suite("Errors")
struct ErrorTests {
    @Test func unknownBlock() {
        #expect(throws: SwapError.blockNotFound("nope")) {
            try swap(SampleDays.schoolDay, missed: "nope", doing: "gaming", now: at(16, 10))
        }
    }

    @Test func unknownCategory() {
        #expect(throws: SwapError.unknownCategory("knitting")) {
            try swap(SampleDays.schoolDay, missed: "homework", doing: "knitting", now: at(16, 10))
        }
    }

    @Test func hardBlockNeverMoves() {
        #expect(throws: SwapError.hardBlockCannotMove("school")) {
            try swap(SampleDays.schoolDay, missed: "school", doing: "gaming", now: at(8, 10))
        }
    }

    @Test func startedBlockIsNotPending() throws {
        let started = try engine.checkIn(day: SampleDays.schoolDay, missedID: "homework", answer: .doingIt, now: at(16, 10))
        #expect(throws: SwapError.blockNotPending("homework")) {
            try swap(started.after, missed: "homework", doing: "gaming", now: at(16, 20))
        }
    }
}

// MARK: - Undo and determinism

@Suite("Undo and determinism")
struct UndoTests {
    @Test("Undo restores the day exactly")
    func undoRestores() throws {
        var session = DaySession(day: SampleDays.schoolDay)
        try session.commit(try swap(session.day, missed: "homework", doing: "gaming", now: at(16, 10)))
        #expect(session.day != SampleDays.schoolDay)
        #expect(session.log.count == 1)
        let undid = session.undo()
        #expect(undid)
        #expect(session.day == SampleDays.schoolDay)
        #expect(session.log.isEmpty)
        #expect(!session.canUndo)
        let undidAgain = session.undo()
        #expect(!undidAgain)
    }

    @Test("Undo goes back one step at a time")
    func multipleUndo() throws {
        var session = DaySession(day: SampleDays.schoolDay)
        try session.commit(try swap(session.day, missed: "homework", doing: "gaming", now: at(16, 10)))
        let afterFirst = session.day
        try session.commit(try swap(session.day, missed: "exercise", doing: "free", now: at(17, 10)))
        #expect(session.log.count == 2)
        session.undo()
        #expect(session.day == afterFirst)
        session.undo()
        #expect(session.day == SampleDays.schoolDay)
    }

    @Test("Commit refuses an outcome computed from a different day")
    func staleOutcome() throws {
        var session = DaySession(day: SampleDays.schoolDay)
        let outcome = try swap(SampleDays.weekend, missed: "w-study", doing: "gaming", now: at(11, 10))
        #expect(throws: SwapError.staleOutcome) { try session.commit(outcome) }
    }

    @Test("Commit refuses unresolved overflow, accepts it once resolved")
    func unresolvedOverflow() throws {
        var session = DaySession(day: SampleDays.tightEvening)
        let outcome = try swap(session.day, missed: "t-homework", doing: "gaming", now: at(18, 10))
        #expect(throws: SwapError.unresolvedOverflow) { try session.commit(outcome) }
        try session.commit(engine.resolve(outcome, decisions: [:]))
        #expect(session.day.tomorrow.count == 2)
        session.undo()
        #expect(session.day == SampleDays.tightEvening)
    }

    @Test("Same input, same output, whatever order the blocks were given in")
    func deterministic() throws {
        let shuffled = Day(blocks: SampleDays.schoolDay.blocks.reversed(), endOfDay: SampleDays.schoolDay.endOfDay)
        let a = try swap(SampleDays.schoolDay, missed: "homework", doing: "gaming", now: at(16, 10))
        let b = try swap(shuffled, missed: "homework", doing: "gaming", now: at(16, 10))
        let c = try swap(SampleDays.schoolDay, missed: "homework", doing: "gaming", now: at(16, 10))
        #expect(a == b)
        #expect(a == c)
    }

    @Test("Every sample day, every movable block, every activity: rules always hold")
    func exhaustiveInvariants() throws {
        let activities = CategoryLibrary.standard.categories.map(\.id)
        var checked = 0
        for sample in SampleDays.all {
            for missed in sample.day.blocks where !missed.isHard {
                for activity in activities {
                    let outcome = try swap(sample.day, missed: missed.id, doing: activity, now: missed.start + 10)
                    expectSane(outcome)
                    if outcome.kind != .markedStarted {
                        // The missed block's full duration is kept: placed pieces + overflow.
                        let placed = outcome.after.blocks
                            .filter { $0.id == missed.id || $0.id.hasPrefix(missed.id + "#") }
                            .reduce(0) { $0 + $1.duration }
                        let left = outcome.overflow
                            .filter { $0.id == missed.id || $0.id.hasPrefix(missed.id + "#") }
                            .reduce(0) { $0 + $1.duration }
                        #expect(placed + left == missed.duration, "\(sample.id)/\(missed.id)/\(activity)")
                    }
                    checked += 1
                }
            }
        }
        #expect(checked > 100)
    }
}

// MARK: - Fixed and shifting schedules

@Suite("Fixed and shifting schedules")
struct ScheduleTests {
    let routine = RoutineTemplate(
        id: "weekday",
        name: "School day",
        weekdays: [2, 3, 4, 5, 6],
        blocks: SampleDays.schoolDay.blocks,
        endOfDay: SampleDays.schoolDay.endOfDay
    )

    @Test("Fixed routine: same layout every chosen weekday, distinct block ids")
    func fixedRoutine() throws {
        let monday = try #require(DayPlanner.day(weekday: 2, dateKey: "2026-12-14", routines: [routine], oneOff: nil))
        let wednesday = try #require(DayPlanner.day(weekday: 4, dateKey: "2026-12-16", routines: [routine], oneOff: nil))
        #expect(monday.blocks.map(\.start) == wednesday.blocks.map(\.start))
        #expect(monday.blocks.map(\.title) == wednesday.blocks.map(\.title))
        #expect(Set(monday.blocks.map(\.id)).isDisjoint(with: wednesday.blocks.map(\.id)))
        #expect(DayPlanner.day(weekday: 1, dateKey: "2026-12-13", routines: [routine], oneOff: nil) == nil)
    }

    @Test("Swap works on a day made from a routine")
    func swapOnRoutineDay() throws {
        let day = routine.makeDay(dateKey: "2026-12-14")
        let outcome = try swap(day, missed: "2026-12-14/homework", doing: "gaming", now: at(16, 10))
        #expect(outcome.kind == .swapped(partnerID: "2026-12-14/gaming"))
        #expect(outcome.after.block(id: "2026-12-14/homework")?.start == at(20))
        expectSane(outcome)
    }

    @Test("Shifting schedule: a one-off day replaces the routine for that date")
    func shiftingOverrides() throws {
        let oneOff = SampleDays.weekend
        let day = try #require(DayPlanner.day(weekday: 2, dateKey: "2026-12-14", routines: [routine], oneOff: oneOff))
        #expect(day == oneOff)
        let outcome = try swap(day, missed: "w-study", doing: "gaming", now: at(11, 10))
        #expect(outcome.kind == .swapped(partnerID: "w-gaming"))
        #expect(outcome.after.block(id: "w-study")?.start == at(16))
        expectSane(outcome)
    }
}

// MARK: - Understanding answers (layer 1)

@Suite("Intent matcher")
struct IntentMatcherTests {
    let matcher = IntentMatcher()

    @Test(arguments: [
        ("I'm playing video games", "gaming"),
        ("just chilling", "free"),
        ("PLAYSTATION!", "gaming"),
        ("watching YouTube", "free"),
        ("I'm at the gym", "exercise"),
        ("eating dinner", "meals"),
    ])
    func categories(text: String, expected: String) {
        #expect(matcher.interpret(text, missedCategoryID: "homework") == .doingSomethingElse(categoryID: expected))
    }

    @Test(arguments: ["I'm on it", "starting now", "Doing it!", "I’m starting", "I'm doing my homework"])
    func doingIt(text: String) {
        #expect(matcher.interpret(text, missedCategoryID: "homework") == .doingIt)
    }

    @Test func snooze() {
        #expect(matcher.interpret("snooze", missedCategoryID: "homework") == .snooze)
        #expect(matcher.interpret("give me five minutes", missedCategoryID: "homework") == .snooze)
    }

    @Test func unknown() {
        #expect(matcher.interpret("blorp", missedCategoryID: "homework") == .unknown)
        #expect(matcher.interpret("", missedCategoryID: "homework") == .unknown)
    }

    @Test("Naming something other than the missed task wins")
    func otherActivityWins() {
        #expect(matcher.interpret("I should be doing homework but I'm watching YouTube", missedCategoryID: "homework")
                == .doingSomethingElse(categoryID: "free"))
    }

    @Test("Whole words only: 'switching' is not the Nintendo Switch")
    func wholeWords() {
        #expect(matcher.interpret("switching tabs", missedCategoryID: "homework") == .unknown)
    }
}

// MARK: - Small pieces

@Suite("Detection and formatting")
struct MiscTests {
    @Test func missedDetection() throws {
        let day = SampleDays.schoolDay
        #expect(MissedDetector.missedBlocks(in: day, now: at(16, 9), grace: 10).isEmpty)
        #expect(MissedDetector.missedBlocks(in: day, now: at(16, 10), grace: 10).map(\.id) == ["homework"])
        #expect(MissedDetector.missedBlocks(in: day, now: at(17), grace: 10).isEmpty)
        let started = try engine.checkIn(day: day, missedID: "homework", answer: .doingIt, now: at(16, 10)).after
        #expect(MissedDetector.missedBlocks(in: started, now: at(16, 20), grace: 10).isEmpty)
    }

    @Test func clock() {
        #expect(Clock.format(0) == "12:00 AM")
        #expect(Clock.format(at(9, 5)) == "9:05 AM")
        #expect(Clock.format(at(12)) == "12:00 PM")
        #expect(Clock.format(at(20)) == "8:00 PM")
        #expect(Clock.format(at(24, 30)) == "12:30 AM")
    }

    @Test func timelineText() {
        let text = TimelineText.render(SampleDays.schoolDay, highlight: ["homework"])
        #expect(text.contains("▸ 4:00 PM– 5:00 PM Homework"))
        #expect(text.contains("School [HARD]"))
    }
}

@Suite("App library and replan")
struct AppLibraryAndReplanTests {
    let engine = SwapEngine(library: .app)

    func b(_ id: String, _ cat: String, _ h: Int, _ m: Int, _ dur: Int, hard: Bool = false, prio: Int = 5,
           status: BlockStatus = .planned) -> Block {
        Block(id: id, title: id, categoryID: cat, start: Clock.at(h, m), duration: dur, isHard: hard,
              priority: prio, status: status)
    }

    @Test func everyAppCategoryIsFlexible() {
        #expect(CategoryLibrary.app.categories.allSatisfy { $0.isFlexible })
        #expect(CategoryLibrary.app.category(id: "gaming") == nil)
        #expect(CategoryLibrary.app.category(id: "homework") == nil)
    }

    @Test func gamingAndHomeworkWordsMapToMergedCategories() {
        let matcher = IntentMatcher(library: .app)
        #expect(matcher.interpret("I'm playing fortnite", missedCategoryID: "study") == .doingSomethingElse(categoryID: "free"))
        #expect(matcher.interpret("doing my homework", missedCategoryID: "exercise") == .doingSomethingElse(categoryID: "study"))
    }

    @Test func anyNonFixedTaskCanGiveTimeButFixedNeverMoves() throws {
        let day = Day(blocks: [
            b("study", "study", 16, 0, 60),
            b("gym", "exercise", 18, 0, 60, prio: 2),
            b("wind", "sleep", 22, 0, 30, hard: true),
        ], endOfDay: 22 * 60 + 30)
        let out = try engine.checkIn(day: day, missedID: "study", answer: .doingSomethingElse(categoryID: "free"),
                                     now: Clock.at(16, 10))
        #expect(out.after.block(id: "wind")?.start == Clock.at(22, 0))
        // No later free-time block, so the lowest-priority flexible task (gym) gives its slot to study.
        #expect(out.after.block(id: "study")?.start == Clock.at(18, 0))
    }

    @Test func replanMovesOverdueIntoFreeTimeByPriority() {
        let day = Day(blocks: [
            b("a", "study", 9, 0, 60, prio: 3),
            b("b", "chores", 10, 0, 30, prio: 8),
            b("fixed", "class", 13, 0, 60, hard: true),
            b("later", "free", 15, 0, 60),
            b("done", "meals", 8, 0, 30, status: .completed),
        ], endOfDay: 22 * 60)
        let r = Replanner.replan(day: day, now: Clock.at(12, 2))
        #expect(r.after.block(id: "b")?.start == Clock.at(12, 5))      // higher priority first
        #expect(r.after.block(id: "a")?.start == Clock.at(14, 0))      // after the fixed class
        #expect(r.after.block(id: "later")?.start == Clock.at(15, 0))  // untouched
        #expect(r.after.block(id: "done")?.start == Clock.at(8, 0))
        #expect(r.overflow.isEmpty)
    }

    @Test func replanOverflowWhenDayIsFull() {
        let day = Day(blocks: [
            b("late", "study", 9, 0, 120),
            b("busy", "work", 20, 0, 120, hard: true),
        ], endOfDay: 22 * 60)
        let r = Replanner.replan(day: day, now: Clock.at(19, 0))
        #expect(r.overflow.map(\.id) == ["late"])
        #expect(r.after.block(id: "late") == nil)
    }

    @Test func replanOnlyEndedLeavesRunningTaskForTheNudge() {
        let day = Day(blocks: [
            b("over", "study", 9, 0, 60),        // ended at 10:00, never started
            b("running", "chores", 11, 30, 60),  // on right now, not started yet
        ], endOfDay: 22 * 60)
        let r = Replanner.replan(day: day, now: Clock.at(12, 0), grace: 10, onlyEnded: true)
        #expect(r.moved.map(\.id) == ["over"])
        #expect(r.after.block(id: "running")?.start == Clock.at(11, 30))
        #expect(r.after.block(id: "over")?.start == Clock.at(12, 30))   // after the running task
    }
}

// MARK: - Fitting into another day and finding patterns

@Suite("Moving to another day")
struct FitterTests {
    @Test func fillsEarliestFreeSlotsInWindowMostImportantFirst() {
        let tomorrow = Day(blocks: [block("wake", "sleep", at(7), 15, hard: true), block("class", "class", at(8), 120, hard: true)])
        let a = block("a", "study", at(18), 60, priority: 3)
        let b = block("b", "study", at(19), 30, priority: 8)
        let result = Fitter.fit([a, b], into: tomorrow, window: at(7)..<at(23))
        #expect(result.unplaced.isEmpty)
        #expect(result.placed.first { $0.id == "b" }?.start == at(7, 15))
        #expect(result.placed.first { $0.id == "a" }?.start == at(10))
    }

    @Test func returnsWhatDoesNotFit() {
        let day = Day(blocks: [block("x", "work", at(6), 360, hard: true)], endOfDay: at(23))
        let big = block("big", "study", at(9), 120)
        let result = Fitter.fit([big], into: day, window: DayPart.morning.window)
        #expect(result.placed.isEmpty)
        #expect(result.unplaced.map(\.id) == ["big"])
    }

    @Test func ignoresItsOwnOldPlaceOnTheSameDay() {
        let gym = block("gym", "exercise", at(20), 60)
        let day = Day(blocks: [gym])
        let result = Fitter.fit([gym], into: day, window: DayPart.morning.window)
        #expect(result.placed.first?.start == at(6))
    }
}

@Suite("Patterns")
struct InsightTests {
    private func fact(_ key: String, _ category: String, _ outcome: HistoryFact.Outcome, at start: Minute,
                      late: Minute? = nil, instead: String? = nil, title: String? = nil) -> HistoryFact {
        HistoryFact(taskKey: key, title: title ?? category, categoryID: category, outcome: outcome,
                    plannedStart: start, minutesLate: late, insteadCategoryID: instead)
    }

    @Test func findsTheBadPartOfTheDay() {
        let facts = [
            fact("e1", "exercise", .miss, at: at(20)), fact("e2", "exercise", .miss, at: at(20)),
            fact("e3", "exercise", .miss, at: at(21)), fact("e4", "exercise", .hit, at: at(19)),
            fact("m1", "exercise", .hit, at: at(7)), fact("m2", "exercise", .hit, at: at(7)),
            fact("m3", "exercise", .miss, at: at(8)),
        ]
        let insights = InsightFinder.find(facts)
        #expect(insights.first == .timeOfDay(categoryID: "exercise", bad: .evening, badMisses: 3, badTotal: 4,
                                             good: .morning, goodMisses: 1, goodTotal: 3))
    }

    @Test func aTaskThatWasMovedButThenStartedCountsAsAHit() {
        let facts = [
            fact("e1", "exercise", .miss, at: at(20)), fact("e1", "exercise", .hit, at: at(21)),
            fact("e2", "exercise", .hit, at: at(20)), fact("e3", "exercise", .hit, at: at(20)),
            fact("m1", "exercise", .hit, at: at(7)), fact("m2", "exercise", .hit, at: at(7)),
            fact("m3", "exercise", .hit, at: at(8)),
        ]
        #expect(InsightFinder.timeOfDay(facts, minSamples: 3).isEmpty)
    }

    @Test func showsAtMostTheLimit() {
        let facts = ["a", "b", "c"].flatMap { title in
            (0..<3).map { fact("\(title)\($0)", "study", .hit, at: at(17), late: 30, title: title) }
        }
        #expect(InsightFinder.find(facts, limit: 2).count == 2)
    }

    @Test func needsEnoughSamples() {
        let facts = [fact("e1", "exercise", .miss, at: at(20)), fact("e2", "exercise", .miss, at: at(20)),
                     fact("m1", "exercise", .hit, at: at(7))]
        #expect(InsightFinder.find(facts).isEmpty)
    }

    @Test func findsUsualLateStart() {
        let facts = [12, 25, 18, 3].enumerated().map { i, late in
            fact("h\(i)", "study", .hit, at: at(17), late: late, title: "Homework")
        }
        #expect(InsightFinder.lateStarts(facts, minSamples: 3) == [.lateStart(title: "Homework", typicalMinutes: 20, count: 4)])
    }

    @Test func onTimeStartsSayNothing() {
        let facts = [0, 2, 5, 30].enumerated().map { i, late in
            fact("h\(i)", "study", .hit, at: at(17), late: late, title: "Homework")
        }
        #expect(InsightFinder.lateStarts(facts, minSamples: 3).isEmpty)
    }

    @Test func findsWhatYouUsuallyDoInstead() {
        let facts = (0..<4).map { fact("s\($0)", "study", .miss, at: at(16), instead: "free") }
            + [fact("s9", "study", .miss, at: at(16), instead: "meals")]
        #expect(InsightFinder.usualSwaps(facts, minSamples: 3) == [.usualSwap(categoryID: "study", insteadID: "free", count: 4)])
    }
}

// MARK: - Time zones and daylight saving

import Foundation

@Suite("Wall clock")
struct WallClockTests {
    let zone = "Asia/Jerusalem"

    /// The days Israel's clocks change in 2027, read from the time-zone database (not hard-coded).
    func transitions() throws -> (spring: String, autumn: String) {
        let tz = try #require(TimeZone(identifier: zone))
        let jan = try #require(ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z"))
        let first = try #require(tz.nextDaylightSavingTimeTransition(after: jan))
        let second = try #require(tz.nextDaylightSavingTimeTransition(after: first))
        return (WallClock.key(for: first, zoneID: zone), WallClock.key(for: second, zoneID: zone))
    }

    @Test func nineAMStaysNineOnTheSpringChange() throws {
        let day = try transitions().spring
        let date = try #require(WallClock.date(dayKey: day, minute: 9 * 60, zoneID: zone))
        #expect(WallClock.minute(of: date, zoneID: zone) == 9 * 60)
        #expect(WallClock.key(for: date, zoneID: zone) == day)
        // The old "midnight + minutes" math is an hour off on this day.
        let old = try #require(WallClock.dayStart(day, zoneID: zone)).addingTimeInterval(9 * 3600)
        #expect(WallClock.minute(of: old, zoneID: zone) == 10 * 60)
    }

    @Test func nineAMStaysNineOnTheAutumnChange() throws {
        let day = try transitions().autumn
        let date = try #require(WallClock.date(dayKey: day, minute: 9 * 60, zoneID: zone))
        #expect(WallClock.minute(of: date, zoneID: zone) == 9 * 60)
    }

    @Test func aSkippedTimeMovesForwardOnTheSameDay() throws {
        let day = try transitions().spring
        let date = try #require(WallClock.date(dayKey: day, minute: 2 * 60 + 30, zoneID: zone))
        #expect(WallClock.key(for: date, zoneID: zone) == day)
        #expect(WallClock.minute(of: date, zoneID: zone) >= 3 * 60)
    }

    @Test func minutesPastMidnightRollIntoTheNextDay() throws {
        let date = try #require(WallClock.date(dayKey: "2027-05-10", minute: 24 * 60 + 30, zoneID: zone))
        #expect(WallClock.key(for: date, zoneID: zone) == "2027-05-11")
        #expect(WallClock.minute(of: date, zoneID: zone) == 30)
    }

    @Test func anEventCreatedInUTCShowsLocalTime() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2027-05-10T07:00:00Z"))
        #expect(WallClock.key(for: date, zoneID: zone) == "2027-05-10")
        #expect(WallClock.minute(of: date, zoneID: zone) == 10 * 60)   // summer time, UTC+3
    }

    @Test func anEventCreatedInNewYorkShowsLocalTime() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2027-05-10T21:00:00-04:00"))
        #expect(WallClock.key(for: date, zoneID: zone) == "2027-05-11")
        #expect(WallClock.minute(of: date, zoneID: zone) == 4 * 60)
    }

    @Test func addingDaysCrossesTheChange() throws {
        let day = try transitions().spring
        let next = try #require(WallClock.key(day, plusDays: 1, zoneID: zone))
        #expect(next > day)
        #expect(WallClock.key(next, plusDays: -1, zoneID: zone) == day)
    }
}

// MARK: - Importance

@Suite("Importance")
struct ImportanceTests {
    func level(_ title: String, _ category: String = "other", fixed: Bool = false, people: Bool = false,
               due: Double? = nil, postponed: Int = 0) -> ImportanceLevel {
        ImportanceRules.evaluate(ImportanceSignals(title: title, categoryID: category, isFixed: fixed,
                                                   hasOtherPeople: people, hoursUntilDue: due,
                                                   timesPostponed: postponed)).level
    }

    @Test func wakeUpIsAnAlarm() {
        #expect(level("Wake up", fixed: true) == .alarm)
        #expect(level("השכמה") == .alarm)
    }

    @Test func testsAndExamsAreCritical() {
        #expect(level("Math exam", "study") == .critical)
        #expect(level("Dentist") == .critical)
        #expect(level("מבחן בהיסטוריה") == .critical)
    }

    @Test func wordsMatchWhole() {
        #expect(level("Latest news", "other") == .normal)   // not "test"
        #expect(level("Contest prep", "other") == .normal)
    }

    @Test func lowStakesAreQuiet() {
        #expect(level("Wind down", "sleep", fixed: true) == .quiet)
        #expect(level("Go to sleep", "other") == .quiet)
        #expect(level("Gaming", "gaming") == .quiet)
    }

    @Test func unsureMeansRemindOnce() {
        #expect(level("Guitar practice", "other") == .normal)
        // Only this "nothing marks it" case is left for the on-device model to break the tie.
        #expect(!ImportanceRules.evaluate(ImportanceSignals(title: "Guitar practice", categoryID: "other")).isSignalled)
        #expect(ImportanceRules.evaluate(ImportanceSignals(title: "Physics", categoryID: "class")).isSignalled)
    }

    @Test func signalsRaiseToImportantButNotCritical() {
        #expect(level("Physics", "class") == .important)
        #expect(level("Team sync", people: true) == .important)
        #expect(level("Homework", "homework", fixed: true, due: 5, postponed: 4) == .important)
    }

    @Test func theReasonNamesTheSignals() {
        let d = ImportanceRules.evaluate(ImportanceSignals(title: "Physics", categoryID: "class", isFixed: true))
        #expect(d.reason == "it's a class and it's at a fixed time")
        let exam = ImportanceRules.evaluate(ImportanceSignals(title: "Math exam", categoryID: "study"))
        #expect(exam.reason.contains("exam"))
    }

    @Test func levelsMapToReminderPlans() {
        #expect(ImportanceLevel.quiet.leadMinutes.isEmpty && ImportanceLevel.quiet.followUps == 0)
        #expect(ImportanceLevel.normal.leadMinutes == [0] && ImportanceLevel.normal.followUps == 0)
        #expect(ImportanceLevel.important.followUps == 1)
        #expect(ImportanceLevel.critical.leadMinutes == [30, 10, 0] && ImportanceLevel.critical.followUps == 3)
    }

    @Test func fixedIsSuggestedForTestsAndClasses() {
        #expect(ImportanceRules.suggestsFixed(title: "Biology test", categoryID: "study"))
        #expect(ImportanceRules.suggestsFixed(title: "Lecture", categoryID: "class"))
        #expect(!ImportanceRules.suggestsFixed(title: "Gym", categoryID: "exercise"))
    }
}

@Suite("Commands")
struct CommandTests {
    // A Wednesday (weekday 4).
    let parser = CommandParser(todayWeekday: 4)

    @Test func movesToTomorrowEvening() {
        #expect(parser.parse("Move gym to tomorrow at 6") ==
                .move(target: "gym", day: 1, time: SpokenTime(minute: 18 * 60)))
    }

    @Test func addsWithDayTimeAndLength() {
        #expect(parser.parse("add gym tomorrow at 6 for an hour") ==
                .add(title: "gym", day: 1, time: SpokenTime(minute: 18 * 60), duration: 60))
        #expect(parser.parse("Add homework on Friday at 4:30pm for 90 minutes") ==
                .add(title: "homework", day: 2, time: SpokenTime(minute: 16 * 60 + 30), duration: 90))
        #expect(parser.parse("schedule a call with dana for half an hour") ==
                .add(title: "call with dana", day: nil, time: nil, duration: 30))
        #expect(parser.parse("add read") == .add(title: "read", day: nil, time: nil, duration: nil))
    }

    @Test func morningHoursCanBeEvening() {
        guard case .move(let target, nil, let time?) = parser.parse("move guitar to 8") else {
            Issue.record("not a move"); return
        }
        #expect(target == "guitar")
        #expect(time == SpokenTime(minute: 8 * 60, isAmbiguous: true))
        #expect(time.resolved(after: 10 * 60) == 20 * 60)   // 8:00 has passed, so 20:00
        #expect(time.resolved(after: 7 * 60) == 8 * 60)
        #expect(parser.parse("move run to 7am") == .move(target: "run", day: nil, time: SpokenTime(minute: 7 * 60)))
        #expect(parser.parse("move run to 18:15") == .move(target: "run", day: nil, time: SpokenTime(minute: 18 * 60 + 15)))
    }

    @Test func cancelsAndAsks() {
        #expect(parser.parse("Cancel guitar") == .cancel(target: "guitar", day: nil))
        #expect(parser.parse("delete my dentist tomorrow") == .cancel(target: "dentist", day: 1))
        #expect(parser.parse("When's my test?") == .whenIs(target: "test"))
        #expect(parser.parse("what time is the physics class") == .whenIs(target: "physics class"))
        #expect(parser.parse("Am I free at 6?") == .freeAt(day: nil, time: SpokenTime(minute: 18 * 60)))
        #expect(parser.parse("am i free tomorrow morning at 9") == .freeAt(day: 1, time: SpokenTime(minute: 9 * 60)))
        #expect(parser.parse("What's next?") == .next)
    }

    @Test func weekdaysCountFromToday() {
        #expect(parser.parse("move gym to monday") == .move(target: "gym", day: 5, time: nil))
        #expect(parser.parse("move gym to next wednesday") == .move(target: "gym", day: 7, time: nil))
    }

    @Test func nonsenseIsUnknown() {
        #expect(parser.parse("hello there") == .unknown)
        #expect(parser.parse("move gym") == .unknown)
        #expect(parser.parse("") == .unknown)
    }
}

@Suite("Overload")
struct OverloadTests {
    func block(_ id: String, _ start: Int, _ length: Int, hard: Bool = false, priority: Int = 5,
               category: String = "other") -> Block {
        Block(id: id, title: id.capitalized, categoryID: category, start: start * 60, duration: length,
              isHard: hard, priority: priority)
    }

    @Test func aDayThatFitsIsFine() {
        let day = Day(blocks: [block("gym", 18, 60), block("reading", 20, 30)], endOfDay: 23 * 60)
        #expect(OverloadAdvisor.check(.init(today: day, now: 17 * 60)) == nil)
    }

    @Test func aFullDaySuggestsMovingTheLeastImportant() throws {
        // 16:00–23:00 is 7 hours. A 3-hour exam that can't move, plus 4.5 hours of flexible work.
        let day = Day(blocks: [
            block("exam", 16, 180, priority: 9),
            block("gym", 19, 60, priority: 5, category: "exercise"),
            block("homework", 20, 120, priority: 7),
            block("project", 21, 90, priority: 7),
        ], endOfDay: 23 * 60)
        let tomorrow = Day(blocks: [block("class", 8, 240, hard: true)], endOfDay: 23 * 60)
        let report = try #require(OverloadAdvisor.check(.init(today: day, now: 16 * 60, protectedIDs: ["exam"],
                                                               laterDays: [tomorrow])))
        #expect(report.excess == 270 + 20 - 240)
        let first = try #require(report.options.first)
        #expect(first.blockID == "gym")
        #expect(first.kind == .move(dayOffset: 1, start: 19 * 60))
        // A test is never offered.
        #expect(!report.options.contains { $0.blockID == "exam" })
    }

    @Test func fixedAndProtectedTasksAreNeverCandidates() {
        let day = Day(blocks: [block("class", 9, 600, hard: true), block("exam", 19, 240, priority: 9)],
                      endOfDay: 23 * 60)
        let report = OverloadAdvisor.check(.init(today: day, now: 9 * 60, protectedIDs: ["exam"]))
        #expect(report == nil)
    }

    @Test func shorteningTakesJustEnough() throws {
        // 21:00–23:00 is 120 min free; guitar (90) + reading (60) need 150, so 30 too many.
        let day = Day(blocks: [block("guitar", 21, 90), block("reading", 22, 60, priority: 7)], endOfDay: 23 * 60)
        let report = try #require(OverloadAdvisor.check(.init(today: day, now: 21 * 60, breakMinutes: 0)))
        #expect(report.excess == 30)
        #expect(report.options.contains { $0.blockID == "guitar" && $0.kind == .shorten(to: 60) })
        #expect(report.options.last?.kind == .drop && report.options.last?.blockID == "guitar")
    }

    @Test func whatYouPickedBeforeGoesFirst() throws {
        let day = Day(blocks: [block("gym", 20, 120, category: "exercise"), block("tv", 21, 120)], endOfDay: 23 * 60)
        let tomorrow = Day(blocks: [], endOfDay: 23 * 60)
        let input = OverloadAdvisor.Input(today: day, now: 20 * 60, laterDays: [tomorrow],
                                          preference: ["exercise|drop": 3, "other|drop": 3])
        let report = try #require(OverloadAdvisor.check(input))
        #expect(report.options.first?.kind == .drop)
    }
}

@Suite("Calendar sync")
struct SyncTests {
    let id = UUID(uuidString: "6F1C2A3B-0000-4000-8000-0000000000AA")!

    @Test func notesBlockRoundTrips() {
        let notes = SyncNotes.compose(userNotes: "Bring the calculator.", id: id, level: .critical, fixed: true)
        let parsed = SyncNotes.parse(notes)
        #expect(parsed.userNotes == "Bring the calculator.")
        #expect(parsed.id == id && parsed.level == .critical && parsed.fixed == true && parsed.hasBlock)
        // Composing again from what was parsed gives the same text (no growth on every sync).
        #expect(SyncNotes.compose(userNotes: parsed.userNotes, id: id, level: .critical, fixed: true) == notes)
    }

    @Test func eventsFromElsewhereHaveNoIDYet() {
        let fromGmail = "Dentist at Dr. Levi\n\n— tradeoff —\nlevel: critical\nv: 1"
        let parsed = SyncNotes.parse(fromGmail)
        #expect(parsed.hasBlock && parsed.id == nil && parsed.level == .critical)
        #expect(parsed.userNotes == "Dentist at Dr. Levi")
        #expect(!SyncNotes.parse("Just notes").hasBlock)
        #expect(SyncNotes.parse(nil).userNotes.isEmpty)
    }

    @Test func gmailLinesSurviveARewrite() {
        let fromTask = """
            Meeting with Dana about the project.

            — tradeoff —
            v: 1
            source: gmail
            thread: 18c2f
            message: 18c30
            from: Dana Levi <dana@example.com>
            importance-hint: meeting
            pending: move to 2027-01-12 15:00 (from 18c31)
            """
        let parsed = SyncNotes.parse(fromTask)
        #expect(parsed.value("source") == "gmail" && parsed.value("thread") == "18c2f")
        #expect(parsed.value("from") == "Dana Levi <dana@example.com>")
        #expect(parsed.pending == ["move to 2027-01-12 15:00 (from 18c31)"])
        #expect(parsed.hintedLevel == .important)
        // Tradeoff adds its id and level, and every line the task wrote is still there.
        let rewritten = SyncNotes.compose(userNotes: parsed.userNotes, id: id, level: .important, fixed: false,
                                          extra: parsed.extra)
        let again = SyncNotes.parse(rewritten)
        #expect(again.extra == parsed.extra && again.id == id && again.userNotes == parsed.userNotes)
    }

    @Test func hintsNeverMakeAnAlarm() {
        #expect(SyncNotes.parse("— tradeoff —\nimportance-hint: test").hintedLevel == .critical)
        #expect(SyncNotes.parse("— tradeoff —\nimportance-hint: social").hintedLevel == nil)
        #expect(SyncNotes.parse("— tradeoff —\nimportance-hint: alarm").hintedLevel == nil)
    }

    @Test func fingerprintsSeeRealChangesOnly() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let a = SyncFingerprint.event(title: "Gym", start: start, end: start + 3600, userNotes: "legs")
        #expect(a == SyncFingerprint.event(title: "Gym ", start: start, end: start + 3600, userNotes: "legs\n"))
        #expect(a != SyncFingerprint.event(title: "Gym", start: start + 300, end: start + 3600, userNotes: "legs"))
        // No location = the same fingerprint as before locations existed; adding one is a change.
        #expect(a == SyncFingerprint.event(title: "Gym", start: start, end: start + 3600, userNotes: "legs", location: " "))
        #expect(a != SyncFingerprint.event(title: "Gym", start: start, end: start + 3600, userNotes: "legs",
                                           location: "Holmes Place, Tel Aviv"))
    }

    @Test func newerEditWinsUnlessProtected() {
        let early = Date(timeIntervalSince1970: 1000), late = Date(timeIntervalSince1970: 2000)
        #expect(SyncRules.decide(localChanged: false, remoteChanged: false, localModified: early, remoteModified: late,
                                 isProtected: false) == .nothing)
        #expect(SyncRules.decide(localChanged: true, remoteChanged: false, localModified: early, remoteModified: late,
                                 isProtected: true) == .push)
        #expect(SyncRules.decide(localChanged: false, remoteChanged: true, localModified: early, remoteModified: late,
                                 isProtected: false) == .pull)
        #expect(SyncRules.decide(localChanged: true, remoteChanged: true, localModified: early, remoteModified: late,
                                 isProtected: false) == .pullNewer)
        #expect(SyncRules.decide(localChanged: true, remoteChanged: true, localModified: late, remoteModified: early,
                                 isProtected: false) == .pushNewer)
        #expect(SyncRules.decide(localChanged: true, remoteChanged: true, localModified: late, remoteModified: early,
                                 isProtected: true) == .ask)
    }

    @Test func duplicatesNeedSameTitleAndCloseStart() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SyncRules.looksSame("Dentist", t, "dentist", t + 240))
        #expect(!SyncRules.looksSame("Dentist", t, "Dentist", t + 600))
        #expect(!SyncRules.looksSame("Dentist", t, "Doctor", t))
    }

    @Test func eventsFromOtherZonesShowInLocalTime() throws {
        // Made in UTC: 09:00 UTC on 15 Jan 2027 is 11:00 in Jerusalem (winter, +2).
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let winter = try #require(utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 9)))
        #expect(WallClock.key(for: winter, zoneID: "Asia/Jerusalem") == "2027-01-15")
        #expect(WallClock.minute(of: winter, zoneID: "Asia/Jerusalem") == 11 * 60)
        // Made in New York: 10:00 there on 1 Jul 2027 is 17:00 in Jerusalem (both on summer time).
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let summer = try #require(ny.date(from: DateComponents(year: 2027, month: 7, day: 1, hour: 10)))
        #expect(WallClock.minute(of: summer, zoneID: "Asia/Jerusalem") == 17 * 60)
        // Late evening in New York is already the next day here.
        let late = try #require(ny.date(from: DateComponents(year: 2027, month: 7, day: 1, hour: 20)))
        #expect(WallClock.key(for: late, zoneID: "Asia/Jerusalem") == "2027-07-02")
    }
}

@Suite("Leave-by")
struct LeaveByTests {
    @Test func leaveTimeIsStartMinusDriveAndBuffer() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let leave = LeaveBy.leaveAt(start: start, driveMinutes: 25, bufferMinutes: 10)
        #expect(start.timeIntervalSince(leave) == 35 * 60)
        #expect(LeaveBy.busyBefore(driveMinutes: 25, bufferMinutes: 10) == 35)
        #expect(LeaveBy.busyBefore(driveMinutes: nil, bufferMinutes: 10) == 0)
    }

    @Test func spokenLineSaysWhenItsAnEstimate() {
        #expect(LeaveBy.line(title: "Dentist", driveMinutes: 25, isEstimate: false)
                == "Leave for Dentist now. About 25 minutes' drive.")
        #expect(LeaveBy.line(title: "Dentist", driveMinutes: 25, isEstimate: true).contains("last estimate"))
    }

    @Test func havingToDriveRaisesTheLevelOneStep() {
        let plain = ImportanceRules.evaluate(ImportanceSignals(title: "Haircut", categoryID: "other"))
        let driving = ImportanceRules.evaluate(ImportanceSignals(title: "Haircut", categoryID: "other", hasLocation: true))
        #expect(plain.level == .normal)
        #expect(driving.level == .important && driving.reason == "you have to get there")
        // Never past Important on its own.
        let both = ImportanceRules.evaluate(ImportanceSignals(title: "Haircut", categoryID: "other", isFixed: true,
                                                              hasLocation: true))
        #expect(both.level == .important)
    }
}

@Suite("Reply times")
struct ReplyTimesTests {
    let rules = ReplyTimes.Rules(wake: 7 * 60, bed: 23 * 60)   // offers between 9:00 and 21:00

    @Test func windowsAvoidSleepBuffersAndCriticalEvents() {
        let days = [
            ReplyTimes.DayInput(key: "d0", busy: []),
            ReplyTimes.DayInput(key: "d1", busy: [.init(start: 10 * 60, end: 11 * 60),
                                                  .init(start: 15 * 60, end: 16 * 60, isCritical: true)]),
        ]
        let windows = ReplyTimes.windows(days: days, now: 18 * 60, rules: rules)
        // Today: nothing before 20:00 (2 hours from now), and nothing after 21:00 → one hour left.
        #expect(windows.first == .init(key: "d0", start: 20 * 60, end: 21 * 60))
        // Tomorrow: 9:00–9:50, 11:30 (buffer, rounded) – 14:00 (an hour clear of the exam), 17:00–21:00.
        let tomorrow = windows.filter { $0.key == "d1" }
        #expect(tomorrow == [.init(key: "d1", start: 11 * 60 + 30, end: 14 * 60),
                             .init(key: "d1", start: 17 * 60, end: 21 * 60)])
    }

    @Test func threeTimesSpreadOverDays() {
        let windows = [ReplyTimes.Window(key: "d1", start: 9 * 60, end: 21 * 60),
                       ReplyTimes.Window(key: "d2", start: 9 * 60, end: 21 * 60)]
        let picks = ReplyTimes.pickThree(windows)
        #expect(picks.count == 3)
        #expect(Set(picks.map(\.key)) == ["d1", "d2"])
        // Two on the same day are at least 2 hours apart.
        let sameDay = picks.filter { $0.key == "d1" }.map(\.start)
        #expect(sameDay.count < 2 || abs(sameDay[0] - sameDay[1]) >= 120)
    }

    @Test func takingAnOfferedTimeIsNoticed() {
        let offered: [(key: String, start: Minute)] = [("d1", 18 * 60), ("d2", 9 * 60)]
        let busy = ["d1": [ReplyTimes.Busy(start: 18 * 60 + 30, end: 19 * 60)]]
        let taken = ReplyTimes.taken(offered, busy: busy)
        #expect(taken.count == 1 && taken[0].key == "d1")
    }
}

@Suite struct WallClockShortcut {
    /// The careful way, without the shortcut or anything remembered.
    private func slow(_ key: String, _ minute: Int, _ zone: String) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        let p = key.split(separator: "-").compactMap { Int($0) }
        let start = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))!
        let offset = Int((Double(minute) / 1440).rounded(.down)), inDay = minute - offset * 1440
        var c = cal.dateComponents([.year, .month, .day], from: cal.date(byAdding: .day, value: offset, to: start)!)
        c.hour = inDay / 60
        c.minute = inDay % 60
        return cal.nextDate(after: cal.date(byAdding: .day, value: offset, to: start)!.addingTimeInterval(-1), matching: c,
                            matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first, direction: .forward)
    }

    /// Cairo and Beirut change at midnight, Lord Howe by half an hour.
    @Test(arguments: ["Asia/Jerusalem", "America/New_York", "Africa/Cairo", "Asia/Beirut", "Australia/Lord_Howe", "UTC"])
    func sameAsTheCarefulWay(zone: String) throws {
        var key = "2026-01-01"
        for _ in 0..<730 {
            for minute in [0, 30, 60, 119, 120, 150, 180, 540, 1439, 1470, -30] {
                #expect(WallClock.date(dayKey: key, minute: minute, zoneID: zone) == slow(key, minute, zone), "\(zone) \(key) \(minute)")
            }
            key = try #require(WallClock.key(key, plusDays: 1, zoneID: zone))
        }
        #expect(key == "2028-01-01")
    }
}
