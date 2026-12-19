public struct CategoryLibrary: Sendable, Hashable, Codable {
    public var categories: [Category]

    public init(categories: [Category]) {
        self.categories = categories
    }

    public func category(id: String) -> Category? {
        categories.first { $0.id == id }
    }

    public func isFlexible(_ categoryID: String) -> Bool {
        category(id: categoryID)?.isFlexible ?? false
    }

    public func name(of categoryID: String) -> String {
        category(id: categoryID)?.name ?? categoryID
    }

    public static let standard = CategoryLibrary(categories: [
        Category(id: "class", name: "Class",
                 aliases: ["class", "school", "lecture", "formation"],
                 isFlexible: false),
        Category(id: "study", name: "Study",
                 aliases: ["study", "studying", "revising", "revision", "reading", "learning"],
                 isFlexible: false),
        Category(id: "homework", name: "Homework",
                 aliases: ["homework", "assignment", "essay", "worksheet", "problem set"],
                 isFlexible: false),
        Category(id: "free", name: "Free time",
                 aliases: ["free time", "chilling", "chill", "relaxing", "resting", "hanging out",
                           "scrolling", "tiktok", "youtube", "watching", "nothing"],
                 isFlexible: true),
        Category(id: "gaming", name: "Gaming",
                 aliases: ["video games", "video game", "gaming", "games", "game", "playing",
                           "playstation", "ps5", "xbox", "nintendo", "switch", "fortnite", "minecraft"],
                 isFlexible: true),
        Category(id: "exercise", name: "Exercise",
                 aliases: ["exercise", "exercising", "working out", "workout", "gym", "running",
                           "training", "sports"],
                 isFlexible: false),
        Category(id: "meals", name: "Meals",
                 aliases: ["eating", "breakfast", "lunch", "dinner", "meal", "snack", "food"],
                 isFlexible: false),
        Category(id: "sleep", name: "Sleep",
                 aliases: ["sleeping", "sleep", "nap", "napping", "in bed"],
                 isFlexible: false),
        Category(id: "other", name: "Other", aliases: [], isFlexible: false),
    ])

    /// The app's categories. Every category is flexible: any task can trade time with a missed one.
    /// Only tasks marked "fixed time" (like waking up or winding down) never move.
    public static let app = CategoryLibrary(categories: [
        Category(id: "study", name: "Study",
                 aliases: ["study", "studying", "homework", "assignment", "essay", "worksheet", "problem set",
                           "revising", "revision", "reading", "learning", "exam prep"],
                 isFlexible: true),
        Category(id: "class", name: "Class",
                 aliases: ["class", "school", "lecture", "lesson", "formation"],
                 isFlexible: true),
        Category(id: "work", name: "Work",
                 aliases: ["work", "working", "job", "shift", "meeting", "coding", "project"],
                 isFlexible: true),
        Category(id: "free", name: "Free time",
                 aliases: ["free time", "chilling", "chill", "relaxing", "resting", "hanging out", "scrolling",
                           "tiktok", "youtube", "watching", "nothing", "video games", "video game", "gaming",
                           "games", "game", "playing", "playstation", "ps5", "xbox", "nintendo", "switch",
                           "fortnite", "minecraft", "netflix", "tv"],
                 isFlexible: true),
        Category(id: "exercise", name: "Exercise",
                 aliases: ["exercise", "exercising", "working out", "workout", "gym", "running", "training",
                           "sports"],
                 isFlexible: true),
        Category(id: "meals", name: "Meals",
                 aliases: ["eating", "breakfast", "lunch", "dinner", "meal", "snack", "food", "cooking"],
                 isFlexible: true),
        Category(id: "chores", name: "Chores",
                 aliases: ["chores", "cleaning", "tidying", "laundry", "shopping", "errands"],
                 isFlexible: true),
        Category(id: "sleep", name: "Sleep",
                 aliases: ["sleeping", "sleep", "nap", "napping", "in bed"],
                 isFlexible: true),
        Category(id: "other", name: "Other", aliases: [], isFlexible: true),
    ])
}
