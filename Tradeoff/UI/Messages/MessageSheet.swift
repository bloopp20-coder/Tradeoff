import SwapEngine
import SwiftData
import SwiftUI

/// What Tradeoff found in a message you shared. Nothing changes until you tap one of the buttons.
struct MessageSheet: View {
    let message: SharedMessage
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var outbox = ReplyOutbox.shared
    @State private var event: MessageEvent?
    @State private var app = MessageService.lastApp
    @State private var contactID: UUID?
    @State private var title = ""
    @State private var date = Date.now
    /// The day and time are known: said in the message, or set by you.
    @State private var timeIsSet = false
    @State private var duration = 60
    @State private var clashes: [TaskItem] = []
    @State private var twin: TaskItem?
    @State private var candidates: [TaskItem] = []
    @State private var picking = false
    /// What was done, and the reply that goes with it.
    @State private var outcome: String?
    @State private var replyID: UUID?

    var body: some View {
        NavigationStack {
            Form {
                if let event {
                    messageSection(event)
                    if let outcome {
                        Section { Label(outcome, systemImage: "checkmark.circle.fill") }
                        if let replyID {
                            Section("Reply") { ReplyCard(id: replyID) }
                        }
                    } else {
                        switch event.kind {
                        case .invite: inviteSections(event)
                        case .move, .cancel: changeSections(event)
                        }
                    }
                } else {
                    HStack(spacing: 12) { ProgressView(); Text("Reading…") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.canvas)
            .navigationTitle("Shared message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if outcome == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Ignore") { SharedInbox.remove(message); dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(outcome == nil)
        .task { await read() }
        .onChange(of: duration) { check(prepare: false) }
        .onChange(of: title) { check(prepare: false) }
        .sheet(isPresented: $picking) {
            ContactPicker(wantsEmail: app.needsEmail) { contact in
                picking = false
                if let contact { contactID = contact.id }
            }
            .ignoresSafeArea()
        }
    }

    /// Picking a time yourself settles it.
    private var pickedDate: Binding<Date> {
        Binding { date } set: { date = $0; timeIsSet = true; check() }
    }

    private var contact: ReplyContact? { outbox.contact(contactID) }

    // MARK: Reading

    private func read() async {
        guard event == nil else { return }
        let text = await MessageService.text(of: message)
        let found = MessageService.parse(text, received: message.receivedAt)
        title = found.title
        duration = found.duration
        let day = found.dayKey ?? DayKey.key(for: .now)
        let nextHour = min(TimeFormat.minuteOfDay(.now) / 60 + 1, 23) * 60
        if let start = WallClock.date(dayKey: day, minute: found.minute ?? nextHour, zoneID: AppClock.zoneID) { date = start }
        contactID = outbox.contact(named: found.sender)?.id
        timeIsSet = found.isClear
        event = found
        check()
        // "Can we move it to 18:00?" means the same day; "to Friday" means the same time. You still see it before it moves.
        if found.kind == .move, !found.isClear, found.dayKey != nil || found.minute != nil, let task = candidates.first,
           let start = WallClock.date(dayKey: found.dayKey ?? task.dayKey, minute: found.minute ?? task.start, zoneID: AppClock.zoneID) {
            date = start
            timeIsSet = true
            check()
        }
    }

    /// - Parameter prepare: off while typing: the day itself hasn't changed.
    private func check(prepare: Bool = true) {
        guard let event, outcome == nil else { return }
        if prepare { MessageService.prepare(date, in: context) }
        candidates = event.kind == .invite ? [] : MessageService.candidates(for: event, contact: contact, in: context)
        twin = MessageService.existing(event, title: title, date: date, in: context)
        clashes = timeIsSet && twin == nil
            ? MessageService.conflicts(key: DayKey.key(for: date), start: TimeFormat.minuteOfDay(date), duration: duration, in: context)
                .filter { clash in !candidates.contains { $0.id == clash.id } }
            : []
    }

    // MARK: The message

    @ViewBuilder
    private func messageSection(_ event: MessageEvent) -> some View {
        Section {
            Text(event.body.isEmpty ? "No readable text." : "“\(event.body)”").font(.subheadline).lineLimit(10)
            if outcome == nil {
                Picker("From", selection: $app) {
                    ForEach(MessageApp.allCases) { Label($0.name, systemImage: $0.icon).tag($0) }
                }
                if app.needsPhone || app.needsEmail {
                    Button { picking = true } label: {
                        LabeledContent("Person") { Text(contact?.name ?? event.sender ?? "Choose").foregroundStyle(Color.brand) }
                    }
                    .foregroundStyle(.primary)
                }
            }
        } footer: {
            if message.imageName != nil, !MessageService.readsHebrewPictures {
                Text("Pictures are read in English only: iOS can't read Hebrew in pictures yet. For Hebrew, share or copy the text.")
            }
        }
    }

    // MARK: A new event

    @ViewBuilder
    private func inviteSections(_ event: MessageEvent) -> some View {
        Section {
            TextField("Name", text: $title)
            DatePicker(timeIsSet ? "Starts" : "When is it?", selection: pickedDate)
                .environment(\.timeZone, AppClock.calendar.timeZone)
            Stepper("Length: \(TimeFormat.duration(duration))", value: $duration, in: 15...12 * 60, step: 15)
        } header: {
            Text("Event")
        } footer: {
            if !timeIsSet {
                Text(missing(event))
            } else if event.isAmbiguous {
                Text("The message didn't say morning or evening. Check the time.")
            }
        }

        if let twin {
            Section {
                Text("\(twin.title) is already in Tradeoff, \(when(twin)).")
                Button("It's the same event") {
                    if twin.sourceApp == nil {
                        MessageService.setSource(twin, event: event, app: app, contact: contact)
                        try? context.save()
                    }
                    finish("Nothing added. \(twin.title) was already there.")
                }
            }
        } else if !timeIsSet {
            Section {
                Button("Use this time") { timeIsSet = true; check() }
            }
        } else if let clash = clashes.first {
            clashSection(event, clash)
        } else {
            Section {
                Button("Add to Tradeoff") { add(event, reply: nil) }.fontWeight(.semibold)
                Button("Add and reply yes") { add(event, reply: .accept) }
            } footer: {
                Text("You're free then.")
            }
        }
    }

    private func missing(_ event: MessageEvent) -> String {
        switch (event.dayKey, event.minute) {
        case (nil, nil): "The message doesn't say when. Tradeoff won't guess: pick the day and time."
        case (nil, _): "The message gives a time but no day. Check the day."
        default: "The message gives a day but no time. Pick the time."
        }
    }

    // MARK: A clash

    @ViewBuilder
    private func clashSection(_ event: MessageEvent, _ clash: TaskItem) -> some View {
        let winner = ConflictRules.decide(existingLevel: clash.level, existingFixed: clash.isHard || clash.calendarEventID != nil,
                                          newHint: event.hint)
        Section {
            ForEach(clashes) { task in
                Label("\(task.title), \(TimeFormat.range(task.start, task.end))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if winner != .keepNew {
                Button("Keep \(clash.title), offer other times") { keepExisting(event) }
                    .fontWeight(winner == .keepExisting ? .semibold : .regular)
            }
            Button("Add it, and move \(clash.title) with a message") { keepNew(event, clash) }
                .fontWeight(winner == .keepNew ? .semibold : .regular)
                .disabled(clash.sourceSender == nil)
            if winner == .keepNew {
                Button("Keep \(clash.title), offer other times") { keepExisting(event) }
            }
            Button("Add it anyway") { add(event, reply: nil) }
        } header: {
            Text("You already have something then")
        } footer: {
            Text(advice(winner, clash))
        }
    }

    private func advice(_ winner: ConflictRules.Winner, _ clash: TaskItem) -> String {
        let first = switch winner {
        case .keepExisting: "Tradeoff would keep \(clash.title). "
        case .keepNew: "Tradeoff would keep the new one: it's harder to move. "
        case .ask: "Either could move, so it's your call. "
        }
        return first + "Replies never say what else you have."
            + (clash.sourceSender == nil ? " Tradeoff doesn't know who \(clash.title) is with, so it can't write to them." : "")
    }

    private func keepExisting(_ event: MessageEvent) {
        let offers = MessageService.offers(length: duration, in: context)
        makeReply(.booked, offers: offers, language: event.language, app: app, contact: contact,
                  name: contact?.name ?? event.sender ?? "\(app == .other ? "Message" : app.name) chat", about: title)
        finish("Nothing added. Here's a reply with other times.")
    }

    private func keepNew(_ event: MessageEvent, _ clash: TaskItem) {
        // Written for the app the older event came from, to the person it came from.
        let oldApp = clash.sourceApp.flatMap(MessageApp.init(rawValue:)) ?? .other
        let name = clash.sourceSender ?? clash.title
        let oldContact = outbox.contact(clash.sourceContactID) ?? outbox.contact(named: clash.sourceSender)
        MessageService.add(title: title, date: date, duration: duration, event: event, app: app, contact: contact, in: context)
        let offers = MessageService.offers(length: clash.duration, in: context)
        makeReply(.moveOurs, offers: offers, language: MessageParser(sentKey: "2026-01-01").parse(clash.title + " " + name).language,
                  app: oldApp, contact: oldContact, name: name, about: clash.title)
        finish("Added \(title). \(clash.title) stays where it is until you agree on a new time.")
    }

    // MARK: A move or a cancellation

    @ViewBuilder
    private func changeSections(_ event: MessageEvent) -> some View {
        if candidates.isEmpty {
            Section {
                Text(event.kind == .cancel ? "This looks like a cancellation, but nothing in Tradeoff matches it."
                                           : "This looks like a change of time, but nothing in Tradeoff matches it.")
                Button("Treat it as a new event") { self.event?.kind = .invite; check() }
            }
        } else {
            Section {
                if event.kind == .move {
                    DatePicker(timeIsSet ? "New time" : "Move to when?", selection: pickedDate)
                        .environment(\.timeZone, AppClock.calendar.timeZone)
                }
                ForEach(candidates.prefix(4)) { task in
                    Button(role: event.kind == .cancel ? .destructive : nil) { change(event, task) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.kind == .cancel ? "Delete \(task.title)" : "Move \(task.title)")
                            Text("Now \(when(task))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(event.kind == .move && !timeIsSet)
                }
                Button("Treat it as a new event") { self.event?.kind = .invite; check() }
            } header: {
                Text(event.kind == .cancel ? "Looks like a cancellation" : "Looks like a change of time")
            } footer: {
                if event.kind == .move, !clashes.isEmpty {
                    Text("You already have \(clashes.map(\.title).joined(separator: " and ")) then.")
                } else if event.kind == .move, !timeIsSet {
                    Text(missing(event))
                }
            }
        }
    }

    private func change(_ event: MessageEvent, _ task: TaskItem) {
        let name = task.title
        if event.kind == .cancel {
            context.delete(task)
            try? context.save()
            finish("Deleted \(name).")
        } else {
            RoutineApplier.ensureMaterialized(date, in: context)
            task.dayKey = DayKey.key(for: date)
            task.start = TimeFormat.minuteOfDay(date)
            task.duration = min(task.duration, 24 * 60 - task.start)
            task.log("Moved to \(TimeFormat.time(task.start)), after a message you shared.")
            try? context.save()
            finish("Moved \(name) to \(when(task)).")
        }
    }

    // MARK: Finishing

    private func add(_ event: MessageEvent, reply purpose: ReplyWriter.Purpose?) {
        let task = MessageService.add(title: title, date: date, duration: duration, event: event, app: app, contact: contact, in: context)
        if let purpose {
            makeReply(purpose, offers: [.init(key: task.dayKey, start: task.start)], language: event.language, app: app,
                      contact: contact, name: contact?.name ?? event.sender ?? "\(app == .other ? "Message" : app.name) chat", about: title)
        }
        finish("Added \(task.title), \(when(task)).")
    }

    private func makeReply(_ purpose: ReplyWriter.Purpose, offers: [PendingReply.Offer], language: MessageEvent.Language,
                           app: MessageApp, contact: ReplyContact?, name: String, about: String) {
        let text = ReplyWriter.text(purpose, times: offers.map { ($0.key, $0.start) }, language: language, zoneID: AppClock.zoneID)
        // A "yes" offers nothing that could be taken later: the time is the event itself.
        let reply = PendingReply(app: app, contactID: contact?.id, name: name, text: text,
                                 offers: purpose == .accept ? [] : offers, about: about)
        outbox.add(reply)
        replyID = reply.id
    }

    private func finish(_ text: String) {
        MessageService.lastApp = app
        SharedInbox.remove(message)
        withAnimation(.snappy) { outcome = text }
    }

    private func when(_ task: TaskItem) -> String {
        guard let start = task.startDate else { return TimeFormat.time(task.start) }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
        style.timeZone = AppClock.calendar.timeZone
        return start.formatted(style)
    }
}
