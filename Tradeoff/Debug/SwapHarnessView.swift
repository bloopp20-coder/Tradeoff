import SwiftUI
import SwapEngine

/// Phase 1 debug screen: pick a fake day, mark a block missed, say what you're doing,
/// and see the day before and after the swap as text.
struct SwapHarnessView: View {
    private let engine = SwapEngine()
    private let library = CategoryLibrary.standard

    @State private var sampleID = SampleDays.all[0].id
    @State private var session = DaySession(day: SampleDays.all[0].day)
    @State private var missedID: String?
    @State private var minutesLate = 10
    @State private var answer = "gaming"          // a category id, or "doingIt"
    @State private var pending: SwapOutcome?      // computed, waiting for an overflow decision
    @State private var decisions: [String: OverflowDecision] = [:]
    @State private var lastOutcome: SwapOutcome?
    @State private var errorText: String?

    var body: some View {
        Form {
                daySection
                missedSection
                answerSection
                if let pending { overflowSection(pending) }
                resultSection
                timelineSection
            }
        .navigationTitle("Swap engine")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Undo") { undo() }.disabled(!session.canUndo)
            }
        }
    }

    // MARK: Sections

    private var daySection: some View {
        Section("1. Fake day") {
            Picker("Day", selection: $sampleID) {
                ForEach(SampleDays.all) { Text($0.name).tag($0.id) }
            }
            .onChange(of: sampleID) { _, _ in reset() }
            Button("Reset day", role: .destructive) { reset() }
        }
    }

    private var missedSection: some View {
        Section("2. Which block did you miss?") {
            ForEach(session.day.blocks.filter { !$0.isHard && $0.status == .planned }) { block in
                Button {
                    missedID = block.id
                } label: {
                    HStack {
                        Text("\(Clock.format(block.start))  \(block.title)")
                            .foregroundStyle(.primary)
                        Spacer()
                        if missedID == block.id { Image(systemName: "checkmark") }
                    }
                }
            }
            Stepper("Checked in \(minutesLate) min after start", value: $minutesLate, in: 0...120, step: 5)
        }
    }

    private var answerSection: some View {
        Section("3. What are you doing right now?") {
            Picker("I'm…", selection: $answer) {
                Text("Doing it / starting now").tag("doingIt")
                ForEach(library.categories) { category in
                    Text(category.name + (category.isFlexible ? " (flexible)" : "")).tag(category.id)
                }
            }
            Button("Run check-in") { run() }
                .disabled(missedID == nil || pending != nil)
                .bold()
            if let errorText {
                Text(errorText).foregroundStyle(.red)
            }
        }
    }

    private func overflowSection(_ outcome: SwapOutcome) -> some View {
        Section("Doesn't fit today: choose") {
            ForEach(outcome.overflow) { block in
                Picker("\(block.title) (\(block.duration) min)", selection: Binding(
                    get: { decisions[block.id] ?? .moveToTomorrow },
                    set: { decisions[block.id] = $0 }
                )) {
                    Text("Tomorrow").tag(OverflowDecision.moveToTomorrow)
                    Text("Drop").tag(OverflowDecision.drop)
                }
            }
            Button("Apply") { applyPending() }.bold()
            Button("Cancel", role: .cancel) { pending = nil; decisions = [:] }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        if let outcome = lastOutcome ?? pending {
            Section("Result") {
                if let summary = outcome.event?.summary { Text(summary).bold() }
                ForEach(outcome.notes, id: \.self) { Text("• " + $0).font(.callout) }
            }
            Section("Before") {
                timelineText(outcome.before, highlight: [])
            }
        }
    }

    private var timelineSection: some View {
        let changed = Set((lastOutcome?.changes ?? []).map(\.id))
        return Section(lastOutcome == nil ? "Day" : "After (▸ = changed)") {
            timelineText(pending?.after ?? session.day, highlight: changed)
        }
    }

    private func timelineText(_ day: Day, highlight: Set<String>) -> some View {
        Text(TimelineText.render(day, library: library, highlight: highlight))
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
    }

    // MARK: Actions

    private func reset() {
        let day = SampleDays.all.first { $0.id == sampleID }?.day ?? SampleDays.schoolDay
        session = DaySession(day: day)
        missedID = nil
        pending = nil
        decisions = [:]
        lastOutcome = nil
        errorText = nil
    }

    private func run() {
        guard let missedID, let missed = session.day.block(id: missedID) else { return }
        errorText = nil
        let checkInAnswer: CheckInAnswer = answer == "doingIt" ? .doingIt : .doingSomethingElse(categoryID: answer)
        do {
            let outcome = try engine.checkIn(day: session.day, missedID: missedID, answer: checkInAnswer,
                                             now: missed.start + minutesLate)
            if outcome.needsDecision {
                pending = outcome
                lastOutcome = nil
            } else {
                try commit(outcome)
            }
        } catch {
            errorText = "\(error)"
        }
    }

    private func applyPending() {
        guard let pending else { return }
        do {
            try commit(engine.resolve(pending, decisions: decisions))
        } catch {
            errorText = "\(error)"
        }
        self.pending = nil
        decisions = [:]
    }

    private func commit(_ outcome: SwapOutcome) throws {
        try session.commit(outcome)
        lastOutcome = outcome
        missedID = nil
    }

    private func undo() {
        session.undo()
        lastOutcome = nil
        pending = nil
        missedID = nil
    }
}

#Preview {
    SwapHarnessView()
}
