/// Tracks which minutes of the day are taken and finds free room.
/// End of day is modelled as an occupied range that runs to `horizon`,
/// so anything that cannot fit lands at or after `endOfDay`.
struct Placer {
    static let horizon: Minute = Int.max / 4

    private(set) var occupied: [Range<Minute>] = []
    let endOfDay: Minute

    init(endOfDay: Minute) {
        self.endOfDay = endOfDay
        occupy(endOfDay..<Placer.horizon)
    }

    mutating func occupy(_ range: Range<Minute>) {
        guard !range.isEmpty else { return }
        let index = occupied.firstIndex { $0.lowerBound > range.lowerBound } ?? occupied.endIndex
        occupied.insert(range, at: index)
    }

    /// Earliest start `>= from` where `duration` minutes are free.
    /// A result `>= endOfDay` means it does not fit today.
    func firstFit(from: Minute, duration: Minute) -> Minute {
        var t = from
        for range in occupied {
            if range.upperBound <= t { continue }
            if range.lowerBound >= t + duration { break }
            t = max(t, range.upperBound)
        }
        return t
    }

    /// The first occupied minute at or after `t` (returns `t` if `t` itself is taken).
    func freeUntil(_ t: Minute) -> Minute {
        var result = Placer.horizon
        for range in occupied {
            if range.contains(t) { return t }
            if range.lowerBound > t { result = min(result, range.lowerBound) }
        }
        return result
    }
}
