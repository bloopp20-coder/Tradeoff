import SwiftUI
import SwiftData

private let weekdaySymbols = Calendar.current.veryShortWeekdaySymbols   // index 0 = Sunday

private func weekdaySummary(_ days: [Int]) -> String {
    let set = Set(days)
    if set.count == 7 { return "Every day" }
    if set == [2, 3, 4, 5, 6] { return "Weekdays" }
    if set == [1, 7] { return "Weekends" }
    if set.isEmpty { return "No days" }
    let names = Calendar.current.shortWeekdaySymbols
    return set.sorted().map { names[$0 - 1] }.joined(separator: ", ")
}

struct RoutinesScreen: View {
    @Query(sort: \Routine.createdAt) private var routines: [Routine]
    @Environment(\.modelContext) private var context
    @State private var path: [Routine] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(routines) { routine in
                        NavigationLink(value: routine) { row(routine) }
                    }
                    .onDelete { offsets in
                        for index in offsets { RoutineApplier.delete(routines[index], in: context) }
                    }
                } footer: {
                    Text("A routine is your fixed schedule. Its tasks appear automatically on the chosen days. You can still move or change them on any single day.")
                }
            }
            .navigationTitle("Routines")
            .scrollContentBackground(.hidden)
            .background(Color.canvas)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New routine", systemImage: "plus") {
                        let routine = Routine(name: "New routine", weekdays: [2, 3, 4, 5, 6])
                        context.insert(routine)
                        path.append(routine)
                    }
                }
            }
            .navigationDestination(for: Routine.self) { RoutineEditor(routine: $0) }
            .overlay {
                if routines.isEmpty {
                    ContentUnavailableView("No routines", systemImage: "arrow.triangle.2.circlepath",
                                           description: Text("Tap + to make a routine for your fixed days."))
                }
            }
        }
    }

    private func row(_ routine: Routine) -> some View {
        let blocks = routine.blocks
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(routine.name).font(.system(.headline, design: .rounded))
                if !routine.isActive {
                    Text("Paused").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            Text("\(weekdaySummary(routine.weekdays)) · \(blocks.count) task\(blocks.count == 1 ? "" : "s")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: -4) {
                ForEach(blocks.prefix(8)) { block in
                    Image(systemName: block.icon)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(block.color.color, in: Circle())
                        .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 1.5))
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct RoutineEditor: View {
    @Bindable var routine: Routine
    @Environment(\.modelContext) private var context
    @State private var editing: TaskDraft?
    @State private var addingNew = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $routine.name)
                    .font(.system(.headline, design: .rounded))
                Toggle("Active", isOn: $routine.isActive)
            }

            Section("Days") {
                HStack(spacing: 6) {
                    ForEach(1...7, id: \.self) { day in
                        let on = routine.weekdays.contains(day)
                        Button {
                            if on { routine.weekdays.removeAll { $0 == day } } else { routine.weekdays.append(day) }
                        } label: {
                            Text(weekdaySymbols[day - 1])
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(on ? Color.brand : Color.primary.opacity(0.08), in: Circle())
                                .foregroundStyle(on ? Color.onBrand : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section {
                ForEach(routine.blocks) { block in
                    Button { editing = block } label: { blockRow(block) }
                        .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    var blocks = routine.blocks
                    blocks.remove(atOffsets: offsets)
                    routine.blocks = blocks
                }
                Button {
                    addingNew = true
                } label: {
                    Label("Add task", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("Tasks")
            } footer: {
                Text("Changes apply to today and upcoming days. Tasks you already changed, started or finished on a day are kept.")
            }
        }
        .navigationTitle(routine.name.isEmpty ? "Routine" : routine.name)
        .scrollContentBackground(.hidden)
        .background(Color.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: routine.blocksData) { RoutineApplier.reapply(routine, in: context) }
        .onChange(of: routine.weekdays) { RoutineApplier.reapply(routine, in: context) }
        .onChange(of: routine.isActive) { RoutineApplier.reapply(routine, in: context) }
        .sheet(item: $editing) { block in
            TaskEditorSheet(draft: block, isNew: false, showsDate: false,
                            onSave: { updated, _ in replace(updated) },
                            onDelete: { routine.blocks = routine.blocks.filter { $0.id != block.id } })
        }
        .sheet(isPresented: $addingNew) {
            TaskEditorSheet(draft: .fresh(start: nextFreeStart()), isNew: true, showsDate: false) { draft, _ in
                routine.blocks = routine.blocks + [draft]
            }
        }
    }

    private func replace(_ draft: TaskDraft) {
        routine.blocks = routine.blocks.map { $0.id == draft.id ? draft : $0 }
    }

    private func nextFreeStart() -> Int {
        min(routine.blocks.map(\.end).max() ?? 9 * 60, 23 * 60)
    }

    private func blockRow(_ block: TaskDraft) -> some View {
        HStack(spacing: 12) {
            Image(systemName: block.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(block.color.color, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(block.title).font(.body.weight(.semibold))
                Text("\(TimeFormat.range(block.start, block.end)) (\(TimeFormat.duration(block.duration)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if block.isHard { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
    }
}
