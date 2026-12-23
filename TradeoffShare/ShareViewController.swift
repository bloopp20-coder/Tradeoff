import SwapEngine
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// The "Tradeoff" button in the share sheet. It shows what it found, and hands the message to the app on your tap.
/// Nothing is added to your plan here: iOS doesn't let a share sheet open its app, so a notification takes you there.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model, onCancel: { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }, onAdd: { [weak self] in
            self?.save()
        }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await load() }
    }

    private func load() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            if let data = await imageData(provider) { model.image = data; break }
        }
        if model.image == nil {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = await string(provider), !text.isEmpty { model.text = text; break }
            }
        }
        if model.image == nil, model.text == nil {
            // Some apps put the words on the item itself instead of attaching them.
            model.text = (extensionContext?.inputItems.first as? NSExtensionItem)?.attributedContentText?.string
        }
        model.loaded = true
    }

    private func string(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                continuation.resume(returning: (value as? NSString) as String?)
            }
        }
    }

    private func imageData(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func save() {
        guard SharedInbox.add(text: model.text, image: model.image) != nil else {
            model.failed = true
            return
        }
        Task {
            let content = UNMutableNotificationContent()
            content.title = "Ready in Tradeoff"
            content.body = "Tap to check the details and add it."
            content.sound = .default
            let request = UNNotificationRequest(identifier: "shared-inbox", content: content,
                                                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
            try? await UNUserNotificationCenter.current().add(request)
            extensionContext?.completeRequest(returningItems: nil)
        }
    }
}

@MainActor @Observable
final class ShareModel {
    var text: String?
    var image: Data?
    var loaded = false
    var failed = false
}

private struct ShareView: View {
    let model: ShareModel
    let onCancel: () -> Void
    let onAdd: () -> Void

    private var event: MessageEvent? {
        model.text.map { MessageParser(sentKey: WallClock.key(for: .now)).parse($0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if !model.loaded {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let data = model.image {
                    if let image = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 600, height: 600)) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                            .frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Text("Tradeoff reads the picture on this iPhone when you open it.").foregroundStyle(.secondary)
                } else if let event, let text = model.text {
                    Section("Message") { Text(event.body.isEmpty ? text : event.body).lineLimit(8) }
                    Section("Found") {
                        LabeledContent("What", value: event.title)
                        LabeledContent("When", value: when(event))
                    }
                } else {
                    Text("There's no text or picture here that Tradeoff can read.").foregroundStyle(.secondary)
                }
                if model.failed { Text("Couldn't save it. Try again.").foregroundStyle(.red) }
            }
            .navigationTitle("Tradeoff")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue", action: onAdd).disabled(model.text == nil && model.image == nil)
                }
            }
        }
    }

    private func when(_ event: MessageEvent) -> String {
        guard let key = event.dayKey, let minute = event.minute, let date = WallClock.date(dayKey: key, minute: minute) else {
            return "No clear time. Tradeoff will ask."
        }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}
