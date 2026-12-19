import SwiftUI
import SwiftData

/// "Homework is on now · 48 min left · Start". One tap to start; no report needed.
struct NowCard: View {
    let item: TaskItem
    let now: Int
    let grace: Int

    @Environment(\.modelContext) private var context
    @State private var appState = AppState.shared

    private var late: Int { now - item.start }
    private var left: Int { item.end - now }
    private var isLate: Bool { late >= grace }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(item.color.color, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(isLate ? "\(item.title) hasn't started" : "\(item.title) is on now")
                        .font(.headline)
                    Text(isLate ? "\(TimeFormat.duration(left)) left. Even 10 minutes counts."
                                : "\(TimeFormat.duration(left)) left, until \(TimeFormat.time(item.end)).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy) { CheckInService.start(item, in: context) }
                } label: {
                    Label("Start now", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.brand, in: Capsule())
                }
                Button {
                    appState.checkInSkipsQuestion = true
                    appState.checkInTaskID = item.id
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 40)
                        .background(Color.hairline, in: Capsule())
                }
                .accessibilityLabel("Doing something else")
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(item.color.color.opacity(isLate ? 0.6 : 0.25), lineWidth: 1)
        }
        .padding(.bottom, 12)
        .sensoryFeedback(.impact(weight: .light), trigger: isLate)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
