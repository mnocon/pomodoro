import Foundation

/// Normalized authorization state for macOS Calendar access.
public enum CalendarAuthorizationStatus: Equatable, Hashable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

/// Normalized metadata for an available macOS Calendar.
public struct CalendarInfo: Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let sourceTitle: String?
    /// Whether this calendar should be selected by default on first authorization
    /// when the user has not yet saved a custom calendar selection.
    public let isEnabledByDefault: Bool

    public init(
        id: String,
        title: String,
        sourceTitle: String? = nil,
        isEnabledByDefault: Bool = true
    ) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.isEnabledByDefault = isEnabledByDefault
    }
}

/// Normalized free/busy availability for a calendar event.
public enum EventAvailability: Equatable, Hashable {
    case busy
    case free
    case tentative
    case unavailable
    case notSupported
}

/// Normalized attendance status of the current user for a calendar event.
public enum EventAttendeeStatus: Equatable, Hashable {
    case none
    case unknown
    case pending
    case accepted
    case declined
    case tentative
}

/// Pure Foundation snapshot of a calendar event pushed into `PomodoroCore`
/// from the EventKit OS adapter (or tests).
public struct CalendarEventSnapshot: Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let calendarID: String
    public let isAllDay: Bool
    public let availability: EventAvailability
    public let selfAttendeeStatus: EventAttendeeStatus

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        calendarID: String,
        isAllDay: Bool = false,
        availability: EventAvailability = .busy,
        selfAttendeeStatus: EventAttendeeStatus = .none
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.calendarID = calendarID
        self.isAllDay = isAllDay
        self.availability = availability
        self.selfAttendeeStatus = selfAttendeeStatus
    }
}

/// One or more overlapping or adjacent timed busy meetings coalesced into a
/// single continuous meeting interval.
public struct MeetingBlock: Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let eventIDs: [String]

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        eventIDs: [String]
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.eventIDs = eventIDs
    }

    public func contains(_ date: Date) -> Bool {
        startDate <= date && date < endDate
    }

    public func remaining(at date: Date) -> TimeInterval {
        max(0, endDate.timeIntervalSince(date))
    }
}

/// Offered when idle with 12–29 minutes before the next calendar meeting so the
/// focus block finishes 5 minutes before the call begins.
public struct FitToMeetingOption: Equatable, Hashable {
    public let meetingBlockID: String
    public let meetingStartDate: Date
    public let focusDuration: TimeInterval
    public let breakDuration: TimeInterval

    public init(
        meetingBlockID: String,
        meetingStartDate: Date,
        focusDuration: TimeInterval,
        breakDuration: TimeInterval = 5 * 60
    ) {
        self.meetingBlockID = meetingBlockID
        self.meetingStartDate = meetingStartDate
        self.focusDuration = focusDuration
        self.breakDuration = breakDuration
    }

    public var focusMinutes: Int {
        max(1, Int(floor(focusDuration / 60)))
    }

    public var breakMinutes: Int {
        max(1, Int(floor(breakDuration / 60)))
    }

    public var title: String {
        "Fit to meeting (\(focusMinutes)m + \(breakMinutes)m break)"
    }
}

/// Pure filtering and back-to-back merging rules for calendar meetings.
public enum MeetingSchedule {
    public static func buildBlocks(
        from events: [CalendarEventSnapshot],
        selectedCalendarIDs: Set<String>,
        suppressedEventIDs: Set<String> = []
    ) -> [MeetingBlock] {
        let filtered = events
            .filter { event in
                guard selectedCalendarIDs.contains(event.calendarID) else { return false }
                guard !suppressedEventIDs.contains(event.id) else { return false }
                guard !event.isAllDay else { return false }
                guard event.availability == .busy else { return false }
                guard event.selfAttendeeStatus != .declined else { return false }
                guard event.endDate > event.startDate else { return false }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
                if lhs.endDate != rhs.endDate { return lhs.endDate < rhs.endDate }
                return lhs.id < rhs.id
            }

        var blocks: [MeetingBlock] = []
        for event in filtered {
            if let last = blocks.last, event.startDate <= last.endDate {
                let mergedEnd = max(last.endDate, event.endDate)
                var mergedIDs = last.eventIDs
                if !mergedIDs.contains(event.id) {
                    mergedIDs.append(event.id)
                }
                let mergedTitle = last.title.isEmpty ? event.title : last.title
                blocks[blocks.count - 1] = MeetingBlock(
                    id: mergedIDs.joined(separator: "+"),
                    title: mergedTitle,
                    startDate: last.startDate,
                    endDate: mergedEnd,
                    eventIDs: mergedIDs
                )
            } else {
                blocks.append(
                    MeetingBlock(
                        id: event.id,
                        title: event.title,
                        startDate: event.startDate,
                        endDate: event.endDate,
                        eventIDs: [event.id]
                    )
                )
            }
        }
        return blocks
    }
}
