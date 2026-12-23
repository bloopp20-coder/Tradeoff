import SwiftUI
import SwiftData
import SwapEngine

/// How often a task comes back. Saved as a routine.
enum RepeatRule: Hashable, CaseIterable {
    case never, everyDay, weekdays, weekends, weekly

    func title(for date: Date) -> String {
        switch self {
        case .never: "Never"
        case .everyDay: "Every day"
        case .weekdays: "Weekdays"
        case .weekends: "Weekends"
        case .weekly: "Every \(date.formatted(.dateTime.weekday(.wide)))"
        }
    }

    /// 1 = Sunday … 7 = Saturday.
    func weekdays(for date: Date) -> [Int] {
        switch self {
        case .never: []
        case .everyDay: Array(1...7)
        case .weekdays: [2, 3, 4, 5, 6]
        case .weekends: [1, 7]
        case .weekly: [AppClock.calendar.component(.weekday, from: date)]
        }
    }
}

/// Create or edit a task (or a routine block when `showsDate` is false).
struct TaskEditorSheet: View {
    @State var draft: TaskDraft
    @State var date: Date
    let isNew: Bool
    var showsDate = true
    /// The task already belongs to a routine, so it repeats there.
    var isRoutineTask = false
    /// Read-only info shown at the bottom.
    var activityLog: [String] = []
    var postponeCount = 0
    /// Someone else is in it (it came from a message), which makes it Important.
    var hasPeople = false
    /// Opens Waze or Maps. Only for a saved task that has a place.
    var onStartDrive: (() -> Void)?
    /// The place as saved: Start drive goes there, so it hides while you're changing it.
    private let savedPlace: Place?
    let onSave: (TaskDraft, Date) -> Void
    var onDelete: (() -> Void)?
    var onDuplicate: (() -> Void)?
    /// Called after `onSave` when the user picked a repeat.
    var onRepeat: ((RepeatRule, TaskDraft, Date) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var showIcons = false
    @State private var iconTouched = false
    @State private var confirmDelete = false
    @State private var showTimeWheel = false
    @State private var repeatRule: RepeatRule = .never
    @State private var newSubtask = ""
    @State private var isSuggesting = false
    @State private var suggestError: String?
    @State private var fixedTouched = false
    @State private var fixedSuggested = false
    @State private var showPlaces = false
    @Query private var rules: [ReminderRule]
    @AppStorage(AlarmScheduler.settingKey) private var alarmsOn = false

    private enum Field: Hashable { case title, newSubtask, notes, subtask(UUID) }

    init(draft: TaskDraft, date: Date = .now, isNew: Bool, showsDate: Bool = true, isRoutineTask: Bool = false,
         activityLog: [String] = [], postponeCount: Int = 0, hasPeople: Bool = false, onStartDrive: (() -> Void)? = nil,
         onSave: @escaping (TaskDraft, Date) -> Void, onDelete: (() -> Void)? = nil,
         onDuplicate: (() -> Void)? = nil, onRepeat: ((RepeatRule, TaskDraft, Date) -> Void)? = nil) {
        var d = draft
        d.start = (d.start / 5) * 5
        _draft = State(initialValue: d)
        _date = State(initialValue: date)
        self.isNew = isNew
        self.showsDate = showsDate
        self.isRoutineTask = isRoutineTask
        self.activityLog = activityLog
        self.postponeCount = postponeCount
        self.hasPeople = hasPeople
        self.onStartDrive = onStartDrive
        savedPlace = draft.place
        self.onSave = onSave
        self.onDelete = onDelete
        self.onDuplicate = onDuplicate
        self.onRepeat = onRepeat
        _iconTouched = State(initialValue: !isNew)
        _fixedTouched = State(initialValue: !isNew)
    }

    private var tint: Color { draft.color.color }
    private var canSave: Bool { !draft.title.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    whenCard
                    placeCard
                    notesCard
                    categorySection
                    colorSection
                    deadlineCard
                    if (showsDate && onRepeat != nil) || isRoutineTask { repeatCard }
                    if !activityLog.isEmpty { logCard }
                    actions
                }
                .padding(20)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.canvas)
        .safeAreaInset(edge: .bottom, spacing: 0) { saveButton }
        .sheet(isPresented: $showIcons) {
            IconPicker(selection: $draft.icon, tint: tint) { iconTouched = true }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showPlaces) {
            PlaceSearchSheet { draft.place = $0 }
        }
        .onAppear { if isNew { focus = .title } }
        .animation(.snappy, value: showTimeWheel)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.hairline, in: Circle())
                }
                .accessibilityLabel("Close")
                Spacer()
            }
            HStack(spacing: 14) {
                Button { showIcons = true } label: {
                    Image(systemName: draft.icon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(tint, in: Circle())
                }
                .accessibilityLabel("Choose icon")
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(TimeFormat.range(draft.start, draft.end)) · \(TimeFormat.duration(draft.duration))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Task name", text: $draft.title)
                        .font(.system(size: 24, weight: .semibold))
                        .focused($focus, equals: .title)
                        .submitLabel(.done)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12))
        .animation(.snappy, value: draft.colorName)
    }

    // MARK: When: date, time, duration, reminders

    private let quickDurations = [15, 30, 45, 60, 90]
    private let moreDurations = [5, 10, 20, 120, 150, 180, 240]

    private var whenCard: some View {
        card {
            if showsDate {
                row(icon: "calendar") {
                    DatePicker("Date", selection: $date, displayedComponents: .date).labelsHidden()
                    Spacer()
                    if AppClock.calendar.isDateInToday(date) { Text("Today").foregroundStyle(.secondary) }
                }
                divider
            }
            Button { showTimeWheel.toggle() } label: {
                row(icon: "clock") {
                    Text(TimeFormat.range(draft.start, draft.end))
                    Spacer()
                    Text(TimeFormat.duration(draft.duration)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showTimeWheel ? 180 : 0))
                }
            }
            .buttonStyle(.plain)
            if showTimeWheel {
                Picker("Start", selection: $draft.start) {
                    ForEach(Array(stride(from: 0, to: 24 * 60, by: 5)), id: \.self) { minute in
                        Text(TimeFormat.range(minute, minute + draft.duration)).tag(minute)
                    }
                }
                .pickerStyle(.wheel)
                .frame(height: 140)
            }
            HStack(spacing: 6) {
                ForEach(quickDurations, id: \.self) { minutes in
                    chip(TimeFormat.duration(minutes), selected: draft.duration == minutes) { draft.duration = minutes }
                }
                Menu {
                    ForEach(moreDurations, id: \.self) { minutes in
                        Button(TimeFormat.duration(minutes)) { draft.duration = minutes }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(quickDurations.contains(draft.duration) ? Color.hairline : tint.opacity(0.25),
                                    in: Capsule())
                }
                .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            divider
            reminderRow
        }
    }

    // MARK: Reminders: Tradeoff decides, you can correct it

    private var decision: ImportanceService.Decision {
        ImportanceService.decide(title: draft.title, categoryID: draft.categoryID, isFixed: draft.isHard,
                                 dueDate: draft.dueDate, postponed: postponeCount, override: draft.importanceOverride,
                                 routineBlockID: (isRoutineTask || !showsDate) ? draft.id : nil, rules: rules,
                                 hasPlace: draft.place != nil, hasPeople: hasPeople)
    }

    private var reminderRow: some View {
        let d = decision
        return VStack(alignment: .leading, spacing: 0) {
            Menu {
                Button { draft.importanceOverride = nil } label: {
                    if draft.importanceOverride == nil { Label("Automatic (recommended)", systemImage: "checkmark") }
                    else { Text("Automatic (recommended)") }
                }
                Divider()
                ForEach(ImportanceLevel.allCases.reversed(), id: \.self) { level in
                    Button { choose(level) } label: {
                        if draft.importanceOverride == level { Label(level.promise, systemImage: "checkmark") }
                        else { Text(level.promise) }
                    }
                }
            } label: {
                row(icon: d.level == .alarm ? "alarm" : d.level == .quiet ? "bell.slash" : "bell") {
                    Text(d.level.promise).foregroundStyle(.primary).lineLimit(1)
                    Spacer()
                    Text(d.isAutomatic ? "Auto" : "You chose").font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.tertiary)
                }
            }
            Text(reasonLine(d))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .padding(.top, -4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reasonLine(_ d: ImportanceService.Decision) -> String {
        guard !draft.title.trimmingCharacters(in: .whitespaces).isEmpty || !d.isAutomatic else {
            return "Tradeoff picks how much to remind you once you name the task."
        }
        var line = "\(d.level.name), because \(d.reason)."
        if d.level == .alarm && !(alarmsOn && AlarmScheduler.isAuthorized) {
            line += AlarmScheduler.isDenied
                ? " Alarms are blocked in iOS Settings, so it's reminded like a Critical task."
                : " Turn on Wake-up alarm in Settings, or it's reminded like a Critical task."
        }
        return line
    }

    private func choose(_ level: ImportanceLevel) {
        draft.importanceOverride = level
        guard level == .alarm, !(alarmsOn && AlarmScheduler.isAuthorized) else { return }
        Task { alarmsOn = await AlarmScheduler.requestAccess() }
    }

    // MARK: Subtasks + notes (one card: a checklist above a note)

    // MARK: Location

    private var placeCard: some View {
        card {
            HStack(spacing: 12) {
                Button { showPlaces = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "mappin.and.ellipse").foregroundStyle(.secondary).frame(width: 24)
                        if let place = draft.place {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.name).foregroundStyle(.primary)
                                if !place.address.isEmpty {
                                    Text(place.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        } else {
                            Text("Add location").foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if draft.place != nil {
                    Button { draft.place = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove location")
                }
            }
            .padding(14)
            if draft.place != nil && showsDate {
                Text("You'll get a “time to leave” alert based on the drive, plus \(TravelService.bufferMinutes) min to spare.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            if let onStartDrive, let savedPlace, draft.place == savedPlace {
                Button(action: onStartDrive) {
                    Label("Start drive", systemImage: "car.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
    }

    private var notesCard: some View {
        card {
            ForEach($draft.subtasks) { $subtask in
                HStack(spacing: 12) {
                    Button { subtask.isDone.toggle() } label: {
                        Image(systemName: subtask.isDone ? "checkmark.square.fill" : "square")
                            .font(.system(size: 19))
                            .foregroundStyle(subtask.isDone ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
                    }
                    .buttonStyle(.plain)
                    TextField("Subtask", text: $subtask.title)
                        .strikethrough(subtask.isDone, color: .secondary)
                        .foregroundStyle(subtask.isDone ? .secondary : .primary)
                        .focused($focus, equals: .subtask(subtask.id))
                    Button {
                        draft.subtasks.removeAll { $0.id == subtask.id }
                    } label: {
                        Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove subtask")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                divider
            }
            HStack(spacing: 12) {
                Image(systemName: "square")
                    .font(.system(size: 19))
                    .foregroundStyle(.quaternary)
                TextField("Add subtask", text: $newSubtask)
                    .focused($focus, equals: .newSubtask)
                    .submitLabel(.next)
                    .onSubmit(addSubtask)
                if SubtaskSuggester.isAvailable {
                    Button(action: suggestSubtasks) {
                        if isSuggesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles").foregroundStyle(tint)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isSuggesting || !canSave)
                    .accessibilityLabel("Suggest subtasks")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            if let suggestError {
                Text(suggestError).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 8)
            }
            divider
            TextField("Notes, links, details…", text: $draft.notes, axis: .vertical)
                .lineLimit(4...12)
                .focused($focus, equals: .notes)
                .padding(14)
        }
    }

    private func addSubtask() {
        let title = newSubtask.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        draft.subtasks.append(Subtask(title: title))
        newSubtask = ""
    }

    private func suggestSubtasks() {
        isSuggesting = true
        suggestError = nil
        Task {
            do {
                let steps = try await SubtaskSuggester.suggest(title: draft.title, notes: draft.notes,
                                                               minutes: draft.duration)
                let existing = Set(draft.subtasks.map { $0.title.lowercased() })
                withAnimation(.snappy) {
                    draft.subtasks += steps.filter { !existing.contains($0.lowercased()) }.map { Subtask(title: $0) }
                }
            } catch {
                suggestError = "Couldn't suggest subtasks right now."
            }
            isSuggesting = false
        }
    }

    // MARK: Category, color

    private var categorySection: some View {
        section("Category") {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(CategoryLibrary.app.categories) { category in
                        Button {
                            draft.categoryID = category.id
                            if !iconTouched {
                                draft.icon = CategoryStyle.icon(for: category.id)
                                draft.colorName = CategoryStyle.color(for: category.id).rawValue
                            }
                        } label: {
                            Label(category.name, systemImage: CategoryStyle.icon(for: category.id))
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(draft.categoryID == category.id ? tint : Color.surface, in: Capsule())
                                .foregroundStyle(draft.categoryID == category.id ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var colorSection: some View {
        section("Color") {
            HStack(spacing: 0) {
                ForEach(TaskColor.allCases) { color in
                    Button {
                        draft.colorName = color.rawValue
                    } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 26, height: 26)
                            .padding(3)
                            .overlay {
                                if draft.colorName == color.rawValue {
                                    Circle().strokeBorder(color.color, lineWidth: 1.5)
                                }
                            }
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.rawValue)
                }
            }
        }
    }

    // MARK: Due date, fixed time

    private var deadlineCard: some View {
        card {
            Toggle(isOn: Binding(get: { draft.dueDate != nil },
                                 set: { draft.dueDate = $0 ? (draft.dueDate ?? defaultDue) : nil })) {
                Label { Text("Due date") } icon: { Image(systemName: "hourglass").foregroundStyle(.secondary) }
            }
            .tint(Color.brand)
            .padding(14)
            if let due = draft.dueDate {
                DatePicker("Due", selection: Binding(get: { due }, set: { draft.dueDate = $0 }))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
            divider
            Toggle(isOn: Binding(get: { draft.isHard }, set: { draft.isHard = $0; fixedTouched = true; fixedSuggested = false })) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fixed time")
                        Text(fixedSuggested ? "Suggested, since it looks like a test or class. Never moved by a swap."
                                            : "Never moved by a swap or replan, like Wake up.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "lock").foregroundStyle(.secondary) }
            }
            .tint(Color.brand)
            .padding(14)
        }
        .onChange(of: draft.title) { suggestFixed() }
        .onChange(of: draft.categoryID) { suggestFixed() }
    }

    /// New tests, exams and classes start as Fixed until you touch the switch.
    private func suggestFixed() {
        guard !fixedTouched else { return }
        let suggested = ImportanceRules.suggestsFixed(title: draft.title, categoryID: draft.categoryID)
        draft.isHard = suggested
        fixedSuggested = suggested
    }

    private var defaultDue: Date {
        let calendar = AppClock.calendar
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        return calendar.date(bySettingHour: 23, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    // MARK: Repeat

    private var repeatCard: some View {
        card {
            if isRoutineTask {
                row(icon: "repeat") {
                    Text("Repeats with its routine")
                    Spacer()
                    Text("Routines tab").foregroundStyle(.secondary)
                }
            } else {
                Menu {
                    ForEach(RepeatRule.allCases, id: \.self) { rule in
                        Button(rule.title(for: date)) { repeatRule = rule }
                    }
                } label: {
                    row(icon: "repeat") {
                        Text("Repeat").foregroundStyle(.primary)
                        Spacer()
                        Text(repeatRule.title(for: date)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    // MARK: Activity log

    private var logCard: some View {
        section("What Tradeoff changed") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(activityLog.suffix(8).reversed().enumerated()), id: \.offset) { _, line in
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: Duplicate / delete

    @ViewBuilder
    private var actions: some View {
        if let onDuplicate, !isNew {
            Button { onDuplicate(); dismiss() } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        if let onDelete, !isNew {
            Button(role: .destructive) { confirmDelete = true } label: {
                Label("Delete task", systemImage: "trash")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .confirmationDialog("Delete \"\(draft.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { onDelete(); dismiss() }
            }
        }
    }

    private var saveButton: some View {
        Button {
            addSubtask()
            var final = draft
            final.title = final.title.trimmingCharacters(in: .whitespaces)
            final.subtasks = final.subtasks.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
            onSave(final, date)
            if repeatRule != .never { onRepeat?(repeatRule, final, date) }
            dismiss()
        } label: {
            Text(isNew ? "Create Task" : "Save")
                .font(.headline)
                .foregroundStyle(canSave ? Color.onBrand : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(canSave ? Color.brand : Color.primary.opacity(0.08), in: Capsule())
        }
        .disabled(!canSave)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            // Solid strip so the form never shows through under the button, with a soft fade above it.
            Color.canvas
                .ignoresSafeArea()
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Color.canvas.opacity(0), Color.canvas], startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                        .offset(y: -24)
                }
                .allowsHitTesting(false)
        }
    }

    // MARK: Helpers

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row<Content: View>(icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            content()
        }
        .padding(14)
        .contentShape(Rectangle())
    }

    private var divider: some View {
        Divider().padding(.leading, 48)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.tertiary)
            content()
        }
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(selected ? tint : Color.hairline, in: Capsule())
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

struct IconPicker: View {
    @Binding var selection: String
    let tint: Color
    let onPick: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                    ForEach(CategoryStyle.icons, id: \.self) { icon in
                        Button {
                            selection = icon
                            onPick()
                            dismiss()
                        } label: {
                            Image(systemName: icon)
                                .font(.title2)
                                .frame(width: 56, height: 56)
                                .background(selection == icon ? tint : Color.surface, in: Circle())
                                .foregroundStyle(selection == icon ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationTitle("Icon")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
