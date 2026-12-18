import EverbyCore
import Darwin
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func testOpeningPromptReferencesOpenCommitments() {
    let commitment = Commitment(description: "finish the validation deck")
    let state = EverbyState(commitments: [commitment])
    let prompt = EverbyBrain().openingPrompt(type: .midday, state: state)

    expect(prompt.contains("finish the validation deck"), "prompt should reference an open commitment")
}

func testResponseAnalysisExtractsCommitments() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let analysis = EverbyBrain().analyzeResponse(
        "I will finish the validation deck today. I need to call the CA tomorrow.",
        type: .morning,
        openCommitments: [],
        now: now,
        calendar: calendar
    )

    expect(analysis.newCommitments.count == 2, "analysis should extract two commitments")
    expect(analysis.newCommitments[0].description == "finish the validation deck", "first commitment should be cleaned")
    expect(analysis.newCommitments[0].dueBy != nil, "today should infer a due date")
    expect(analysis.newCommitments[1].description == "call the CA", "second commitment should be cleaned")
}

func testResponseAnalysisInfersOutcome() {
    let commitment = Commitment(description: "finish the validation deck")
    let analysis = EverbyBrain().analyzeResponse(
        "I finished the validation deck.",
        type: .evening,
        openCommitments: [commitment]
    )

    expect(analysis.inferredOutcomes.count == 1, "analysis should infer one outcome")
    expect(analysis.inferredOutcomes[0].status == .done, "finished should infer done")
}

func testStorePersistsState() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = try EverbyStore(directoryURL: directory)
    let checkIn = try store.saveCheckIn(
        type: .morning,
        userText: "I will ship the prototype today.",
        modelText: "Morning.",
        summary: "Prototype day.",
        startedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    try store.addCommitment(description: "ship the prototype", sourceCheckInId: checkIn.id)

    let reloaded = try EverbyStore(directoryURL: directory)
    expect(reloaded.snapshot().checkIns.count == 1, "store should persist check-ins")
    expect(reloaded.openCommitments().first?.description == "ship the prototype", "store should persist commitments")
}

func testStorePersistsReminders() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyReminderTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = try EverbyStore(directoryURL: directory)
    let due = Date(timeIntervalSince1970: 1_800_000_060)
    let reminder = try store.addReminder(message: "ask what changed", scheduledAt: due)

    var pending = store.pendingReminders(now: due.addingTimeInterval(1))
    expect(pending.count == 1, "due reminders should become pending")
    expect(pending[0].message == "ask what changed", "reminder message should persist")

    try store.markReminderDelivered(id: reminder.id, deliveredAt: due.addingTimeInterval(2))
    pending = store.pendingReminders(now: due.addingTimeInterval(3))
    expect(pending.isEmpty, "delivered reminders should not remain pending")
}

func testBackwardsCompatibleStateDecode() throws {
    let json = """
    {
      "version": 1,
      "settings": {
        "schedule": {
          "morning": "09:00",
          "midday": "13:00",
          "evening": "18:00"
        },
        "promptOnWake": true,
        "wakeCooldownMinutes": 90,
        "speakPrompts": true
      },
      "checkIns": [],
      "commitments": [],
      "memories": [],
      "notifications": []
    }
    """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let state = try decoder.decode(EverbyState.self, from: Data(json.utf8))

    expect(state.reminders.isEmpty, "old state files should default missing reminders")
    expect(state.chatMessages.isEmpty, "old state files should default missing chat messages")
    expect(state.conversationDigests.isEmpty, "old state files should default missing conversation digests")
    expect(state.dailyDigests.isEmpty, "old state files should default missing daily digests")
    expect(state.weeklyDigests.isEmpty, "old state files should default missing weekly digests")
    expect(state.settings.geminiModel == EverbySettings.defaultPrimaryModel, "old settings should use the current primary model default")
    expect(state.settings.openRouterFallbackModel == EverbySettings.defaultFallbackModel, "old settings should use the current backup model default")
    expect(state.settings.openRouterProviderSlug.isEmpty, "old settings should default to automatic provider routing")
    expect(state.settings.openRouterAllowProviderFallbacks, "old settings should enable provider fallbacks")
    expect(state.activityDays.isEmpty, "old state files should default missing activity days")
}

func testModelDefaultsMigrateWithoutOverwritingCustomChoices() {
    var shippedDefaults = EverbySettings(
        geminiModel: "openai/gpt-5.4-mini",
        openRouterFallbackModel: "anthropic/claude-haiku-4.5"
    )
    expect(shippedDefaults.migrateRecommendedModelsIfNeeded(), "the old default pair should migrate")
    expect(shippedDefaults.geminiModel == EverbySettings.defaultPrimaryModel, "migration should update the primary model")
    expect(shippedDefaults.openRouterFallbackModel == EverbySettings.defaultFallbackModel, "migration should update the backup model")

    var customChoice = EverbySettings(geminiModel: "openai/gpt-5.4-mini", openRouterFallbackModel: "")
    expect(!customChoice.migrateRecommendedModelsIfNeeded(), "custom model settings should not be overwritten")
    expect(customChoice.openRouterFallbackModel.isEmpty, "custom backup model should remain unchanged")
}

func testNotificationBannerTextKeepsMessagesCompact() {
    let original = "This is a deliberately long notification body that should be shortened at a word boundary before it appears in a macOS banner."
    let banner = NotificationText.bannerBody(from: original, maximumLength: 60)

    expect(banner.count <= 60, "banner text should honor the configured maximum length")
    expect(banner.hasSuffix("…"), "shortened banner text should make truncation clear")
    expect(NotificationText.bannerBody(from: "  Short\n message  ") == "Short message", "banner text should collapse whitespace")
}

func testStorePersistsChatMessages() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyChatTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = try EverbyStore(directoryURL: directory)
    try store.appendChatMessage(role: .assistant, text: "How is the day going?", checkInType: .adhoc)
    try store.appendChatMessage(role: .user, text: "I am testing chat history.", checkInType: .adhoc)

    let reloaded = try EverbyStore(directoryURL: directory)
    let messages = reloaded.recentChatMessages()
    expect(messages.count == 2, "store should persist chat messages")
    expect(messages[0].role == .assistant, "assistant message should remain first")
    expect(messages[1].text == "I am testing chat history.", "user message should persist")
}

func testStorePersistsLayeredMemoryDigests() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyLayeredMemoryTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = try EverbyStore(directoryURL: directory)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let reply = start.addingTimeInterval(120)
    try store.appendChatMessage(role: .user, text: "I polished the Everby chat UI.", checkInType: .adhoc, createdAt: start)
    try store.appendChatMessage(role: .assistant, text: "What part still feels rough?", checkInType: .adhoc, createdAt: reply)

    let conversation = try store.upsertCurrentConversationDigest(
        summary: "Sathwik polished the Everby chat UI and is checking rough edges.",
        topics: ["app UI", "Everby"],
        memoryNotes: ["Everby UI polish is active today."],
        now: reply
    )
    expect(conversation != nil, "store should create a conversation digest")

    let daily = try store.upsertDailyDigest(
        summary: "The day includes Everby UI polish.",
        highlights: ["Polished the chat UI"],
        openLoops: ["Check remaining rough edges"],
        conversationIds: conversation.map { [$0.id] } ?? [],
        day: reply
    )
    expect(daily != nil, "store should create a daily digest")

    let weekly = try store.upsertWeeklyDigest(
        summary: "This week includes Everby MVP polish.",
        themes: ["Everby MVP"],
        openLoops: ["Keep checking app rough edges"],
        dayIds: daily.map { [$0.id] } ?? [],
        day: reply
    )
    expect(weekly != nil, "store should create a weekly digest")

    let reloaded = try EverbyStore(directoryURL: directory)
    expect(reloaded.snapshot().conversationDigests.count == 1, "store should persist conversation digests")
    expect(reloaded.snapshot().dailyDigests.count == 1, "store should persist daily digests")
    expect(reloaded.snapshot().weeklyDigests.count == 1, "store should persist weekly digests")
    expect(reloaded.recentConversationDigests().first?.topics.contains("app UI") == true, "conversation topics should persist")
}

func testConversationPacingClosesOnLateNightBedCue() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let base = calendar.date(from: DateComponents(year: 2026, month: 5, day: 29, hour: 23, minute: 0))!
    let messages = [
        ChatMessage(role: .user, text: "im working on the app, some energy left", createdAt: base),
        ChatMessage(role: .assistant, text: "What are you polishing right now?", createdAt: base.addingTimeInterval(60)),
        ChatMessage(role: .user, text: "memory and reasoning changes", createdAt: base.addingTimeInterval(120)),
        ChatMessage(role: .assistant, text: "Are you wrapping up after this?", createdAt: base.addingTimeInterval(180)),
        ChatMessage(role: .user, text: "both done, i will get back to bed then", createdAt: base.addingTimeInterval(240))
    ]

    let pacing = ConversationPacing.analyze(
        messages: messages,
        latestUserText: "both done, i will get back to bed then",
        now: base.addingTimeInterval(300),
        calendar: calendar
    )

    expect(pacing.mode == .closeConversation, "late-night bed cue should close the conversation")
    expect(pacing.closingCues.contains("bed/sleep"), "bed cue should be detected")
}

func testConversationPacingClosesAfterFollowUpBudget() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let messages = [
        ChatMessage(role: .user, text: "I worked on the app.", createdAt: base),
        ChatMessage(role: .assistant, text: "What part did you touch?", createdAt: base.addingTimeInterval(60)),
        ChatMessage(role: .user, text: "memory", createdAt: base.addingTimeInterval(120)),
        ChatMessage(role: .assistant, text: "What changed there?", createdAt: base.addingTimeInterval(180)),
        ChatMessage(role: .user, text: "summaries", createdAt: base.addingTimeInterval(240)),
        ChatMessage(role: .assistant, text: "What will you test next?", createdAt: base.addingTimeInterval(300)),
        ChatMessage(role: .user, text: "idk", createdAt: base.addingTimeInterval(360))
    ]

    let pacing = ConversationPacing.analyze(
        messages: messages,
        latestUserText: "idk",
        now: base.addingTimeInterval(420)
    )

    expect(pacing.mode == .closeConversation, "short replies after several questions should close")
}

func testConversationPacingOffersChoiceForTimeBox() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let messages = [
        ChatMessage(role: .user, text: "still got a good burst left but not more than 10 mins", createdAt: base),
        ChatMessage(role: .assistant, text: "App or game for those last few minutes?", createdAt: base.addingTimeInterval(60))
    ]

    let pacing = ConversationPacing.analyze(
        messages: messages,
        latestUserText: "still got a good burst left but not more than 10 mins",
        now: base.addingTimeInterval(120)
    )

    expect(pacing.mode == .offerChoice, "time-boxed energy should taper instead of opening a new thread")
    expect(pacing.closingCues.contains("time-boxed"), "time-box cue should be detected")
}

func testRegularCheckInDoesNotCarryPreviousNightIntoEarlyMorning() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let previousNight = calendar.date(from: DateComponents(year: 2026, month: 6, day: 4, hour: 23, minute: 45))!
    let earlyMorning = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 3, minute: 46))!
    let state = EverbyState(chatMessages: [
        ChatMessage(role: .assistant, text: "Goodnight.", createdAt: previousNight, checkInType: .regular)
    ])

    let due = RegularCheckInScheduler.dueCheckIn(
        now: earlyMorning,
        state: state,
        settings: EverbySettings(),
        calendar: calendar
    )

    expect(due == nil, "regular check-in should not fire before the 4 AM daily gate")
}

func testRegularCheckInFiresAtFirstActiveMoment() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let firstActive = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 8, minute: 45))!
    let dayStart = calendar.startOfDay(for: firstActive)
    let state = EverbyState(activityDays: [
        ActivityDay(dayStart: dayStart, firstActiveAt: firstActive)
    ])

    let due = RegularCheckInScheduler.dueCheckIn(
        now: firstActive,
        state: state,
        settings: EverbySettings(),
        calendar: calendar
    )

    expect(due?.dueAt == firstActive, "first regular check-in should be due at the first active moment")
    expect(due?.countToday == 0, "first regular check-in should be the first one of the day")
}

func testRegularCheckInWaitsUntilIntervalAndCanBeLate() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let firstActive = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 8, minute: 45))!
    let earlyReturn = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 11, minute: 0))!
    let lateReturn = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 14, minute: 0))!
    let dayStart = calendar.startOfDay(for: firstActive)
    let state = EverbyState(
        chatMessages: [
            ChatMessage(role: .assistant, text: "First check-in.", createdAt: firstActive, checkInType: .regular)
        ],
        activityDays: [
            ActivityDay(dayStart: dayStart, firstActiveAt: firstActive)
        ]
    )

    // With a limit above 2 the second check-in is a middle one and follows the interval.
    let intervalSettings = EverbySettings(regularCheckInLimit: 4)
    let earlyDue = RegularCheckInScheduler.dueCheckIn(
        now: earlyReturn,
        state: state,
        settings: intervalSettings,
        calendar: calendar
    )
    let lateDue = RegularCheckInScheduler.dueCheckIn(
        now: lateReturn,
        state: state,
        settings: intervalSettings,
        calendar: calendar
    )

    expect(earlyDue == nil, "regular check-in should not fire before four hours have elapsed")
    expect(lateDue?.dueAt == firstActive.addingTimeInterval(4 * 60 * 60), "late regular check-in should remain due until the user is active")
}

func testFinalCheckInAnchorsToEvening() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let firstActive = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 8, minute: 45))!
    let afternoon = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 14, minute: 0))!
    let lateEvening = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 22, minute: 30))!
    let expectedAnchor = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 19, minute: 0))!
    let dayStart = calendar.startOfDay(for: firstActive)
    let state = EverbyState(
        chatMessages: [
            ChatMessage(role: .assistant, text: "First check-in.", createdAt: firstActive, checkInType: .regular)
        ],
        activityDays: [
            ActivityDay(dayStart: dayStart, firstActiveAt: firstActive)
        ]
    )

    // Default limit is 2, so the second check-in of the day is the wind-down one.
    let afternoonDue = RegularCheckInScheduler.dueCheckIn(
        now: afternoon,
        state: state,
        settings: EverbySettings(),
        calendar: calendar
    )
    let eveningDue = RegularCheckInScheduler.dueCheckIn(
        now: lateEvening,
        state: state,
        settings: EverbySettings(),
        calendar: calendar
    )
    let explicitDue = RegularCheckInScheduler.dueCheckIn(
        now: lateEvening,
        state: state,
        settings: EverbySettings(eveningCheckInTime: "21:30"),
        calendar: calendar
    )

    expect(afternoonDue == nil, "final check-in should wait for the evening anchor")
    expect(eveningDue?.dueAt == expectedAnchor, "final check-in should anchor to 19:00 by default")
    expect(explicitDue?.dueAt == calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 21, minute: 30))!, "explicit evening time should win")
}

func testFinalCheckInLearnsEarlyWindDown() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let firstActive = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 9, minute: 0))!
    let earlyEvening = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 18, minute: 0))!
    let dayStart = calendar.startOfDay(for: firstActive)

    // Three prior days where the user always stopped at 17:30.
    var activityDays = [ActivityDay(dayStart: dayStart, firstActiveAt: firstActive)]
    for daysBack in 1...3 {
        let priorStart = calendar.date(byAdding: .day, value: -daysBack, to: dayStart)!
        let priorFirst = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: priorStart)!
        let priorLast = calendar.date(bySettingHour: 17, minute: 30, second: 0, of: priorStart)!
        activityDays.append(ActivityDay(dayStart: priorStart, firstActiveAt: priorFirst, lastActiveAt: priorLast))
    }

    let state = EverbyState(
        chatMessages: [
            ChatMessage(role: .assistant, text: "First check-in.", createdAt: firstActive, checkInType: .regular)
        ],
        activityDays: activityDays
    )

    let due = RegularCheckInScheduler.dueCheckIn(
        now: earlyEvening,
        state: state,
        settings: EverbySettings(),
        calendar: calendar
    )

    let expectedAnchor = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 17, minute: 0))!
    expect(due?.dueAt == expectedAnchor, "wind-down anchor should learn an early close from activity history")
}

func testPendingProactiveCheckInDetection() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyPendingTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    do {
        let store = try EverbyStore(directoryURL: directory)
        let notificationId = UUID()
        try store.appendChatMessage(role: .assistant, text: "How is the morning going?", checkInType: .regular, sourceNotificationId: notificationId, createdAt: base)
        expect(store.pendingProactiveCheckInMessage() != nil, "an unanswered regular prompt should be pending")
        expect(store.pendingProactiveCheckInMessage()?.sourceNotificationId == notificationId, "a pending prompt should retain its exact notification id")

        try store.appendChatMessage(role: .user, text: "going fine", checkInType: .regular, createdAt: base.addingTimeInterval(60))
        expect(store.pendingProactiveCheckInMessage() == nil, "an answered prompt should not be pending")

        // A conversational assistant reply carries a sourceCheckInId and must not look pending.
        try store.appendChatMessage(role: .assistant, text: "Good to hear.", checkInType: .regular, sourceCheckInId: UUID(), createdAt: base.addingTimeInterval(120))
        expect(store.pendingProactiveCheckInMessage() == nil, "a conversational reply should not be treated as a pending prompt")

        try store.appendChatMessage(role: .assistant, text: "Quick check-in.", checkInType: .regular, createdAt: base.addingTimeInterval(180))
        if let pending = store.pendingProactiveCheckInMessage() {
            try store.removeChatMessage(id: pending.id)
            expect(store.pendingProactiveCheckInMessage() == nil, "removing the pending prompt should clear it")
        } else {
            expect(false, "a new unanswered prompt should be pending again")
        }
    } catch {
        expect(false, "pending check-in test threw: \(error.localizedDescription)")
    }
}

func testNotificationOutcomesAreExact() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyRespondedTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    do {
        let store = try EverbyStore(directoryURL: directory)
        let dismissed = try store.recordNotification(type: .regular, firedAt: base.addingTimeInterval(-3600))
        let responded = try store.recordNotification(type: .regular, firedAt: base.addingTimeInterval(60))
        let superseded = try store.recordNotification(type: .regular, firedAt: base.addingTimeInterval(120))

        try store.markNotificationDismissed(id: dismissed.id)
        try store.markNotificationResponded(id: responded.id, at: base.addingTimeInterval(600))
        try store.markNotificationSuperseded(id: superseded.id, at: base.addingTimeInterval(700))

        let notifications = store.snapshot().notifications.sorted { $0.firedAt < $1.firedAt }
        expect(notifications[0].dismissed && !notifications[0].responded, "only the explicitly dismissed notification should be dismissed")
        expect(notifications[1].responded && !notifications[1].dismissed, "only the exact replied-to notification should be marked responded")
        expect(notifications[1].respondedWithinSeconds == 540, "response latency should be recorded from the exact notification")
        expect(notifications[2].supersededAt != nil && !notifications[2].responded, "a replaced prompt should be superseded, not answered")
    } catch {
        expect(false, "responded attribution test threw: \(error.localizedDescription)")
    }
}

func testMemoryManagement() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EverbyMemoryManagementTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try EverbyStore(directoryURL: directory)
    let memory = try store.addMemory(fact: "The project lead is Alex.", category: .person)

    try store.updateMemory(id: memory.id, fact: "The project lead is Sam.", category: .person)
    expect(store.snapshot().memories.first?.fact == "The project lead is Sam.", "memory corrections should replace the stored fact")
    try store.setMemoryActive(id: memory.id, active: false)
    expect(store.activeMemories().isEmpty, "inactive memories should not be supplied to the model")
    try store.deleteMemory(id: memory.id)
    expect(store.snapshot().memories.isEmpty, "deleted memories should be removed")
}

func testImmediateSafetyResponse() {
    let response = SafetySupport.immediateResponse(for: "I think I want to end my life")
    expect(response?.contains("local emergency services") == true, "immediate self-harm language should receive a deterministic safety response")
    expect(SafetySupport.immediateResponse(for: "This bug is killing my productivity") == nil, "ordinary figurative language should not trigger crisis messaging")
}

func testAssistantRepliesDoNotCountAsRegularCheckIns() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let firstActive = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 8, minute: 45))!
    let lateEvening = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 22, minute: 30))!
    let dayStart = calendar.startOfDay(for: firstActive)
    let morningLog = NotificationLog(firedAt: firstActive, scheduledType: .regular)
    let state = EverbyState(
        notifications: [morningLog],
        chatMessages: [
            ChatMessage(
                role: .assistant, text: "Morning check-in.", createdAt: firstActive,
                checkInType: .regular, sourceNotificationId: morningLog.id
            ),
            ChatMessage(role: .user, text: "going fine", createdAt: firstActive.addingTimeInterval(60), checkInType: .regular),
            ChatMessage(
                role: .assistant, text: "Good to hear.", createdAt: firstActive.addingTimeInterval(120),
                checkInType: .regular, sourceCheckInId: UUID()
            )
        ],
        activityDays: [ActivityDay(dayStart: dayStart, firstActiveAt: firstActive)]
    )

    let due = RegularCheckInScheduler.dueCheckIn(
        now: lateEvening, state: state, settings: EverbySettings(), calendar: calendar
    )

    expect(due?.countToday == 1, "a reply to the morning check-in must not use up the evening check-in")
}

func testReplacedCheckInsStillCountTowardDailyLimit() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let firstActive = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 8, minute: 45))!
    let evening = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 19, minute: 0))!
    let lateEvening = calendar.date(from: DateComponents(year: 2026, month: 6, day: 5, hour: 22, minute: 30))!
    let dayStart = calendar.startOfDay(for: firstActive)
    // The ignored morning prompt was replaced by the evening one, so only the
    // evening message is left in the chat. Both fires remain in the log.
    let morningLog = NotificationLog(firedAt: firstActive, scheduledType: .regular)
    let eveningLog = NotificationLog(firedAt: evening, scheduledType: .regular)
    let state = EverbyState(
        notifications: [morningLog, eveningLog],
        chatMessages: [
            ChatMessage(
                role: .assistant, text: "Evening check-in.", createdAt: evening,
                checkInType: .regular, sourceNotificationId: eveningLog.id
            )
        ],
        activityDays: [ActivityDay(dayStart: dayStart, firstActiveAt: firstActive)]
    )

    let due = RegularCheckInScheduler.dueCheckIn(
        now: lateEvening, state: state, settings: EverbySettings(), calendar: calendar
    )

    expect(due == nil, "ignored check-ins must not re-fire past the daily limit")
}

func testClosingCuesMatchWholeWordsOnly() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let text = "working on the embedded design for the rest of the interesting collateral"
    let pacing = ConversationPacing.analyze(
        messages: [ChatMessage(role: .user, text: text, createdAt: base)],
        latestUserText: text,
        now: base.addingTimeInterval(60)
    )
    expect(!pacing.closingCues.contains("good night"), "\"design\" should not read as \"gn\"")
    expect(!pacing.closingCues.contains("bed/sleep"), "\"embedded\" should not read as \"bed\"")
    expect(!pacing.closingCues.contains("later/tomorrow"), "\"collateral\" should not read as \"later\"")

    let tired = ConversationPacing.analyze(
        messages: [ChatMessage(role: .user, text: "ok gn, heading to bed", createdAt: base)],
        latestUserText: "ok gn, heading to bed",
        now: base.addingTimeInterval(60)
    )
    expect(tired.closingCues.contains("good night"), "a real \"gn\" should still be detected")
    expect(tired.closingCues.contains("bed/sleep"), "a real bed cue should still be detected")
}

do {
    testOpeningPromptReferencesOpenCommitments()
    testResponseAnalysisExtractsCommitments()
    testResponseAnalysisInfersOutcome()
    try testStorePersistsState()
    try testStorePersistsReminders()
    try testBackwardsCompatibleStateDecode()
    testModelDefaultsMigrateWithoutOverwritingCustomChoices()
    testNotificationBannerTextKeepsMessagesCompact()
    try testStorePersistsChatMessages()
    try testStorePersistsLayeredMemoryDigests()
    testConversationPacingClosesOnLateNightBedCue()
    testConversationPacingClosesAfterFollowUpBudget()
    testConversationPacingOffersChoiceForTimeBox()
    testRegularCheckInDoesNotCarryPreviousNightIntoEarlyMorning()
    testRegularCheckInFiresAtFirstActiveMoment()
    testRegularCheckInWaitsUntilIntervalAndCanBeLate()
    testFinalCheckInAnchorsToEvening()
    testFinalCheckInLearnsEarlyWindDown()
    testAssistantRepliesDoNotCountAsRegularCheckIns()
    testReplacedCheckInsStillCountTowardDailyLimit()
    testClosingCuesMatchWholeWordsOnly()
    testPendingProactiveCheckInDetection()
    testNotificationOutcomesAreExact()
    try testMemoryManagement()
    testImmediateSafetyResponse()
    print("Everby smoke tests passed")
} catch {
    fputs("FAIL: \(error.localizedDescription)\n", stderr)
    exit(1)
}
