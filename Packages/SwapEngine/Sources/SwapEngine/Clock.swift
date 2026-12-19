public enum Clock {
    /// `Clock.at(16, 30)` → 990.
    public static func at(_ hour: Int, _ minute: Int = 0) -> Minute {
        hour * 60 + minute
    }

    /// 990 → "4:30 PM".
    public static func format(_ minute: Minute) -> String {
        let total = ((minute % 1440) + 1440) % 1440
        let h24 = total / 60
        let mm = total % 60
        var h = h24 % 12
        if h == 0 { h = 12 }
        let suffix = h24 < 12 ? "AM" : "PM"
        return "\(h):\(mm < 10 ? "0" : "")\(mm) \(suffix)"
    }
}
