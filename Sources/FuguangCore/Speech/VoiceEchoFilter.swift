import Foundation

// MARK: - VoiceEchoFilter

/// Pure cross-platform acoustic tail-echo sanitizer and readiness-keyword detector shared between
/// `FuguangVoiceDirector` and deterministic unit tests.
public enum VoiceEchoFilter: Sendable {
    private static let tailWindowLength = 12

    private static let chineseReadinessKeywords: [String] = [
        "好了", "可以了", "开始", "行了", "就位"
    ]

    private static let englishReadinessKeywords: Set<String> = [
        "ready", "ok", "okay", "done"
    ]

    /// Strips whitespace and rejects accidental microphone transcripts that match or are contained within
    /// the trailing 12-character normalized tail of `lastSpokenText` (e.g. TTS `"准备好了就告诉我"` echoing
    /// `"好了"` -> `nil`), while preserving genuine user utterances (e.g. `"好了，开始拍吧"`).
    public static func sanitizeHeardTranscript(_ raw: String, lastSpokenText: String?) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalizedHeard = normalizedCoreText(trimmed)
        guard !normalizedHeard.isEmpty else { return nil }

        if let spoken = lastSpokenText, !spoken.isEmpty {
            let spokenTail = normalizedTail(spoken)
            if !spokenTail.isEmpty,
               normalizedHeard.count <= tailWindowLength,
               spokenTail.contains(normalizedHeard) {
                return nil
            }
        }
        return trimmed
    }

    /// Returns `true` when the spoken utterance signals the user is ready to proceed (`好了`, `可以了`, `开始`,
    /// `行了`, `就位`, `ready`, `ok`, `done`).
    public static func containsReadinessKeyword(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let core = normalizedCoreText(trimmed)
        if chineseReadinessKeywords.contains(where: { core.contains($0) }) {
            return true
        }

        // Split Latin tokens cleanly so words like "book" or "look" never falsely trigger "ok".
        let tokens = trimmed
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return tokens.contains { englishReadinessKeywords.contains($0) }
    }

    // MARK: - Normalization Helpers

    internal static func normalizedCoreText(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    internal static func normalizedTail(_ text: String) -> String {
        String(normalizedCoreText(text).suffix(tailWindowLength))
    }
}
