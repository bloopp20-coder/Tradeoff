import CryptoKit
import Foundation
import Security

/// Asks the mail script in your Google account directly. macOS only fetches Google calendars about every 5 minutes,
/// so waiting for the calendar is slow; this has the script check the mail now and say what it found.
///
/// The script's address is open to anyone, so it only answers with a random key that is made here and stays in this
/// Mac's keychain. The script knows just its fingerprint.
enum ScriptLink {
    /// An open question, as it is in the calendar.
    struct Found: Decodable, Sendable {
        var id: String
        var title: String
        var start: Double
        var end: Double
        var notes: String
    }

    private struct Reply: Decodable { var invites: [Found]? }
    struct Unanswered: Error {}

    /// Your script's web app address (Deploy › Manage deployments), set once with
    /// `defaults write com.tradeoff.planner.mac scriptAddress https://script.google.com/macros/s/…/exec`.
    /// Not set: the Mac waits for the calendar instead.
    private static var address: URL? {
        UserDefaults.standard.string(forKey: "scriptAddress").flatMap(URL.init(string:))
    }
    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 25
        return URLSession(configuration: settings)
    }()

    static var fingerprint: String? { key.map { Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString() } }

    /// The invitations still waiting, after passing on `message` (an answer, or which device has the question).
    static func ask(_ message: [String: String] = [:]) async throws -> [Found] {
        guard let key, let address else { throw Unanswered() }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(message.merging(["key": key]) { $1 })
        let (data, _) = try await session.data(for: request)
        guard let found = try JSONDecoder().decode(Reply.self, from: data).invites else { throw Unanswered() }
        return found
    }

    /// Made once, 256 random bits.
    private static let key: String? = {
        let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.tradeoff.planner.mac",
                                     kSecAttrAccount: "mail script"]
        var saved: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &saved)
        if status == errSecSuccess { return (saved as? Data).flatMap { String(data: $0, encoding: .utf8) } }
        guard status == errSecItemNotFound else { return nil }   // locked or refused: never replace the real one
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let new = Data(bytes).base64EncodedString()
        let added = SecItemAdd(item.merging([kSecValueData: Data(new.utf8)]) { $1 } as CFDictionary, nil)
        return added == errSecSuccess ? new : nil
    }()
}
