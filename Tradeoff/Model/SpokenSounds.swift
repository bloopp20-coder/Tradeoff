import AVFoundation
import Foundation
import UserNotifications

/// Turns a short question into the notification's own sound, so a locked iPhone says it out loud.
///
/// iOS doesn't run the app when a notification fires, so nothing can speak then. Instead, while the app is
/// running, each upcoming question is recorded with the on-device voice into `Library/Sounds`, and the
/// notification plays that file. iOS plays the default sound for files over 30 s, so lines stay short.
/// In silent mode iOS only vibrates, as with any notification sound.
@MainActor
enum SpokenSounds {
    static let settingKey = "speakNotifications"
    static var isOn: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    private static let prefix = "tradeoff-say-"
    private static var rendering: Set<String> = []
    private static var synthesizer: AVSpeechSynthesizer?

    private static var folder: URL? {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let url = library.appending(path: "Sounds", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Same words and voice → same file, so nothing is recorded twice.
    static func fileName(for line: String) -> String {
        let voice = VoiceSpeaker.bestVoice?.identifier ?? "default"
        var hash: UInt64 = 1469598103934665603   // FNV-1a: stable between launches, unlike `hashValue`
        for byte in ("pcm16|" + voice + "|" + line).utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return prefix + String(hash, radix: 16) + ".caf"
    }

    /// The spoken sound if it's ready. If not, records it for next time and returns nil (use the default sound).
    static func sound(for line: String) -> UNNotificationSound? {
        guard isOn, let folder else { return nil }
        let name = fileName(for: line)
        if FileManager.default.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false)) {
            return UNNotificationSound(named: UNNotificationSoundName(name))
        }
        pending.append(line)
        return nil
    }

    private static var pending: [String] = []

    /// Records every line asked for since the last call, then calls `done` if anything new was made
    /// (so the caller can point the notifications at the new files). Deletes files no longer needed.
    static func finish(keeping lines: Set<String>, done: @escaping @MainActor () -> Void) {
        let todo = pending.filter { !rendering.contains(fileName(for: $0)) }
        pending = []
        removeUnused(keeping: Set(lines.map(fileName)))
        guard !todo.isEmpty else { return }
        Task { @MainActor in
            var made = false
            for line in Array(Set(todo)) where await render(line) { made = true }
            if made { done() }
        }
    }

    private static func removeUnused(keeping names: Set<String>) {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        else { return }
        for file in files where file.hasPrefix(prefix) && !names.contains(file) && !rendering.contains(file) {
            try? FileManager.default.removeItem(at: folder.appending(path: file))
        }
    }

    /// Writes the voice to a .caf file. Returns whether a file was made.
    private static func render(_ line: String) async -> Bool {
        guard let folder else { return false }
        let name = fileName(for: line)
        let url = folder.appending(path: name)
        let partial = folder.appending(path: "partial-" + name)
        rendering.insert(name)
        defer { rendering.remove(name) }

        let utterance = AVSpeechUtterance(string: line)
        utterance.voice = VoiceSpeaker.bestVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        let synth = AVSpeechSynthesizer()
        synthesizer = synth   // kept alive until writing finishes

        let ok: Bool = await withCheckedContinuation { continuation in
            let writer = BufferWriter(url: partial) { continuation.resume(returning: $0) }
            synth.write(utterance) { buffer in writer.append(buffer) }
        }
        synthesizer = nil
        guard ok else { try? FileManager.default.removeItem(at: partial); return false }
        try? FileManager.default.removeItem(at: url)
        return (try? FileManager.default.moveItem(at: partial, to: url)) != nil
    }
}

/// Collects the synthesizer's audio into a file. The synthesizer calls back off the main thread.
private final class BufferWriter: @unchecked Sendable {
    private let url: URL
    private var file: AVAudioFile?
    private var frames: AVAudioFrameCount = 0
    private var finished = false
    private let done: (Bool) -> Void
    private let lock = NSLock()

    init(url: URL, done: @escaping (Bool) -> Void) {
        self.url = url
        self.done = done
    }

    func append(_ buffer: AVAudioBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
            // An empty buffer marks the end.
            finished = true
            file = nil   // closes the file
            done(frames > 0)
            return
        }
        do {
            if file == nil {
                try? FileManager.default.removeItem(at: url)
                // Stored as plain 16-bit PCM, the format notification sounds are documented to support.
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: pcm.format.sampleRate,
                    AVNumberOfChannelsKey: pcm.format.channelCount,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                ]
                file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
            }
            try file?.write(from: pcm)
            frames += pcm.frameLength
        } catch {
            finished = true
            file = nil
            done(false)
        }
    }
}
