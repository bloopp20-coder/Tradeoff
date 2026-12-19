import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Suggests checklist steps for a task with Apple's on-device model (iOS 26+, Apple Intelligence on).
/// Runs fully offline. On phones without it, `isAvailable` is false and the ✨ button is hidden.
enum SubtaskSuggester {
    enum SuggestError: Error { case unavailable }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    static func suggest(title: String, notes: String, minutes: Int) async throws -> [String] {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return try await OnDevice.suggest(title: title, notes: notes, minutes: minutes)
        }
        #endif
        throw SuggestError.unavailable
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
private enum OnDevice {
    @Generable
    struct Steps {
        @Guide(description: "3 to 6 short, concrete steps, each under 8 words, in the order they should be done")
        var steps: [String]
    }

    static func suggest(title: String, notes: String, minutes: Int) async throws -> [String] {
        let session = LanguageModelSession(instructions: """
            You break a personal task into a short checklist of practical steps. \
            Write each step as a brief imperative, like "Outline the essay". No numbering.
            """)
        var prompt = "Task: \(title)\nTime available: \(minutes) minutes."
        if !notes.isEmpty { prompt += "\nNotes: \(notes)" }
        let response = try await session.respond(to: prompt, generating: Steps.self)
        return response.content.steps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(6)
            .map { $0 }
    }
}
#endif
