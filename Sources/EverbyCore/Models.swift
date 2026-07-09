import Foundation

public enum CheckInType: String, Codable, CaseIterable, Identifiable {
    case morning
    case midday
    case evening
    case regular
    case adhoc
    case wake
    case reminder

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .morning: "Morning intent"
        case .midday: "Midday pulse"
        case .evening: "Evening reflection"
        case .regular: "Regular check-in"
        case .adhoc: "Ad-hoc check-in"
        case .wake: "Wake check-in"
        case .reminder: "Reminder"
        }
    }

    /// Check-ins Everby starts on its own, as opposed to user-initiated or user-scheduled ones.
    public var isProactive: Bool {
        switch self {
        case .morning, .midday, .evening, .regular, .wake: true
        case .adhoc, .reminder: false
        }
    }
}

public enum CommitmentStatus: String, Codable, CaseIterable, Identifiable {
    case open
    case done
    case slipped
    case cancelled

    public var id: String { rawValue }
}

public enum MemoryCategory: String, Codable, CaseIterable, Identifiable {
    case preference
    case context
    case project
    case person
    case pattern

    public var id: String { rawValue }
}

public enum ChatRole: String, Codable, Equatable {
    case user
    case assistant
}

public struct ChatMessage: Codable, Equatable, Identifiable {
    public var id: UUID
    public var role: ChatRole
    public var text: String
    public var createdAt: Date
    public var checkInType: CheckInType?
    public var sourceCheckInId: UUID?
    public var sourceNotificationId: UUID?

    public init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        createdAt: Date = Date(),
        checkInType: CheckInType? = nil,
        sourceCheckInId: UUID? = nil,
        sourceNotificationId: UUID? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.checkInType = checkInType
        self.sourceCheckInId = sourceCheckInId
        self.sourceNotificationId = sourceNotificationId
    }
}

public struct CheckIn: Codable, Equatable, Identifiable {
    public var id: UUID
    public var type: CheckInType
    public var startedAt: Date
    public var endedAt: Date?
    public var transcriptUser: String
    public var transcriptModel: String
    public var summary: String
    public var userEngaged: Bool

    public init(
        id: UUID = UUID(),
        type: CheckInType,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        transcriptUser: String = "",
        transcriptModel: String = "",
        summary: String = "",
        userEngaged: Bool = true
    ) {
        self.id = id
        self.type = type
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.transcriptUser = transcriptUser
        self.transcriptModel = transcriptModel
        self.summary = summary
        self.userEngaged = userEngaged
    }
}

public struct Commitment: Codable, Equatable, Identifiable {
    public var id: UUID
    public var description: String
    public var committedAt: Date
    public var dueBy: Date?
    public var sourceCheckInId: UUID?
    public var status: CommitmentStatus
    public var resolvedAt: Date?
    public var resolutionNotes: String
    public var resolutionCheckInId: UUID?

    public init(
        id: UUID = UUID(),
        description: String,
        committedAt: Date = Date(),
        dueBy: Date? = nil,
        sourceCheckInId: UUID? = nil,
        status: CommitmentStatus = .open,
        resolvedAt: Date? = nil,
        resolutionNotes: String = "",
        resolutionCheckInId: UUID? = nil
    ) {
        self.id = id
        self.description = description
        self.committedAt = committedAt
        self.dueBy = dueBy
        self.sourceCheckInId = sourceCheckInId
        self.status = status
        self.resolvedAt = resolvedAt
        self.resolutionNotes = resolutionNotes
        self.resolutionCheckInId = resolutionCheckInId
    }
}

public struct Memory: Codable, Equatable, Identifiable {
    public var id: UUID
    public var fact: String
    public var category: MemoryCategory
    public var createdAt: Date
    public var lastReferencedAt: Date?
    public var referenceCount: Int
    public var sourceCheckInId: UUID?
    public var active: Bool

    public init(
        id: UUID = UUID(),
        fact: String,
        category: MemoryCategory,
        createdAt: Date = Date(),
        lastReferencedAt: Date? = nil,
        referenceCount: Int = 0,
        sourceCheckInId: UUID? = nil,
        active: Bool = true
    ) {
        self.id = id
        self.fact = fact
        self.category = category
        self.createdAt = createdAt
        self.lastReferencedAt = lastReferencedAt
        self.referenceCount = referenceCount
        self.sourceCheckInId = sourceCheckInId
        self.active = active
    }
}

public struct ConversationDigest: Codable, Equatable, Identifiable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date
    public var updatedAt: Date
    public var summary: String
    public var topics: [String]
    public var memoryNotes: [String]
    public var messageIds: [UUID]

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        endedAt: Date,
        updatedAt: Date = Date(),
        summary: String,
        topics: [String] = [],
        memoryNotes: [String] = [],
        messageIds: [UUID] = []
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.updatedAt = updatedAt
        self.summary = summary
        self.topics = topics
        self.memoryNotes = memoryNotes
        self.messageIds = messageIds
    }
}

public struct DailyDigest: Codable, Equatable, Identifiable {
    public var id: UUID
    public var dayStart: Date
    public var updatedAt: Date
    public var summary: String
    public var highlights: [String]
    public var openLoops: [String]
    public var conversationIds: [UUID]

    public init(
        id: UUID = UUID(),
        dayStart: Date,
        updatedAt: Date = Date(),
        summary: String,
        highlights: [String] = [],
        openLoops: [String] = [],
        conversationIds: [UUID] = []
    ) {
        self.id = id
        self.dayStart = dayStart
        self.updatedAt = updatedAt
        self.summary = summary
        self.highlights = highlights
        self.openLoops = openLoops
        self.conversationIds = conversationIds
    }
}

public struct WeeklyDigest: Codable, Equatable, Identifiable {
    public var id: UUID
    public var weekStart: Date
    public var updatedAt: Date
    public var summary: String
    public var themes: [String]
    public var openLoops: [String]
    public var dayIds: [UUID]

    public init(
        id: UUID = UUID(),
        weekStart: Date,
        updatedAt: Date = Date(),
        summary: String,
        themes: [String] = [],
        openLoops: [String] = [],
        dayIds: [UUID] = []
    ) {
        self.id = id
        self.weekStart = weekStart
        self.updatedAt = updatedAt
        self.summary = summary
        self.themes = themes
        self.openLoops = openLoops
        self.dayIds = dayIds
    }
}

public struct NotificationLog: Codable, Equatable, Identifiable {
    public var id: UUID
    public var firedAt: Date
    public var scheduledType: CheckInType
    public var responded: Bool
    public var respondedWithinSeconds: Int?
    public var dismissed: Bool
    public var checkInId: UUID?
    public var supersededAt: Date?

    public init(
        id: UUID = UUID(),
        firedAt: Date = Date(),
        scheduledType: CheckInType,
        responded: Bool = false,
        respondedWithinSeconds: Int? = nil,
        dismissed: Bool = false,
        checkInId: UUID? = nil,
        supersededAt: Date? = nil
    ) {
        self.id = id
        self.firedAt = firedAt
        self.scheduledType = scheduledType
        self.responded = responded
        self.respondedWithinSeconds = respondedWithinSeconds
        self.dismissed = dismissed
        self.checkInId = checkInId
        self.supersededAt = supersededAt
    }
}

public struct Reminder: Codable, Equatable, Identifiable {
    public var id: UUID
    public var message: String
    public var scheduledAt: Date
    public var createdAt: Date
    public var deliveredAt: Date?
    public var sourceCheckInId: UUID?
    public var originalRequest: String

    public init(
        id: UUID = UUID(),
        message: String,
        scheduledAt: Date,
        createdAt: Date = Date(),
        deliveredAt: Date? = nil,
        sourceCheckInId: UUID? = nil,
        originalRequest: String = ""
    ) {
        self.id = id
        self.message = message
        self.scheduledAt = scheduledAt
        self.createdAt = createdAt
        self.deliveredAt = deliveredAt
        self.sourceCheckInId = sourceCheckInId
        self.originalRequest = originalRequest
    }
}

public struct DailySchedule: Codable, Equatable {
    public var morning: String
    public var midday: String
    public var evening: String

    public init(morning: String = "09:00", midday: String = "13:00", evening: String = "18:00") {
        self.morning = morning
        self.midday = midday
        self.evening = evening
    }

    public func time(for type: CheckInType) -> String? {
        switch type {
        case .morning: morning
        case .midday: midday
        case .evening: evening
        case .regular, .adhoc, .wake, .reminder: nil
        }
    }
}

public struct ActivityDay: Codable, Equatable, Identifiable {
    public var dayStart: Date
    public var firstActiveAt: Date
    public var lastActiveAt: Date
    public var observationCount: Int

    public var id: Date { dayStart }

    public init(
        dayStart: Date,
        firstActiveAt: Date,
        lastActiveAt: Date? = nil,
        observationCount: Int = 1
    ) {
        self.dayStart = dayStart
        self.firstActiveAt = firstActiveAt
        self.lastActiveAt = lastActiveAt ?? firstActiveAt
        self.observationCount = observationCount
    }
}

public enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

public struct EverbySettings: Codable, Equatable {
    /// The recommended OpenRouter models for new installs and uncustomized older state.
    public static let defaultPrimaryModel = "deepseek/deepseek-v4-pro"
    public static let defaultFallbackModel = "openai/gpt-5.6-terra"

    private static let previousDefaultPrimaryModel = "openai/gpt-5.4-mini"
    private static let previousDefaultFallbackModel = "anthropic/claude-haiku-4.5"

    public var schedule: DailySchedule
    public var reminderIntervalMinutes: Int
    public var promptOnWake: Bool
    public var wakeCooldownMinutes: Int
    public var regularCheckInIntervalMinutes: Int
    public var regularCheckInLimit: Int
    public var regularCheckInRestGapMinutes: Int
    /// Optional explicit 24-hour HH:mm time for the final wind-down check-in of the day.
    /// When nil, Everby uses the learned typical end of the user's day, defaulting to 22:00.
    public var eveningCheckInTime: String?
    public var useGemini: Bool
    public var geminiApiKey: String
    public var geminiModel: String
    public var openRouterFallbackModel: String
    public var openRouterProviderSlug: String
    public var openRouterAllowProviderFallbacks: Bool
    public var appearanceMode: AppearanceMode

    public init(
        schedule: DailySchedule = DailySchedule(),
        reminderIntervalMinutes: Int = 120,
        promptOnWake: Bool = true,
        wakeCooldownMinutes: Int = 90,
        regularCheckInIntervalMinutes: Int = 240,
        regularCheckInLimit: Int = 2,
        regularCheckInRestGapMinutes: Int = 480,
        eveningCheckInTime: String? = nil,
        useGemini: Bool = true,
        geminiApiKey: String = "",
        geminiModel: String = EverbySettings.defaultPrimaryModel,
        openRouterFallbackModel: String = EverbySettings.defaultFallbackModel,
        openRouterProviderSlug: String = "",
        openRouterAllowProviderFallbacks: Bool = true,
        appearanceMode: AppearanceMode = .system
    ) {
        self.schedule = schedule
        self.reminderIntervalMinutes = reminderIntervalMinutes
        self.promptOnWake = promptOnWake
        self.wakeCooldownMinutes = wakeCooldownMinutes
        self.regularCheckInIntervalMinutes = regularCheckInIntervalMinutes
        self.regularCheckInLimit = regularCheckInLimit
        self.regularCheckInRestGapMinutes = regularCheckInRestGapMinutes
        self.eveningCheckInTime = eveningCheckInTime
        self.useGemini = useGemini
        self.geminiApiKey = geminiApiKey
        self.geminiModel = geminiModel
        self.openRouterFallbackModel = openRouterFallbackModel
        self.openRouterProviderSlug = openRouterProviderSlug
        self.openRouterAllowProviderFallbacks = openRouterAllowProviderFallbacks
        self.appearanceMode = appearanceMode
    }

    private enum CodingKeys: String, CodingKey {
        case schedule
        case reminderIntervalMinutes
        case promptOnWake
        case wakeCooldownMinutes
        case regularCheckInIntervalMinutes
        case regularCheckInLimit
        case regularCheckInRestGapMinutes
        case eveningCheckInTime
        case useGemini
        case geminiApiKey
        case geminiModel
        case openRouterFallbackModel
        case openRouterProviderSlug
        case openRouterAllowProviderFallbacks
        case appearanceMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schedule = try container.decodeIfPresent(DailySchedule.self, forKey: .schedule) ?? DailySchedule()
        reminderIntervalMinutes = try container.decodeIfPresent(Int.self, forKey: .reminderIntervalMinutes) ?? 120
        promptOnWake = try container.decodeIfPresent(Bool.self, forKey: .promptOnWake) ?? true
        wakeCooldownMinutes = try container.decodeIfPresent(Int.self, forKey: .wakeCooldownMinutes) ?? 90
        regularCheckInIntervalMinutes = try container.decodeIfPresent(Int.self, forKey: .regularCheckInIntervalMinutes) ?? 240
        regularCheckInLimit = try container.decodeIfPresent(Int.self, forKey: .regularCheckInLimit) ?? 2
        regularCheckInRestGapMinutes = try container.decodeIfPresent(Int.self, forKey: .regularCheckInRestGapMinutes) ?? 480
        eveningCheckInTime = try container.decodeIfPresent(String.self, forKey: .eveningCheckInTime)
        useGemini = try container.decodeIfPresent(Bool.self, forKey: .useGemini) ?? true
        geminiApiKey = try container.decodeIfPresent(String.self, forKey: .geminiApiKey) ?? ""
        geminiModel = try container.decodeIfPresent(String.self, forKey: .geminiModel) ?? Self.defaultPrimaryModel
        openRouterFallbackModel = try container.decodeIfPresent(String.self, forKey: .openRouterFallbackModel) ?? Self.defaultFallbackModel
        openRouterProviderSlug = try container.decodeIfPresent(String.self, forKey: .openRouterProviderSlug) ?? ""
        openRouterAllowProviderFallbacks = try container.decodeIfPresent(Bool.self, forKey: .openRouterAllowProviderFallbacks) ?? true
        appearanceMode = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? .system
    }

    /// Updates only the exact pair that shipped as the old defaults. Any model
    /// combination the user changed is left untouched.
    public mutating func migrateRecommendedModelsIfNeeded() -> Bool {
        guard geminiModel == Self.previousDefaultPrimaryModel,
              openRouterFallbackModel == Self.previousDefaultFallbackModel else {
            return false
        }
        geminiModel = Self.defaultPrimaryModel
        openRouterFallbackModel = Self.defaultFallbackModel
        return true
    }
}

public struct EverbyState: Codable, Equatable {
    public var version: Int
    public var settings: EverbySettings
    public var checkIns: [CheckIn]
    public var commitments: [Commitment]
    public var memories: [Memory]
    public var conversationDigests: [ConversationDigest]
    public var dailyDigests: [DailyDigest]
    public var weeklyDigests: [WeeklyDigest]
    public var notifications: [NotificationLog]
    public var reminders: [Reminder]
    public var chatMessages: [ChatMessage]
    public var activityDays: [ActivityDay]

    public init(
        version: Int = 3,
        settings: EverbySettings = EverbySettings(),
        checkIns: [CheckIn] = [],
        commitments: [Commitment] = [],
        memories: [Memory] = [],
        conversationDigests: [ConversationDigest] = [],
        dailyDigests: [DailyDigest] = [],
        weeklyDigests: [WeeklyDigest] = [],
        notifications: [NotificationLog] = [],
        reminders: [Reminder] = [],
        chatMessages: [ChatMessage] = [],
        activityDays: [ActivityDay] = []
    ) {
        self.version = version
        self.settings = settings
        self.checkIns = checkIns
        self.commitments = commitments
        self.memories = memories
        self.conversationDigests = conversationDigests
        self.dailyDigests = dailyDigests
        self.weeklyDigests = weeklyDigests
        self.notifications = notifications
        self.reminders = reminders
        self.chatMessages = chatMessages
        self.activityDays = activityDays
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case settings
        case checkIns
        case commitments
        case memories
        case conversationDigests
        case dailyDigests
        case weeklyDigests
        case notifications
        case reminders
        case chatMessages
        case activityDays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        settings = try container.decodeIfPresent(EverbySettings.self, forKey: .settings) ?? EverbySettings()
        checkIns = try container.decodeIfPresent([CheckIn].self, forKey: .checkIns) ?? []
        commitments = try container.decodeIfPresent([Commitment].self, forKey: .commitments) ?? []
        memories = try container.decodeIfPresent([Memory].self, forKey: .memories) ?? []
        conversationDigests = try container.decodeIfPresent([ConversationDigest].self, forKey: .conversationDigests) ?? []
        dailyDigests = try container.decodeIfPresent([DailyDigest].self, forKey: .dailyDigests) ?? []
        weeklyDigests = try container.decodeIfPresent([WeeklyDigest].self, forKey: .weeklyDigests) ?? []
        notifications = try container.decodeIfPresent([NotificationLog].self, forKey: .notifications) ?? []
        reminders = try container.decodeIfPresent([Reminder].self, forKey: .reminders) ?? []
        chatMessages = try container.decodeIfPresent([ChatMessage].self, forKey: .chatMessages) ?? []
        activityDays = try container.decodeIfPresent([ActivityDay].self, forKey: .activityDays) ?? []
    }
}
