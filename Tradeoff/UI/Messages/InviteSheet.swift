import SwiftData
import SwiftUI
import SwapEngine

/// "Coffee with Dana, Thu 17:00. Accept?" for a time someone emailed you. If you're already booked then, it shows
/// free times to offer instead, and the reply is only written from the ones you leave on.
struct InviteSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let review: SyncReview
    @State private var offer: ClashOffer?
    @State private var changed = false

    private var isClash: Bool { review.clash == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(review.question).font(.headline)
                    InviteDetails(review: review)
                }
                if isClash { timesSection }
                if let choices = review.choices {
                    Section("Which one works for you?") {
                        ForEach(choices, id: \.self) { time in
                            Button(time.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).hour().minute()), systemImage: "checkmark") {
                                HubSync.pick(time, for: review, in: context)
                                NotificationScheduler.reschedule(in: context)
                                dismiss()
                            }
                        }
                    }
                }
                Section {
                    if review.choices == nil { Button(isClash ? "Accept anyway" : "Accept", systemImage: "checkmark") { answer(.yes) } }
                    Button("Decline", systemImage: "xmark", role: .destructive) { answer(.no) }
                }
            }
            .navigationTitle(review.whatsApp == true ? "WhatsApp invite" : "Email invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        }
        .onAppear { if isClash && offer == nil { offer = HubSync.clashOffer(for: review, in: context) } }
    }

    @ViewBuilder private var timesSection: some View {
        if let current = offer, let times = Binding($offer) {
            Section {
                ClashTimes(offer: times)
                Button(current.buttonTitle, systemImage: current.isReady ? "paperplane" : "arrow.triangle.2.circlepath") { send() }
            } header: {
                Text("Do these times work for you?")
            } footer: {
                Text(review.whatsApp == true && !changed ? "Free in your Tradeoff day. Turn off any that don't work for you. WhatsApp then opens with the reply, and you send it."
                     : changed ? "One of those times was just taken, so nothing was sent. These are free now."
                     : "Free in your Tradeoff day. Turn off any that don't work for you.")
            }
        }
    }

    private func send() {
        guard var next = offer else { return }
        let ready = next.press()
        withAnimation { offer = next }
        guard ready else { return }
        guard HubSync.offer(next.kept, for: review, in: context) else {
            offer = HubSync.clashOffer(for: review, in: context)
            changed = true
            return
        }
        NotificationScheduler.reschedule(in: context)
        dismiss()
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
            if review.whatsApp == true {
                Text("Your answer opens WhatsApp with the reply. You choose the chat and send it.\nAccept: “\(yes)”\nDecline: “\(no)”")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("\(review.choices == nil ? "Accept" : "A yes") emails: “\(yes)”\(review.choices == nil ? "" : " (with the time you choose)")\nDecline emails: “\(no)”")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
