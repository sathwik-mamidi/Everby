import Foundation

public enum SafetySupport {
    private static let immediateSelfHarmPhrases = [
        "kill myself",
        "end my life",
        "take my own life",
        "commit suicide",
        "i am suicidal",
        "i'm suicidal",
        "hurt myself",
        "harm myself",
        "don't want to live",
        "do not want to live",
        "better off dead"
    ]

    public static func immediateResponse(for text: String) -> String? {
        let normalized = text
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmedAndCollapsedWhitespace()
        guard immediateSelfHarmPhrases.contains(where: normalized.contains) else {
            return nil
        }
        return "I'm sorry you're in this much pain. Your immediate safety matters more than this chat. If you might act on this or are in immediate danger, call local emergency services now or go to the nearest emergency department. Move away from anything you could use to hurt yourself, and contact a trusted person who can stay with you. Everby is not emergency support."
    }
}
