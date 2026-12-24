// Compiled into the app, its notification and the Mac app.
import SwiftUI
import SwapEngine

/// "Do these times work for you?" with a switch for each, and the message they'd make.
struct ClashTimes: View {
    @Binding var offer: ClashOffer

    var body: some View {
        ForEach($offer.times) { $time in
            Toggle(isOn: $time.isOn) { Text(Self.text(time, zoneID: offer.zoneID)) }
        }
        if offer.ranOut || offer.times.isEmpty {
            Text(offer.times.isEmpty ? "Nothing else is free in the next 7 days." : "No other free times in the next 7 days.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Text(offer.isReady ? "\(offer.inWhatsApp == true ? "Reply" : "Send emails"): “\(offer.message)”"
             : "The ones you turned off are swapped for other free times. You see those before anything is sent.")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func text(_ time: ClashOffer.Time, zoneID: String) -> String {
        guard let date = WallClock.date(dayKey: time.key, minute: time.start, zoneID: zoneID) else { return time.id }
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.abbreviated).hour().minute()
        style.timeZone = TimeZone(identifier: zoneID) ?? .current
        return date.formatted(style)
    }
}
