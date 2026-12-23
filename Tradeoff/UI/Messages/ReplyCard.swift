import Contacts
import ContactsUI
import MessageUI
import SwapEngine
import SwiftData
import SwiftUI

/// One reply: who it's for, the text (editable), the times it offers, and the button that sends it on its way.
/// Used in the message sheet, on Connections, and when Shortcuts reports back.
struct ReplyCard: View {
    let id: UUID
    @Environment(\.modelContext) private var context
    @State private var outbox = ReplyOutbox.shared
    @State private var composing = false
    @State private var picking = false
    @State private var copied = false
    @State private var failed: String?

    var body: some View {
        if let reply = outbox.reply(id) {
            VStack(alignment: .leading, spacing: 12) {
                header(reply)
                switch reply.state {
                case .draft: draft(reply)
                case .opened: opened(reply)
                case .sent:
                    Label(reply.attempt?.state == .confirmed ? "Sent (Shortcuts confirmed)" : "Sent",
                          systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .padding(.vertical, 4)
            .buttonStyle(.borderless)   // several buttons in one list row: each reacts to its own tap
            .sheet(isPresented: $composing) {
                MessageComposer(phone: outbox.contact(reply.contactID)?.phone, text: reply.text) { sent in
                    composing = false
                    if sent { outbox.markSent(id) }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $picking) {
                ContactPicker(wantsEmail: reply.app.needsEmail) { contact in
                    picking = false
                    guard let contact else { return }
                    outbox.update(id) { $0.contactID = contact.id; $0.name = contact.name }
                }
                .ignoresSafeArea()
            }
            // Waits out the 20 seconds Shortcuts gets to answer.
            .task(id: reply.attempt) {
                guard let attempt = reply.attempt, attempt.state == .running else { return }
                let left = SendAttempt.patience - Date.now.timeIntervalSince(attempt.startedAt)
                try? await Task.sleep(for: .seconds(max(0, left) + 0.2))
                if !Task.isCancelled { outbox.tick(id) }
            }
        }
    }

    private func header(_ reply: PendingReply) -> some View {
        HStack {
            Label(reply.name, systemImage: reply.app.icon).font(.headline)
            Spacer()
            if reply.state == .draft, reply.app.needsPhone || reply.app.needsEmail {
                Button(outbox.contact(reply.contactID) == nil ? "Choose person" : "Change") { picking = true }.font(.subheadline)
            }
        }
    }

    // MARK: Before sending

    @ViewBuilder
    private func draft(_ reply: PendingReply) -> some View {
        TextField("Reply", text: Binding(get: { reply.text }, set: { new in outbox.update(id) { $0.text = new } }), axis: .vertical)
            .padding(10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        ForEach(ReplyService.takenTimes(reply, in: context).map(ReplyService.describe), id: \.self) { time in
            Label("\(time) is now taken. Change it before sending.", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(.orange)
        }
        let route = outbox.route(for: reply)
        Text(explanation(route, reply)).font(.footnote).foregroundStyle(.secondary)
        if let failed { Text(failed).font(.footnote).foregroundStyle(.red) }
        HStack {
            if route != .notInstalled {
                Button(buttonTitle(route, reply)) { send(route, reply) }
                    .buttonStyle(.borderedProminent)
                    .disabled(reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Button(copied ? "Copied" : "Copy the text") { UIPasteboard.general.string = reply.text; copied = true }
                    .buttonStyle(.bordered)
            }
            Spacer()
            Button("Discard", role: .destructive) { outbox.remove(id) }
        }
    }

    private func explanation(_ route: ReplyOutbox.Route, _ reply: PendingReply) -> String {
        switch route {
        case .shortcut: "Sends it to \(reply.name) through your shortcut when you tap Send."
        case .link where reply.app.needsEmail: "Opens \(reply.app.name) with this text, and copies it in case it's missing there. You press send."
        case .link: "Opens \(reply.app.name) with this text. You press send there."
        case .messages: "Opens a message with this text. You press send there."
        case .copy(nil): "Copies the text, so you can paste it where the message came from."
        case .copy: reply.app.needsPhone || reply.app.needsEmail
            ? "Choose the person to open their chat. For a group, this copies the text and opens \(reply.app.name)."
            : "Copies the text and opens \(reply.app.name). Paste it in the chat."
        case .notInstalled: "\(reply.app.name) isn't on this iPhone, so Tradeoff can't open it."
        }
    }

    private func buttonTitle(_ route: ReplyOutbox.Route, _ reply: PendingReply) -> String {
        switch route {
        case .shortcut: "Send"
        case .link, .messages: "Open \(reply.app.name)"
        case .copy(nil): "Copy"
        case .copy: "Copy and open"
        case .notInstalled: ""
        }
    }

    private func send(_ route: ReplyOutbox.Route, _ reply: PendingReply) {
        failed = nil
        switch route {
        case .shortcut:
            outbox.runShortcut(id)
        case .link(let url):
            // Outlook and Teams sometimes open without the text, so it's also ready to paste.
            if reply.app.needsEmail { UIPasteboard.general.string = reply.text }
            open(url, reply)
        case .messages:
            if MFMessageComposeViewController.canSendText() { composing = true }
            else { failed = "This iPhone isn't set up to send messages." }
        case .copy(let url):
            UIPasteboard.general.string = reply.text
            if let url { open(url, reply) } else { outbox.update(id) { $0.state = .opened } }
        case .notInstalled:
            break
        }
    }

    private func open(_ url: URL, _ reply: PendingReply) {
        UIApplication.shared.open(url) { opened in
            Task { @MainActor in
                if opened { outbox.update(id) { $0.state = .opened } }
                else { failed = "Couldn't open \(reply.app.name)." }
            }
        }
    }

    // MARK: After

    @ViewBuilder
    private func opened(_ reply: PendingReply) -> some View {
        Text("“\(reply.text)”").font(.footnote).foregroundStyle(.secondary)
        if reply.attempt?.state == .running {
            HStack(spacing: 10) { ProgressView(); Text("Waiting for Shortcuts…") }
        } else if reply.attempt != nil {
            // Never sent a second time by Tradeoff: only you can tell whether it already went out.
            Label("Check WhatsApp first: it may already have gone out.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            HStack {
                Button("It was sent") { outbox.markSent(id) }.buttonStyle(.bordered)
                Button("Open the chat") {
                    guard let phone = outbox.contact(reply.contactID)?.phone.flatMap({ PhoneNumber.international($0) }),
                          let url = ReplyLinks.whatsApp(phone: phone, text: reply.text) else { return }
                    UIApplication.shared.open(url)
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Discard", role: .destructive) { outbox.remove(id) }
            }
        } else {
            Text("Did you send it?")
            HStack {
                Button("Yes, sent") { outbox.markSent(id) }.buttonStyle(.borderedProminent)
                Button("Not yet") { outbox.update(id) { $0.state = .draft } }.buttonStyle(.bordered)
            }
        }
    }
}

/// Apple's own message window. You press send in it.
struct MessageComposer: UIViewControllerRepresentable {
    let phone: String?
    let text: String
    let onFinish: @MainActor (_ sent: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.recipients = phone.map { [$0] }
        controller.body = text
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, @preconcurrency MFMessageComposeViewControllerDelegate {
        let onFinish: @MainActor (Bool) -> Void
        init(onFinish: @escaping @MainActor (Bool) -> Void) { self.onFinish = onFinish }

        @MainActor func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                                     didFinishWith result: MessageComposeResult) {
            onFinish(result == .sent)
        }
    }
}

/// Apple's contact picker. Tradeoff only sees the one number or address you tap, so it needs no Contacts permission.
struct ContactPicker: UIViewControllerRepresentable {
    let wantsEmail: Bool
    let onPick: @MainActor (ReplyContact?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.displayedPropertyKeys = [wantsEmail ? CNContactEmailAddressesKey : CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: wantsEmail ? "emailAddresses.@count > 0" : "phoneNumbers.@count > 0")
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, @preconcurrency CNContactPickerDelegate {
        let onPick: @MainActor (ReplyContact?) -> Void
        init(onPick: @escaping @MainActor (ReplyContact?) -> Void) { self.onPick = onPick }

        @MainActor func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
            let name = CNContactFormatter.string(from: property.contact, style: .fullName) ?? "Contact"
            let phone = (property.value as? CNPhoneNumber)?.stringValue
            let email = property.value as? String
            onPick(ReplyOutbox.shared.remember(name: name, phone: phone, email: phone == nil ? email : nil))
        }

        @MainActor func contactPickerDidCancel(_ picker: CNContactPickerViewController) { onPick(nil) }
    }
}
