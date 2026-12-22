import SwiftUI
import SwiftData
import UserNotifications
import AVFoundation
import Speech
import EventKit

/// First launch: what Tradeoff does, then each permission with the reason it's needed.
/// Every permission can be skipped; the app still works with taps.
struct OnboardingView: View {
    let onFinish: () -> Void

    @Environment(\.modelContext) private var context
    @State private var page = 0
    @State private var notificationsGranted: Bool?
    @State private var voiceGranted: Bool?
    @State private var calendarGranted: Bool?
    @AppStorage(CalendarSync.settingKey) private var showCalendar = false

    private let pageCount = 5

    var body: some View {
        VStack(spacing: 0) {
            // A plain switch, not a paging TabView: a paging TabView doesn't reliably follow a
            // selection changed from code, so the dots moved but the page didn't.
            ZStack {
                switch page {
                case 0: welcome
                case 1: howItWorks
                case 2: notifications
                case 3: voice
                default: calendar
                }
            }
            .id(page)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            .animation(.snappy, value: page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 6) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Color.brand : Color.primary.opacity(0.15))
                        .frame(width: index == page ? 18 : 6, height: 6)
                }
            }
            .animation(.snappy, value: page)
            .padding(.bottom, 18)
        }
        .background(Color.canvas.ignoresSafeArea())
    }

    // MARK: Pages

    private var welcome: some View {
        OnboardingPage(icon: "square.stack.3d.up.fill", title: "Plan your day.\nActually do it.",
                       text: "Tradeoff is a day planner that checks in when a task doesn't start, and trades the time fairly when you're doing something else.") {
            primary("Get started") { page = 1 }
        }
    }

    private var howItWorks: some View {
        OnboardingPage(icon: "arrow.left.arrow.right", title: "How it works", text: nil) {
            VStack(alignment: .leading, spacing: 18) {
                step("calendar.day.timeline.left", "Plan blocks", "Drag tasks on your timeline, or use routines for every day.")
                step("bell.badge", "It asks if you started", "A few minutes in, Tradeoff asks. One tap: yes, not yet, or something else.")
                step("arrow.triangle.swap", "It trades the time", "Gaming instead of homework? Homework moves to later, and time comes from something flexible.")
                step("lock.shield", "Everything stays on your iPhone", "No account, no internet, no tracking.")
            }
            .padding(.bottom, 24)
            primary("Next") { page = 2 }
        }
    }

    private var notifications: some View {
        OnboardingPage(icon: "bell.badge.fill", title: "Notifications",
                       text: "So Tradeoff can remind you when a task starts and ask “Did you start?” when it hasn't, even when the app is closed. They're scheduled on your iPhone; nothing is sent from a server.") {
            permissionButtons(granted: notificationsGranted, allowTitle: "Allow notifications") {
                notificationsGranted = (try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
                NotificationScheduler.reschedule(in: context)
            } next: { page = 3 }
        }
    }

    private var voice: some View {
        OnboardingPage(icon: "waveform", title: "Answer by voice",
                       text: "When you choose to answer a check-in by voice, Tradeoff needs the microphone to hear you and speech recognition to turn your words into text. Speech is recognized on this iPhone only; audio never leaves it. iOS will say speech data may be sent to Apple, but Tradeoff turns that off.") {
            permissionButtons(granted: voiceGranted, allowTitle: "Allow microphone & speech") {
                voiceGranted = await VoiceListener().authorize()
            } next: { page = 4 }
        }
    }

    private var calendar: some View {
        OnboardingPage(icon: "calendar", title: "Your calendar (optional)",
                       text: "Show events from the Calendar app on your timeline as fixed tasks, so trades plan around them. Tradeoff only reads them, and they stay on your iPhone.") {
            if calendarGranted == nil {
                primary("Show my calendar") {
                    Task {
                        calendarGranted = await CalendarSync.requestAccess()
                        showCalendar = calendarGranted == true
                        if showCalendar {
                            let today = AppClock.calendar.startOfDay(for: .now)
                            let days = (-7..<21).compactMap { AppClock.calendar.date(byAdding: .day, value: $0, to: today) }
                            CalendarSync.sync(days: days, in: context)
                            try? context.save()
                        }
                    }
                }
                secondary("Not now") { onFinish() }
            } else {
                statusLine(granted: calendarGranted == true)
                primary("Start planning") { onFinish() }
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private func permissionButtons(granted: Bool?, allowTitle: String, request: @escaping () async -> Void,
                                   next: @escaping () -> Void) -> some View {
        if granted == nil {
            primary(allowTitle) { Task { await request() } }
            secondary("Not now") { next() }
        } else {
            statusLine(granted: granted == true)
            primary("Next") { next() }
        }
    }

    private func statusLine(granted: Bool) -> some View {
        Label(granted ? "Allowed" : "Not allowed. You can turn it on later in Settings › Tradeoff.",
              systemImage: granted ? "checkmark.circle.fill" : "info.circle")
            .font(.subheadline)
            .foregroundStyle(granted ? Color.brand : .secondary)
            .padding(.bottom, 12)
    }

    private func step(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.brand)
                .frame(width: 40, height: 40)
                .background(Color.brand.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.onBrand)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(Color.brand, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }
}

private struct OnboardingPage<Actions: View>: View {
    let icon: String
    let title: String
    let text: String?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 40)
            Image(systemName: icon)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Color.onBrand)
                .frame(width: 72, height: 72)
                .background(Color.brand, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.bottom, 26)
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            if let text {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 30)
            actions()
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
    }
}
