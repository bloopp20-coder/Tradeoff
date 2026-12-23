import SwiftUI
import SwiftData
import SwapEngine
import UserNotifications

struct SettingsScreen: View {
    @AppStorage("endOfDay") private var endOfDay = 23 * 60
    @AppStorage("graceMinutes") private var graceMinutes = 10
    @AppStorage("remindersOn") private var remindersOn = true
    @AppStorage(AlarmScheduler.settingKey) private var wakeAlarm = false
    @AppStorage(SpokenSounds.settingKey) private var speakNotifications = true
    @State private var alarmDenied = false
    @Query(sort: \ReminderRule.createdAt) private var learnedRules: [ReminderRule]
    @AppStorage("checkInsOn") private var checkInsOn = true
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission: UNAuthorizationStatus = .notDetermined
    @AppStorage(CalendarSync.settingKey) private var showCalendar = false
    @AppStorage(VoiceAnswer.askAloudKey) private var askAloud = true
    @AppStorage(NotificationScheduler.autoMoveKey) private var autoMove = true
    @AppStorage(WidgetBridge.liveActivityKey) private var liveActivity = true
    @AppStorage(EveningReview.settingKey) private var eveningReview = true
    @State private var hasSampleHistory = false
    @State private var calendarDenied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Day ends at", selection: $endOfDay) {
                        ForEach(Array(stride(from: 18 * 60, through: 23 * 60 + 30, by: 30)), id: \.self) { minute in
                            Text(TimeFormat.time(minute)).tag(minute)
                        }
                    }
                    Stepper("Check in \(graceMinutes) min after a missed start", value: $graceMinutes, in: 1...30)
                } header: {
                    Text("Day")
                } footer: {
                    Text("Swaps never schedule anything after the end of your day.")
                }

                Section {
                    if permission == .denied {
                        Button {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Notifications are off. Turn them on in Settings", systemImage: "bell.slash")
                        }
                    }
                    Toggle("Reminders", isOn: $remindersOn)
                    Toggle(isOn: $speakNotifications) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Say them out loud")
                            Text("Important ones ask “Homework. Did you start?” even when locked. Tap to answer by voice. Silent mode only vibrates.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: Binding(get: { wakeAlarm }, set: { on in
                        if on {
                            Task {
                                let granted = await AlarmScheduler.requestAccess()
                                wakeAlarm = granted
                                alarmDenied = !granted
                            }
                        } else {
                            wakeAlarm = false
                        }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Wake-up alarm")
                            Text("A real alarm for Wake up. Rings in silent mode and Focus.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if alarmDenied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        } label: {
                            Label("Alarms are blocked. Allow them in Settings", systemImage: "alarm.waves.left.and.right")
                        }
                    }
                    Toggle("Nudge me to start", isOn: $checkInsOn)
                    Toggle("Move missed tasks automatically", isOn: $autoMove)
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Tradeoff decides how much to remind you about each task, and shows why when you open it. Exams and tests: 30 and 10 min before, at the start, and up to 3 nudges if you haven't started. Classes, meetings and fixed tasks: at the start and one nudge. Most tasks: once. Sleep, free time and meals: never. To change one, open it and tap its reminder line, or hold a notification and tap “Stop reminding me about this”.")
                }

                if !learnedRules.isEmpty {
                    Section {
                        ForEach(learnedRules) { rule in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.scope == "category" ? "All \(rule.label) tasks" : rule.label)
                                Text(rule.level.promise).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { learnedRules[$0] }.forEach(context.delete)
                            try? context.save()
                        }
                    } header: {
                        Text("What you taught Tradeoff")
                    } footer: {
                        Text("Swipe left to forget one. Exams and your wake-up are never silenced by a rule about a whole category.")
                    }
                }

                Section {
                    Toggle("Ask out loud and listen", isOn: $askAloud)
                } header: {
                    Text("Voice check-in")
                } footer: {
                    Text("Tap a spoken check-in and Tradeoff opens already listening: say “yes”, “not yet”, “I'm gaming” or “stop reminding me”. During a class or test, questions arrive silently and are asked when it ends. Speech is understood on this iPhone only.")
                }

                Section {
                    Toggle("Review my day at Wind down", isOn: $eveningReview)
                } header: {
                    Text("Evening review")
                } footer: {
                    Text("When Wind down starts, you get a notification and a card on the timeline: see what got done, and move what didn't happen to tomorrow in one tap.")
                }

                Section {
                    Toggle("Show the current task", isOn: $liveActivity)
                } header: {
                    Text("Lock Screen")
                } footer: {
                    Text("While a task is on, the Lock Screen and Dynamic Island show it with a countdown and Started / 10 more min buttons. Siri works too: say “I started in Tradeoff”, “Not yet in Tradeoff” or “What's next in Tradeoff”. To use the Action button, pick Controls › I started my task. For the Home Screen, add the “Now & next” widget: touch and hold the Home Screen, tap Edit › Add Widget, and search Tradeoff.")
                }

                Section {
                    NavigationLink {
                        ConnectionsScreen()
                    } label: {
                        LabeledContent {
                            if AppState.shared.syncReviewCount + ReplyOutbox.shared.waiting.count > 0 {
                                Text("\(AppState.shared.syncReviewCount + ReplyOutbox.shared.waiting.count) waiting").foregroundStyle(.orange)
                            } else {
                                Text(HubSync.isLinked ? "Linked" : "Not linked")
                            }
                        } label: {
                            Label("Connections", systemImage: "link")
                        }
                    }
                } footer: {
                    Text("Sync with a Tradeoff calendar in Google, and see replies waiting to be sent.")
                }

                LeaveBySettings()

                Section {
                    Toggle("Show Calendar events", isOn: $showCalendar)
                    if calendarDenied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        } label: {
                            Label("Calendar access is off. Allow it in Settings", systemImage: "calendar.badge.exclamationmark")
                        }
                    }
                } header: {
                    Text("Calendar")
                } footer: {
                    Text("Events from your other calendars appear on your timeline as fixed tasks, so swaps plan around them. Tradeoff never changes them; edit them in the Calendar app.")
                }

                Section {
                    ForEach(CategoryLibrary.app.categories) { category in
                        HStack(spacing: 12) {
                            Image(systemName: CategoryStyle.icon(for: category.id))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(CategoryStyle.color(for: category.id).color, in: Circle())
                            Text(category.name)
                            Spacer()
                        }
                    }
                } header: {
                    Text("Categories")
                } footer: {
                    Text("Every task can trade time with a missed one, except tasks marked Fixed time (like Wake up and Wind down).")
                }

                Section {
                    Button { UserDefaults.standard.set(false, forKey: "onboarded") } label: {
                        Label("Show the intro again", systemImage: "sparkles")
                    }
                    Button {
                        makeTestMissedTask()
                    } label: {
                        Label("Create a test missed task", systemImage: "exclamationmark.bubble")
                    }
                    Button {
                        AppState.shared.reviewDayKey = DayKey.key(for: .now)
                    } label: {
                        Label("Open today's evening review", systemImage: "moon.stars")
                    }
                    Button {
                        if hasSampleHistory { SampleHistory.remove(in: context) } else { SampleHistory.add(in: context) }
                        hasSampleHistory = SampleHistory.exists(in: context)
                    } label: {
                        Label(hasSampleHistory ? "Remove sample history" : "Add sample history",
                              systemImage: "chart.bar.doc.horizontal")
                    }
                    NavigationLink {
                        SwapHarnessView()
                    } label: {
                        Label("Swap engine test bench", systemImage: "hammer.fill")
                    }
                    Button {
                        let sent = Date.now.formatted(.verbatim("\(day: .twoDigits)/\(month: .twoDigits)/\(year: .defaultDigits), \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):00", timeZone: .current, calendar: .current))
                        SharedInbox.add(text: "[\(sent)] Dana: Can we meet tomorrow at 16:00?", image: nil)
                        AppState.shared.sharedMessage = SharedInbox.all().first
                    } label: {
                        Label("Add sample shared message", systemImage: "bubble.left")
                    }
                    if HubSync.isLinked {
                        Button {
                            HubSync.addSampleGmailEvents()
                            HubSync.sync(in: context)
                        } label: {
                            Label("Add sample Gmail events", systemImage: "envelope.badge")
                        }
                    }
                } header: {
                    Text("Developer")
                } footer: {
                    Text("The test task adds \"Homework\" that started \(graceMinutes + 5) min ago and \"Gaming\" at 8:00 PM today. Sample history fills the last three weeks so you can see Patterns on the History tab; remove it again with the same button.")
                }

                Section {
                    Label("Everything stays on this iPhone, unless you link a calendar in Connections or send a reply yourself. If you turned on email invites, a script in your own Google account sends your answers and replies to clashes. Drive times and place searches ask Apple Maps.", systemImage: "lock.shield.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .task(id: scenePhase) { permission = await NotificationScheduler.authorizationStatus() }
            .task { hasSampleHistory = SampleHistory.exists(in: context) }
            .onChange(of: [remindersOn, checkInsOn, autoMove, liveActivity, eveningReview, wakeAlarm, speakNotifications]) { NotificationScheduler.reschedule(in: context) }
            .onChange(of: graceMinutes) { NotificationScheduler.reschedule(in: context) }
            .onChange(of: showCalendar) { _, on in
                Task {
                    if on { calendarDenied = !(await CalendarSync.requestAccess()) }
                    let today = AppClock.calendar.startOfDay(for: .now)
                    let days = (-7..<21).compactMap { AppClock.calendar.date(byAdding: .day, value: $0, to: today) }
                    CalendarSync.sync(days: days, in: context)
                    try? context.save()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.canvas)
        }
    }

    /// Sets up a missed task right now so the check-in can be tried without waiting.
    private func makeTestMissedTask() {
        let now = TimeFormat.minuteOfDay(.now)
        let key = DayKey.key(for: .now)
        RoutineApplier.ensureMaterialized(.now, in: context)
        let homework = TaskDraft(title: "Homework", icon: "pencil",
                                 colorName: CategoryStyle.color(for: "study").rawValue,
                                 start: max(0, now - graceMinutes - 5), duration: 60, categoryID: "study",
                                 importanceOverride: .important)
        let item = TaskItem(dayKey: key, draft: homework)
        context.insert(item)
        if now < 20 * 60 {
            let gaming = TaskDraft(title: "Gaming", icon: "gamecontroller.fill",
                                   colorName: TaskColor.purple.rawValue,
                                   start: 20 * 60, duration: 60, categoryID: "free")
            context.insert(TaskItem(dayKey: key, draft: gaming))
        }
        try? context.save()
        AppState.shared.showTimeline += 1
    }
}
