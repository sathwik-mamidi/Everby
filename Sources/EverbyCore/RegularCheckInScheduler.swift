import Foundation

public struct RegularCheckInDue: Equatable {
    public var key: String
    public var dueAt: Date
    public var countToday: Int

    public init(key: String, dueAt: Date, countToday: Int) {
        self.key = key
        self.dueAt = dueAt
        self.countToday = countToday
    }
}

public enum RegularCheckInScheduler {
    public static let dailyStartHour = 4

    public static func dailyStart(for date: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        return calendar.date(bySettingHour: dailyStartHour, minute: 0, second: 0, of: startOfDay)
            ?? startOfDay.addingTimeInterval(TimeInterval(dailyStartHour * 60 * 60))
    }

    /// When each regular check-in fired today, oldest first.
    ///
    /// The notification log is the source of truth: it survives an unanswered prompt
    /// being replaced by a newer one, so an ignored check-in still counts toward the
    /// daily limit. Chat prompts without a matching log entry are counted too, for
    /// state written before logs existed. Assistant replies inside a conversation
    /// (which carry `sourceCheckInId`) are never counted as check-ins.
    public static func regularFireDatesToday(
        now: Date,
        state: EverbyState,
        calendar: Calendar = .current
    ) -> [Date] {
        let start = dailyStart(for: now, calendar: calendar)
        guard now >= start else {
            return []
        }

        let logs = state.notifications.filter { log in
            log.scheduledType == .regular && log.firedAt >= start && log.firedAt <= now
        }
        let loggedIds = Set(logs.map(\.id))
        let unloggedPrompts = state.chatMessages.filter { message in
            guard message.role == .assistant,
                  message.checkInType == .regular,
                  message.sourceCheckInId == nil,
                  message.createdAt >= start,
                  message.createdAt <= now else {
                return false
            }
            if let notificationId = message.sourceNotificationId {
                return !loggedIds.contains(notificationId)
            }
            return true
        }

        return (logs.map(\.firedAt) + unloggedPrompts.map(\.createdAt)).sorted()
    }

    public static func activityToday(
        now: Date,
        state: EverbyState,
        calendar: Calendar = .current
    ) -> ActivityDay? {
        state.activityDays.first { activity in
            calendar.isDate(activity.dayStart, inSameDayAs: now)
        }
    }

    public static func nextDueDate(
        now: Date,
        state: EverbyState,
        settings: EverbySettings,
        calendar: Calendar = .current
    ) -> Date? {
        let start = dailyStart(for: now, calendar: calendar)
        if now < start {
            return start
        }

        let interval = TimeInterval(max(15, settings.regularCheckInIntervalMinutes) * 60)
        let limit = max(1, settings.regularCheckInLimit)
        let regulars = regularFireDatesToday(now: now, state: state, calendar: calendar)

        if regulars.count >= limit {
            return nil
        }

        if let lastRegular = regulars.last {
            // The final check-in of the day anchors to the wind-down time instead of
            // the flat interval, so the day ends with a reflection rather than a ping
            // that happens to land mid-afternoon.
            if regulars.count == limit - 1, limit >= 2 {
                let anchor = eveningAnchorDate(now: now, state: state, settings: settings, calendar: calendar)
                let minimumGap = lastRegular.addingTimeInterval(TimeInterval(90 * 60))
                return max(anchor, minimumGap)
            }
            return lastRegular.addingTimeInterval(interval)
        }

        guard let activity = activityToday(now: now, state: state, calendar: calendar) else {
            return nil
        }
        return max(activity.firstActiveAt, start)
    }

    public static func dueCheckIn(
        now: Date,
        state: EverbyState,
        settings: EverbySettings,
        calendar: Calendar = .current
    ) -> RegularCheckInDue? {
        let start = dailyStart(for: now, calendar: calendar)
        guard now >= start else {
            return nil
        }

        let regulars = regularFireDatesToday(now: now, state: state, calendar: calendar)
        guard regulars.count < max(1, settings.regularCheckInLimit),
              let dueAt = nextDueDate(now: now, state: state, settings: settings, calendar: calendar),
              dueAt <= now else {
            return nil
        }

        let dayToken = Int(start.timeIntervalSince1970)
        return RegularCheckInDue(
            key: "regular-\(dayToken)-\(regulars.count)",
            dueAt: dueAt,
            countToday: regulars.count
        )
    }

    /// The minute of day for the final wind-down check-in. Uses the explicit setting when
    /// present, otherwise the learned end of the user's day minus a buffer, otherwise 19:00.
    /// The learned anchor can move as early as 16:00 so users who close the laptop in the
    /// late afternoon still get asked before they leave.
    public static func eveningAnchorMinute(
        now: Date,
        state: EverbyState,
        settings: EverbySettings,
        calendar: Calendar = .current
    ) -> Int {
        if let explicit = settings.eveningCheckInTime,
           let minute = parseMinuteOfDay(explicit) {
            return minute
        }

        let defaultMinute = 19 * 60
        guard let typicalLast = typicalLastActiveMinute(now: now, state: state, calendar: calendar) else {
            return defaultMinute
        }
        let buffered = typicalLast - 30
        return min(max(buffered, 16 * 60), 22 * 60)
    }

    public static func eveningAnchorDate(
        now: Date,
        state: EverbyState,
        settings: EverbySettings,
        calendar: Calendar = .current
    ) -> Date {
        let minute = eveningAnchorMinute(now: now, state: state, settings: settings, calendar: calendar)
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: now)
            ?? calendar.startOfDay(for: now).addingTimeInterval(TimeInterval(minute * 60))
    }

    public static func parseMinuteOfDay(_ value: String) -> Int? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
            return nil
        }
        return parts[0] * 60 + parts[1]
    }

    public static func typicalFirstActiveMinute(
        now: Date,
        state: EverbyState,
        lookbackDays: Int = 10,
        calendar: Calendar = .current
    ) -> Int? {
        typicalMinute(
            now: now,
            activityDays: state.activityDays,
            lookbackDays: lookbackDays,
            calendar: calendar,
            date: \.firstActiveAt
        )
    }

    public static func typicalLastActiveMinute(
        now: Date,
        state: EverbyState,
        lookbackDays: Int = 10,
        calendar: Calendar = .current
    ) -> Int? {
        typicalMinute(
            now: now,
            activityDays: state.activityDays,
            lookbackDays: lookbackDays,
            calendar: calendar,
            date: \.lastActiveAt
        )
    }

    private static func typicalMinute(
        now: Date,
        activityDays: [ActivityDay],
        lookbackDays: Int,
        calendar: Calendar,
        date: KeyPath<ActivityDay, Date>
    ) -> Int? {
        let todayStart = calendar.startOfDay(for: now)
        let cutoff = calendar.date(byAdding: .day, value: -max(1, lookbackDays), to: todayStart) ?? .distantPast
        let minutes = activityDays
            .filter { activity in
                activity.dayStart >= cutoff && activity.dayStart < todayStart
            }
            .compactMap { minuteOfDay($0[keyPath: date], calendar: calendar) }

        guard !minutes.isEmpty else {
            return nil
        }
        let average = Double(minutes.reduce(0, +)) / Double(minutes.count)
        return Int(average.rounded())
    }

    private static func minuteOfDay(_ date: Date, calendar: Calendar) -> Int? {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return nil
        }
        return hour * 60 + minute
    }
}
