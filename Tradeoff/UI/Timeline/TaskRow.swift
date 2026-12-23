import SwiftUI
import SwiftData
import SwapEngine

/// One task on the timeline: times on the left, a colored pill sized by duration, title, and a done circle.
///
/// - Tap: edit.
/// - Press and hold anywhere on the row, then drag up/down: move (5-minute steps).
/// - Press and hold the bottom of a tall pill (the small bar), then drag: change duration.
///
/// Both use one gesture that picks move or resize from where the finger is when the hold is recognised,
/// so the two can never fire together.
struct TaskRow: View {
    let item: TaskItem
    let now: Int?
    /// Starts before the previous task ends: tuck the pill into the one above, like a notch.
    var overlapsPrevious = false
    /// Only one row draws the current-time line, even when tasks overlap.
    var showsNowMarker = true
    let onTap: () -> Void

    @Environment(\.modelContext) private var context
    @State private var moveOffset: CGFloat = 0
    @State private var resizeOffset: CGFloat = 0
    @State private var isMoving = false
    @State private var showSubtasks = false
    @State private var isResizing = false
    /// The pill's frame on screen, used to tell a resize grab from a move grab.
    @State private var pillFrame: CGRect = .zero

    /// Points of finger travel per minute.
    private let pointsPerMinute: CGFloat = 1.2

    private func snapped(_ offset: CGFloat) -> Int {
        Int((offset / pointsPerMinute / 5).rounded()) * 5
    }

    private var previewStart: Int {
        min(max(item.start + snapped(moveOffset), 0), 24 * 60 - 5)
    }

    private var previewDuration: Int {
        min(max(item.duration + snapped(resizeOffset), 5), 24 * 60 - previewStart)
    }

    private var pillHeight: CGFloat { TimelineMetrics.pillHeight(previewDuration) }

    /// Only pills tall enough to have a clear bottom grip can be resized by dragging;
    /// shorter tasks change length in the editor.
    private var canResize: Bool { TimelineMetrics.pillHeight(item.duration) >= 64 }

    private var progress: CGFloat? {
        guard let now, now >= item.start, now < item.end, item.duration > 0 else { return nil }
        return CGFloat(now - item.start) / CGFloat(item.duration)
    }

    var body: some View {
        HStack(alignment: .top, spacing: TimelineMetrics.spacing) {
            timeColumn
            pill
            details
            Spacer(minLength: 0)
            doneButton
        }
        .padding(.vertical, 4)
        .background(alignment: .top) {
            // Solid connector line behind the pill, in the task's color.
            VLine()
                .stroke(item.color.color.opacity(0.3), lineWidth: 2)
                .frame(width: TimelineMetrics.pillWidth)
                .padding(.leading, TimelineMetrics.timeColumn + TimelineMetrics.spacing)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .topLeading) {
            if let progress, showsNowMarker, !isMoving, !isResizing { nowMarker(progress) }
        }
        // Tuck up into the task above only after the overlays are placed, so they stay aligned with the pill.
        .padding(.top, overlapsPrevious ? -TimelineMetrics.overlapTuck : 0)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .gesture(holdAndDrag)
        .offset(y: isMoving ? moveOffset : 0)
        .zIndex(isMoving || isResizing ? 1 : 0)
        .scaleEffect(isMoving ? 1.02 : 1)
        .animation(.snappy(duration: 0.2), value: isMoving)
        .sensoryFeedback(.selection, trigger: previewStart)
        .sensoryFeedback(.selection, trigger: previewDuration)
        .sensoryFeedback(.impact(weight: .medium), trigger: isMoving)
    }

    // MARK: Parts

    private var timeColumn: some View {
        VStack(alignment: .trailing) {
            Text(TimeFormat.time(previewStart))
            Spacer(minLength: 0)
            if previewDuration >= 30 {
                Text(TimeFormat.time(previewStart + previewDuration))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(isMoving || isResizing ? AnyShapeStyle(Color.brand) : AnyShapeStyle(.tertiary))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: TimelineMetrics.timeColumn, height: pillHeight, alignment: .trailing)
        .padding(.top, 4)
    }

    private var pill: some View {
        ZStack(alignment: .top) {
            Capsule()
                .fill(item.color.color)
                .opacity(item.isDone ? 0.4 : 1)
            Image(systemName: item.icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(height: TimelineMetrics.pillWidth)
                .padding(.top, overlapsPrevious ? 4 : 0)
            if canResize {
                Capsule()
                    .fill(.white.opacity(isResizing ? 1 : 0.5))
                    .frame(width: 14, height: 3)
                    .padding(.bottom, 9)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(width: TimelineMetrics.pillWidth, height: pillHeight)
        .background {
            // A ring in the page color cuts a notch into the pill above when they overlap.
            if overlapsPrevious { Capsule().fill(Color.canvas).padding(-3.5) }
        }
        .shadow(color: item.color.color.opacity(isMoving || isResizing ? 0.45 : 0), radius: 12, y: 4)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pillFrame = $0 }
    }

    private enum DragMode { case move, resize }
    @State private var dragMode: DragMode?

    /// Hold, then drag. Measured in global coordinates: the row itself moves while dragging,
    /// so local coordinates would shift under the finger and lose distance.
    private var holdAndDrag: some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                guard let drag else {
                    // Held long enough, finger not moved yet: lift the row.
                    if dragMode == nil { dragMode = .move; isMoving = true }
                    return
                }
                if dragMode == .move, moveOffset == 0, resizeOffset == 0, isInResizeGrip(drag.startLocation) {
                    dragMode = .resize
                    isMoving = false
                    isResizing = true
                }
                switch dragMode {
                case .resize: resizeOffset = drag.translation.height
                default: moveOffset = drag.translation.height
                }
            }
            .onEnded { _ in
                let newStart = previewStart, newDuration = previewDuration
                withAnimation(.snappy) {
                    if newStart != item.start || newDuration != item.duration {
                        item.start = newStart
                        item.duration = newDuration
                        if item.routineID != nil { item.isCustomized = true }
                    }
                    moveOffset = 0
                    resizeOffset = 0
                    isMoving = false
                    isResizing = false
                }
                dragMode = nil
                saveNow()
            }
    }

    /// Otherwise it waits for SwiftData's own save, 10 to 20 seconds later, and so do the calendar and the reminders.
    private func saveNow() {
        if context.hasChanges { try? context.save() }
    }

    private func isInResizeGrip(_ point: CGPoint) -> Bool {
        guard canResize else { return false }
        let grip = CGRect(x: pillFrame.minX - 12, y: pillFrame.maxY - 26,
                          width: pillFrame.width + 24, height: 36)
        return grip.contains(point)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if overlapsPrevious {
                Text("Tasks are \(Text("overlapping").foregroundStyle(Color.brand))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }
            HStack(spacing: 4) {
                Text("\(TimeFormat.range(previewStart, previewStart + previewDuration)) · \(TimeFormat.duration(previewDuration))")
                if item.routineID != nil {
                    Image(systemName: "repeat")
                }
                if item.isHard {
                    Image(systemName: "lock.fill")
                }
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Text(item.title)
                .font(.system(size: 16, weight: .medium))
                .strikethrough(item.isDone, color: .secondary)
                .foregroundStyle(item.isDone ? .secondary : .primary)
                .lineLimit(2)

            if item.status == .swapped || item.status == .started || item.status == .missed {
                Text(item.status.rawValue.capitalized)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(item.color.color)
            }

            extras
        }
        .padding(.top, overlapsPrevious ? 6 + TimelineMetrics.overlapTuck : 6)
    }

    /// Small symbol when the task has notes or subtasks; tap it to unfold the checklist right here.
    @ViewBuilder
    private var extras: some View {
        let subtasks = item.subtasks
        if !subtasks.isEmpty || !item.notes.isEmpty {
            Button {
                guard !subtasks.isEmpty else { onTap(); return }
                withAnimation(.snappy) { showSubtasks.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: subtasks.isEmpty ? "note.text" : "checklist")
                    if !subtasks.isEmpty {
                        Text("\(subtasks.filter(\.isDone).count)/\(subtasks.count)")
                            .monospacedDigit()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(showSubtasks ? 180 : 0))
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(subtasks.isEmpty ? "Has notes" : "Subtasks")

            if showSubtasks {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(subtasks) { subtask in
                        Button {
                            var list = item.subtasks
                            if let i = list.firstIndex(where: { $0.id == subtask.id }) { list[i].isDone.toggle() }
                            withAnimation(.snappy) { item.subtasks = list }
                            saveNow()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: subtask.isDone ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(subtask.isDone ? AnyShapeStyle(item.color.color)
                                                                    : AnyShapeStyle(.tertiary))
                                Text(subtask.title)
                                    .strikethrough(subtask.isDone, color: .secondary)
                                    .foregroundStyle(subtask.isDone ? .secondary : .primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .font(.subheadline)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 6)
                .transition(.opacity)
                .sensoryFeedback(.selection, trigger: subtasks.filter(\.isDone).count)
            }
        }
    }

    private var doneButton: some View {
        Button {
            withAnimation(.snappy) {
                if item.isDone {
                    item.status = .planned
                    if let context = item.modelContext { HistoryLog.removeCompleted(taskID: item.id, in: context) }
                } else {
                    item.status = .completed
                    if let context = item.modelContext {
                        HistoryLog.record(.completed, item, summary: "Finished \(item.title).", in: context)
                    }
                }
            }
            saveNow()
        } label: {
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1.5)
                if item.isDone {
                    Circle().fill(item.color.color)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 24, height: 24)
            .padding(.top, 12)
            .frame(width: 44, height: 44, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.success, trigger: item.isDone) { _, new in new }
        .accessibilityLabel(item.isDone ? "Mark not done" : "Mark done")
    }

    /// Thin line across the row showing how far into this task we are.
    private func nowMarker(_ progress: CGFloat) -> some View {
        HStack(spacing: 4) {
            // Right at the start the task's own start time is already there; don't print it twice.
            Text(progress * pillHeight < 14 ? "" : TimeFormat.time(now ?? 0))
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.brand)
                .padding(.horizontal, 4)
                .background(progress * pillHeight < 14 ? Color.clear : Color.canvas)
                .frame(width: TimelineMetrics.timeColumn, alignment: .trailing)
            Capsule()
                .fill(Color.brand)
                .frame(height: 1.5)
        }
        .offset(y: 4 + progress * pillHeight - 6)
        .allowsHitTesting(false)
    }
}
