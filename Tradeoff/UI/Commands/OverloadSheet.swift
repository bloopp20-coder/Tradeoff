import SwiftUI
import SwiftData
import SwapEngine

/// "Today doesn't fit anymore. I'd move the gym to tomorrow at 18:00. Okay, or would you rather …?"
/// Recommends first, asks out loud, and changes nothing until you pick.
struct OverloadSheet: View {
    let report: OverloadAdvisor.Report

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(VoiceAnswer.askAloudKey) private var askAloud = true
    @State private var listener = VoiceListener()
    @State private var speaker = VoiceSpeaker()
    @State private var note: String?
    @State private var showCommands = false

    private var endOfDay: Int { UserDefaults.standard.object(forKey: "endOfDay") as? Int ?? 23 * 60 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "rectangle.stack.badge.minus")
                .font(.title).foregroundStyle(Color.brand)
            Text("Today doesn't fit anymore").font(.title2.weight(.bold))
            Text("You have \(TimeFormat.duration(report.excess)) more planned than the free time left before \(TimeFormat.time(endOfDay)). Nothing moves until you pick.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(report.options.enumerated()), id: \.offset) { index, option in
                Button { pick(option) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(OverloadService.describe(option)).font(.headline)
                            if index == 0 {
                                Text("Recommended: \(reason(option))").font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .background(index == 0 ? Color.brand.opacity(0.14) : Color.surface,
                                in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }

            if listener.state == .listening {
                Label(listener.transcript.isEmpty ? "Listening…" : "“\(listener.transcript)”", systemImage: "waveform")
                    .foregroundStyle(Color.brand)
            }
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }

            Spacer(minLength: 0)
            HStack {
                Button("Something else…") { listener.stop(); speaker.stop(); showCommands = true }
                Spacer()
                Button("Not now") { notNow() }.buttonStyle(.bordered)
            }
        }
        .padding(22)
        .background(Color.canvas)
        .sheet(isPresented: $showCommands, onDismiss: {
            // A command may have fixed it.
            if OverloadService.report(in: context) == nil { dismiss() }
        }) {
            CommandSheet().presentationDetents([.medium, .large])
        }
        .task {
            for _ in 0..<20 where scenePhase != .active { try? await Task.sleep(for: .milliseconds(100)) }
            guard askAloud, scenePhase == .active, let first = report.options.first else { return }
            var line = "Today doesn't fit anymore. I'd \(OverloadService.spoken(first)), \(reason(first))."
            if report.options.count > 1 { line += " Okay, or would you rather \(OverloadService.spoken(report.options[1]))?" }
            else { line += " Okay?" }
            speaker.say(line) { listen() }
        }
        .onDisappear { listener.stop(); speaker.stop() }
    }

    private func reason(_ option: OverloadAdvisor.Option) -> String {
        switch option.kind {
        case .move: "since it's flexible and there's room then"
        case .shorten: "it frees just enough time"
        case .drop: "it matters least today"
        }
    }

    private func listen() {
        Task {
            await listener.listen { text in handle(text) }
        }
    }

    private func handle(_ text: String) {
        let words = " " + text.lowercased().filter { $0.isLetter || $0 == " " } + " "
        guard words.trimmingCharacters(in: .whitespaces).isEmpty == false else { return }
        let options = report.options
        if [" not now ", " leave it ", " later ", " no ", " nothing ", " keep it "].contains(where: words.contains) {
            notNow(); return
        }
        if [" second ", " other one ", " the other "].contains(where: words.contains), options.count > 1 {
            pick(options[1]); return
        }
        if [" third ", " last one "].contains(where: words.contains), options.count > 2 { pick(options[2]); return }
        for (word, key) in [(" shorten ", "shorten"), (" drop ", "drop"), (" skip ", "drop")] where words.contains(word) {
            if let match = options.first(where: { $0.kind.key == key }) { pick(match); return }
        }
        if VoiceAnswer.confirmation(text) == true || words.contains(" first ") {
            if let first = options.first { pick(first) }
            return
        }
        // Their own idea ("move homework to Friday") goes through the command layer.
        Task {
            let command = await CommandService.understand(text)
            switch CommandService.run(command, in: context) {
            case .done(let message, _), .answer(let message):
                note = message
                speaker.say(message)
                if OverloadService.report(in: context) == nil { AppState.shared.overload = nil; dismiss() }
            case .confirm(let message, _), .which(let message, _), .notUnderstood(let message):
                note = message + " Tap Something else to finish it."
                speaker.say("Sorry, I didn't get that. Pick one, or say not now.")
            }
        }
    }

    private func pick(_ option: OverloadAdvisor.Option) {
        listener.stop()
        let message = OverloadService.apply(option, in: context)
        if askAloud { VoiceSpeaker.parting.say(message) }
        dismiss()
    }

    private func notNow() {
        listener.stop()
        speaker.stop()
        OverloadService.notNow()
        if askAloud { VoiceSpeaker.parting.say("Okay. Nothing moved. I'll ask again later.") }
        dismiss()
    }
}
