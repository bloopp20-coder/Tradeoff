import SwiftUI
import SwiftData
import SwapEngine

/// "Move gym to tomorrow at 6", "cancel guitar", "when's my test?" — said or typed. Works offline.
struct CommandSheet: View {
    var listensAtOnce = false

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(VoiceAnswer.askAloudKey) private var askAloud = true
    @State private var listener = VoiceListener()
    @State private var speaker = VoiceSpeaker()
    @State private var typed = ""
    @State private var heard = ""
    @State private var thinking = false
    @State private var result: CommandService.Result?
    @State private var lastCommand: PlannerCommand?
    @State private var byVoice = false
    @FocusState private var typing: Bool

    private let examples = ["What's next?", "When's my test?", "Add gym tomorrow at 6 for an hour",
                            "Move guitar to 8", "Am I free at 6?", "Cancel guitar"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Ask or tell Tradeoff").font(.title3.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 30, height: 30).background(Color.surface, in: Circle())
                }
                .accessibilityLabel("Close")
            }

            micRow

            HStack(spacing: 8) {
                TextField("Type a command", text: $typed)
                    .focused($typing)
                    .submitLabel(.go)
                    .onSubmit { submit(typed, voice: false) }
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                if !typed.isEmpty {
                    Button { submit(typed, voice: false) } label: {
                        Image(systemName: "arrow.up").font(.headline).foregroundStyle(Color.onBrand)
                            .frame(width: 46, height: 46).background(Color.brand, in: Circle())
                    }
                    .accessibilityLabel("Send")
                }
            }

            if thinking {
                ProgressView().frame(maxWidth: .infinity)
            } else if let result {
                resultCard(result)
            } else {
                exampleChips
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Color.canvas)
        .animation(.snappy, value: listener.state)
        .sensoryFeedback(.start, trigger: listener.state == .listening)
        .task {
            guard listensAtOnce else { return }
            for _ in 0..<20 where scenePhase != .active { try? await Task.sleep(for: .milliseconds(100)) }
            listen()
        }
        .onDisappear { listener.stop(); speaker.stop() }
    }

    // MARK: Pieces

    private var micRow: some View {
        let listening = listener.state == .listening
        return Button {
            if listening { listener.stop() } else { speaker.stop(); listen() }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: listening ? "waveform" : "mic.fill")
                    .font(.title2)
                    .foregroundStyle(listening ? Color.onBrand : Color.brand)
                    .symbolEffect(.variableColor.iterative, isActive: listening)
                    .frame(width: 56, height: 56)
                    .background(listening ? Color.brand : Color.brand.opacity(0.12), in: Circle())
                    .scaleEffect(listening ? 1 + listener.level * 0.3 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    switch listener.state {
                    case .listening:
                        Text(listener.transcript.isEmpty ? "Listening…" : "“\(listener.transcript)”")
                    case .denied:
                        Text("Microphone or speech access is off. Type instead.")
                    case .unavailable:
                        Text("Voice isn't available on this iPhone. Type instead.")
                    case .idle:
                        Text(heard.isEmpty ? "Tap and speak" : "“\(heard)”")
                    }
                }
                .font(.body)
                .foregroundStyle(listener.transcript.isEmpty && heard.isEmpty ? .secondary : .primary)
                .multilineTextAlignment(.leading)
                Spacer()
            }
        }
        .buttonStyle(.plain)
        .disabled(thinking || listener.state == .denied || listener.state == .unavailable)
        .accessibilityLabel(listening ? "Stop listening" : "Speak a command")
    }

    private var exampleChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(examples, id: \.self) { example in
                Button { submit(example, voice: false) } label: {
                    Text(example).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.surface, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func resultCard(_ result: CommandService.Result) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch result {
            case .answer(let text), .notUnderstood(let text):
                Text(text).font(.title3)
            case .done(let text, let undo):
                Label(text, systemImage: "checkmark.circle.fill").font(.title3).foregroundStyle(.primary)
                HStack {
                    Button("Undo") {
                        undo()
                        self.result = .answer("Undone.")
                        NotificationScheduler.reschedule(in: context)
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
                }
            case .confirm(let text, let apply):
                Text(text).font(.title3)
                HStack {
                    Button("No, leave it") { self.result = .answer("Okay, nothing changed.") }.buttonStyle(.bordered)
                    Spacer()
                    Button("Yes") { confirm(apply) }.buttonStyle(.borderedProminent)
                }
            case .which(let text, let options):
                Text(text).font(.title3)
                ForEach(options, id: \.self) { title in
                    Button(title) { choose(title) }.buttonStyle(.bordered)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: Actions

    private func listen() {
        Task {
            heard = ""
            await listener.listen { text in
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return }
                heard = trimmed
                submit(trimmed, voice: true)
            }
        }
    }

    private func submit(_ text: String, voice: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        byVoice = voice
        typing = false
        typed = ""
        if !voice { heard = trimmed }

        // Answering a pending yes/no or "which one?" out loud.
        if voice, case .confirm(_, let apply)? = result, let yes = VoiceAnswer.confirmation(trimmed) {
            yes ? confirm(apply) : (result = .answer("Okay, nothing changed."))
            return
        }
        if voice, case .which(_, let options)? = result,
           let pick = options.first(where: { trimmed.lowercased().contains($0.lowercased()) }) {
            choose(pick)
            return
        }

        thinking = true
        Task {
            let command = await CommandService.understand(trimmed)
            lastCommand = command
            thinking = false
            show(CommandService.run(command, in: context))
        }
    }

    private func choose(_ title: String) {
        guard let command = lastCommand else { return }
        let exact: PlannerCommand
        switch command {
        case .move(_, let day, let time): exact = .move(target: title, day: day, time: time)
        case .cancel(_, let day): exact = .cancel(target: title, day: day)
        case .whenIs: exact = .whenIs(target: title)
        default: return
        }
        lastCommand = exact
        show(CommandService.run(exact, in: context))
    }

    private func confirm(_ apply: () -> String) {
        let message = apply()
        result = .answer(message)
        say(message)
    }

    private func show(_ new: CommandService.Result) {
        result = new
        switch new {
        case .answer(let text), .notUnderstood(let text), .done(let text, _): say(text)
        case .confirm(let text, _): say(text + " Say yes or no.", listenAfter: true)
        case .which(let text, let options): say("\(text) \(options.joined(separator: ", or "))?", listenAfter: true)
        }
    }

    /// Speaks back only when the command was spoken, so typing stays quiet.
    private func say(_ text: String, listenAfter: Bool = false) {
        guard byVoice, askAloud, scenePhase == .active else { return }
        speaker.say(text) { if listenAfter && byVoice { listen() } }
    }
}
