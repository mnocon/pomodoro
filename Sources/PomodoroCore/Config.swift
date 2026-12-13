import Foundation

/// Local wall-clock time-of-day (24-hour `hour` and `minute`).
public struct ClockTime: Equatable, Hashable {
    public let hour: Int
    public let minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    public var label: String {
        String(format: "%02d:%02d", hour, minute)
    }
}

/// App configuration. Every duration can be overridden for testing via
/// command-line arguments, which macOS maps into UserDefaults automatically:
///
///     swift run PomodoroBar -taskSeconds 15 -breakSeconds 10 -activityWindowSeconds 10 -snoozeSeconds 20
public struct Config: Equatable {
    public let taskDuration: TimeInterval
    public let breakDuration: TimeInterval
    /// Optional longer break offered after `longBreakCadence` consecutive completed pomodoros.
    public let longBreakDuration: TimeInterval
    /// Consecutive completed pomodoros required before offering an optional long break.
    public let longBreakCadence: Int
    public let extendIncrement: TimeInterval
    public let activityWindow: TimeInterval
    public let snoozeDuration: TimeInterval
    public let pollInterval: TimeInterval
    /// Seconds remaining before a running pomodoro or break triggers a gentle heads-up pill.
    public let headsUpSeconds: TimeInterval
    /// Seconds before an upcoming calendar meeting starts during a running pomodoro
    /// when a mid-pomodoro meeting heads-up pill appears (default: 5 minutes).
    public let meetingHeadsUpSeconds: TimeInterval
    /// Elapsed seconds before an ignored prompt escalates from Stage 1 (pill) to Stage 2 (card).
    public let stage2EscalationSeconds: TimeInterval
    /// Elapsed seconds before an ignored prompt escalates from Stage 2 (card) to Stage 3 (edge glow).
    public let stage3EscalationSeconds: TimeInterval
    /// Interval between gentle visual nudge pulses once in Stage 2+.
    public let nudgePulseInterval: TimeInterval
    /// Idle stretch during overtime after which the prompt is considered unattended,
    /// falling back to the scheduled finish timestamp when sealing the session.
    public let overtimeIdleThreshold: TimeInterval
    /// How long the task dialog waits on NocoDB before giving up.
    public let nocodbTimeout: TimeInterval
    /// Background refresh interval for the task list shown in the menu.
    public let taskListRefresh: TimeInterval
    /// Work-hours window; task mode auto-engages outside it.
    public let workDayStartHour: Int
    public let workDayEndHour: Int
    /// How many tasks the status bar menu lists.
    public let menuTaskLimit: Int
    /// An idle stretch at least this long during a pomodoro counts as a break
    /// already taken: the completion prompt then suggests skipping the break.
    public let awayThreshold: TimeInterval
    /// Hour of the day (0–23) when a new logical day begins (default: 6 AM).
    public let dayStartHour: Int
    /// Local wall-clock time for the gentle evening wind-down pill (default: 22:15).
    public let windDownTime: ClockTime
    /// Local wall-clock time for the escalating bedtime guard (default: 22:30).
    public let bedtimeTime: ClockTime
    /// Snooze interval offered by the Bedtime HUD past bedtime (default: 10 minutes).
    public let bedtimeSnoozeSeconds: TimeInterval
    /// Minimum idle time (seconds) at break end to consider the user AFK and trigger an ntfy alert (default: 30s).
    public let breakEndNtfyAfkThreshold: TimeInterval
    /// Request timeout for sending ntfy notifications (default: 5s).
    public let ntfyTimeout: TimeInterval

    public var windDownHour: Int { windDownTime.hour }
    public var windDownMinute: Int { windDownTime.minute }
    public var bedtimeHour: Int { bedtimeTime.hour }
    public var bedtimeMinute: Int { bedtimeTime.minute }

    public init(
        taskDuration: TimeInterval = 25 * 60,
        breakDuration: TimeInterval = 5 * 60,
        longBreakDuration: TimeInterval = 15 * 60,
        longBreakCadence: Int = 3,
        extendIncrement: TimeInterval = 5 * 60,
        activityWindow: TimeInterval = 120,
        snoozeDuration: TimeInterval = 5 * 60,
        pollInterval: TimeInterval = 5,
        headsUpSeconds: TimeInterval = 2 * 60,
        meetingHeadsUpSeconds: TimeInterval = 5 * 60,
        stage2EscalationSeconds: TimeInterval = 90,
        stage3EscalationSeconds: TimeInterval = 240,
        nudgePulseInterval: TimeInterval = 30,
        overtimeIdleThreshold: TimeInterval = 60,
        nocodbTimeout: TimeInterval = 3,
        taskListRefresh: TimeInterval = 5 * 60,
        workDayStartHour: Int = 9,
        workDayEndHour: Int = 17,
        menuTaskLimit: Int = 7,
        awayThreshold: TimeInterval = 5 * 60,
        dayStartHour: Int = 6,
        windDownHour: Int = 22,
        windDownMinute: Int = 15,
        bedtimeHour: Int = 22,
        bedtimeMinute: Int = 30,
        bedtimeSnoozeSeconds: TimeInterval = 10 * 60,
        breakEndNtfyAfkThreshold: TimeInterval = 30,
        ntfyTimeout: TimeInterval = 5
    ) {
        self.taskDuration = taskDuration
        self.breakDuration = breakDuration
        self.longBreakDuration = longBreakDuration
        self.longBreakCadence = longBreakCadence
        self.extendIncrement = extendIncrement
        self.activityWindow = activityWindow
        self.snoozeDuration = snoozeDuration
        self.pollInterval = pollInterval
        self.headsUpSeconds = headsUpSeconds
        self.meetingHeadsUpSeconds = meetingHeadsUpSeconds
        self.stage2EscalationSeconds = stage2EscalationSeconds
        self.stage3EscalationSeconds = stage3EscalationSeconds
        self.nudgePulseInterval = nudgePulseInterval
        self.overtimeIdleThreshold = overtimeIdleThreshold
        self.nocodbTimeout = nocodbTimeout
        self.taskListRefresh = taskListRefresh
        self.workDayStartHour = workDayStartHour
        self.workDayEndHour = workDayEndHour
        self.menuTaskLimit = menuTaskLimit
        self.awayThreshold = awayThreshold
        self.dayStartHour = dayStartHour
        self.windDownTime = ClockTime(hour: windDownHour, minute: windDownMinute)
        self.bedtimeTime = ClockTime(hour: bedtimeHour, minute: bedtimeMinute)
        self.bedtimeSnoozeSeconds = bedtimeSnoozeSeconds
        self.breakEndNtfyAfkThreshold = breakEndNtfyAfkThreshold
        self.ntfyTimeout = ntfyTimeout
    }

    public static func load(from defaults: UserDefaults = .standard) -> Config {
        func seconds(_ key: String, default def: TimeInterval) -> TimeInterval {
            let value = defaults.double(forKey: key)
            return value > 0 ? value : def
        }
        // Hours and counts, unlike durations, have meaningful zero values.
        func integer(_ key: String, default def: Int) -> Int {
            defaults.object(forKey: key) == nil ? def : defaults.integer(forKey: key)
        }
        return Config(
            taskDuration: seconds("taskSeconds", default: 25 * 60),
            breakDuration: seconds("breakSeconds", default: 5 * 60),
            longBreakDuration: seconds("longBreakSeconds", default: 15 * 60),
            longBreakCadence: integer("longBreakCadence", default: 3),
            extendIncrement: seconds("extendSeconds", default: 5 * 60),
            activityWindow: seconds("activityWindowSeconds", default: 120),
            snoozeDuration: seconds("snoozeSeconds", default: 5 * 60),
            pollInterval: seconds("pollSeconds", default: 5),
            headsUpSeconds: seconds("headsUpSeconds", default: 2 * 60),
            meetingHeadsUpSeconds: seconds("meetingHeadsUpSeconds", default: 5 * 60),
            stage2EscalationSeconds: seconds("stage2EscalationSeconds", default: 90),
            stage3EscalationSeconds: seconds("stage3EscalationSeconds", default: 240),
            nudgePulseInterval: seconds("nudgePulseInterval", default: 30),
            overtimeIdleThreshold: seconds("overtimeIdleThreshold", default: 60),
            nocodbTimeout: seconds("nocodbTimeoutSeconds", default: 3),
            taskListRefresh: seconds("taskListRefreshSeconds", default: 5 * 60),
            workDayStartHour: integer("workDayStartHour", default: 9),
            workDayEndHour: integer("workDayEndHour", default: 17),
            menuTaskLimit: integer("menuTaskLimit", default: 7),
            awayThreshold: seconds("awaySeconds", default: 5 * 60),
            dayStartHour: integer("dayStartHour", default: 6),
            windDownHour: integer("windDownHour", default: 22),
            windDownMinute: integer("windDownMinute", default: 15),
            bedtimeHour: integer("bedtimeHour", default: 22),
            bedtimeMinute: integer("bedtimeMinute", default: 30),
            bedtimeSnoozeSeconds: seconds("bedtimeSnoozeSeconds", default: 10 * 60),
            breakEndNtfyAfkThreshold: seconds("breakEndNtfyAfkSeconds", default: 30),
            ntfyTimeout: seconds("ntfyTimeoutSeconds", default: 5)
        )
    }

    public var extendLabel: String { Config.durationLabel(extendIncrement) }
    public var extendShortLabel: String { Config.compactDurationLabel(extendIncrement) }
    public var longBreakShortLabel: String { Config.compactDurationLabel(longBreakDuration) }
    public var snoozeLabel: String { Config.durationLabel(snoozeDuration) }
    public var bedtimeSnoozeShortLabel: String { Config.compactDurationLabel(bedtimeSnoozeSeconds) }
    public var windDownTimeLabel: String { windDownTime.label }
    public var bedtimeTimeLabel: String { bedtimeTime.label }

    public static func durationLabel(_ interval: TimeInterval) -> String {
        if interval >= 60 && interval.truncatingRemainder(dividingBy: 60) == 0 {
            return "\(Int(interval) / 60) min"
        }
        return "\(Int(interval)) s"
    }

    public static func compactDurationLabel(_ interval: TimeInterval) -> String {
        if interval >= 60 && interval.truncatingRemainder(dividingBy: 60) == 0 {
            return "\(Int(interval) / 60)m"
        }
        return "\(Int(interval))s"
    }
}

public extension Calendar {
    /// Start of the logical day, where a new day begins at `dayStartHour` (default 6:00 AM)
    /// rather than midnight. Any timestamp between 00:00 and `dayStartHour` belongs to the
    /// previous calendar day.
    func logicalStartOfDay(for date: Date, dayStartHour: Int = 6) -> Date {
        let shifted = self.date(byAdding: .hour, value: -dayStartHour, to: date) ?? date
        return self.startOfDay(for: shifted)
    }

    func isDateInLogicalToday(_ date: Date, now: Date = Date(), dayStartHour: Int = 6) -> Bool {
        logicalStartOfDay(for: date, dayStartHour: dayStartHour) ==
            logicalStartOfDay(for: now, dayStartHour: dayStartHour)
    }

    /// Timestamp of the next logical day boundary (`dayStartHour:00`, default 06:00 AM) strictly after `date`.
    func nextLogicalDayStart(after date: Date, dayStartHour: Int = 6) -> Date {
        let currentLogicalMidnight = logicalStartOfDay(for: date, dayStartHour: dayStartHour)
        let nextLogicalMidnight = self.date(byAdding: .day, value: 1, to: currentLogicalMidnight) ?? currentLogicalMidnight
        return self.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: nextLogicalMidnight)
            ?? nextLogicalMidnight.addingTimeInterval(TimeInterval(dayStartHour * 3600))
    }
}
