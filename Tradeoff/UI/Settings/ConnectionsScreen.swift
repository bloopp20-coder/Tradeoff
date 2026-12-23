import EventKit
import SwapEngine
import SwiftData
import SwiftUI

/// Links Tradeoff to the "Tradeoff" calendar in your Google account, shows how sync is doing,
/// and lists the changes waiting for your yes.
struct ConnectionsScreen: View {
    @Environment(\.modelContext) private var context
    @AppStorage(HubSync.routinesKey) private var includeRoutines = false
    @State private var candidates: [EKCalendar] = []
    @State private var denied = false
    @State private var linked: EKCalendar?
    @State private var reviews: [SyncReview] = []
    @State private var lastSync: Date?
    @State private var confirmUnlink = false
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                NavigationLink {
                    MessageAppsScreen()
                } label: {
                    LabeledContent {
                        if !ReplyOutbox.shared.waiting.isEmpty {
                            Text("\(ReplyOutbox.shared.waiting.count) to send").foregroundStyle(.orange)
                        }
                    } label: {
                        Label("Message apps", systemImage: "bubble.left.and.bubble.right")
                    }
                }
            } footer: {
                Text("Share a message to Tradeoff from WhatsApp, Messages, Slack, Outlook or Teams, and reply in the same app.")
            }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else if let linked {
                Section {
                    LabeledContent("Calendar", value: linked.title)
                    LabeledContent("Account", value: linked.source.title)
                    LabeledContent("Last synced", value: lastSync.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                    Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { syncNow() }
                    Toggle("Include routine tasks", isOn: $includeRoutines)
                        .onChange(of: includeRoutines) { syncNow() }
                } header: {
                    Text("Google Calendar")
                } footer: {
                    Text("Your tasks for today and the next two weeks appear in this calendar, and events you add there appear here. Tradeoff only ever writes to this calendar. Google sends changes to your iPhone when iOS next checks, which can take up to about an hour; opening the Calendar app usually speeds it up.")
                }

                if !reviews.isEmpty {
                    Section("Waiting for you") {
                        ForEach(reviews) { review in
                            ReviewRow(review: review, taken: takenTimes(review),
                                      answer: { answer in resolve(review, answer) },
                                      setTime: { date in
                                          HubSync.setTime(review, start: date, in: context)
                                          NotificationScheduler.reschedule(in: context)
                                          refresh()
                                      })
                        }
                    }
                }

                Section {
                    Button("Unlink calendar", role: .destructive) { confirmUnlink = true }
                } footer: {
                    Text("Stops syncing. Nothing is deleted in Tradeoff or in Google.")
                }
            } else if denied {
                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Calendar access is off. Allow it in Settings", systemImage: "calendar.badge.exclamationmark")
                    }
                }
            } else if candidates.isEmpty {
                Section {
                    Text("No calendar named “Tradeoff” on this iPhone yet.")
                    Button("Look again", systemImage: "arrow.clockwise") { Task { await load() } }
                } header: {
                    Text("Google Calendar")
                } footer: {
                    Text("""
                        1. On calendar.google.com, create a calendar named Tradeoff (Other calendars › + › Create new calendar).
                        2. On this iPhone, open Settings › Apps › Calendar › Calendar Accounts, add your Google account and turn Calendars on.
                        3. Open the Calendar app once so it fetches, then come back and tap Look again.
                        Use a personal account. Don't link a work account unless your company allows it.
                        """)
                }
            } else {
                Section {
                    ForEach(candidates, id: \.calendarIdentifier) { calendar in
                        Button {
                            HubSync.link(calendar)
                            syncNow()
                        } label: {
                            LabeledContent {
                                Image(systemName: "link")
                            } label: {
                                Text(calendar.title)
                                Text(calendar.source.title).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Link this calendar?")
                } footer: {
                    Text("Tradeoff will add your tasks to it and read events from it. It never changes your other calendars.")
                }
            }
        }
        .navigationTitle("Connections")
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in refresh() }
        .confirmationDialog("Unlink the Tradeoff calendar?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) {
                HubSync.unlink(in: context)
                Task { await load() }
            }
        } message: {
            Text("Events already in Google stay there.")
        }
    }

    private func load() async {
        denied = !(await CalendarSync.requestAccess())
        guard !denied else { loaded = true; return }
        HubSync.store.refreshSourcesIfNecessary()
        candidates = HubSync.candidates()
        refresh()
        loaded = true
    }

    private func refresh() {
        linked = HubSync.linkedCalendar
        reviews = HubSync.reviews
        lastSync = HubSync.lastSync
    }

    private func syncNow() {
        HubSync.sync(in: context)
        NotificationScheduler.reschedule(in: context)
        refresh()
    }

    /// Offered times that are now taken, for a reply waiting in Gmail.
    private func takenTimes(_ review: SyncReview) -> [String] {
        guard review.kind == .replyWaiting else { return [] }
        let parsed = SyncNotes.parse("— tradeoff —\nreply: draft \(review.detail ?? "")\nreply-times: \(review.replyTimes ?? "")")
        guard let draft = ReplyService.draft(in: parsed) else { return [] }
        return ReplyService.takenTimes(draft, in: context, excluding: review.taskID).map(ReplyService.describe)
    }

    private func resolve(_ review: SyncReview, _ answer: HubSync.Answer) {
        HubSync.resolve(review, answer, in: context)
        NotificationScheduler.reschedule(in: context)
        refresh()
    }
}

private struct ReviewRow: View {
    let review: SyncReview
    var taken: [String] = []
    let answer: (HubSync.Answer) -> Void
    let setTime: (Date) -> Void
    @State private var showsTimes = false
    @State private var time = AppClock.calendar.nextDate(after: .now, matching: DateComponents(minute: 0),
                                                          matchingPolicy: .nextTime) ?? .now

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(review.question).fixedSize(horizontal: false, vertical: true)
            if let detail = review.detail, review.kind == .needsTime {
                // Words from the email, shown as a quote only.
                Text("“\(detail)”").font(.footnote).italic().foregroundStyle(.secondary)
            }
            if review.kind == .invite { InviteDetails(review: review) }
            if review.kind == .replyWaiting {
                if let to = review.replyTo, !to.isEmpty {
                    LabeledContent("To", value: to).font(.footnote)
                }
                if let text = review.replyText, !text.isEmpty {
                    Text("“\(text)”").font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let parsed = SyncNotes.parse("— tradeoff —\nreply: draft x\nreply-times: \(review.replyTimes ?? "")")
                let times = (ReplyService.draft(in: parsed)?.times ?? []).map(ReplyService.describe)
                if !times.isEmpty {
                    Text("Offers: " + times.joined(separator: ", ")).font(.footnote)
                }
                ForEach(taken, id: \.self) { time in
                    Label("\(time) is now taken. Change it in Gmail before sending.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if review.kind == .needsTime {
                DatePicker("Starts", selection: $time, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
            }
            HStack {
                switch review.kind {
                case .conflict:
                    Button("Keep Tradeoff's") { answer(.yes) }
                    Button("Keep Google's") { answer(.no) }
                case .deleteInCalendar, .deleteInTradeoff:
                    Button("Delete", role: .destructive) { answer(.yes) }
                    Button("Keep it") { answer(.no) }
                case .duplicate:
                    Button("Same event") { answer(.yes) }
                    Button("Keep both") { answer(.no) }
                case .needsTime:
                    Button("Set time") { setTime(time) }
                case .pendingMove:
                    if HubSync.moveTarget(review.detail) != nil { Button("Move it") { answer(.yes) } }
                    Button("Keep the time") { answer(.no) }
                case .pendingCancel:
                    Button("Delete", role: .destructive) { answer(.yes) }
                    Button("It's still on") { answer(.no) }
                case .replyWaiting:
                    Button("Open in Gmail") {
                        ReplyService.openInGmail(ReplyService.Draft(draftID: review.detail ?? "", to: "", text: "", times: []))
                    }
                    Button("Done") { answer(.yes) }
                case .invite:
                    if review.clash == true || review.choices != nil {
                        Button(review.choices != nil ? "Choose a time" : "See free times") { showsTimes = true }.sheet(isPresented: $showsTimes) { InviteSheet(review: review) }
                    } else {
                        Button("Accept") { answer(.yes) }
                    }
                    Button("Decline", role: .destructive) { answer(.no) }
                case .conflictAsk:
                    Button("Keep it") { answer(.yes) }
                    Button("Delete", role: .destructive) { answer(.no) }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}
