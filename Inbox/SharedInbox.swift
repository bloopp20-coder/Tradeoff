// Compiled into both the app and the Share extension.
import Foundation

/// A message or screenshot you shared to Tradeoff, waiting for you to look at it in the app.
struct SharedMessage: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var receivedAt = Date()
    var text: String?
    /// A picture in the same folder, read on this iPhone when you open it.
    var imageName: String?
}

/// The folder both sides can see. The extension only ever adds files here; the app reads and removes them,
/// so the two never write to the database at the same time.
enum SharedInbox {
    static let groupID = "group.com.tradeoff.planner"

    static var folder: URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else { return nil }
        let folder = base.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @discardableResult
    static func add(text: String?, image: Data?) -> SharedMessage? {
        guard let folder else { return nil }
        var message = SharedMessage(text: text)
        do {
            if let image {
                let name = "\(message.id.uuidString).image"
                try image.write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
                message.imageName = name
            }
            try JSONEncoder().encode(message).write(to: folder.appendingPathComponent("\(message.id.uuidString).json"),
                                                    options: [.atomic, .completeFileProtection])
            return message
        } catch {
            return nil
        }
    }

    /// Oldest first.
    static func all() -> [SharedMessage] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(SharedMessage.self, from: Data(contentsOf: $0)) }
            .sorted { $0.receivedAt < $1.receivedAt }
    }

    static func image(of message: SharedMessage) -> Data? {
        guard let folder, let name = message.imageName else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func remove(_ message: SharedMessage) {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(message.id.uuidString).json"))
        if let name = message.imageName { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }
}
