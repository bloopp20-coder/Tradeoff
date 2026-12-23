import SwapEngine
import SwiftUI

/// What Tradeoff can do with each message app, and the people it can send to for you.
struct MessageAppsScreen: View {
    @State private var outbox = ReplyOutbox.shared

    var body: some View {
        List {
            if !outbox.waiting.isEmpty {
                Section("Replies waiting") {
                    ForEach(outbox.waiting) { ReplyCard(id: $0.id) }
                }
            }
            Section {
                ForEach(MessageApp.allCases.filter { $0 != .other }) { app in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: app.icon).foregroundStyle(Color.brand).frame(width: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(app.name)
                                Spacer()
                                if !app.isInstalled { Text("Not installed").font(.caption).foregroundStyle(.secondary) }
                            }
                            Text(app.ability).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Apps")
            } footer: {
                Text("In any of them, share a message or a screenshot and pick Tradeoff. If an app has no Share button for text, copy the message or take a screenshot. Tradeoff can't read your chats by itself, and never sends anything you haven't approved.")
            }
            Section {
                ForEach(outbox.contacts) { contact in
                    NavigationLink {
                        ContactScreen(id: contact.id)
                    } label: {
                        LabeledContent(contact.name, value: contact.sendsForMe ? "Sends for me" : "")
                    }
                }
                .onDelete { offsets in offsets.map { outbox.contacts[$0].id }.forEach(outbox.removeContact) }
            } header: {
                Text("People")
            } footer: {
                Text(outbox.contacts.isEmpty ? "People you reply to appear here."
                                             : "Open someone to let Tradeoff press send in WhatsApp for you.")
            }
        }
        .navigationTitle("Message apps")
    }
}

/// One person: their number, and the guide for the shortcut that sends for you.
struct ContactScreen: View {
    let id: UUID
    @State private var outbox = ReplyOutbox.shared
    @State private var copied = false

    var body: some View {
        if let contact = outbox.contact(id) {
            List {
                Section {
                    if let phone = contact.phone { LabeledContent("Phone", value: phone) }
                    if let email = contact.email { LabeledContent("Email", value: email) }
                }
                if contact.phone != nil {
                    Section {
                        Toggle("Send WhatsApp replies for me", isOn: Binding(
                            get: { contact.sendsForMe }, set: { outbox.setSendsForMe(id, $0) }))
                    } footer: {
                        Text("Turn this on only after making the shortcut below. You still see every reply first: nothing goes out until you tap Send.")
                    }
                    Section {
                        step(1, "Copy this name.")
                        Button { UIPasteboard.general.string = contact.shortcutName; copied = true } label: {
                            Label(copied ? "Copied" : contact.shortcutName, systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        step(2, "Open Shortcuts and make a new shortcut with exactly that name.")
                        if let url = URL(string: "shortcuts://create-shortcut") {
                            Button { UIApplication.shared.open(url) } label: { Label("Open Shortcuts", systemImage: "square.stack.3d.up") }
                        }
                        step(3, "Add WhatsApp's “Send Message” action. If it isn't in the list, your WhatsApp doesn't offer it: leave the switch off, and replies open in WhatsApp for you to send.")
                        step(4, "Set the recipient to \(contact.name). Check the number.")
                        step(5, "Set the message to “Shortcut Input”, then tap Done and turn on the switch above.")
                    } header: {
                        Text("Make \(contact.name)'s shortcut")
                    }
                }
            }
            .navigationTitle(contact.name)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Not here anymore", systemImage: "person.slash")
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "\(number).circle.fill").foregroundStyle(Color.brand) }
    }
}
