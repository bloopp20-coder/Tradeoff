import AppKit
import SwapEngine
import SwiftUI

/// The cards in the top right corner. They stay until you answer or say Later, and don't take the keyboard from
/// the app you're using.
@MainActor
final class InvitePanel {
    private let store: InviteStore
    private var panel: NSPanel?
    private var host: NSHostingController<InviteCards>?
    private var shown: Set<String> = []

    init(store: InviteStore) { self.store = store }

    func update() {
        let ids = Set(store.shown.map(\.id))
        guard !ids.isEmpty else {
            panel?.orderOut(nil)
            shown = []
            return
        }
        let panel = panel ?? make()
        self.panel = panel
        if !ids.isSubset(of: shown) { NSSound(named: "Glass")?.play() }
        shown = ids
        place()
        panel.orderFrontRegardless()
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        // Resizing the window while SwiftUI is laying it out starts another layout inside that one, without end.
        // So only `place` sizes it, and only once the layout is done.
        let host = NSHostingController(rootView: InviteCards(store: store) { [weak self] in
            DispatchQueue.main.async { self?.place() }
        })
        host.sizingOptions = []
        panel.contentViewController = host
        self.host = host
        return panel
    }

    /// Keeps the top right corner still while the card grows or shrinks.
    private func place() {
        guard let panel, let screen = NSScreen.main?.visibleFrame, let host else { return }
        let size = host.sizeThatFits(in: NSSize(width: 390, height: CGFloat.greatestFiniteMagnitude))
        let frame = NSRect(x: screen.maxX - size.width, y: screen.maxY - size.height, width: size.width, height: size.height)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }
}

private struct InviteCards: View {
    let store: InviteStore
    let resized: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ForEach(store.shown.prefix(3)) { InviteCard(store: store, invite: $0) }
        }
        .padding(14)
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
        // The panel never becomes the active window, and macOS greys out switches and buttons in those.
        .environment(\.appearsActive, true)
        .tint(.indigo)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { _ in resized() }
    }
}

struct InviteCard: View {
    let store: InviteStore
    let invite: Invite
    @State private var offer: ClashOffer?
    @State private var problem: String?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(!invite.choices.isEmpty ? "\(invite.title): which time?" : invite.isClash ? "\(invite.title) clashes" : "Accept \(invite.title)?").font(.headline)
                Spacer()
                Button("Later", systemImage: "xmark") { store.remindLater(invite) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Text(invite.choices.isEmpty ? "\(Self.text(invite.start)), from \(invite.from)" : "From \(invite.from)")
                .font(.subheadline).foregroundStyle(.secondary)
            if !invite.quote.isEmpty {
                // Words from the email, shown as a quote only.
                Text("“\(invite.quote)”").font(.footnote).italic().foregroundStyle(.secondary).lineLimit(3)
            }
            if !invite.choices.isEmpty {
                ForEach(invite.choices, id: \.self) { time in
                    Button { settle { () async throws(InviteStore.Failure) in try await store.pick(time, for: invite) } } label: {
                        Text(Self.text(time)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                HStack {
                    Text("Your choice is emailed.").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    declineButton
                }
            } else if invite.isClash {
                if let current = offer, let times = Binding($offer) {
                    Text("You're already booked then. Do these times work for you?").font(.subheadline)
                    ClashTimes(offer: times).toggleStyle(WideSwitch())
                    HStack {
                        Button(current.buttonTitle) { send() }.buttonStyle(.borderedProminent)
                        Spacer()
                        declineButton
                    }
                } else {
                    Text("You're already booked then. Open Tradeoff on your iPhone once, so this Mac gets your free times.")
                        .font(.subheadline)
                    HStack { Spacer(); declineButton }
                }
            } else {
                if let yes = invite.acceptText, let no = invite.declineText {
                    Text(invite.isWhatsApp ? "Your answer opens WhatsApp with the reply. You choose the chat and send it.\nAccept: “\(yes)”\nDecline: “\(no)”"
                         : "Accept emails: “\(yes)”\nDecline emails: “\(no)”").font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Accept") { answer(.accept) }.buttonStyle(.borderedProminent)
                    Spacer()
                    declineButton
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
        }
        .disabled(isSaving)
        .padding(16)
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.separator) }
        .shadow(radius: 8, y: 3)
        .onAppear { refresh() }
        .onChange(of: [invite.start, invite.end] + invite.choices) { refresh() }
        .onChange(of: invite.isClash) { refresh() }   // not on every change: that would undo your switches
    }

    private static func text(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).hour().minute())
    }

    private var declineButton: some View { Button("Decline", role: .destructive) { answer(.decline) } }

    private func refresh() { offer = invite.isClash ? store.offer(for: invite) : nil }

    private func send() {
        guard var next = offer else { return }
        let ready = next.press()
        offer = next
        if ready { answer(.times(next.kept)) }
    }

    private func answer(_ answer: SyncNotes.InviteAnswer) {
        settle { () async throws(InviteStore.Failure) in try await store.answer(invite, answer) }
    }

    private func settle(_ save: @escaping () async throws(InviteStore.Failure) -> Void) {
        isSaving = true
        problem = nil
        Task {
            do throws(InviteStore.Failure) {
                try await save()
            } catch .taken {
                refresh()
                problem = "One of those times was just taken, so nothing was sent. These are free now."
            } catch {
                problem = "Your answer couldn't be saved. Nothing was sent. Try again."
            }
            isSaving = false
        }
    }
}

/// The text on the left, the switch on the right, like on the iPhone. Drawn here because the system's switch is always
/// grey in a window that isn't active, and then on and off look the same.
private struct WideSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.15)) { configuration.isOn.toggle() }
        } label: {
            HStack {
                configuration.label
                Spacer()
                Capsule()
                    .fill(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 40, height: 22)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(radius: 1).padding(2)
                    }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
