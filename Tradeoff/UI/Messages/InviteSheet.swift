import SwiftData
import SwiftUI

/// "Coffee with Dana, Thu 17:00. Accept?" for a time someone emailed you.
struct InviteSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let review: SyncReview

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(review.question).font(.headline)
                    InviteDetails(review: review)
                }
                Section {
                    Button("Accept", systemImage: "checkmark") { answer(.yes) }
                    Button("Decline", systemImage: "xmark", role: .destructive) { answer(.no) }
                }
            }
            .navigationTitle("Email invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        }
        // Swiped away or "Later": it waits in Settings › Connections, and is asked again next time the app starts.
        .onDisappear { AppState.shared.laterInvites.insert(review.id) }
    }

    private func answer(_ answer: HubSync.Answer) {
        HubSync.resolve(review, answer, in: context)
        NotificationScheduler.reschedule(in: context)
        dismiss()
    }
}

/// Who wrote, their words, what you already have then, and exactly what each answer sends.
struct InviteDetails: View {
    @Environment(\.modelContext) private var context
    let review: SyncReview

    var body: some View {
        if let from = review.replyTo { LabeledContent("From", value: from).font(.footnote) }
        if let quote = review.detail, !quote.isEmpty {
            // Words from the email, shown as a quote only.
            Text("“\(quote)”").font(.footnote).italic().foregroundStyle(.secondary)
        }
        ForEach(HubSync.clashes(with: review, in: context), id: \.self) { title in
            Label("Overlaps \(title)", systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
        }
        if let yes = review.replyText, let no = review.declineText {
            Text("Accept emails: “\(yes)”\nDecline emails: “\(no)”").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
