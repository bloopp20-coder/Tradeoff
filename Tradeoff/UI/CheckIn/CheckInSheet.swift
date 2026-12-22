import AudioToolbox
import SwiftUI
import SwiftData
import SwapEngine

/// "Did you start Homework?" → yes / not yet / no, I'm doing something else → preview of the trade → apply.
struct CheckInSheet: View {
    enum Step { case question, choose }

    let item: TaskItem
    @State var step: Step = .question

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var outcome: SwapOutcome?
    @State private var decisions: [String: OverflowDecision] = [:]
    @State private var errorText: String?
    @State private var listener = VoiceListener()
    @State private var speaker = VoiceSpeaker()
    @State private var heard = ""
    @State private var thinking = false
    @State private var typed = ""
    @State private var showTyping = false
    @State private var heardNothing = false
    @AppStorage(VoiceAnswer.askAloudKey) private var askAloud = true
    @Environment(\.scenePhase) private var scenePhase

    private let library = CategoryLibrary.app

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let outcome {
                        preview(outcome)
                    } else if step == .question {
                        question
                    } else {
                        choices
                    }
                }
                .padding(20)
            }
        }
        .background(Color.canvas)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .animation(.snappy, value: outcome)
        .animation(.snappy, value: step)
        .animation(.snappy, value: listener.state)
        .sensoryFeedback(.selection, trigger: outcome)
        .sensoryFeedback(.start, trigger: listener.state == .listening)
        .task {
            let fromNotification = AppState.shared.checkInListensAtOnce
            AppState.shared.checkInListensAtOnce = false
            guard askAloud, outcome == nil else { return }
            // Opened from the Lock Screen, the app becomes active only after Face ID. Wait for that:
            // iOS never lets an app talk or listen from the background.
            for _ in 0..<40 where scenePhase != .active { try? await Task.sleep(for: .milliseconds(150)) }
            guard scenePhase == .active else { return }
            if fromNotification && step == .question {
                // The notification already said "Did you start …?". A short tone, then listen.
                AudioServicesPlaySystemSound(1113)
                try? await Task.sleep(for: .milliseconds(350))
                listenForAnswer()
                return
            }
            try? await Task.sleep(for: .milliseconds(400))
            let line = step == .question ? "Did you start \(item.title)?" : "What are you doing instead of \(item.title)?"
            speaker.say(line) { listenForAnswer() }
        }
        .onDisappear {
            speaker.stop()
            listener.stop()
        }
    }

    // MARK: Voice

    private var voiceCard: some View {
        let listening = listener.state == .listening
        return VStack(spacing: 12) {
            Button {
                if listening { listener.stop() } else { speaker.stop(); listenForAnswer() }
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.brand.opacity(0.15))
                        .frame(width: 84, height: 84)
                        .scaleEffect(listening ? 1 + listener.level * 0.35 : 1)
                        .animation(.easeOut(duration: 0.12), value: listener.level)
                    Circle()
                        .fill(listening ? Color.brand : Color.surface)
                        .frame(width: 64, height: 64)
                    if thinking {
                        ProgressView()
                    } else {
                        Image(systemName: listening ? "waveform" : "mic.fill")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(listening ? Color.onBrand : Color.brand)
                            .symbolEffect(.variableColor.iterative, isActive: listening)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(thinking || listener.state == .unavailable || listener.state == .denied)
            .accessibilityLabel(listening ? "Stop listening" : "Answer by voice")

            Group {
                switch listener.state {
                case .listening:
                    Text(listener.transcript.isEmpty ? "Listening…" : "“\(listener.transcript)”")
                        .foregroundStyle(listener.transcript.isEmpty ? .secondary : .primary)
                case .denied:
                    Text("Voice needs microphone and speech access. Turn them on in Settings › Tradeoff.")
                        .foregroundStyle(.secondary)
                case .unavailable:
                    Text("This iPhone can't recognize speech on-device, so voice is off. Tap an answer below.")
                        .foregroundStyle(.secondary)
                case .idle:
                    if thinking {
                        Text("“\(heard)”")
                    } else if heardNothing {
                        Text("Didn't hear anything. Tap the mic and try again.")
                            .foregroundStyle(.secondary)
                    } else if !heard.isEmpty, let errorText {
                        Text(errorText).foregroundStyle(.secondary)
                    } else {
                        Text(step == .question ? "Tap and say “yes”, “not yet”, or what you're doing"
                                               : "Tap and say it: “gaming”, “at the gym”, “eating”…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)

            if showTyping {
                TextField("Type what you're doing", text: $typed)
                    .submitLabel(.go)
                    .onSubmit { let text = typed; typed = ""; handle(text, byVoice: false) }
                    .padding(12)
                    .background(Color.surface, in: Capsule())
            } else {
                Button("Type instead") { listener.stop(); speaker.stop(); showTyping = true }
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func listenForAnswer() {
        Task {
            heardNothing = false
            await listener.listen { text in
                heardNothing = text.trimmingCharacters(in: .whitespaces).isEmpty
                handle(text)
            }
        }
    }

    /// Understands a spoken or typed answer and acts on it.
    private func handle(_ text: String, byVoice: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        heard = trimmed
        errorText = nil
        thinking = true
        Task {
            let meaning = step == .question
                ? await VoiceAnswer.interpretStarted(trimmed, missedCategoryID: item.categoryID)
                : await VoiceAnswer.interpret(trimmed, missedCategoryID: item.categoryID)
            thinking = false
            switch meaning {
            case .no:
                chooseSomethingElse(byVoice: byVoice)
            case .answer(let answer):
                if item.isHard, case .doingSomethingElse = answer {
                    errorText = "\(item.title) is fixed, so it can't be traded."
                    return
                }
                run(answer, spoken: byVoice)
            case .snooze:
                CheckInService.snooze(item)
                if byVoice { VoiceSpeaker.parting.say("Okay, I'll ask again in ten minutes.") }
                dismiss()
            case .skip:
                CheckInService.skip(item, in: context)
                if byVoice { VoiceSpeaker.parting.say("Okay, skipped.") }
                dismiss()
            case .stopReminding:
                let message = ImportanceService.stopReminding(item, in: context)
                NotificationScheduler.clearDelivered(for: item.id)
                NotificationScheduler.reschedule(in: context)
                if byVoice { VoiceSpeaker.parting.say(message) }
                dismiss()
            case .unknown:
                errorText = "Didn't catch what that is: “\(trimmed)”. Try again or tap an answer."
                if byVoice { speaker.say("Sorry, I didn't get that.") }
            }
        }
    }

    /// "No, I'm doing something else": show the activities and ask what instead.
    private func chooseSomethingElse(byVoice: Bool) {
        listener.stop()
        speaker.stop()
        heard = ""
        heardNothing = false
        errorText = nil
        step = .choose
        if byVoice || askAloud {
            speaker.say("What are you doing instead?") { listenForAnswer() }
        }
    }

    // MARK: Step 0: did you start?

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            voiceCard
                .padding(.bottom, 10)

            Button { run(.doingIt) } label: {
                Label("Yes, I started", systemImage: "checkmark")
                    .font(.headline)
                    .foregroundStyle(Color.onBrand)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.brand, in: Capsule())
            }
            .buttonStyle(.plain)

            questionButton("Not yet · ask me in 10 min", icon: "clock") {
                speaker.stop(); listener.stop()
                CheckInService.snooze(item)
                NotificationScheduler.reschedule(in: context)
                dismiss()
            }
            if !item.isHard {
                questionButton("No, I'm doing something else", icon: "arrow.left.arrow.right") {
                    chooseSomethingElse(byVoice: false)
                }
            }
            Button("Skip it today") {
                speaker.stop(); listener.stop()
                CheckInService.skip(item, in: context)
                dismiss()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)

            if let errorText, heard.isEmpty {
                Text(errorText).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func questionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Color.surface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// After a voice answer: read the trade out and wait for "yes" or "no".
    private func confirmByVoice(_ outcome: SwapOutcome) {
        var line = outcome.event?.summary ?? "Here's the change."
        if outcome.needsDecision {
            line += " Some things don't fit today, so they move to tomorrow."
        }
        speaker.say(line + " Should I do it?") {
            Task {
                await listener.listen { reply in
                    guard self.outcome == outcome else { return }
                    switch VoiceAnswer.confirmation(reply) {
                    case true?: applyOutcome(outcome)
                    case false?: self.outcome = nil
                    case nil: break   // stays on screen: tap Apply or Back
                    }
                }
            }
        }
    }

    private func applyOutcome(_ outcome: SwapOutcome) {
        CheckInService.apply(outcome, decisions: decisions, dayKey: item.dayKey, in: context)
        speaker.stop()
        listener.stop()
        dismiss()
    }

    private func spokenTime(_ minute: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: item.icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(item.color.color, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("\(item.title) started at \(TimeFormat.time(item.start))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(outcome != nil ? "Here's the trade"
                     : step == .question ? "Did you start it?" : "What are you doing instead?")
                    .font(.system(size: 22, weight: .semibold))
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(item.color.color.opacity(0.12))
    }

    // MARK: Step 1: what are you doing?

    private var choices: some View {
        VStack(alignment: .leading, spacing: 22) {
            voiceCard

            if item.isHard {
                Text("\(item.title) is a fixed-time task, so it can't be traded for something else.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("DOING SOMETHING ELSE")
                        .font(.caption.weight(.semibold))
                        .tracking(0.6)
                        .foregroundStyle(.tertiary)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(library.categories.filter { $0.id != item.categoryID }) { category in
                            Button { run(.doingSomethingElse(categoryID: category.id)) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: CategoryStyle.icon(for: category.id))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.white)
                                        .frame(width: 28, height: 28)
                                        .background(CategoryStyle.color(for: category.id).color, in: Circle())
                                    Text(category.name)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("Your plan adjusts: \(item.title) moves to later and the time is taken from something flexible.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    // MARK: Step 2: preview

    private func preview(_ outcome: SwapOutcome) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(outcome.changes.enumerated()), id: \.offset) { index, change in
                    if index > 0 { Divider().padding(.leading, 52) }
                    changeRow(change)
                }
                if outcome.changes.isEmpty {
                    Text("Nothing else changes.")
                        .font(.subheadline).foregroundStyle(.secondary).padding(14)
                }
            }
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if outcome.needsDecision {
                VStack(alignment: .leading, spacing: 10) {
                    Text("DOESN'T FIT BEFORE \(TimeFormat.time(outcome.after.endOfDay).uppercased())")
                        .font(.caption.weight(.semibold))
                        .tracking(0.6)
                        .foregroundStyle(.tertiary)
                    ForEach(outcome.overflow) { block in
                        HStack {
                            Text("\(block.title) · \(TimeFormat.duration(block.duration))")
                                .font(.subheadline)
                            Spacer()
                            Picker(block.title, selection: decisionBinding(block.id)) {
                                Text("Tomorrow").tag(OverflowDecision.moveToTomorrow)
                                Text("Drop").tag(OverflowDecision.drop)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 170)
                        }
                        .padding(12)
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }

            Text("You can undo this right after.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func changeRow(_ change: BlockChange) -> some View {
        let block = change.after ?? change.before
        let category = block?.categoryID ?? "other"
        return HStack(spacing: 12) {
            Image(systemName: CategoryStyle.icon(for: category))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(CategoryStyle.color(for: category).color.opacity(change.after == nil ? 0.4 : 1), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(change.title).font(.subheadline.weight(.medium))
                Text(describe(change)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func describe(_ change: BlockChange) -> String {
        let after = change.after, before = change.before
        switch (before, after) {
        case (nil, let a?): return "New · \(TimeFormat.range(a.start, a.end))"
        case (let b?, nil): return "Removed from today (was \(TimeFormat.range(b.start, b.end)))"
        case (let b?, let a?):
            if a.status == .started && b.status != .started && a.start == b.start {
                return "Started · \(TimeFormat.range(a.start, a.end))"
            }
            return "\(TimeFormat.range(b.start, b.end)) → \(TimeFormat.range(a.start, a.end))"
        default: return ""
        }
    }

    private func decisionBinding(_ id: String) -> Binding<OverflowDecision> {
        Binding { decisions[id] ?? .moveToTomorrow } set: { decisions[id] = $0 }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 6) {
            if let outcome {
                if listener.state == .listening {
                    Label("Say “yes” to apply or “no” to go back", systemImage: "waveform")
                        .font(.caption)
                        .foregroundStyle(Color.brand)
                        .padding(.bottom, 4)
                }
                Button {
                    applyOutcome(outcome)
                } label: {
                    Text("Apply")
                        .font(.headline)
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.brand, in: Capsule())
                }
                .buttonStyle(.plain)
                Button("Back") { listener.stop(); speaker.stop(); self.outcome = nil }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else if step == .choose {
                HStack(spacing: 10) {
                    secondary("Back") {
                        listener.stop(); speaker.stop()
                        heard = ""; errorText = nil; heardNothing = false
                        step = .question
                    }
                    secondary("Not now") {
                        CheckInService.snooze(item)
                        dismiss()
                    }

                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Color.canvas.ignoresSafeArea())
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.surface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions

    private func run(_ answer: CheckInAnswer, spoken: Bool = false) {
        errorText = nil
        if !spoken { speaker.stop(); listener.stop() }
        do {
            let result = try CheckInService.preview(item, answer: answer, in: context)
            if case .markedStarted = result.kind {
                // Nothing to review: just start it.
                CheckInService.apply(result, decisions: [:], dayKey: item.dayKey, in: context)
                if spoken { VoiceSpeaker.parting.say("Nice. Go for it.") }
                dismiss()
            } else {
                decisions = [:]
                outcome = result
                if spoken { confirmByVoice(result) }
            }
        } catch {
            errorText = message(for: error)
        }
    }

    private func message(for error: SwapError) -> String {
        switch error {
        case .hardBlockCannotMove: "\(item.title) is fixed, so it can't move."
        case .blockNotPending: "\(item.title) was already handled."
        default: "Couldn't work that out. Try again."
        }
    }
}
