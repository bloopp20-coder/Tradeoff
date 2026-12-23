import SwiftUI
import SwiftData
import SwapEngine
import EventKit

enum AppTab: Hashable {
    case timeline, routines, history, settings
}

/// What the task editor sheet should show.
enum EditorRequest: Identifiable {
    case new(date: Date, start: Int)
    case edit(TaskItem)

    var id: String {
        switch self {
        case .new(let date, let start): "new-\(date.timeIntervalSince1970)-\(start)"
        case .edit(let item): item.id.uuidString
        }
    }
}

@MainActor @Observable
final class EditorRouter {
    var request: EditorRequest?
}

/// Which day the evening review is about.
struct ReviewTarget: Identifiable {
    let id: String
}

/// Which reply Shortcuts reported back about.
struct ReplyTarget: Identifiable {
    let id: UUID
}

/// Which task the check-in sheet is about.
struct CheckInTarget: Identifiable {
    let id: UUID
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: AppTab = .timeline
    @AppStorage("onboarded") private var onboarded = false
    @State private var selectedDate = AppClock.calendar.startOfDay(for: .now)
    @State private var router = EditorRouter()
    @State private var appState = AppState.shared
    @State private var rescheduleTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case .timeline: TimelineScreen(selectedDate: $selectedDate)
                case .routines: RoutinesScreen()
                case .history: HistoryScreen()
                case .settings: SettingsScreen()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 66) }

            VStack(spacing: 10) {
                if let record = appState.lastCheckIn {
                    UndoBanner(text: record.summary) {
                        withAnimation(.snappy) { CheckInService.undo(record, in: context) }
                    } onClose: {
                        withAnimation(.snappy) { appState.lastCheckIn = nil }
                    }
                    .task(id: record.id) {
                        try? await Task.sleep(for: .seconds(30))
                        withAnimation(.snappy) { if appState.lastCheckIn?.id == record.id { appState.lastCheckIn = nil } }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                BottomBar(tab: $tab, showPlus: tab == .timeline) {
                    router.request = .new(date: selectedDate, start: suggestedStart())
                }
            }
            .animation(.snappy, value: appState.lastCheckIn?.id)
        }
        .environment(router)
        .sheet(item: $router.request) { request in
            editor(for: request)
        }
        .fullScreenCover(isPresented: Binding(get: { !onboarded }, set: { onboarded = !$0 })) {
            OnboardingView { onboarded = true }
        }
        .sheet(item: reviewBinding) { target in
            ReviewSheet(dayKey: target.id)
        }
        .sheet(item: Binding(get: { appState.sharedMessage }, set: { appState.sharedMessage = $0 }), onDismiss: openSharedMessage) {
            MessageSheet(message: $0)
        }
        .sheet(item: Binding(get: { appState.openReply.map(ReplyTarget.init) }, set: { appState.openReply = $0?.id })) { target in
            NavigationStack {
                Form { ReplyCard(id: target.id) }
                    .navigationTitle("Reply")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { appState.openReply = nil } } }
            }
            .presentationDetents([.medium, .large])
            // Discarded: nothing left to show.
            .onChange(of: ReplyOutbox.shared.reply(target.id) == nil) { _, gone in if gone { appState.openReply = nil } }
        }
        .sheet(item: Binding(get: { appState.openInvite }, set: { next in
            // Swiped away or "Later": it waits in Settings › Connections, and is asked again next time the app starts.
            // Noted before the sheet closes, or `onDismiss` would open the same one again.
            if next == nil, let closed = appState.openInvite { appState.laterInvites.insert(closed.id) }
            appState.openInvite = next
        }), onDismiss: openInvite) {
            InviteSheet(review: $0)
        }
        .onChange(of: appState.syncReviewCount) { openInvite() }
        .onChange(of: appState.laterInvites) { openInvite() }
        .onOpenURL { url in
            // Only Shortcuts' answer about a reply. It can mark that one reply, and nothing else.
            guard let back = ReplyLinks.callback(url),
                  let id = ReplyOutbox.shared.receive(back.outcome, attempt: back.attempt) else { return }
            if !isBusy { appState.openReply = id }
        }
        .sheet(item: checkInBinding, onDismiss: {
            // The next natural moment to ask about an overloaded day.
            OverloadService.checkInClosed(in: context)
        }) { target in
            CheckInSheetLoader(id: target.id, asksFirst: !appState.checkInSkipsQuestion)
                .presentationDetents([.large])
                .interactiveDismissDisabled()   // it has to be answered
        }
        .sheet(isPresented: Binding(get: { appState.showCommands }, set: { appState.showCommands = $0 }), onDismiss: {
            // A command may have filled the day: ask about it now rather than at the next 30-second tick.
            OverloadService.check(in: context, canAsk: canAskOverload)
        }) {
            CommandSheet(listensAtOnce: appState.commandListens)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: Binding(get: { appState.overload.map(OverloadTarget.init) },
                             set: { if $0 == nil { appState.overload = nil } })) { target in
            OverloadSheet(report: target.report)
                .presentationDetents([.large])
        }
        .task {
            // Permissions are asked on the onboarding screens, with the reason for each.
            if onboarded { await NotificationScheduler.requestPermission() }
            NotificationScheduler.reschedule(in: context)
            // While the app is open, tidy up tasks that ran out without being started.
            while !Task.isCancelled {
                openSharedMessage()
                HubSync.fetch()
                openInvite()
                moveMissedTasks()
                askAboutCurrentTask()
                OverloadService.check(in: context, canAsk: canAskOverload)
                if scenePhase == .active { WidgetBridge.refreshLiveActivity(in: context) }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            try? context.save()
            NotificationScheduler.reschedule(in: context)
            if phase == .active {
                HubSync.fetch()
                HubSync.sync(in: context)   // full compare-and-repair on every return
                TravelService.refresh(in: context)
                DriveTracker.shared.resume()
                openSharedMessage()
                openInvite()
                moveMissedTasks()
                askAboutCurrentTask()
            } else if phase == .background {
                HubSync.scheduleBackgroundSync()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            // iOS fetched new data from Google (or another app changed a calendar): pull it in.
            HubSync.sync(in: context)
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            scheduleReschedule()
        }
        .onChange(of: appState.reviewDayKey) { _, key in
            if key != nil { tab = .timeline }
        }
        .onChange(of: appState.showTimeline) {
            tab = .timeline
            askAboutCurrentTask()
        }
        .onChange(of: router.request == nil) { _, closed in
            if closed { try? context.save() }
        }
    }

    private var reviewBinding: Binding<ReviewTarget?> {
        Binding {
            appState.reviewDayKey.map(ReviewTarget.init)
        } set: { newValue in
            appState.reviewDayKey = newValue?.id
        }
    }

    private var checkInBinding: Binding<CheckInTarget?> {
        Binding {
            appState.checkInTaskID.map(CheckInTarget.init)
        } set: { newValue in
            appState.checkInTaskID = newValue?.id
        }
    }

    /// A sheet is already on screen. iOS drops a second one, so everything that asks by itself waits for this.
    private var isBusy: Bool {
        router.request != nil || appState.checkInTaskID != nil || appState.reviewDayKey != nil || appState.showCommands
            || appState.overload != nil || appState.sharedMessage != nil || appState.openReply != nil
            || appState.openInvite != nil
    }

    /// Asks about the next emailed invite, one at a time.
    private func openInvite() {
        guard onboarded, scenePhase == .active, !isBusy else { return }
        guard let invite = HubSync.invites.first(where: { !appState.laterInvites.contains($0.id) }) else { return }
        appState.openInvite = invite
        HubSync.showingHere(invite)
    }

    /// Opens the oldest message you shared, one at a time.
    private func openSharedMessage() {
        guard onboarded, scenePhase == .active, !isBusy else { return }
        appState.sharedMessage = SharedInbox.all().first
    }

    /// Asks "Did you start …?" as soon as a task is past its grace period and not started.
    /// "Not yet" snoozes it for 10 minutes, then it asks again.
    private func askAboutCurrentTask() {
        let on = UserDefaults.standard.object(forKey: "checkInsOn") as? Bool ?? true
        // A check-in asked for while another sheet is showing would be stuck "open" without ever appearing.
        guard on, onboarded, scenePhase == .active, !isBusy else { return }
        if let missed = CheckInService.missedTasks(in: context).first {
            appState.checkInSkipsQuestion = false
            appState.checkInListensAtOnce = false
            appState.checkInTaskID = missed.id
        }
    }

    /// A task whose time ran out without being started gets a new slot by itself, so you never have to
    /// report a miss. You see an Undo banner. A task that's on right now is left for the nudge card.
    private func moveMissedTasks() {
        let autoMove = UserDefaults.standard.object(forKey: NotificationScheduler.autoMoveKey) as? Bool ?? true
        guard autoMove, onboarded, scenePhase == .active, router.request == nil, appState.checkInTaskID == nil,
              appState.sharedMessage == nil, appState.openInvite == nil else { return }
        withAnimation(.snappy) {
            _ = CheckInService.replan(dayKey: DayKey.key(for: .now), in: context, automatic: true)
        }
    }

    /// Saves can come in bursts (dragging, typing); rebuild notifications once things settle.
    private func scheduleReschedule() {
        rescheduleTask?.cancel()
        rescheduleTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            HubSync.sync(in: context)   // push edits made in Tradeoff
            TravelService.refresh(in: context)   // drive times for tasks with a place
            NotificationScheduler.reschedule(in: context)
            ReplyService.warnAboutReplies(in: context)
            OverloadService.check(in: context, canAsk: canAskOverload)
        }
    }

    /// Only when nothing else is on screen: no editor, check-in, review or command sheet.
    private var canAskOverload: Bool {
        onboarded && scenePhase == .active && router.request == nil && appState.checkInTaskID == nil
            && appState.reviewDayKey == nil && !appState.showCommands && appState.sharedMessage == nil && appState.openReply == nil
            && appState.openInvite == nil
    }

    @ViewBuilder
    private func editor(for request: EditorRequest) -> some View {
        switch request {
        case .new(let date, let start):
            let created = ItemBox()
            TaskEditorSheet(draft: .fresh(start: start), date: date, isNew: true,
                            onSave: { newDraft, newDate in
                                RoutineApplier.ensureMaterialized(newDate, in: context)
                                let item = TaskItem(dayKey: DayKey.key(for: newDate), draft: newDraft)
                                context.insert(item)
                                created.item = item
                            },
                            onRepeat: { rule, draft, date in
                                if let item = created.item { makeRepeating(item, rule: rule, draft: draft, date: date) }
                            })
        case .edit(let item):
            TaskEditorSheet(draft: item.draft, date: DayKey.date(from: item.dayKey) ?? selectedDate, isNew: false,
                            isRoutineTask: item.routineID != nil,
                            activityLog: item.activityLog, postponeCount: item.postponeCount,
                            hasPeople: item.hasAttendees,
                            onStartDrive: item.place == nil ? nil : {
                                TravelService.startDrive(to: item)
                                try? context.save()
                            },
                            onSave: { newDraft, newDate in
                                item.apply(newDraft)
                                item.dayKey = DayKey.key(for: newDate)
                                if item.routineID != nil { item.isCustomized = true }
                            },
                            onDelete: { context.delete(item) },
                            onDuplicate: {
                                var copy = item.draft
                                copy.id = UUID()
                                copy.start = min(item.end, 24 * 60 - copy.duration)
                                context.insert(TaskItem(dayKey: item.dayKey, draft: copy))
                            },
                            onRepeat: { rule, draft, date in
                                makeRepeating(item, rule: rule, draft: draft, date: date)
                            })
        }
    }

    /// Repeat = a one-task routine. This task becomes its first copy; other days get theirs from the routine.
    private func makeRepeating(_ item: TaskItem, rule: RepeatRule, draft: TaskDraft, date: Date) {
        var block = draft
        block.id = item.id
        let routine = Routine(name: draft.title, weekdays: rule.weekdays(for: date), blocks: [block])
        context.insert(routine)
        item.routineID = routine.id
        item.routineBlockID = item.id
        item.isCustomized = true
        RoutineApplier.reapply(routine, in: context)
        try? context.save()
    }


    /// Next round quarter-hour today, or 9:00 on other days.
    private func suggestedStart() -> Int {
        guard AppClock.calendar.isDateInToday(selectedDate) else { return 9 * 60 }
        let now = TimeFormat.minuteOfDay(.now)
        return min(((now + 14) / 15) * 15, 23 * 60 + 45)
    }
}

struct BottomBar: View {
    @Binding var tab: AppTab
    var showPlus: Bool
    var onPlus: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                item(.timeline, "Timeline", "calendar.day.timeline.left")
                item(.routines, "Routines", "repeat")
                item(.history, "History", "chart.bar.xaxis")
                item(.settings, "Settings", "slider.horizontal.3")
            }
            .padding(5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06)))
            .shadow(color: .black.opacity(0.06), radius: 12, y: 4)

            if showPlus {
                Button(action: onPlus) {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Color.onBrand)
                        .frame(width: 56, height: 56)
                        .background(Color.brand, in: Circle())
                        .shadow(color: Color.brand.opacity(0.3), radius: 10, y: 4)
                }
                .accessibilityLabel("Add task")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
        .animation(.snappy, value: showPlus)
    }

    private func item(_ value: AppTab, _ title: String, _ icon: String) -> some View {
        Button {
            tab = value
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: tab == value ? .semibold : .regular))
                .foregroundStyle(tab == value ? AnyShapeStyle(Color.brand) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background {
                    if tab == value { Capsule().fill(Color.brand.opacity(0.1)) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .sensoryFeedback(.selection, trigger: tab)
    }
}

struct OverloadTarget: Identifiable {
    let report: OverloadAdvisor.Report
    var id: Int { report.hashValue }
}

/// Fetches the task for the check-in sheet; closes itself if the task is gone.
struct CheckInSheetLoader: View {
    let id: UUID
    var asksFirst = true
    @Query private var items: [TaskItem]

    init(id: UUID, asksFirst: Bool = true) {
        self.id = id
        self.asksFirst = asksFirst
        _items = Query(filter: #Predicate<TaskItem> { $0.id == id })
    }

    var body: some View {
        if let item = items.first {
            CheckInSheet(item: item, step: asksFirst ? .question : .choose)
        } else {
            ContentUnavailableView("Task not found", systemImage: "questionmark.circle",
                                   description: Text("It may have been deleted."))
        }
    }
}

/// "Gaming moves up to now. Homework moves to 8:00 PM.  Undo"
struct UndoBanner: View {
    let text: String
    let onUndo: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.brand)
            Text(text)
                .font(.footnote)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", action: onUndo)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.brand)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .padding(.horizontal, 20)
    }
}

/// Lets the editor's two save callbacks share the task that was just created.
final class ItemBox {
    var item: TaskItem?
}
