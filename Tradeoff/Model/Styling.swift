import SwiftUI
import os
import SwapEngine

/// Task colors: soft, slightly muted tones that sit quietly on the canvas.
/// Case names are stored in the database, so they stay fixed even though the tones changed.
enum TaskColor: String, CaseIterable, Codable, Identifiable {
    case coral, orange, yellow, green, teal, blue, indigo, purple, pink, gray

    var id: String { rawValue }

    /// Same values as `color`, for the widget and Live Activity.
    var hex: UInt32 {
        switch self {
        case .coral: 0xE27D6A
        case .orange: 0xEBA25E
        case .yellow: 0xDDBB5E
        case .green: 0x86B396
        case .teal: 0x6AAFAA
        case .blue: 0x7EA3D6
        case .indigo: 0x8088D8
        case .purple: 0xA98FD1
        case .pink: 0xDB8FA6
        case .gray: 0x9C9FA6
        }
    }

    var color: Color {
        switch self {
        case .coral: Color(hex: 0xE27D6A)   // clay
        case .orange: Color(hex: 0xEBA25E)  // apricot
        case .yellow: Color(hex: 0xDDBB5E)  // sand
        case .green: Color(hex: 0x86B396)   // sage
        case .teal: Color(hex: 0x6AAFAA)    // eucalyptus
        case .blue: Color(hex: 0x7EA3D6)    // sky
        case .indigo: Color(hex: 0x8088D8)  // periwinkle
        case .purple: Color(hex: 0xA98FD1)  // lavender
        case .pink: Color(hex: 0xDB8FA6)    // rose
        case .gray: Color(hex: 0x9C9FA6)    // slate
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    /// Light/dark pair.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    /// The one accent: a calm ink-indigo.
    static let brand = Color(light: 0x4C56C9, dark: 0x9AA1F2)
    /// Text and icons drawn on top of the accent.
    static let onBrand = Color(light: 0xFFFFFF, dark: 0x16163A)
    /// Page background: warm paper in light mode, soft black in dark mode.
    static let canvas = Color(light: 0xF7F6F3, dark: 0x0E0E10)
    /// Cards and controls that sit on the canvas.
    static let surface = Color(light: 0xFFFFFF, dark: 0x1A1A1D)
    /// Hairlines, tracks and empty chips.
    static let hairline = Color.primary.opacity(0.07)
}

/// Default look for each category, so picking a category fills in icon and color.
enum CategoryStyle {
    static func icon(for categoryID: String) -> String {
        switch categoryID {
        case "class": "building.columns.fill"
        case "study": "book.fill"
        case "work": "laptopcomputer"
        case "free": "sofa.fill"
        case "exercise": "figure.run"
        case "meals": "fork.knife"
        case "chores": "house.fill"
        case "sleep": "moon.fill"
        default: "circle.fill"
        }
    }

    static func color(for categoryID: String) -> TaskColor {
        switch categoryID {
        case "class": .indigo
        case "study": .teal
        case "work": .blue
        case "free": .green
        case "exercise": .orange
        case "meals": .yellow
        case "chores": .pink
        case "sleep": .purple
        default: .coral
        }
    }

    static let icons = [
        "alarm.fill", "sun.max.fill", "moon.fill", "bed.double.fill", "cup.and.saucer.fill", "fork.knife",
        "book.fill", "pencil", "graduationcap.fill", "building.columns.fill", "laptopcomputer", "doc.text.fill",
        "gamecontroller.fill", "tv.fill", "sofa.fill", "music.note", "headphones", "paintbrush.fill",
        "figure.run", "dumbbell.fill", "bicycle", "figure.walk", "sportscourt.fill", "heart.fill",
        "cart.fill", "car.fill", "bus.fill", "house.fill", "shower.fill", "pills.fill",
        "phone.fill", "envelope.fill", "at", "person.2.fill", "briefcase.fill", "star.fill",
        "flag.fill", "leaf.fill", "pawprint.fill", "circle.fill",
    ]
}

enum TimeFormat {
    private static func date(for minute: Int) -> Date {
        let base = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        return base.addingTimeInterval(TimeInterval(((minute % 1440) + 1440) % 1440 * 60))
    }

    /// "4:30 PM" or "16:30", following the phone's 12/24-hour setting.
    static func time(_ minute: Int) -> String {
        if let known = known.withLock({ $0[minute] }) { return known }
        let text = date(for: minute).formatted(date: .omitted, time: .shortened)
        known.withLock { $0[minute] = text }
        return text
    }

    /// Every row asks for a few of these each time it's drawn, and working one out is slow.
    private static let known = OSAllocatedUnfairLock(initialState: [Int: String]())

    /// The language or the 12/24-hour setting may have changed.
    static func forget() { known.withLock { $0 = [:] } }

    /// "4:30 – 5:30 PM"-style range.
    static func range(_ start: Int, _ end: Int) -> String {
        "\(time(start)) – \(time(end))"
    }

    /// 90 → "1h 30m", 45 → "45m".
    static func duration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    static func minuteOfDay(_ date: Date) -> Int {
        WallClock.minute(of: date, zoneID: AppClock.zoneID)
    }
}

/// The time zone every task's clock time is in. Asia/Jerusalem unless changed.
enum AppClock {
    static let zoneKey = "homeTimeZone"
    static var zoneID: String { UserDefaults.standard.string(forKey: zoneKey) ?? WallClock.defaultZoneID }
    /// Use this, not `Calendar.current`, for anything about task days and times.
    static var calendar: Calendar { WallClock.calendar(zoneID) }
}

enum DayKey {
    static func key(for date: Date) -> String {
        WallClock.key(for: date, zoneID: AppClock.zoneID)
    }

    static func date(from key: String) -> Date? {
        WallClock.dayStart(key, zoneID: AppClock.zoneID)
    }
}
