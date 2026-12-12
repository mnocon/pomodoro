import Foundation

/// Tracks normalized macOS Calendar snapshots, early-ended meeting blocks,
/// and schedule-pacing queries (fit-to-meeting and pre-meeting breather windows).
internal struct MeetingTracker {
    var authorizationStatus: CalendarAuthorizationStatus = .notDetermined
    var availableCalendars: [CalendarInfo] = []
    var rawEvents: [CalendarEventSnapshot] = []
    var earlyEndedEventIDs: Set<String> = []
    var lastObservedActiveMeeting: MeetingBlock?
    var lastMeetingDisplayTitle: String?
    var dismissedMeetingHeadsUpBlockID: String?
    var meetingHeadsUpSoundPlayedBlockID: String?
    var dismissedPreMeetingBreatherBlockID: String?

    func selectedCalendarIDs(preferences: PreferencesStoring) -> Set<String> {
        if let saved = preferences.selectedCalendarIDs {
            return saved
        }
        return Set(availableCalendars.filter(\.isEnabledByDefault).map(\.id))
    }

    func meetingBlocks(preferences: PreferencesStoring) -> [MeetingBlock] {
        guard authorizationStatus == .authorized else { return [] }
        return MeetingSchedule.buildBlocks(
            from: rawEvents,
            selectedCalendarIDs: selectedCalendarIDs(preferences: preferences),
            suppressedEventIDs: earlyEndedEventIDs
        )
    }

    func activeMeetingBlock(at now: Date, preferences: PreferencesStoring) -> MeetingBlock? {
        meetingBlocks(preferences: preferences).first { $0.contains(now) }
    }

    func nextMeetingBlock(at now: Date, preferences: PreferencesStoring) -> MeetingBlock? {
        meetingBlocks(preferences: preferences).first { $0.startDate > now }
    }

    func fitToMeetingOption(
        at now: Date,
        engineState: PomodoroState,
        bedtimePhase: BedtimePhase,
        preferences: PreferencesStoring
    ) -> FitToMeetingOption? {
        guard engineState == .idle,
              activeMeetingBlock(at: now, preferences: preferences) == nil,
              bedtimePhase == .daytime,
              let nextMeeting = nextMeetingBlock(at: now, preferences: preferences) else {
            return nil
        }
        let secondsUntil = nextMeeting.startDate.timeIntervalSince(now)
        let wholeMinutesUntil = Int(floor(secondsUntil / 60))
        guard wholeMinutesUntil >= 12 && wholeMinutesUntil <= 29 else {
            return nil
        }
        let breakBuffer: TimeInterval = 5 * 60
        let focusDuration = secondsUntil - breakBuffer
        guard focusDuration > 0 else { return nil }
        return FitToMeetingOption(
            meetingBlockID: nextMeeting.id,
            meetingStartDate: nextMeeting.startDate,
            focusDuration: focusDuration,
            breakDuration: breakBuffer
        )
    }

    func preMeetingBreatherContext(
        at now: Date,
        bedtimePhase: BedtimePhase,
        preferences: PreferencesStoring
    ) -> (meeting: MeetingBlock, remaining: TimeInterval)? {
        guard activeMeetingBlock(at: now, preferences: preferences) == nil,
              bedtimePhase == .daytime,
              let nextMeeting = nextMeetingBlock(at: now, preferences: preferences) else {
            return nil
        }
        let remaining = nextMeeting.startDate.timeIntervalSince(now)
        guard remaining > 0 && remaining < 10 * 60 else { return nil }
        return (nextMeeting, remaining)
    }

    mutating func resetHeadsUpTracking() {
        dismissedMeetingHeadsUpBlockID = nil
        meetingHeadsUpSoundPlayedBlockID = nil
    }
}
