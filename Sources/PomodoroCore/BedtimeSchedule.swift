import Foundation

/// Phase of the daily Bedtime Wind-Down Guard relative to the current logical day.
public enum BedtimePhase: Equatable {
    /// Normal daytime hours (`dayStartHour:00` until `windDownHour:windDownMinute`).
    case daytime
    /// Gentle wind-down window (`windDownHour:windDownMinute` until `bedtimeHour:bedtimeMinute`).
    case windDown(remainingUntilBedtime: TimeInterval)
    /// Late-night bedtime guard window (`bedtimeHour:bedtimeMinute` until next `dayStartHour:00`).
    case bedtime(secondsPastBedtime: TimeInterval)
}

/// Pure wall-clock schedule evaluation for the daily Bedtime Wind-Down Guard.
public struct BedtimeSchedule {
    public let config: Config
    public let calendar: Calendar

    public init(config: Config, calendar: Calendar = .current) {
        self.config = config
        self.calendar = calendar
    }

    /// Logical day start anchor (`00:00` of the shifted logical date) for `date`.
    public func logicalDay(for date: Date) -> Date {
        calendar.logicalStartOfDay(for: date, dayStartHour: config.dayStartHour)
    }

    /// Wall-clock timestamp for `(hour, minute)` belonging to the logical day containing `date`.
    /// Hours earlier than `dayStartHour` (e.g. `00:30`) wrap onto the following calendar date
    /// within the same logical day.
    public func dateInLogicalDay(of date: Date, hour: Int, minute: Int) -> Date {
        let baseMidnight = logicalDay(for: date)
        let calendarDay: Date
        if hour < config.dayStartHour {
            calendarDay = calendar.date(byAdding: .day, value: 1, to: baseMidnight) ?? baseMidnight
        } else {
            calendarDay = baseMidnight
        }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendarDay)
            ?? calendarDay.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
    }

    public func windDownDate(for date: Date) -> Date {
        dateInLogicalDay(of: date, hour: config.windDownHour, minute: config.windDownMinute)
    }

    public func bedtimeDate(for date: Date) -> Date {
        dateInLogicalDay(of: date, hour: config.bedtimeHour, minute: config.bedtimeMinute)
    }

    public func phase(at now: Date) -> BedtimePhase {
        let bedtime = bedtimeDate(for: now)
        if now >= bedtime {
            return .bedtime(secondsPastBedtime: max(0, now.timeIntervalSince(bedtime)))
        }
        let windDown = windDownDate(for: now)
        if now >= windDown {
            return .windDown(remainingUntilBedtime: max(0, bedtime.timeIntervalSince(now)))
        }
        return .daytime
    }

    /// Formats elapsed time past configured bedtime, e.g. `+15m past 22:45`.
    public func pastBedtimeLabel(secondsPastBedtime: TimeInterval) -> String {
        let minutes = Int(floor(max(0, secondsPastBedtime) / 60))
        return "+\(minutes)m past \(config.bedtimeTimeLabel)"
    }
}
