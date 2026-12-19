import SwiftUI
import SwiftData

/// End of the day: what got done, what didn't, and one tap to give the rest a slot tomorrow.
struct ReviewSheet: View {
    let dayKey: String

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var items: [TaskItem]
    @State private var chosen: Set<UUID> = []
    /// What didn't happen, as it was when the review opened. Moved tasks leave today's list,
    /// but the review keeps showing them (and where they went).
    @State private var missed: [MissedRow] = []
    @State private var didLoad = false
    @State private var placed: [UUID: String] = [:]
    @State private var result: String?
    @State private var record: CheckInRecord?

    struct MissedRow: Identifiable {
        let id: UUID
        let title: String
        let icon: String
        let color: Color
        let range: String
    }

    init(dayKey: String) {
        self.dayKey = dayKey
        _items = Query(filter: #Predicate<TaskItem> { $0.dayKey == dayKey }, sort: \.start)
    }

    private var finished: [TaskItem] { EveningReview.finished(items) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if let result { resultCard(result) }
                    if !finished.isEmpty {
                        section("Done", count: finished.count) {
                            ForEach(finished) { item in
                                rowView(title: item.title, icon: item.icon, color: item.color.color,
                                        range: TimeFormat.range(item.start, item.end),
                                        trailing: AnyView(Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(item.color.color)))
                            }
                        }
                    }
                    if !missed.isEmpty {
                        section("Didn't happen", count: missed.count) {
                            ForEach(missed) { row in
                                Button { toggle(row.id) } label: {
                                    rowView(title: row.title, icon: row.icon, color: row.color.opacity(0.55),
                                            range: row.range, trailing: AnyView(choice(for: row.id)))
                                }
                                .buttonStyle(.plain)
                                .disabled(result != nil)
                            }
                        }
                        if result == nil {
                            Text("Ticked tasks go to the earliest free time tomorrow. You can undo it.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color.canvas)
            .safeAreaInset(edge: .bottom) { footer }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            missed = EveningReview.unfinished(items).map {
                MissedRow(id: $0.id, title: $0.title, icon: $0.icon, color: $0.color.color,
                          range: TimeFormat.range($0.start, $0.end))
            }
            chosen = Set(missed.map(\.id))
            didLoad = true
        }
        .onDisappear {
            EveningReview.markReviewed(dayKey)
            NotificationScheduler.reschedule(in: context)
        }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(missed.isEmpty ? "Everything happened" : "How today went")
                .font(.largeTitle.weight(.bold))
            Text(summaryLine)
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private var summaryLine: String {
        let done = finished.count, missed = missed.count
        if done + missed == 0 { return "Nothing flexible was planned today." }
        if missed == 0 { return "All \(done) tasks done or started. Nice work." }
        if done == 0 { return "\(missed) task\(missed == 1 ? "" : "s") didn't happen. Let's give them a slot tomorrow." }
        return "\(done) of \(done + missed) done or started. \(missed) didn't happen."
    }

    private func section<Content: View>(_ title: String, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) { content() }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func rowView(title: String, icon: String, color: Color, range: String, trailing: AnyView) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium))
                Text(range)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func choice(for id: UUID) -> some View {
        if result != nil {
            Text(placed[id] ?? "Stays")
                .font(.caption.weight(.semibold))
                .foregroundStyle(placed[id] == nil ? .secondary : Color.brand)
        } else {
            let on = chosen.contains(id)
            Label(on ? "Tomorrow" : "Leave", systemImage: on ? "arrow.turn.up.right" : "minus")
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(on ? Color.brand : Color.hairline, in: Capsule())
                .foregroundStyle(on ? Color.onBrand : .secondary)
        }
    }

    private func resultCard(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.brand)
            Spacer(minLength: 8)
            if let record {
                Button("Undo") {
                    withAnimation(.snappy) {
                        CheckInService.undo(record, in: context)
                        self.record = nil
                        placed = [:]
                        result = nil
                    }
                    UserDefaults.standard.removeObject(forKey: EveningReview.reviewedKey)
                }
                .font(.subheadline.weight(.semibold))
            }
        }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if result == nil && !missed.isEmpty {
                Button(action: move) {
                    Text(chosen.isEmpty ? "Choose tasks to move" : "Move \(chosen.count) to tomorrow")
                        .font(.headline)
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.brand.opacity(chosen.isEmpty ? 0.4 : 1), in: Capsule())
                }
                .disabled(chosen.isEmpty)
                Button("Leave them where they are") { dismiss() }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Button { dismiss() } label: {
                    Text("Done")
                        .font(.headline)
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.brand, in: Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(Color.canvas)
    }

    // MARK: Actions

    private func toggle(_ id: UUID) {
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
    }

    private func move() {
        let picked = EveningReview.unfinished(items).filter { chosen.contains($0.id) }
        let (record, unplaced) = CheckInService.moveToTomorrow(picked, from: dayKey, in: context)
        for item in picked where !unplaced.contains(where: { $0.id == item.id }) {
            placed[item.id] = "Tomorrow \(TimeFormat.time(item.start))"
        }
        let moved = picked.count - unplaced.count
        var text = moved == 0 ? "Tomorrow is full." : "Moved \(moved) to tomorrow."
        if !unplaced.isEmpty {
            text += " \(unplaced.map(\.title).joined(separator: ", ")) didn't fit, so \(unplaced.count == 1 ? "it stays" : "they stay") here."
        }
        withAnimation(.snappy) {
            result = text
            self.record = record
        }
        // Undo lives here, so the banner on the timeline isn't needed.
        if record != nil { AppState.shared.lastCheckIn = nil }
    }
}

/// Shown on today's timeline from Wind down until you've reviewed the day.
struct ReviewCard: View {
    let missed: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.onBrand)
                    .frame(width: 42, height: 42)
                    .background(Color.brand, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review your day").font(.headline)
                    Text(missed == 0 ? "See what you got done." : "\(missed) didn't happen. Give \(missed == 1 ? "it" : "them") a slot tomorrow.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
