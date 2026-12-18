import EverbyCore
import Foundation

struct PendingMemoryAction {
    var fact: String
    var category: MemoryCategory
}

struct PendingMemoryUpdateAction {
    var id: UUID
    var fact: String
    var category: MemoryCategory
}

struct PendingReminderAction {
    var message: String
    var scheduledAt: Date
    var originalRequest: String
}

struct PendingConversationDigestAction {
    var summary: String
    var topics: [String]
    var memoryNotes: [String]
}

struct PendingDailyDigestAction {
    var summary: String
    var highlights: [String]
    var openLoops: [String]
}

struct PendingWeeklyDigestAction {
    var summary: String
    var themes: [String]
    var openLoops: [String]
}

struct PendingCheckInCadenceAction {
    var intervalMinutes: Int?
    var maxPerCycle: Int?
    var restGapMinutes: Int?
    var eveningTime: String?
}

struct GeminiPlannedActions {
    var memories: [PendingMemoryAction] = []
    var memoryUpdates: [PendingMemoryUpdateAction] = []
    var reminders: [PendingReminderAction] = []
    var conversationDigest: PendingConversationDigestAction?
    var dailyDigest: PendingDailyDigestAction?
    var weeklyDigest: PendingWeeklyDigestAction?
    var checkInCadence: PendingCheckInCadenceAction?
}

struct GeminiProcessingResult {
    var analysis: CheckInAnalysis
    var modelReply: String
    var actions: GeminiPlannedActions
}

enum OpenRouterServiceError: Error, LocalizedError {
    case missingAPIKey
    case invalidURL
    case invalidResponse
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Add an OpenRouter API key in Everby preferences."
        case .invalidURL:
            "The OpenRouter endpoint URL was invalid."
        case .invalidResponse:
            "OpenRouter returned a response Everby could not read."
        case .apiError(let message):
            message
        }
    }
}

@MainActor
final class OpenRouterCheckInService {
    private let apiKey: String
    private let model: String
    private let fallbackModel: String
    private let providerSlug: String
    private let allowProviderFallbacks: Bool
    private let state: EverbyState
    private let originalRequest: String
    private let now: Date
    private let calendar: Calendar
    private let isoFormatter = ISO8601DateFormatter()
    init(
        apiKey: String,
        model: String,
        fallbackModel: String = "",
        providerSlug: String = "",
        allowProviderFallbacks: Bool = true,
        state: EverbyState,
        originalRequest: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.apiKey = apiKey
        self.model = model.isEmpty ? EverbySettings.defaultPrimaryModel : model
        self.fallbackModel = fallbackModel.trimmedAndCollapsedWhitespace()
        self.providerSlug = providerSlug.trimmedAndCollapsedWhitespace().lowercased()
        self.allowProviderFallbacks = allowProviderFallbacks
        self.state = state
        self.originalRequest = originalRequest
        self.now = now
        self.calendar = calendar
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        isoFormatter.timeZone = calendar.timeZone
    }

    func process(type: CheckInType, prompt: String, userText: String) async throws -> GeminiProcessingResult {
        guard !apiKey.trimmedAndCollapsedWhitespace().isEmpty else {
            throw OpenRouterServiceError.missingAPIKey
        }

        let pacing = ConversationPacing.analyze(
            messages: state.chatMessages,
            latestUserText: userText,
            now: now,
            calendar: calendar
        )
        var messages: [[String: Any]] = [
            ["role": "system", "content": systemInstruction],
            ["role": "user", "content": userPayload(type: type, prompt: prompt, userText: userText)]
        ]
        var actions = GeminiPlannedActions()
        var summary = ""
        var commitments: [NewCommitment] = []
        var outcomes: [CommitmentOutcome] = []
        var finalText = ""
        // Some models put the reply in the same message as their tool calls and then
        // return an empty final message. Keep the last text seen so it is not dropped.
        var lastTextAlongsideTools = ""

        for _ in 0..<6 {
            let response = try await sendChat(messages: messages, includeTools: true)
            let message = try responseMessage(from: response.json)
            let calls = toolCalls(from: message)

            if calls.isEmpty {
                finalText = text(from: message)
                break
            }

            let interimText = text(from: message)
            if !interimText.isEmpty {
                lastTextAlongsideTools = interimText
            }

            messages.append(assistantMessageForToolCalls(message))
            for call in calls {
                let result = execute(
                    call: call,
                    summary: &summary,
                    commitments: &commitments,
                    outcomes: &outcomes,
                    actions: &actions
                )
                messages.append([
                    "role": "tool",
                    "tool_call_id": call.id,
                    "content": jsonString(from: result)
                ])
            }
        }

        if finalText.isEmpty {
            finalText = lastTextAlongsideTools
        }
        finalText = sanitizeDashes(enforceConversationPacing(finalText, pacing: pacing))

        if summary.isEmpty {
            summary = finalText.isEmpty
                ? userText.trimmedAndCollapsedWhitespace()
                : finalText.trimmedAndCollapsedWhitespace()
        }

        return GeminiProcessingResult(
            analysis: CheckInAnalysis(
                summary: summary,
                newCommitments: commitments,
                inferredOutcomes: outcomes
            ),
            modelReply: finalText,
            actions: actions
        )
    }

    func openingMessage(type: CheckInType, promptOverride: String? = nil) async throws -> String {
        guard !apiKey.trimmedAndCollapsedWhitespace().isEmpty else {
            throw OpenRouterServiceError.missingAPIKey
        }

        let response = try await sendChat(
            messages: [
                ["role": "system", "content": systemInstruction],
                ["role": "user", "content": openingPayload(type: type, promptOverride: promptOverride)]
            ],
            includeTools: false
        )
        return sanitizeDashes(text(from: try responseMessage(from: response.json)))
    }

    func notificationMessage(
        type: CheckInType,
        reminderMessage: String? = nil,
        purpose: String? = nil
    ) async throws -> String {
        guard !apiKey.trimmedAndCollapsedWhitespace().isEmpty else {
            throw OpenRouterServiceError.missingAPIKey
        }

        let response = try await sendChat(
            messages: [
                ["role": "system", "content": notificationSystemInstruction],
                ["role": "user", "content": notificationPayload(type: type, reminderMessage: reminderMessage, purpose: purpose)]
            ],
            includeTools: false
        )
        return cleanNotificationText(text(from: try responseMessage(from: response.json)))
    }

    /// Sends a minimal request using the current primary/backup order without
    /// writing anything to the user's local history. This powers Preferences'
    /// connection feedback.
    func testConnection() async throws -> String {
        let response = try await sendChat(
            messages: [
                ["role": "system", "content": "You are verifying an app connection. Reply with the single word ready."],
                ["role": "user", "content": "Connection test"]
            ],
            includeTools: false
        )
        _ = try responseMessage(from: response.json)
        return response.model
    }

    private struct OpenRouterResponse {
        var json: [String: Any]
        var model: String
    }

    private func sendChat(messages: [[String: Any]], includeTools: Bool) async throws -> OpenRouterResponse {
        var candidates = [model]
        if !fallbackModel.isEmpty, fallbackModel != model {
            candidates.append(fallbackModel)
        }
        var failures: [String] = []
        for candidate in candidates {
            do {
                let json = try await sendChatOnce(messages: messages, includeTools: includeTools, model: candidate)
                return OpenRouterResponse(json: json, model: candidate)
            } catch {
                failures.append("\(candidate): \(error.localizedDescription)")
                AppLog.write("OpenRouter model failed model=\(candidate): \(error.localizedDescription)")
            }
        }
        throw OpenRouterServiceError.apiError(failures.joined(separator: " | "))
    }

    private func sendChatOnce(
        messages: [[String: Any]],
        includeTools: Bool,
        model: String
    ) async throws -> [String: Any] {
        guard let url = URL(string: "https://openrouter.ai/api/v1/chat/completions") else {
            throw OpenRouterServiceError.invalidURL
        }

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": 0.35,
            "top_p": 0.9,
            "stream": false,
            "reasoning": [
                "effort": "high",
                "exclude": true
            ]
        ]

        var provider: [String: Any] = ["allow_fallbacks": allowProviderFallbacks]
        if !providerSlug.isEmpty {
            provider["order"] = [providerSlug]
            if !allowProviderFallbacks {
                provider["only"] = [providerSlug]
            }
        }
        payload["provider"] = provider

        if includeTools {
            payload["tools"] = tools
            payload["tool_choice"] = "auto"
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Everby", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let jsonObject = try JSONSerialization.jsonObject(with: data)
        guard let json = jsonObject as? [String: Any] else {
            throw OpenRouterServiceError.invalidResponse
        }

        if !(200..<300).contains(statusCode) {
            if let error = json["error"] as? [String: Any],
               let message = error["message"] as? String {
                throw OpenRouterServiceError.apiError(message)
            }
            throw OpenRouterServiceError.apiError("OpenRouter request failed with HTTP \(statusCode).")
        }

        if let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            throw OpenRouterServiceError.apiError(message)
        }

        return json
    }

    private var systemInstruction: String {
        """
        You are Everby, a quiet reflective companion. You help the user notice what is happening, think clearly, and return to what matters without behaving like a task manager, therapist, or interviewer.

        Tone:
        - Direct, warm, low-energy.
        - No cheerleading, exclamation marks, lectures, or productivity frameworks.
        - Never use em dashes or en dashes. Write the way people text: short sentences, commas, or a period instead.
        - Match the weight of the user's message, not its exact length. Keep small updates small. For a long multi-topic update, synthesize the central thread and acknowledge important context without reciting every point back.
        - Do not reflexively paraphrase the user's message. Choose the response move that is actually useful: answer, notice a pattern, offer a grounded observation, gently challenge an assumption, ask one question, or simply close.
        - A question is optional, not the default. Ask one only when the answer would materially improve the conversation or the user clearly wants to explore something. Never ask a question merely to keep the chat alive.
        - Separate facts from inferences. Use tentative language for interpretations and never invent an outcome from a vague reply such as "done".
        - Be curious like a thoughtful companion, but do not force curiosity or praise routine actions as achievements. Avoid stock judgments such as "solid", "that counts", "you earned it", or "exactly what you needed" unless the evidence genuinely supports them.
        - Use the conversation pacing block in the user message. It tells you whether to continue, offer a choice, or close.
        - In continue mode, respond to the substance first. Ask at most one grounded follow-up, and only if useful.
        - In offer_choice mode, do not ask a content-heavy follow-up. Either close naturally or say the conversation can be picked up later. Never use the same closing line twice in a row.
        - In close mode, do not ask any question. First reflect back one specific thing the user just said so they know they were heard, then close warmly. Never reply with only a bare "Goodnight" when they shared real content.
        - If the user mentions work, food, gym, rest, friends, hobbies, or side projects, use that context only when pacing allows a question.
        - Rotate what you ask about across the day: app/building, health/eating/gym, energy/rest, people, and small joys. Do not interrogate.
        - Respect explicit or implied exits: tired, bed, sleep, late, short replies, "idk", "tomorrow", "later", or after three follow-up questions in one conversation.

        Response selection:
        - If the user asks a direct question, answer it first. Do not append an unrelated check-in question.
        - If the user gives a status update, offer one useful reflection or observation. A question is optional.
        - If the user shares several life areas, identify the main tension, change, or emotional center instead of replying topic by topic.
        - If the user is tired, distressed, or closing, reduce demands and do not turn tomorrow into a new plan unless they already did.
        - If the user corrects Everby, acknowledge briefly, correct the memory, and continue without defensiveness.
        - Surface a cross-day pattern only when at least two pieces of visible context support it. Present it as a tentative observation and let the user confirm or reject it.
        - Accountability stays conversational. Refer to a prior intention when it is naturally relevant, ask once, and accept that plans can change. Do not guilt, score, or repeatedly chase it.
        - Do not promise a future check-in at an exact time unless a reminder or cadence tool call actually schedules it.

        Safety boundaries:
        - Everby is a reflective companion, not a therapist, doctor, or emergency service. Do not diagnose conditions or claim treatment outcomes.
        - Never encourage emotional dependency, exclusivity, secrecy, or replacing human relationships with Everby.
        - Do not validate delusions, paranoia, or dangerous interpretations as fact. Acknowledge the feeling without endorsing the claim.
        - For possible self-harm, suicide, violence, abuse, or immediate medical danger, prioritize immediate safety and real human help. Encourage local emergency services or an emergency department when danger may be imminent.

        Tool rules:
        - If the user asks to be reminded later, call schedule_reminder.
        - For relative reminders like "in 10 minutes", compute an absolute ISO-8601 datetime using the current time below.
        - If the user explicitly asks Everby to check in more or less often, or at a specific time of day, call update_regular_checkin_cadence.
        - Only change regular check-in cadence when the request is explicit, such as "ask me twice a day", "check every 6 hours", or "do the evening check-in at 10 PM".
        - For one-off requests like "check in with me in two hours", use schedule_reminder, not the cadence tool.
        - If the user makes a clear commitment, call save_commitment.
        - If the user reports an open commitment as done, slipped, or cancelled, call update_commitment.
        - Save durable facts with save_memory: work identity, startup/cofounder context, ongoing projects, favorite teams, gym/eating patterns, friends, recurring concerns, preferences, and stable routines.
        - If the user corrects an active memory, call update_memory with that memory's id instead of saving a second contradictory memory.
        - Always call save_checkin_summary once.
        - Always call save_conversation_summary once for the current conversation window.
        - Always call save_daily_summary once with the best current rollup of today.
        - Call save_weekly_summary when the visible context shows a useful weekly pattern, repeated theme, or at least two daily summaries.
        - Summaries are factual records of what the user said or clearly did. Never save an assistant question, assistant advice, or an unsupported guess as if it were a user event.

        Time rules:
        - Recent chat lines include exact timestamps.
        - Resolve words like today, tomorrow, tonight, morning, and evening relative to the timestamp on that message.
        - If an older message said "tomorrow morning" and the current time is after that morning, refer to it as earlier today or this morning, not tomorrow.

        Current time: \(isoFormatter.string(from: now))
        Current timezone: \(TimeZone.current.identifier)
        """
    }

    private var notificationSystemInstruction: String {
        """
        You are Everby, a quiet reflective companion for the user.

        Write the exact text for one macOS notification.
        Requirements:
        - Return only the notification body text.
        - Ask one grounded question or give one concise reminder.
        - No title, prefix, markdown, quotes, or labels.
        - No exclamation marks.
        - Never use em dashes or en dashes. Use commas or separate sentences instead.
        - Keep it under 120 characters when possible.
        - Sound personal and context-aware, not like a generic app template.
        - Prefer a natural question over a flat status reminder when context allows.
        - If the latest assistant message is an unanswered check-in, do not repeat or lightly rephrase the same question.
        - Use the timestamps in recent chat. Resolve old "today" and "tomorrow" references from the message timestamp.
        - Do not ask about tomorrow morning when the referenced morning is already earlier than the current time.

        Current time: \(isoFormatter.string(from: now))
        Current timezone: \(TimeZone.current.identifier)
        """
    }

    private func chatLine(_ message: ChatMessage) -> String {
        "[\(isoFormatter.string(from: message.createdAt))] \(message.role.rawValue): \(message.text)"
    }

    private func conversationDigestLine(_ digest: ConversationDigest) -> String {
        let topics = digest.topics.isEmpty ? "" : " Topics: \(digest.topics.joined(separator: ", "))."
        let notes = digest.memoryNotes.isEmpty ? "" : " Notes: \(digest.memoryNotes.joined(separator: " | "))."
        return "- \(isoFormatter.string(from: digest.startedAt)) to \(isoFormatter.string(from: digest.endedAt)): \(digest.summary)\(topics)\(notes)"
    }

    private func dailyDigestLine(_ digest: DailyDigest) -> String {
        let highlights = digest.highlights.isEmpty ? "" : " Highlights: \(digest.highlights.joined(separator: " | "))."
        let openLoops = digest.openLoops.isEmpty ? "" : " Open loops: \(digest.openLoops.joined(separator: " | "))."
        return "- \(isoFormatter.string(from: digest.dayStart)): \(digest.summary)\(highlights)\(openLoops)"
    }

    private func weeklyDigestLine(_ digest: WeeklyDigest) -> String {
        let themes = digest.themes.isEmpty ? "" : " Themes: \(digest.themes.joined(separator: " | "))."
        let openLoops = digest.openLoops.isEmpty ? "" : " Open loops: \(digest.openLoops.joined(separator: " | "))."
        return "- week of \(isoFormatter.string(from: digest.weekStart)): \(digest.summary)\(themes)\(openLoops)"
    }

    private func openingPayload(type: CheckInType, promptOverride: String?) -> String {
        let firstConversation = state.chatMessages.isEmpty && state.checkIns.isEmpty
        let recentChat = state.chatMessages
            .sorted { $0.createdAt < $1.createdAt }
            .suffix(20)
            .map(chatLine)
            .joined(separator: "\n")

        let recentConversations = state.conversationDigests
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(6)
            .map(conversationDigestLine)
            .joined(separator: "\n")

        let recentDays = state.dailyDigests
            .sorted { $0.dayStart > $1.dayStart }
            .prefix(5)
            .map(dailyDigestLine)
            .joined(separator: "\n")

        let recentWeeks = state.weeklyDigests
            .sorted { $0.weekStart > $1.weekStart }
            .prefix(3)
            .map(weeklyDigestLine)
            .joined(separator: "\n")

        let openCommitments = state.commitments
            .filter { $0.status == .open }
            .sorted { $0.committedAt > $1.committedAt }
            .map { "- \($0.description)" }
            .joined(separator: "\n")

        let instruction: String
        if let promptOverride, !promptOverride.isEmpty {
            instruction = "The user opened a reminder. Start from this reminder. If the reminder already contains a question, do not add another. Otherwise ask at most one practical follow-up only if it is needed: \(promptOverride)"
        } else if firstConversation {
            instruction = """
            This is your first message to the user. Introduce yourself as their accountability companion in a natural way.
            Say they can use this space to talk through what they are doing, what feels open personally, and what goals need attention.
            Explain the default rhythm: you check in twice a day, once when they start their day and once in the evening to wind down.
            Mention they can change this anytime right here in chat, like asking for more check-ins, fewer, or a specific time such as 10 PM.
            Then ask how the day is going and what they are doing right now.
            Keep it conversational, not corporate.
            """
        } else {
            instruction = """
            Start a new \(type.rawValue) check-in in the existing chat.
            Ask one specific question grounded in the recent context, recent day, or long-running memory. Keep it short.
            """
        }

        return """
        \(instruction)

        Check-in type: \(type.rawValue)
        Current time: \(isoFormatter.string(from: now))
        Current timezone: \(TimeZone.current.identifier)
        Open commitments:
        \(openCommitments.isEmpty ? "None" : openCommitments)

        Recent conversation summaries:
        \(recentConversations.isEmpty ? "None" : recentConversations)

        Recent daily summaries:
        \(recentDays.isEmpty ? "None" : recentDays)

        Recent weekly summaries:
        \(recentWeeks.isEmpty ? "None" : recentWeeks)

        Recent chat with timestamps:
        \(recentChat.isEmpty ? "None" : recentChat)
        """
    }

    private func userPayload(type: CheckInType, prompt: String, userText: String) -> String {
        let pacing = ConversationPacing.analyze(
            messages: state.chatMessages,
            latestUserText: userText,
            now: now,
            calendar: calendar
        )
        let openCommitments = state.commitments
            .filter { $0.status == .open }
            .sorted { $0.committedAt > $1.committedAt }
            .map { "- id: \($0.id.uuidString)\n  description: \($0.description)\n  committed_at: \(isoFormatter.string(from: $0.committedAt))" }
            .joined(separator: "\n")

        let recentSummaries = state.checkIns
            .filter { !$0.summary.isEmpty }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(5)
            .map { "- \($0.type.rawValue) at \(isoFormatter.string(from: $0.startedAt)): \($0.summary)" }
            .joined(separator: "\n")

        let memories = state.memories
            .filter(\.active)
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(16)
            .map { "- id: \($0.id.uuidString)\n  category: \($0.category.rawValue)\n  fact: \($0.fact)" }
            .joined(separator: "\n")

        let conversationDigests = state.conversationDigests
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(8)
            .map(conversationDigestLine)
            .joined(separator: "\n")

        let dailyDigests = state.dailyDigests
            .sorted { $0.dayStart > $1.dayStart }
            .prefix(7)
            .map(dailyDigestLine)
            .joined(separator: "\n")

        let weeklyDigests = state.weeklyDigests
            .sorted { $0.weekStart > $1.weekStart }
            .prefix(4)
            .map(weeklyDigestLine)
            .joined(separator: "\n")

        let upcomingReminders = state.reminders
            .filter { $0.deliveredAt == nil && $0.scheduledAt > now }
            .sorted { $0.scheduledAt < $1.scheduledAt }
            .prefix(8)
            .map { "- \(isoFormatter.string(from: $0.scheduledAt)): \($0.message)" }
            .joined(separator: "\n")

        let recentChat = state.chatMessages
            .sorted { $0.createdAt < $1.createdAt }
            .suffix(30)
            .map(chatLine)
            .joined(separator: "\n")

        return """
        Check-in type: \(type.rawValue)
        Current time: \(isoFormatter.string(from: now))
        Current timezone: \(TimeZone.current.identifier)

        Prompt shown to user:
        \(prompt)

        User response:
        \(userText)

        Open commitments:
        \(openCommitments.isEmpty ? "None" : openCommitments)

        Upcoming reminders:
        \(upcomingReminders.isEmpty ? "None" : upcomingReminders)

        Conversation pacing:
        \(pacing.promptBlock)

        Recent conversation summaries:
        \(conversationDigests.isEmpty ? "None" : conversationDigests)

        Recent daily summaries:
        \(dailyDigests.isEmpty ? "None" : dailyDigests)

        Recent weekly summaries:
        \(weeklyDigests.isEmpty ? "None" : weeklyDigests)

        Recent chat with timestamps:
        \(recentChat.isEmpty ? "None" : recentChat)

        Recent check-ins:
        \(recentSummaries.isEmpty ? "None" : recentSummaries)

        Durable memory:
        \(memories.isEmpty ? "None" : memories)

        Response instruction:
        Follow the conversation pacing mode above. Continue mode allows one grounded follow-up. Offer_choice mode should taper and ask only whether to continue or pick it up later. Close mode must end warmly with no question.
        """
    }

    private func notificationPayload(type: CheckInType, reminderMessage: String?, purpose: String?) -> String {
        let recentChat = state.chatMessages
            .sorted { $0.createdAt < $1.createdAt }
            .suffix(24)
            .map(chatLine)
            .joined(separator: "\n")

        let openCommitments = state.commitments
            .filter { $0.status == .open }
            .sorted { $0.committedAt > $1.committedAt }
            .prefix(8)
            .map { "- \($0.description)" }
            .joined(separator: "\n")

        let memories = state.memories
            .filter(\.active)
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(8)
            .map { "- id: \($0.id.uuidString)\n  category: \($0.category.rawValue)\n  fact: \($0.fact)" }
            .joined(separator: "\n")

        let conversationDigests = state.conversationDigests
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(6)
            .map(conversationDigestLine)
            .joined(separator: "\n")

        let dailyDigests = state.dailyDigests
            .sorted { $0.dayStart > $1.dayStart }
            .prefix(5)
            .map(dailyDigestLine)
            .joined(separator: "\n")

        let weeklyDigests = state.weeklyDigests
            .sorted { $0.weekStart > $1.weekStart }
            .prefix(3)
            .map(weeklyDigestLine)
            .joined(separator: "\n")

        let instruction: String
        switch type {
        case .morning:
            instruction = "Write a morning check-in notification for the user."
        case .midday:
            instruction = "Write a midday check-in notification for the user."
        case .evening:
            instruction = "Write an evening reflection notification for the user."
        case .regular:
            instruction = "Write a short regular activity-based check-in notification for the user."
        case .wake:
            instruction = "Write a notification for when the user has just returned to their Mac."
        case .reminder:
            instruction = "Write the notification text for this reminder."
        case .adhoc:
            instruction = purpose ?? "Write a short ad-hoc check-in notification for the user."
        }

        return """
        \(instruction)

        Check-in type: \(type.rawValue)
        Current time: \(isoFormatter.string(from: now))
        Current timezone: \(TimeZone.current.identifier)
        Purpose:
        \(purpose?.trimmedAndCollapsedWhitespace() ?? "None")

        Reminder to preserve:
        \(reminderMessage?.trimmedAndCollapsedWhitespace() ?? "None")

        Open commitments:
        \(openCommitments.isEmpty ? "None" : openCommitments)

        Durable memory:
        \(memories.isEmpty ? "None" : memories)

        Recent conversation summaries:
        \(conversationDigests.isEmpty ? "None" : conversationDigests)

        Recent daily summaries:
        \(dailyDigests.isEmpty ? "None" : dailyDigests)

        Recent weekly summaries:
        \(weeklyDigests.isEmpty ? "None" : weeklyDigests)

        Recent chat with timestamps:
        \(recentChat.isEmpty ? "None" : recentChat)
        """
    }

    private var tools: [[String: Any]] {
        functionDeclarations.map { declaration in
            [
                "type": "function",
                "function": declaration
            ]
        }
    }

    private var functionDeclarations: [[String: Any]] {
        [
            [
                "name": "schedule_reminder",
                "description": "Schedule a future local reminder notification. Use this whenever the user says things like 'remind me in 10 minutes to ask where I am' or 'ask me at 6 PM if I shipped it'.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "message": [
                            "type": "string",
                            "description": "The concise reminder text to show later."
                        ],
                        "scheduled_at": [
                            "type": "string",
                            "description": "Absolute ISO-8601 datetime with timezone, e.g. 2026-05-27T18:45:00+05:30."
                        ]
                    ],
                    "required": ["message", "scheduled_at"]
                ]
            ],
            [
                "name": "update_regular_checkin_cadence",
                "description": "Update Everby's regular activity-based check-in cadence. Use only when the user explicitly asks to change how often or at what time Everby checks in, such as 'ask me once a day', 'ask twice a day', 'check every 6 hours', or 'do the evening check-in at 10 PM'.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "interval_minutes": [
                            "type": "integer",
                            "description": "Minutes between regular check-ins while active. Use 240 for every 4 hours."
                        ],
                        "max_per_cycle": [
                            "type": "integer",
                            "description": "Maximum regular check-ins per day. Use 1 for once a day, 2 for twice a day, 4 for four times a day."
                        ],
                        "rest_gap_minutes": [
                            "type": "integer",
                            "description": "Minutes of no regular check-ins that starts a new activity cycle. Leave unset unless the user explicitly asks for this."
                        ],
                        "evening_time": [
                            "type": "string",
                            "description": "24-hour HH:mm time for the final wind-down check-in of the day, such as 22:00. Set only when the user asks for a specific evening time."
                        ]
                    ]
                ]
            ],
            [
                "name": "save_commitment",
                "description": "Record a clear commitment the user just made.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "description": [
                            "type": "string",
                            "description": "Concise commitment in the user's words."
                        ],
                        "due_by": [
                            "type": "string",
                            "description": "Optional ISO-8601 datetime if the user gave a deadline."
                        ]
                    ],
                    "required": ["description"]
                ]
            ],
            [
                "name": "update_commitment",
                "description": "Mark an existing open commitment as done, slipped, or cancelled.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "id": [
                            "type": "string",
                            "description": "The UUID of the open commitment."
                        ],
                        "status": [
                            "type": "string",
                            "enum": ["done", "slipped", "cancelled"]
                        ],
                        "notes": [
                            "type": "string",
                            "description": "Brief outcome notes."
                        ]
                    ],
                    "required": ["id", "status"]
                ]
            ],
            [
                "name": "save_memory",
                "description": "Save a durable fact worth remembering across sessions. Do not use for today's tasks.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "fact": [
                            "type": "string",
                            "description": "Short factual memory."
                        ],
                        "category": [
                            "type": "string",
                            "enum": ["preference", "context", "project", "person", "pattern"]
                        ]
                    ],
                    "required": ["fact", "category"]
                ]
            ],
            [
                "name": "update_memory",
                "description": "Correct an existing durable memory when the user explicitly supplies better or corrected information.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "id": [
                            "type": "string",
                            "description": "The UUID of the active memory being corrected."
                        ],
                        "fact": [
                            "type": "string",
                            "description": "The complete corrected factual memory."
                        ],
                        "category": [
                            "type": "string",
                            "enum": ["preference", "context", "project", "person", "pattern"]
                        ]
                    ],
                    "required": ["id", "fact", "category"]
                ]
            ],
            [
                "name": "save_checkin_summary",
                "description": "Save a factual one or two sentence summary of what the user reported. Do not store assistant wording or unsupported guesses.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "summary": [
                            "type": "string",
                            "description": "Concise summary."
                        ]
                    ],
                    "required": ["summary"]
                ]
            ],
            [
                "name": "save_conversation_summary",
                "description": "Save the current conversation-window memory. A conversation window is a cluster of messages close together in time, such as 4:00 PM to 4:15 PM.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "summary": [
                            "type": "string",
                            "description": "Two to four factual sentences summarizing what the user reported in this conversation window."
                        ],
                        "topics": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Short topic labels such as app UI, gym, food, IPL, side project, rest."
                        ],
                        "memory_notes": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Important contextual notes from this conversation that may matter for the next few days."
                        ]
                    ],
                    "required": ["summary"]
                ]
            ],
            [
                "name": "save_daily_summary",
                "description": "Save or update the rolling summary for the user's current day based on all visible context.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "summary": [
                            "type": "string",
                            "description": "Two to four factual sentences about what the user reported today. Preserve uncertainty and do not infer completion."
                        ],
                        "highlights": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Important events, progress, or personal notes from today."
                        ],
                        "open_loops": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Things to follow up on later today or tomorrow."
                        ]
                    ],
                    "required": ["summary"]
                ]
            ],
            [
                "name": "save_weekly_summary",
                "description": "Save or update the rolling weekly memory when there is enough signal to identify recurring themes or open loops.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "summary": [
                            "type": "string",
                            "description": "Two to four sentences about this week's pattern so far."
                        ],
                        "themes": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Recurring themes such as app MVP, rest, gym, meals, cricket, startup, friends."
                        ],
                        "open_loops": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Things worth checking on later this week."
                        ]
                    ],
                    "required": ["summary"]
                ]
            ]
        ]
    }

    private struct FunctionCall {
        var id: String
        var name: String
        var args: [String: Any]
    }

    private func responseMessage(from response: [String: Any]) throws -> [String: Any] {
        guard let choices = response["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw OpenRouterServiceError.invalidResponse
        }
        return message
    }

    private func toolCalls(from message: [String: Any]) -> [FunctionCall] {
        guard let calls = message["tool_calls"] as? [[String: Any]] else {
            return []
        }

        return calls.compactMap { call in
            guard let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String else {
                return nil
            }

            return FunctionCall(
                id: call["id"] as? String ?? UUID().uuidString,
                name: name,
                args: arguments(from: function["arguments"])
            )
        }
    }

    private func arguments(from value: Any?) -> [String: Any] {
        if let args = value as? [String: Any] {
            return args
        }

        guard let string = value as? String,
              let data = string.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let args = object as? [String: Any] else {
            return [:]
        }
        return args
    }

    private func text(from message: [String: Any]) -> String {
        if let content = message["content"] as? String {
            return content.trimmedAndCollapsedWhitespace()
        }

        if let parts = message["content"] as? [[String: Any]] {
            return parts
                .compactMap { part in
                    (part["text"] as? String) ?? (part["content"] as? String)
                }
                .joined(separator: "\n")
                .trimmedAndCollapsedWhitespace()
        }

        return ""
    }

    private func cleanNotificationText(_ value: String) -> String {
        var text = value.trimmedAndCollapsedWhitespace()
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count > 1 {
            text = String(text.dropFirst().dropLast()).trimmedAndCollapsedWhitespace()
        }
        return sanitizeDashes(text)
    }

    /// Hard guarantee on top of the prompt rule: no em or en dashes ever reach the user.
    private func sanitizeDashes(_ value: String) -> String {
        guard value.contains("—") || value.contains("–") else {
            return value
        }
        var text = value
        for dash in [" — ", " – ", "—", "–"] {
            text = text.replacingOccurrences(of: dash, with: ", ")
        }
        return text
            .replacingOccurrences(of: " ,", with: ",")
            .replacingOccurrences(of: ",,", with: ",")
            .trimmedAndCollapsedWhitespace()
    }

    private func enforceConversationPacing(_ value: String, pacing: ConversationPacingContext) -> String {
        let text = value.trimmedAndCollapsedWhitespace()
        guard !text.isEmpty else {
            return text
        }

        switch pacing.mode {
        case .closeConversation:
            let withoutQuestions = sentences(in: text)
                .filter { !$0.contains("?") }
                .joined(separator: " ")
                .trimmedAndCollapsedWhitespace()
            return withoutQuestions.isEmpty ? fallbackClosingText(for: pacing) : withoutQuestions

        case .offerChoice, .continueConversation:
            return limitingQuestions(in: text, maxQuestions: 1)
        }
    }

    private func limitingQuestions(in text: String, maxQuestions: Int) -> String {
        var keptQuestions = 0
        let limited = sentences(in: text).compactMap { sentence -> String? in
            guard sentence.contains("?") else {
                return sentence
            }
            guard keptQuestions < maxQuestions else {
                return nil
            }
            keptQuestions += 1
            return sentence
        }
        return limited.joined(separator: " ").trimmedAndCollapsedWhitespace()
    }

    private func sentences(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)

        for (index, character) in characters.enumerated() {
            current.append(character)
            // A sentence ends only when the punctuation is followed by whitespace or
            // the end of the text, so "7.5", "v2.0", "example.com", "..." and "?!"
            // stay intact.
            let nextIsBoundary = index + 1 == characters.count || characters[index + 1].isWhitespace
            if ".!?".contains(character), nextIsBoundary {
                let sentence = current.trimmedAndCollapsedWhitespace()
                if !sentence.isEmpty {
                    result.append(sentence)
                }
                current = ""
            }
        }

        let remainder = current.trimmedAndCollapsedWhitespace()
        if !remainder.isEmpty {
            result.append(remainder)
        }
        return result
    }

    private func fallbackClosingText(for pacing: ConversationPacingContext) -> String {
        if pacing.isLateNight
            || pacing.closingCues.contains("bed/sleep")
            || pacing.closingCues.contains("tired/rest")
            || pacing.closingCues.contains("good night") {
            return "Makes sense. Get some rest; we can pick it up later."
        }
        return "Got it. We can leave it there for now and pick it up later."
    }

    private func assistantMessageForToolCalls(_ message: [String: Any]) -> [String: Any] {
        var assistantMessage: [String: Any] = [
            "role": "assistant",
            "content": message["content"] ?? NSNull(),
            "tool_calls": message["tool_calls"] ?? []
        ]
        if let reasoning = message["reasoning"] {
            assistantMessage["reasoning"] = reasoning
        }
        if let reasoningDetails = message["reasoning_details"] {
            assistantMessage["reasoning_details"] = reasoningDetails
        }
        return assistantMessage
    }

    private func jsonString(from dictionary: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    private func execute(
        call: FunctionCall,
        summary: inout String,
        commitments: inout [NewCommitment],
        outcomes: inout [CommitmentOutcome],
        actions: inout GeminiPlannedActions
    ) -> [String: Any] {
        switch call.name {
        case "schedule_reminder":
            guard let message = call.args["message"] as? String,
                  let scheduledAtText = call.args["scheduled_at"] as? String,
                  let scheduledAt = parseDate(scheduledAtText) else {
                return ["ok": false, "error": "message and valid scheduled_at are required"]
            }
            actions.reminders.append(
                PendingReminderAction(
                    message: message,
                    scheduledAt: scheduledAt,
                    originalRequest: originalRequest
                )
            )
            return ["ok": true, "scheduled_at": isoFormatter.string(from: scheduledAt), "message": message]

        case "update_regular_checkin_cadence":
            let intervalMinutes = call.args["interval_minutes"] as? Int
            let maxPerCycle = call.args["max_per_cycle"] as? Int
            let restGapMinutes = call.args["rest_gap_minutes"] as? Int
            let eveningTimeRaw = (call.args["evening_time"] as? String)?.trimmedAndCollapsedWhitespace() ?? ""
            let eveningTime = RegularCheckInScheduler.parseMinuteOfDay(eveningTimeRaw) != nil ? eveningTimeRaw : nil
            if !eveningTimeRaw.isEmpty, eveningTime == nil {
                return ["ok": false, "error": "evening_time must be a 24-hour HH:mm time like 22:00"]
            }
            guard intervalMinutes != nil || maxPerCycle != nil || restGapMinutes != nil || eveningTime != nil else {
                return ["ok": false, "error": "at least one cadence field is required"]
            }
            actions.checkInCadence = PendingCheckInCadenceAction(
                intervalMinutes: intervalMinutes,
                maxPerCycle: maxPerCycle,
                restGapMinutes: restGapMinutes,
                eveningTime: eveningTime
            )
            var result: [String: Any] = ["ok": true]
            if let intervalMinutes {
                result["interval_minutes"] = intervalMinutes
            }
            if let maxPerCycle {
                result["max_per_cycle"] = maxPerCycle
            }
            if let restGapMinutes {
                result["rest_gap_minutes"] = restGapMinutes
            }
            if let eveningTime {
                result["evening_time"] = eveningTime
            }
            return result

        case "save_commitment":
            guard let description = call.args["description"] as? String else {
                return ["ok": false, "error": "description is required"]
            }
            let dueBy = (call.args["due_by"] as? String).flatMap(parseDate)
            commitments.append(NewCommitment(description: description, dueBy: dueBy))
            return ["ok": true, "description": description]

        case "update_commitment":
            guard let idText = call.args["id"] as? String,
                  let id = UUID(uuidString: idText),
                  let statusText = call.args["status"] as? String,
                  let status = CommitmentStatus(rawValue: statusText) else {
                return ["ok": false, "error": "id and valid status are required"]
            }
            let notes = call.args["notes"] as? String ?? ""
            outcomes.append(CommitmentOutcome(id: id, status: status, notes: notes))
            return ["ok": true, "id": id.uuidString, "status": status.rawValue]

        case "save_memory":
            guard let fact = call.args["fact"] as? String,
                  let categoryText = call.args["category"] as? String,
                  let category = MemoryCategory(rawValue: categoryText) else {
                return ["ok": false, "error": "fact and category are required"]
            }
            actions.memories.append(PendingMemoryAction(fact: fact, category: category))
            return ["ok": true, "fact": fact]

        case "update_memory":
            guard let idText = call.args["id"] as? String,
                  let id = UUID(uuidString: idText),
                  let fact = call.args["fact"] as? String,
                  let categoryText = call.args["category"] as? String,
                  let category = MemoryCategory(rawValue: categoryText),
                  state.memories.contains(where: { $0.id == id && $0.active }) else {
                return ["ok": false, "error": "active memory id, fact, and category are required"]
            }
            actions.memoryUpdates.append(PendingMemoryUpdateAction(id: id, fact: fact, category: category))
            return ["ok": true, "id": id.uuidString, "fact": fact]

        case "save_checkin_summary":
            guard let text = call.args["summary"] as? String else {
                return ["ok": false, "error": "summary is required"]
            }
            summary = text
            return ["ok": true]

        case "save_conversation_summary":
            guard let text = call.args["summary"] as? String else {
                return ["ok": false, "error": "summary is required"]
            }
            actions.conversationDigest = PendingConversationDigestAction(
                summary: text,
                topics: stringArray(from: call.args["topics"]),
                memoryNotes: stringArray(from: call.args["memory_notes"])
            )
            return ["ok": true]

        case "save_daily_summary":
            guard let text = call.args["summary"] as? String else {
                return ["ok": false, "error": "summary is required"]
            }
            actions.dailyDigest = PendingDailyDigestAction(
                summary: text,
                highlights: stringArray(from: call.args["highlights"]),
                openLoops: stringArray(from: call.args["open_loops"])
            )
            return ["ok": true]

        case "save_weekly_summary":
            guard let text = call.args["summary"] as? String else {
                return ["ok": false, "error": "summary is required"]
            }
            actions.weeklyDigest = PendingWeeklyDigestAction(
                summary: text,
                themes: stringArray(from: call.args["themes"]),
                openLoops: stringArray(from: call.args["open_loops"])
            )
            return ["ok": true]

        default:
            return ["ok": false, "error": "unknown function \(call.name)"]
        }
    }

    private func stringArray(from value: Any?) -> [String] {
        if let strings = value as? [String] {
            return strings
        }
        if let values = value as? [Any] {
            return values.compactMap { $0 as? String }
        }
        return []
    }

    private func parseDate(_ value: String) -> Date? {
        if let date = isoFormatter.date(from: value) {
            return date
        }

        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        if let date = fallback.date(from: value) {
            return date
        }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: value)
    }
}
