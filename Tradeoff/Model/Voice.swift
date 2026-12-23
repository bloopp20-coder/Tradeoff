import Foundation
import AVFoundation
import Speech
#if canImport(FoundationModels)
import FoundationModels
#endif
import SwapEngine

/// Listens for one spoken answer with on-device speech recognition. Audio never leaves the phone:
/// if this iPhone can't recognize speech on-device, voice is turned off rather than using Apple's servers.
@MainActor @Observable
final class VoiceListener {
    enum State: Equatable {
        case idle
        case listening
        case denied
        case unavailable
    }

    private(set) var state: State = .idle
    /// Live words as they are heard.
    private(set) var transcript = ""
    /// Rough input level, 0…1, for the pulsing mic.
    private(set) var level: Double = 0

    private let recognizer: SFSpeechRecognizer?
    /// Made fresh for every listen, after the session is in recording mode. An engine whose input was
    /// touched while the session was playback-only keeps a dead 0-channel format, and recording with it crashes.
    private var audio: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var limitTimer: Task<Void, Never>?
    private var onFinish: ((String) -> Void)?
    private var session = 0

    init() {
        // The answer matcher understands English, so listen in English.
        let current = Locale.current
        let locale = current.language.languageCode == .english ? current : Locale(identifier: "en-US")
        recognizer = SFSpeechRecognizer(locale: locale)
    }

    var isAvailable: Bool { recognizer?.supportsOnDeviceRecognition == true }

    /// Asks for microphone and speech access the first time. Returns whether both are allowed.
    func authorize() async -> Bool {
        guard await Self.speechAuthorization() == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// Listens until the speaker pauses, then calls `onFinish` with what was said (may be empty).
    func listen(onFinish: @escaping (String) -> Void) async {
        stop()
        guard isAvailable, let recognizer else { state = .unavailable; return }
        guard await authorize() else { state = .denied; return }

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: [])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let audio = AVAudioEngine()
            let format = audio.inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                // No usable microphone right now (e.g. another app holds it). Don't record.
                stop()
                state = .unavailable
                return
            }
            self.audio = audio

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .confirmation
            request.contextualStrings = CategoryLibrary.app.categories.flatMap { [$0.name] + $0.aliases.prefix(4) }
            self.request = request

            session += 1
            let id = session
            Self.installTap(on: audio, format: format, request: request) { [weak self] level in
                Task { @MainActor in self?.level = level }
            }
            audio.prepare()
            try audio.start()

            transcript = ""
            self.onFinish = onFinish
            state = .listening
            task = Self.recognize(recognizer, request: request) { [weak self] text, isFinal, failed in
                Task { @MainActor in self?.heard(text, isFinal: isFinal, failed: failed, session: id) }
            }
            // Give up after 12 seconds, or 5 seconds of silence before anything is said.
            limitTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { return }
                self?.finish()
            }
            restartSilenceTimer(after: 5)
        } catch {
            stop()
            state = .unavailable
        }
    }

    /// Stops listening without reporting anything.
    func stop() {
        silenceTimer?.cancel()
        limitTimer?.cancel()
        onFinish = nil
        teardown()
        if state == .listening { state = .idle }
    }

    private func heard(_ text: String?, isFinal: Bool, failed: Bool, session id: Int) {
        guard id == session, state == .listening else { return }
        if let text, !text.isEmpty, text != transcript {
            transcript = text
            restartSilenceTimer(after: 1.3)
        }
        if isFinal || failed { finish() }
    }

    private func restartSilenceTimer(after seconds: Double) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func finish() {
        guard state == .listening else { return }
        silenceTimer?.cancel()
        limitTimer?.cancel()
        let callback = onFinish
        onFinish = nil
        teardown()
        state = .idle
        callback?(transcript)
    }

    private func teardown() {
        if let audio {
            if audio.isRunning { audio.stop() }
            audio.inputNode.removeTap(onBus: 0)
        }
        audio = nil
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // iOS answers on a background queue, so this closure must not belong to the main actor.
    private nonisolated static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
    }

    // Runs on the audio thread, so it lives outside the main actor.
    private nonisolated static func installTap(on engine: AVAudioEngine, format: AVAudioFormat,
                                               request: SFSpeechAudioBufferRecognitionRequest,
                                               level: @escaping @Sendable (Double) -> Void) {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
            let rms = sqrt(sum / Float(buffer.frameLength))
            level(min(1, Double(rms) * 12))
        }
    }

    private nonisolated static func recognize(_ recognizer: SFSpeechRecognizer,
                                              request: SFSpeechAudioBufferRecognitionRequest,
                                              update: @escaping @Sendable (String?, Bool, Bool) -> Void)
        -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            update(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
        }
    }
}

/// Says the check-in question out loud with the built-in on-device voice.
@MainActor
final class VoiceSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    /// For a last line said as the sheet closes, so closing doesn't cut it off.
    static let parting = VoiceSpeaker()

    private let synthesizer = AVSpeechSynthesizer()
    private var onDone: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String, then done: @escaping () -> Void = {}) {
        stop()
        // Speak through the normal media path at full quality. The microphone setup
        // (playAndRecord / measurement) routes audio like a phone call and makes the voice sound thin and quiet.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        onDone = done
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.prefersAssistiveTechnologySettings = true
        synthesizer.speak(utterance)
    }

    /// The nicest English voice on this iPhone: Premium, then Enhanced, then the default.
    /// More voices: Settings › Accessibility › Spoken Content › Voices › English.
    /// Going through all voices takes a while, so the last answer is used at once and checked off to the side.
    static var bestVoice: AVSpeechSynthesisVoice? {
        if let voice { return voice }
        voice = UserDefaults.standard.string(forKey: voiceKey).flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? findBestVoice()
        return voice
    }
    private static var voice: AVSpeechSynthesisVoice?
    private static let voiceKey = "voice.best"

    /// Notices a voice you downloaded or removed since last time. Returns whether it changed.
    static func refreshBestVoice() async -> Bool {
        let found = await Task.detached(priority: .utility) { findBestVoice()?.identifier }.value
        guard let found, found != UserDefaults.standard.string(forKey: voiceKey) else { return false }
        UserDefaults.standard.set(found, forKey: voiceKey)
        let changed = voice != nil && voice?.identifier != found
        voice = AVSpeechSynthesisVoice(identifier: found)
        return changed
    }

    private nonisolated static func findBestVoice() -> AVSpeechSynthesisVoice? {
        let preferred = Locale.current.language.languageCode == .english
            ? Locale.current.identifier.replacingOccurrences(of: "_", with: "-") : "en-US"
        let english = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        func rank(_ v: AVSpeechSynthesisVoice) -> (Int, Int) {
            (v.quality == .premium ? 2 : v.quality == .enhanced ? 1 : 0, v.language == preferred ? 1 : 0)
        }
        return english.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    func stop() {
        onDone = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            let done = self.onDone
            self.onDone = nil
            if done == nil {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            done?()
        }
    }
}

/// Turns a spoken or typed answer into a check-in action.
enum VoiceAnswer {
    enum Meaning: Equatable {
        case answer(CheckInAnswer)
        case snooze
        case skip
        /// A plain "no" to "Did you start?" (no activity named).
        case no
        /// "Stop reminding me about this."
        case stopReminding
        case unknown
    }

    /// Answer to "Did you start X?". A named activity wins ("no, I'm gaming").
    static func interpretStarted(_ text: String, missedCategoryID: String) async -> Meaning {
        if asksToStopReminding(text) { return .stopReminding }
        let lower = " " + text.lowercased().filter { $0.isLetter || $0 == " " || $0 == "'" } + " "
        if [" not yet ", " in a minute ", " later ", " soon ", " give me "].contains(where: lower.contains) { return .snooze }
        if [" skip ", " not today "].contains(where: lower.contains) { return .skip }
        switch IntentMatcher(library: .app).interpret(text, missedCategoryID: missedCategoryID) {
        case .doingSomethingElse(let id): return .answer(.doingSomethingElse(categoryID: id))
        case .doingIt: return .answer(.doingIt)
        case .snooze: return .snooze
        case .unknown: break
        }
        switch confirmation(text) {
        case true?: return .answer(.doingIt)
        case false?: return .no
        case nil: return await interpret(text, missedCategoryID: missedCategoryID)
        }
    }

    static let askAloudKey = "voice.askAloud"

    /// Layer 1: keywords (instant, always works). Layer 2: Apple's on-device model, when this iPhone has it.
    static func interpret(_ text: String, missedCategoryID: String) async -> Meaning {
        if asksToStopReminding(text) { return .stopReminding }
        let lower = " " + text.lowercased() + " "
        if [" skip ", " skipping ", " not doing it ", " not today "].contains(where: lower.contains) { return .skip }
        switch IntentMatcher(library: .app).interpret(text, missedCategoryID: missedCategoryID) {
        case .doingIt: return .answer(.doingIt)
        case .doingSomethingElse(let id): return .answer(.doingSomethingElse(categoryID: id))
        case .snooze: return .snooze
        case .unknown:
            if let id = await classify(text), id != missedCategoryID {
                return .answer(.doingSomethingElse(categoryID: id))
            }
            return .unknown
        }
    }

    /// "Stop reminding me (about this)", "don't remind me", "no more reminders"…
    static func asksToStopReminding(_ text: String) -> Bool {
        let words = " " + text.lowercased().filter { $0.isLetter || $0 == " " || $0 == "'" }
            .replacingOccurrences(of: "'", with: "") + " "
        return [" stop reminding ", " dont remind ", " do not remind ", " no more reminders ", " stop asking ",
                " stop the reminders "].contains(where: words.contains)
    }

    /// "yes" / "no" after the trade is read out.
    static func confirmation(_ text: String) -> Bool? {
        let words = " " + text.lowercased().filter { $0.isLetter || $0 == " " } + " "
        let yes = [" yes ", " yeah ", " yep ", " sure ", " ok ", " okay ", " apply ", " do it ", " sounds good ", " fine ", " go "]
        let no = [" no ", " nope ", " back ", " cancel ", " don't ", " dont ", " wait "]
        if no.contains(where: words.contains) { return false }
        if yes.contains(where: words.contains) { return true }
        return nil
    }

    private static func classify(_ text: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let categories = CategoryLibrary.app.categories
            let list = categories.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")
            let session = LanguageModelSession(instructions: """
                Classify what a person says they are doing into exactly one category id from this list: \(list). \
                Reply with the id only.
                """)
            guard let reply = try? await session.respond(to: text).content.lowercased() else { return nil }
            return categories.first { reply.contains($0.id) }?.id
        }
        #endif
        return nil
    }
}
