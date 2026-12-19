/// Fake days for tests and the debug screen.
public enum SampleDays {
    public struct Sample: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var day: Day
    }

    public static let all: [Sample] = [
        Sample(id: "school", name: "School day", day: schoolDay),
        Sample(id: "weekend", name: "Weekend (shifting)", day: weekend),
        Sample(id: "tight", name: "Tight evening (overflow)", day: tightEvening),
    ]

    /// The classic case: homework at 4 PM, gaming at 8 PM.
    public static let schoolDay = Day(blocks: [
        Block(id: "breakfast", title: "Breakfast", categoryID: "meals", start: Clock.at(7), duration: 30, priority: 6),
        Block(id: "school", title: "School", categoryID: "class", start: Clock.at(8), duration: 7 * 60, isHard: true, priority: 10),
        Block(id: "snack", title: "Snack", categoryID: "meals", start: Clock.at(15, 30), duration: 30, priority: 3),
        Block(id: "homework", title: "Homework", categoryID: "homework", start: Clock.at(16), duration: 60, priority: 8),
        Block(id: "exercise", title: "Exercise", categoryID: "exercise", start: Clock.at(17), duration: 60, priority: 5),
        Block(id: "dinner", title: "Family dinner", categoryID: "meals", start: Clock.at(18, 30), duration: 45, isHard: true, priority: 9),
        Block(id: "gaming", title: "Gaming", categoryID: "gaming", start: Clock.at(20), duration: 60, priority: 2),
        Block(id: "free", title: "Free time", categoryID: "free", start: Clock.at(21), duration: 60, priority: 1),
        Block(id: "sleep", title: "Sleep", categoryID: "sleep", start: Clock.at(22, 30), duration: 8 * 60, isHard: true, priority: 10),
    ], endOfDay: Clock.at(22, 30))

    public static let weekend = Day(blocks: [
        Block(id: "w-free", title: "Lazy morning", categoryID: "free", start: Clock.at(10), duration: 60, priority: 1),
        Block(id: "w-study", title: "Study for test", categoryID: "study", start: Clock.at(11), duration: 90, priority: 8),
        Block(id: "w-lunch", title: "Lunch", categoryID: "meals", start: Clock.at(13), duration: 45, isHard: true, priority: 7),
        Block(id: "w-gym", title: "Gym", categoryID: "exercise", start: Clock.at(14), duration: 60, priority: 5),
        Block(id: "w-gaming", title: "Gaming with friends", categoryID: "gaming", start: Clock.at(16), duration: 120, priority: 3),
        Block(id: "w-dinner", title: "Dinner", categoryID: "meals", start: Clock.at(19), duration: 60, isHard: true, priority: 7),
        Block(id: "w-free2", title: "Movie", categoryID: "free", start: Clock.at(20, 30), duration: 90, priority: 2),
    ], endOfDay: Clock.at(23))

    public static let tightEvening = Day(blocks: [
        Block(id: "t-homework", title: "Big project", categoryID: "homework", start: Clock.at(18), duration: 120, priority: 9),
        Block(id: "t-dinner", title: "Dinner", categoryID: "meals", start: Clock.at(20), duration: 30, isHard: true, priority: 8),
        Block(id: "t-reading", title: "Reading", categoryID: "study", start: Clock.at(20, 30), duration: 30, priority: 6),
        Block(id: "t-gaming", title: "Gaming", categoryID: "gaming", start: Clock.at(21), duration: 30, priority: 2),
        Block(id: "t-free", title: "Free time", categoryID: "free", start: Clock.at(21, 30), duration: 30, priority: 1),
    ], endOfDay: Clock.at(22))
}
