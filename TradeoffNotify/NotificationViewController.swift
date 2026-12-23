import SwapEngine
import SwiftUI
import UIKit
import UserNotifications
import UserNotificationsUI

/// The opened notification for a clash: a switch for each free time. "Send" sits under it as the notification's button.
@objc(NotificationViewController)
final class NotificationViewController: UIViewController, @preconcurrency UNNotificationContentExtension {
    private let model = ClashModel()
    private lazy var host = UIHostingController(rootView: ClashNotificationView(model: model))
    private var eventKey: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        model.changed = { [weak self] in self?.refreshButtons(); self?.view.setNeedsLayout() }
    }

    /// iOS sizes the notification from this, so it follows the text and the number of times.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = host.sizeThatFits(in: CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude))
        if abs(size.height - preferredContentSize.height) > 0.5 {
            preferredContentSize = CGSize(width: view.bounds.width, height: size.height)
        }
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        eventKey = content.userInfo[ClashNotice.eventKeyInfo] as? String
        model.title = content.title
        model.detail = content.body.components(separatedBy: " Free instead:")[0].components(separatedBy: " Hold to")[0]   // it's open, with the times below
        model.offer = (content.userInfo[ClashNotice.offerInfo] as? Data).flatMap { try? JSONDecoder().decode(ClashOffer.self, from: $0) }
        refreshButtons()
    }

    func didReceive(_ response: UNNotificationResponse,
                    completionHandler completion: @escaping (UNNotificationContentExtensionResponseOption) -> Void) {
        guard response.actionIdentifier == ClashNotice.sendAction, var offer = model.offer, let eventKey else {
            completion(.dismissAndForwardAction)
            return
        }
        guard offer.press() else {
            withAnimation { model.offer = offer }
            completion(.doNotDismiss)
            return
        }
        ClashNotice.save(offer, for: eventKey)
        completion(.dismissAndForwardAction)
    }

    private func refreshButtons() {
        guard let offer = model.offer else { return }
        extensionContext?.notificationActions = [
            UNNotificationAction(identifier: ClashNotice.sendAction, title: offer.buttonTitle, options: [.authenticationRequired],
                                 icon: UNNotificationActionIcon(systemImageName: offer.isReady ? "paperplane" : "arrow.triangle.2.circlepath")),
            UNNotificationAction(identifier: ClashNotice.declineAction, title: "Decline", options: [.authenticationRequired],
                                 icon: UNNotificationActionIcon(systemImageName: "xmark")),
        ]
    }
}

@MainActor @Observable
private final class ClashModel {
    var title = ""
    var detail = ""
    var offer: ClashOffer? { didSet { if offer != oldValue { changed() } } }
    @ObservationIgnored var changed: () -> Void = {}
}

private struct ClashNotificationView: View {
    @Bindable var model: ClashModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.headline)
                Text(model.detail).font(.footnote).foregroundStyle(.secondary)
            }
            if let offer = Binding($model.offer) {
                Text("Do these times work for you?").font(.subheadline)
                ClashTimes(offer: offer)
            }
        }
        .padding()
        .tint(.indigo)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
