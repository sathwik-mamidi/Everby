import Foundation

public enum ConversationPacingMode: String, Codable, Equatable {
    case continueConversation = "continue"
    case offerChoice = "offer_choice"
    case closeConversation = "close"
}

public struct ConversationPacingContext: Equatable {
    public var mode: ConversationPacingMode
    public var sessionStartedAt: Date?
    public var sessionElapsedMinutes: Int
    public var userMessageCount: Int
    public var assistantQuestionCount: Int
    public var recentShortUserReplyCount: Int
    public var latestUserWordCount: Int
    public var isLateNight: Bool
    public var closingCues: [String]
    public var rationale: String

    public var promptBlock: String {
        """
        Mode: \(mode.rawValue)
        Session elapsed minutes: \(sessionElapsedMinutes)
        User messages in this session: \(userMessageCount)
        Assistant follow-up questions in this session: \(assistantQuestionCount)
        Latest user response word count: \(latestUserWordCount)
        Recent short user replies: \(recentShortUserReplyCount)
        Late night: \(isLateNight ? "yes" : "no")
        Closing cues: \(closingCues.isEmpty ? "none" : closingCues.joined(separator: ", "))
        Guidance: \(rationale)
        """
    }
}

public enum ConversationPacing {
    public static func analyze(
        messages: [ChatMessage],
        latestUserText: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        sessionGapMinutes: Int = 45
    ) -> ConversationPacingContext {
        let session = currentSessionMessages(
            messages: messages,
            sessionGapMinutes: sessionGapMinutes,
            calendar: calendar
        )
        let userMessages = session.filter { $0.role == .user }
        let assistantMessages = session.filter { $0.role == .assistant }
        let latestText = latestUserText?.trimmedAndCollapsedWhitespace()
            ?? userMessages.last?.text.trimmedAndCollapsedWhitespace()
            ?? ""
        let latestWordCount = wordCount(latestText)
        let recentShortCount = userMessages
            .suffix(3)
            .filter { isShortOrLowSignal($0.text) }
            .count
        let assistantQuestionCount = assistantMessages.filter { $0.text.contains("?") }.count
        let closingCues = closingCueLabels(in: latestText)
        let hour = calendar.component(.hour, from: now)
        let isLateNight = hour >= 22 || hour < 6
        let sessionStartedAt = session.first?.createdAt
        let elapsed = sessionStartedAt.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? 0
        let hasBedOrSleepCue = closingCues.contains("bed/sleep") || closingCues.contains("good night")
        let hasTiredCue = closingCues.contains("tired/rest")
        let hasTimeBoxCue = closingCues.contains("time-boxed")
        let latestIsShort = latestWordCount <= 5 || isShortOrLowSignal(latestText)

        if assistantQuestionCount >= 4 {
            return context(
                .closeConversation,
                sessionStartedAt: sessionStartedAt,
                elapsed: elapsed,
                userMessages: userMessages.count,
                assistantQuestions: assistantQuestionCount,
                recentShortReplies: recentShortCount,
                latestWords: latestWordCount,
                lateNight: isLateNight,
                cues: closingCues,
                rationale: "The follow-up budget is exhausted. Close warmly with no question and no new topic."
            )
        }

        if isLateNight && (hasBedOrSleepCue || hasTiredCue) {
            return context(
                .closeConversation,
                sessionStartedAt: sessionStartedAt,
                elapsed: elapsed,
                userMessages: userMessages.count,
                assistantQuestions: assistantQuestionCount,
                recentShortReplies: recentShortCount,
                latestWords: latestWordCount,
                lateNight: isLateNight,
                cues: closingCues,
                rationale: "The user is giving late-night rest cues. Acknowledge and end the thread with no question."
            )
        }

        if assistantQuestionCount >= 3 && (latestIsShort || isLateNight || !closingCues.isEmpty) {
            return context(
                .closeConversation,
                sessionStartedAt: sessionStartedAt,
                elapsed: elapsed,
                userMessages: userMessages.count,
                assistantQuestions: assistantQuestionCount,
                recentShortReplies: recentShortCount,
                latestWords: latestWordCount,
                lateNight: isLateNight,
                cues: closingCues,
                rationale: "The conversation has already had several follow-ups and the latest signal is low or winding down. Close with no question."
            )
        }

        if recentShortCount >= 2 && assistantQuestionCount >= 2 {
            return context(
                .closeConversation,
                sessionStartedAt: sessionStartedAt,
                elapsed: elapsed,
                userMessages: userMessages.count,
                assistantQuestions: assistantQuestionCount,
                recentShortReplies: recentShortCount,
                latestWords: latestWordCount,
                lateNight: isLateNight,
                cues: closingCues,
                rationale: "Recent replies are short after multiple questions. End the conversation instead of pulling for more."
            )
        }

        if hasTimeBoxCue || assistantQuestionCount >= 2 || (isLateNight && latestWordCount < 20) || latestIsShort {
            return context(
                .offerChoice,
                sessionStartedAt: sessionStartedAt,
                elapsed: elapsed,
                userMessages: userMessages.count,
                assistantQuestions: assistantQuestionCount,
                recentShortReplies: recentShortCount,
                latestWords: latestWordCount,
                lateNight: isLateNight,
                cues: closingCues,
                rationale: "Do not ask a content-heavy follow-up. Either close naturally or ask one consent-style question about continuing later."
            )
        }

        return context(
            .continueConversation,
            sessionStartedAt: sessionStartedAt,
            elapsed: elapsed,
            userMessages: userMessages.count,
            assistantQuestions: assistantQuestionCount,
            recentShortReplies: recentShortCount,
            latestWords: latestWordCount,
            lateNight: isLateNight,
            cues: closingCues,
            rationale: "The user is engaged enough for one grounded follow-up if it is useful."
        )
    }

    private static func context(
        _ mode: ConversationPacingMode,
        sessionStartedAt: Date?,
        elapsed: Int,
        userMessages: Int,
        assistantQuestions: Int,
        recentShortReplies: Int,
        latestWords: Int,
        lateNight: Bool,
        cues: [String],
        rationale: String
    ) -> ConversationPacingContext {
        ConversationPacingContext(
            mode: mode,
            sessionStartedAt: sessionStartedAt,
            sessionElapsedMinutes: elapsed,
            userMessageCount: userMessages,
            assistantQuestionCount: assistantQuestions,
            recentShortUserReplyCount: recentShortReplies,
            latestUserWordCount: latestWords,
            isLateNight: lateNight,
            closingCues: cues,
            rationale: rationale
        )
    }

    private static func currentSessionMessages(
        messages: [ChatMessage],
        sessionGapMinutes: Int,
        calendar: Calendar
    ) -> [ChatMessage] {
        let sorted = messages.sorted { $0.createdAt < $1.createdAt }
        guard let last = sorted.last else {
            return []
        }

        let gap = TimeInterval(sessionGapMinutes * 60)
        var session: [ChatMessage] = []
        for message in sorted.reversed() {
            guard calendar.isDate(message.createdAt, inSameDayAs: last.createdAt) else {
                break
            }
            if let newest = session.first, newest.createdAt.timeIntervalSince(message.createdAt) > gap {
                break
            }
            session.insert(message, at: 0)
        }
        return session
    }

    private static func wordCount(_ text: String) -> Int {
        text
            .split { !$0.isLetter && !$0.isNumber }
            .count
    }

    private static func isShortOrLowSignal(_ text: String) -> Bool {
        let clean = text.trimmedAndCollapsedWhitespace().lowercased()
        guard !clean.isEmpty else {
            return true
        }

        if wordCount(clean) <= 3 {
            return true
        }

        let lowSignalPhrases = [
            "idk",
            "i don't know",
            "not sure",
            "maybe",
            "same",
            "ok",
            "okay",
            "yeah",
            "yep",
            "nope"
        ]
        return lowSignalPhrases.contains { clean == $0 || clean.hasPrefix("\($0),") || clean.hasPrefix("\($0)..") }
    }

    private static func closingCueLabels(in text: String) -> [String] {
        let lower = text.lowercased()
        var labels: [String] = []

        if containsAny(lower, ["bed", "sleep", "sleeping", "asleep", "go to sleep", "back to bed", "heading to bed"]) {
            labels.append("bed/sleep")
        }
        if containsAny(lower, ["tired", "exhausted", "sleepy", "rest", "resting", "low energy", "no energy"]) {
            labels.append("tired/rest")
        }
        if containsAny(lower, ["good night", "goodnight", "gn", "night", "nite"]) {
            labels.append("good night")
        }
        if containsAny(lower, ["later", "tomorrow", "not tonight", "pick up later", "talk later"]) {
            labels.append("later/tomorrow")
        }
        if containsAny(lower, ["10 mins", "10 minutes", "few mins", "few minutes", "last few", "not more than"]) {
            labels.append("time-boxed")
        }
        if containsAny(lower, ["done for today", "wrap up", "wrapping up", "wind down", "winding down"]) {
            labels.append("wrap-up")
        }

        return Array(Set(labels)).sorted()
    }

    /// Single-word cues must match a whole word ("gn" must not match "design",
    /// "rest" must not match "interesting"); multi-word cues match as phrases.
    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        let words = Set(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        return needles.contains { needle in
            needle.contains(" ") ? text.contains(needle) : words.contains(needle)
        }
    }
}
