import Foundation

public enum EverbyStoreError: Error, LocalizedError {
    case homeDirectoryUnavailable

    public var errorDescription: String? {
        switch self {
        case .homeDirectoryUnavailable:
            "Could not find the user home directory."
        }
    }
}

public final class EverbyStore {
    public let fileURL: URL

    private let fileManager: FileManager
    private var state: EverbyState
    private let lock = NSRecursiveLock()

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        let directory = try directoryURL ?? Self.defaultDirectoryURL(fileManager: fileManager)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("everby.json")

        // One-time migration from the legacy Companion data location.
        if !fileManager.fileExists(atPath: fileURL.path),
           directoryURL == nil,
           let home = fileManager.homeDirectoryForCurrentUserIfAvailable {
            let legacy = home.appendingPathComponent(".companion/companion.json")
            if fileManager.fileExists(atPath: legacy.path) {
                try? fileManager.copyItem(at: legacy, to: fileURL)
            }
        }

        if fileManager.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            state = try decoder.decode(EverbyState.self, from: data)
        } else {
            state = EverbyState()
            try persistUnlocked()
        }
    }

    public static func defaultDirectoryURL(fileManager: FileManager = .default) throws -> URL {
        guard let home = fileManager.homeDirectoryForCurrentUserIfAvailable else {
            throw EverbyStoreError.homeDirectoryUnavailable
        }
        return home.appendingPathComponent(".everby", isDirectory: true)
    }

    public func snapshot() -> EverbyState {
        locked { state }
    }

    public func settings() -> EverbySettings {
        locked { state.settings }
    }

    public func updateSettings(_ settings: EverbySettings) throws {
        try locked {
            state.settings = settings
            try persistUnlocked()
        }
    }

    @discardableResult
    public func appendChatMessage(
        role: ChatRole,
        text: String,
        checkInType: CheckInType? = nil,
        sourceCheckInId: UUID? = nil,
        sourceNotificationId: UUID? = nil,
        createdAt: Date = Date()
    ) throws -> ChatMessage {
        try locked {
            let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = ChatMessage(
                role: role,
                text: cleanText,
                createdAt: createdAt,
                checkInType: checkInType,
                sourceCheckInId: sourceCheckInId,
                sourceNotificationId: sourceNotificationId
            )
            guard !message.text.isEmpty else {
                return message
            }
            state.chatMessages.append(message)
            try persistUnlocked()
            return message
        }
    }

    public func removeChatMessage(id: UUID) throws {
        try locked {
            guard let index = state.chatMessages.firstIndex(where: { $0.id == id }) else {
                return
            }
            state.chatMessages.remove(at: index)
            try persistUnlocked()
        }
    }

    /// The newest chat message if it is an unanswered proactive check-in prompt.
    /// Conversational assistant replies carry a sourceCheckInId and are excluded, so only
    /// notification-style prompts the user never replied to are ever treated as pending.
    public func pendingProactiveCheckInMessage() -> ChatMessage? {
        locked {
            guard let last = state.chatMessages.max(by: { $0.createdAt < $1.createdAt }),
                  last.role == .assistant,
                  last.sourceCheckInId == nil,
                  let type = last.checkInType,
                  type.isProactive else {
                return nil
            }
            return last
        }
    }

    public func lastUserMessageDate() -> Date? {
        locked {
            state.chatMessages
                .filter { $0.role == .user }
                .map(\.createdAt)
                .max()
        }
    }

    public func recentChatMessages(limit: Int = 80) -> [ChatMessage] {
        locked {
            state.chatMessages
                .sorted { $0.createdAt < $1.createdAt }
                .suffix(limit)
                .map { $0 }
        }
    }

    @discardableResult
    public func saveCheckIn(
        type: CheckInType,
        userText: String,
        modelText: String,
        summary: String,
        startedAt: Date,
        endedAt: Date = Date(),
        userEngaged: Bool = true
    ) throws -> CheckIn {
        try locked {
            let checkIn = CheckIn(
                type: type,
                startedAt: startedAt,
                endedAt: endedAt,
                transcriptUser: userText,
                transcriptModel: modelText,
                summary: summary,
                userEngaged: userEngaged
            )
            state.checkIns.append(checkIn)
            try persistUnlocked()
            return checkIn
        }
    }

    @discardableResult
    public func addCommitment(
        description: String,
        dueBy: Date? = nil,
        sourceCheckInId: UUID? = nil,
        committedAt: Date = Date()
    ) throws -> Commitment {
        try locked {
            let cleanDescription = description.trimmedAndCollapsedWhitespace()
            let commitment = Commitment(
                description: cleanDescription,
                committedAt: committedAt,
                dueBy: dueBy,
                sourceCheckInId: sourceCheckInId
            )
            guard !cleanDescription.isEmpty else {
                return commitment
            }
            state.commitments.append(commitment)
            try persistUnlocked()
            return commitment
        }
    }

    public func updateCommitment(
        id: UUID,
        status: CommitmentStatus,
        notes: String = "",
        resolutionCheckInId: UUID? = nil,
        resolvedAt: Date = Date()
    ) throws {
        try locked {
            guard let index = state.commitments.firstIndex(where: { $0.id == id }) else {
                return
            }

            state.commitments[index].status = status
            state.commitments[index].resolutionNotes = notes
            state.commitments[index].resolutionCheckInId = resolutionCheckInId
            state.commitments[index].resolvedAt = status == .open ? nil : resolvedAt
            try persistUnlocked()
        }
    }

    @discardableResult
    public func addMemory(
        fact: String,
        category: MemoryCategory,
        sourceCheckInId: UUID? = nil,
        createdAt: Date = Date()
    ) throws -> Memory {
        try locked {
            let cleanFact = fact.trimmedAndCollapsedWhitespace()
            let memory = Memory(
                fact: cleanFact,
                category: category,
                createdAt: createdAt,
                sourceCheckInId: sourceCheckInId
            )
            guard !cleanFact.isEmpty else {
                return memory
            }
            state.memories.append(memory)
            try persistUnlocked()
            return memory
        }
    }

    public func activeMemories(limit: Int = 12) -> [Memory] {
        locked {
            state.memories
                .filter(\.active)
                .sorted { $0.createdAt > $1.createdAt }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func updateMemory(id: UUID, fact: String, category: MemoryCategory) throws {
        try locked {
            guard let index = state.memories.firstIndex(where: { $0.id == id }) else {
                return
            }
            let cleanFact = fact.trimmedAndCollapsedWhitespace()
            guard !cleanFact.isEmpty else {
                return
            }
            state.memories[index].fact = cleanFact
            state.memories[index].category = category
            state.memories[index].active = true
            try persistUnlocked()
        }
    }

    public func setMemoryActive(id: UUID, active: Bool) throws {
        try locked {
            guard let index = state.memories.firstIndex(where: { $0.id == id }) else {
                return
            }
            state.memories[index].active = active
            try persistUnlocked()
        }
    }

    public func deleteMemory(id: UUID) throws {
        try locked {
            guard let index = state.memories.firstIndex(where: { $0.id == id }) else {
                return
            }
            state.memories.remove(at: index)
            try persistUnlocked()
        }
    }

    @discardableResult
    public func upsertCurrentConversationDigest(
        summary: String,
        topics: [String] = [],
        memoryNotes: [String] = [],
        now: Date = Date(),
        calendar: Calendar = .current,
        sessionGapMinutes: Int = 45
    ) throws -> ConversationDigest? {
        try locked {
            let messages = currentSessionMessagesUnlocked(
                now: now,
                calendar: calendar,
                sessionGapMinutes: sessionGapMinutes
            )
            guard let first = messages.first, let last = messages.last else {
                return nil
            }

            let cleanSummary = summary.trimmedAndCollapsedWhitespace()
            guard !cleanSummary.isEmpty else {
                return nil
            }

            let cleanTopics = Self.cleanList(topics)
            let cleanMemoryNotes = Self.cleanList(memoryNotes)
            let messageIds = messages.map(\.id)

            if let index = currentConversationIndexUnlocked(
                lastMessageAt: last.createdAt,
                calendar: calendar,
                sessionGapMinutes: sessionGapMinutes
            ) {
                state.conversationDigests[index].startedAt = min(state.conversationDigests[index].startedAt, first.createdAt)
                state.conversationDigests[index].endedAt = max(state.conversationDigests[index].endedAt, last.createdAt)
                state.conversationDigests[index].updatedAt = now
                state.conversationDigests[index].summary = cleanSummary
                state.conversationDigests[index].topics = cleanTopics
                state.conversationDigests[index].memoryNotes = cleanMemoryNotes
                state.conversationDigests[index].messageIds = messageIds
                let digest = state.conversationDigests[index]
                try persistUnlocked()
                return digest
            }

            let digest = ConversationDigest(
                startedAt: first.createdAt,
                endedAt: last.createdAt,
                updatedAt: now,
                summary: cleanSummary,
                topics: cleanTopics,
                memoryNotes: cleanMemoryNotes,
                messageIds: messageIds
            )
            state.conversationDigests.append(digest)
            try persistUnlocked()
            return digest
        }
    }

    @discardableResult
    public func upsertDailyDigest(
        summary: String,
        highlights: [String] = [],
        openLoops: [String] = [],
        conversationIds: [UUID] = [],
        day: Date = Date(),
        calendar: Calendar = .current
    ) throws -> DailyDigest? {
        try locked {
            let cleanSummary = summary.trimmedAndCollapsedWhitespace()
            guard !cleanSummary.isEmpty else {
                return nil
            }

            let dayStart = calendar.startOfDay(for: day)
            let ids = conversationIds.isEmpty
                ? state.conversationDigests
                    .filter { calendar.isDate($0.startedAt, inSameDayAs: dayStart) }
                    .map(\.id)
                : conversationIds

            if let index = state.dailyDigests.firstIndex(where: { calendar.isDate($0.dayStart, inSameDayAs: dayStart) }) {
                state.dailyDigests[index].updatedAt = day
                state.dailyDigests[index].summary = cleanSummary
                state.dailyDigests[index].highlights = Self.cleanList(highlights)
                state.dailyDigests[index].openLoops = Self.cleanList(openLoops)
                state.dailyDigests[index].conversationIds = Array(Set(state.dailyDigests[index].conversationIds + ids))
                let digest = state.dailyDigests[index]
                try persistUnlocked()
                return digest
            }

            let digest = DailyDigest(
                dayStart: dayStart,
                updatedAt: day,
                summary: cleanSummary,
                highlights: Self.cleanList(highlights),
                openLoops: Self.cleanList(openLoops),
                conversationIds: ids
            )
            state.dailyDigests.append(digest)
            try persistUnlocked()
            return digest
        }
    }

    public func recentConversationDigests(limit: Int = 8) -> [ConversationDigest] {
        locked {
            state.conversationDigests
                .sorted { $0.startedAt > $1.startedAt }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func recentDailyDigests(limit: Int = 7) -> [DailyDigest] {
        locked {
            state.dailyDigests
                .sorted { $0.dayStart > $1.dayStart }
                .prefix(limit)
                .map { $0 }
        }
    }

    @discardableResult
    public func upsertWeeklyDigest(
        summary: String,
        themes: [String] = [],
        openLoops: [String] = [],
        dayIds: [UUID] = [],
        day: Date = Date(),
        calendar: Calendar = .current
    ) throws -> WeeklyDigest? {
        try locked {
            let cleanSummary = summary.trimmedAndCollapsedWhitespace()
            guard !cleanSummary.isEmpty else {
                return nil
            }

            let weekStart = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
            let ids = dayIds.isEmpty
                ? state.dailyDigests
                    .filter { digest in
                        guard let interval = calendar.dateInterval(of: .weekOfYear, for: digest.dayStart) else {
                            return false
                        }
                        return calendar.isDate(interval.start, inSameDayAs: weekStart)
                    }
                    .map(\.id)
                : dayIds

            if let index = state.weeklyDigests.firstIndex(where: { calendar.isDate($0.weekStart, inSameDayAs: weekStart) }) {
                state.weeklyDigests[index].updatedAt = day
                state.weeklyDigests[index].summary = cleanSummary
                state.weeklyDigests[index].themes = Self.cleanList(themes)
                state.weeklyDigests[index].openLoops = Self.cleanList(openLoops)
                state.weeklyDigests[index].dayIds = Array(Set(state.weeklyDigests[index].dayIds + ids))
                let digest = state.weeklyDigests[index]
                try persistUnlocked()
                return digest
            }

            let digest = WeeklyDigest(
                weekStart: weekStart,
                updatedAt: day,
                summary: cleanSummary,
                themes: Self.cleanList(themes),
                openLoops: Self.cleanList(openLoops),
                dayIds: ids
            )
            state.weeklyDigests.append(digest)
            try persistUnlocked()
            return digest
        }
    }

    public func recentWeeklyDigests(limit: Int = 6) -> [WeeklyDigest] {
        locked {
            state.weeklyDigests
                .sorted { $0.weekStart > $1.weekStart }
                .prefix(limit)
                .map { $0 }
        }
    }

    @discardableResult
    public func addReminder(
        message: String,
        scheduledAt: Date,
        sourceCheckInId: UUID? = nil,
        originalRequest: String = "",
        createdAt: Date = Date()
    ) throws -> Reminder {
        try locked {
            let cleanMessage = message.trimmedAndCollapsedWhitespace()
            let reminder = Reminder(
                message: cleanMessage,
                scheduledAt: scheduledAt,
                createdAt: createdAt,
                sourceCheckInId: sourceCheckInId,
                originalRequest: originalRequest.trimmedAndCollapsedWhitespace()
            )
            guard !cleanMessage.isEmpty else {
                return reminder
            }
            state.reminders.append(reminder)
            try persistUnlocked()
            return reminder
        }
    }

    public func pendingReminders(now: Date = Date()) -> [Reminder] {
        locked {
            state.reminders
                .filter { $0.deliveredAt == nil && $0.scheduledAt <= now }
                .sorted { $0.scheduledAt < $1.scheduledAt }
        }
    }

    public func upcomingReminders(limit: Int = 10, now: Date = Date()) -> [Reminder] {
        locked {
            state.reminders
                .filter { $0.deliveredAt == nil && $0.scheduledAt > now }
                .sorted { $0.scheduledAt < $1.scheduledAt }
                .prefix(limit)
                .map { $0 }
        }
    }

    @discardableResult
    public func recordUserActivity(
        at activeAt: Date = Date(),
        calendar: Calendar = .current,
        minimumUpdateGapMinutes: Int = 15
    ) throws -> ActivityDay {
        try locked {
            let dayStart = calendar.startOfDay(for: activeAt)
            let minimumUpdateGap = TimeInterval(max(1, minimumUpdateGapMinutes) * 60)

            if let index = state.activityDays.firstIndex(where: { calendar.isDate($0.dayStart, inSameDayAs: activeAt) }) {
                var activity = state.activityDays[index]
                var shouldPersist = false

                if activeAt < activity.firstActiveAt {
                    activity.firstActiveAt = activeAt
                    shouldPersist = true
                }

                if activeAt > activity.lastActiveAt,
                   activeAt.timeIntervalSince(activity.lastActiveAt) >= minimumUpdateGap {
                    activity.lastActiveAt = activeAt
                    activity.observationCount += 1
                    shouldPersist = true
                }

                if shouldPersist {
                    state.activityDays[index] = activity
                    pruneActivityDaysUnlocked(calendar: calendar, latestDayStart: dayStart)
                    try persistUnlocked()
                }
                return activity
            }

            let activity = ActivityDay(dayStart: dayStart, firstActiveAt: activeAt)
            state.activityDays.append(activity)
            pruneActivityDaysUnlocked(calendar: calendar, latestDayStart: dayStart)
            try persistUnlocked()
            return activity
        }
    }

    public func recentActivityDays(limit: Int = 10) -> [ActivityDay] {
        locked {
            state.activityDays
                .sorted { $0.dayStart > $1.dayStart }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func markReminderDelivered(id: UUID, deliveredAt: Date = Date()) throws {
        try locked {
            guard let index = state.reminders.firstIndex(where: { $0.id == id }) else {
                return
            }
            state.reminders[index].deliveredAt = deliveredAt
            try persistUnlocked()
        }
    }

    @discardableResult
    public func recordNotification(type: CheckInType, firedAt: Date = Date()) throws -> NotificationLog {
        try locked {
            let log = NotificationLog(firedAt: firedAt, scheduledType: type)
            state.notifications.append(log)
            try persistUnlocked()
            return log
        }
    }

    public func markNotificationResponded(id: UUID, checkInId: UUID? = nil, at respondedAt: Date = Date()) throws {
        try locked {
            guard let index = state.notifications.firstIndex(where: { $0.id == id }) else {
                return
            }

            let firedAt = state.notifications[index].firedAt
            state.notifications[index].responded = true
            state.notifications[index].dismissed = false
            state.notifications[index].respondedWithinSeconds = max(0, Int(respondedAt.timeIntervalSince(firedAt)))
            state.notifications[index].checkInId = checkInId
            state.notifications[index].supersededAt = nil
            try persistUnlocked()
        }
    }

    public func markNotificationSuperseded(id: UUID, at date: Date = Date()) throws {
        try locked {
            guard let index = state.notifications.firstIndex(where: { $0.id == id }),
                  !state.notifications[index].responded,
                  !state.notifications[index].dismissed else {
                return
            }
            state.notifications[index].supersededAt = date
            try persistUnlocked()
        }
    }

    public func markNotificationDismissed(id: UUID) throws {
        try locked {
            guard let index = state.notifications.firstIndex(where: { $0.id == id }),
                  !state.notifications[index].responded,
                  state.notifications[index].supersededAt == nil else {
                return
            }

            state.notifications[index].dismissed = true
            state.notifications[index].supersededAt = nil
            try persistUnlocked()
        }
    }

    public func openCommitments(limit: Int = 12) -> [Commitment] {
        locked {
            state.commitments
                .filter { $0.status == .open }
                .sorted { $0.committedAt > $1.committedAt }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func lastCheckIn(of type: CheckInType? = nil) -> CheckIn? {
        locked {
            state.checkIns
                .filter { type == nil || $0.type == type }
                .sorted { $0.startedAt > $1.startedAt }
                .first
        }
    }

    public func firedNotification(type: CheckInType, onDayContaining date: Date, calendar: Calendar = .current) -> Bool {
        locked {
            state.notifications.contains { log in
                log.scheduledType == type && calendar.isDate(log.firedAt, inSameDayAs: date)
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func persistUnlocked() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: [.atomic])
    }

    private static func cleanList(_ values: [String]) -> [String] {
        values
            .map { $0.trimmedAndCollapsedWhitespace() }
            .filter { !$0.isEmpty }
    }

    private func pruneActivityDaysUnlocked(calendar: Calendar, latestDayStart: Date) {
        guard let cutoff = calendar.date(byAdding: .day, value: -30, to: latestDayStart) else {
            return
        }
        state.activityDays.removeAll { activity in
            activity.dayStart < cutoff
        }
    }

    private func currentConversationIndexUnlocked(
        lastMessageAt: Date,
        calendar: Calendar,
        sessionGapMinutes: Int
    ) -> Int? {
        let gap = TimeInterval(sessionGapMinutes * 60)
        return state.conversationDigests.indices
            .filter { index in
                let digest = state.conversationDigests[index]
                return calendar.isDate(digest.startedAt, inSameDayAs: lastMessageAt)
                    && lastMessageAt.timeIntervalSince(digest.updatedAt) <= gap
            }
            .max { lhs, rhs in
                state.conversationDigests[lhs].updatedAt < state.conversationDigests[rhs].updatedAt
            }
    }

    private func currentSessionMessagesUnlocked(
        now: Date,
        calendar: Calendar,
        sessionGapMinutes: Int
    ) -> [ChatMessage] {
        let sortedMessages = state.chatMessages.sorted { $0.createdAt < $1.createdAt }
        guard let last = sortedMessages.last else {
            return []
        }

        if let index = currentConversationIndexUnlocked(
            lastMessageAt: last.createdAt,
            calendar: calendar,
            sessionGapMinutes: sessionGapMinutes
        ) {
            let digest = state.conversationDigests[index]
            return sortedMessages.filter { message in
                message.createdAt >= digest.startedAt
                    && calendar.isDate(message.createdAt, inSameDayAs: last.createdAt)
            }
        }

        let gap = TimeInterval(sessionGapMinutes * 60)
        var session: [ChatMessage] = []
        for message in sortedMessages.reversed() {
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
}

private extension FileManager {
    var homeDirectoryForCurrentUserIfAvailable: URL? {
        let home = homeDirectoryForCurrentUser
        return home.path.isEmpty ? nil : home
    }
}

public extension String {
    func trimmedAndCollapsedWhitespace() -> String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
