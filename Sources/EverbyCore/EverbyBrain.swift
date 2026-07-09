import Foundation

public struct NewCommitment: Equatable {
    public var description: String
    public var dueBy: Date?

    public init(description: String, dueBy: Date? = nil) {
        self.description = description
        self.dueBy = dueBy
    }
}

public struct CommitmentOutcome: Equatable {
    public var id: UUID
    public var status: CommitmentStatus
    public var notes: String

    public init(id: UUID, status: CommitmentStatus, notes: String = "") {
        self.id = id
        self.status = status
        self.notes = notes
    }
}

public struct CheckInAnalysis: Equatable {
    public var summary: String
    public var newCommitments: [NewCommitment]
    public var inferredOutcomes: [CommitmentOutcome]

    public init(
        summary: String,
        newCommitments: [NewCommitment] = [],
        inferredOutcomes: [CommitmentOutcome] = []
    ) {
        self.summary = summary
        self.newCommitments = newCommitments
        self.inferredOutcomes = inferredOutcomes
    }
}

public struct EverbyBrain {
    public init() {}

    public func openingPrompt(type: CheckInType, state: EverbyState, now: Date = Date()) -> String {
        let open = state.commitments
            .filter { $0.status == .open }
            .sorted { $0.committedAt > $1.committedAt }
        let commitmentPhrase = commitmentListPhrase(open)

        switch type {
        case .morning:
            let evening = lastSummary(.evening, in: state)
            if let evening, !commitmentPhrase.isEmpty {
                return "Morning. Last night you left \(evening). You also had \(commitmentPhrase) open. Where are those, and what does today need to look like?"
            }
            if !commitmentPhrase.isEmpty {
                return "Morning. You still have \(commitmentPhrase) open. What is the shape of today?"
            }
            return "Morning. What does today need to look like by the time you close the laptop?"

        case .midday:
            if !commitmentPhrase.isEmpty {
                return "Halfway through. You named \(commitmentPhrase). Is that still the right focus for the next couple of hours?"
            }
            return "Halfway through. Where is the day actually going, and what should the next couple of hours protect?"

        case .evening:
            let morning = lastSummary(.morning, in: state)
            if let morning {
                return "End of day. This morning you said \(morning). What moved, what slipped, and what needs to stay open?"
            }
            if !commitmentPhrase.isEmpty {
                return "End of day. You had \(commitmentPhrase) open. What moved, what slipped, and what stays open?"
            }
            return "End of day. What actually happened, and what is still open?"

        case .regular:
            if !commitmentPhrase.isEmpty {
                return "Quick check-in. You had \(commitmentPhrase) open. What moved since we last checked in?"
            }
            return "Quick check-in. What is open right now, and what should the next stretch protect?"

        case .adhoc:
            return "What is open right now?"

        case .wake:
            if !commitmentPhrase.isEmpty {
                return "You are back. Before opening anything else, are you returning to \(commitmentPhrase), or has the plan changed?"
            }
            return "You are back. What are you returning to?"

        case .reminder:
            return "Reminder. What needs attention now?"
        }
    }

    public func analyzeResponse(
        _ text: String,
        type: CheckInType,
        openCommitments: [Commitment],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> CheckInAnalysis {
        let cleanText = text.trimmedAndCollapsedWhitespace()
        let summary = makeSummary(from: cleanText, type: type)
        let newCommitments = extractNewCommitments(from: cleanText, now: now, calendar: calendar)
        let inferredOutcomes = inferOutcomes(from: cleanText, openCommitments: openCommitments)
        return CheckInAnalysis(
            summary: summary,
            newCommitments: newCommitments,
            inferredOutcomes: inferredOutcomes
        )
    }

    private func lastSummary(_ type: CheckInType, in state: EverbyState) -> String? {
        state.checkIns
            .filter { $0.type == type && !$0.summary.isEmpty }
            .sorted { $0.startedAt > $1.startedAt }
            .first?
            .summary
    }

    private func commitmentListPhrase(_ commitments: [Commitment]) -> String {
        let descriptions = commitments.prefix(3).map(\.description)
        switch descriptions.count {
        case 0:
            return ""
        case 1:
            return descriptions[0]
        case 2:
            return "\(descriptions[0]) and \(descriptions[1])"
        default:
            return "\(descriptions[0]), \(descriptions[1]), and \(descriptions[2])"
        }
    }

    private func makeSummary(from text: String, type: CheckInType) -> String {
        guard !text.isEmpty else {
            return "No substantive response captured."
        }

        let maxLength = 260
        if text.count <= maxLength {
            return text
        }

        let index = text.index(text.startIndex, offsetBy: maxLength)
        return String(text[..<index]).trimmedAndCollapsedWhitespace() + "..."
    }

    private func extractNewCommitments(from text: String, now: Date, calendar: Calendar) -> [NewCommitment] {
        let sentences = splitIntoSentences(text)
        let triggers = [
            "i will ",
            "i'll ",
            "i am going to ",
            "i'm going to ",
            "i need to ",
            "i have to ",
            "i should "
        ]

        var commitments: [NewCommitment] = []
        var seen = Set<String>()

        for sentence in sentences {
            let lower = sentence.lowercased()
            guard let match = triggers
                .compactMap({ trigger -> (String, Range<String.Index>)? in
                    guard let range = lower.range(of: trigger) else { return nil }
                    return (trigger, range)
                })
                .sorted(by: { $0.1.lowerBound < $1.1.lowerBound })
                .first
            else {
                continue
            }

            let raw = String(sentence[match.1.upperBound...])
            let description = cleanCommitmentDescription(raw)
            guard description.count >= 4 else {
                continue
            }

            let key = description.lowercased()
            guard !seen.contains(key) else {
                continue
            }
            seen.insert(key)
            commitments.append(
                NewCommitment(description: description, dueBy: inferredDueDate(from: lower, now: now, calendar: calendar))
            )
        }

        return commitments
    }

    private func splitIntoSentences(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\n", with: ". ")
            .split(whereSeparator: { ".!?".contains($0) })
            .map { String($0).trimmedAndCollapsedWhitespace() }
            .filter { !$0.isEmpty }
    }

    private func cleanCommitmentDescription(_ text: String) -> String {
        var result = text.trimmedAndCollapsedWhitespace()
        let stopPhrases = [
            " before i sleep",
            " by end of day",
            " by eod",
            " today",
            " tomorrow"
        ]

        for phrase in stopPhrases {
            if let range = result.lowercased().range(of: phrase) {
                result = String(result[..<range.lowerBound])
            }
        }

        return result
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-"))
            .trimmedAndCollapsedWhitespace()
    }

    private func inferredDueDate(from lowercasedSentence: String, now: Date, calendar: Calendar) -> Date? {
        if lowercasedSentence.contains("tomorrow") {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
            return calendar.date(bySettingHour: 18, minute: 0, second: 0, of: tomorrow)
        }

        if lowercasedSentence.contains("today")
            || lowercasedSentence.contains("eod")
            || lowercasedSentence.contains("end of day") {
            return calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now)
        }

        return nil
    }

    private func inferOutcomes(from text: String, openCommitments: [Commitment]) -> [CommitmentOutcome] {
        let lower = text.lowercased()
        let status = inferredStatus(from: lower)
        guard let status else {
            return []
        }

        return openCommitments.compactMap { commitment in
            let tokens = significantTokens(in: commitment.description)
            let matchingCount = tokens.filter { lower.contains($0) }.count
            guard matchingCount >= min(2, tokens.count), !tokens.isEmpty else {
                return nil
            }
            return CommitmentOutcome(id: commitment.id, status: status, notes: text)
        }
    }

    private func inferredStatus(from lowercasedText: String) -> CommitmentStatus? {
        if containsAny(["cancelled", "dropped", "not doing"], in: lowercasedText) {
            return .cancelled
        }
        if containsAny(["slipped", "missed", "did not", "didn't", "pushed", "postponed"], in: lowercasedText) {
            return .slipped
        }
        if containsAny(["done", "finished", "completed", "shipped", "sent", "closed"], in: lowercasedText) {
            return .done
        }
        return nil
    }

    private func containsAny(_ needles: [String], in haystack: String) -> Bool {
        needles.contains { haystack.contains($0) }
    }

    private func significantTokens(in text: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "a", "an", "and", "or", "to", "of", "for", "in", "on", "with",
            "this", "that", "today", "tomorrow", "my", "your", "our", "i", "will"
        ]

        return text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 2 && !stopWords.contains($0) }
    }
}
