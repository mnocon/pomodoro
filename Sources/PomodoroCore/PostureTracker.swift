import Foundation

/// Tracks soft Sit ↔ Stand posture rhythm, session silence, meeting standing credits,
/// and daily sit/stand balance across a logical day.
internal struct PostureTracker {
    private var silencedSessionID: UUID?
    private var meetingPostureEntries: [PostureEntry] = []
    private var checkedMeetingDeskBlockIDs: Set<String> = []
    private var creditedStandingMeetingBlockIDs: Set<String> = []

    mutating func resetSessionSilence() {
        silencedSessionID = nil
    }

    mutating func silenceForSession(_ sessionID: UUID) {
        silencedSessionID = sessionID
    }

    func isSilenced(for sessionID: UUID) -> Bool {
        silencedSessionID == sessionID
    }

    mutating func recordMeetingPosture(_ position: DeskPosition, at timestamp: Date) {
        meetingPostureEntries.append(PostureEntry(timestamp: timestamp, position: position))
    }

    /// Credits `.standing` posture for `blockID` idempotently. Returns `true` if newly credited.
    @discardableResult
    mutating func creditStandingForMeeting(blockID: String, at timestamp: Date) -> Bool {
        guard !creditedStandingMeetingBlockIDs.contains(blockID) else { return false }
        creditedStandingMeetingBlockIDs.insert(blockID)
        recordMeetingPosture(.standing, at: timestamp)
        return true
    }

    func isStandingConfirmed(for blockID: String) -> Bool {
        creditedStandingMeetingBlockIDs.contains(blockID)
    }

    /// Claims a one-time automatic background desk check for an active meeting block.
    mutating func claimAutomaticMeetingCheck(blockID: String) -> Bool {
        guard !checkedMeetingDeskBlockIDs.contains(blockID),
              !creditedStandingMeetingBlockIDs.contains(blockID) else {
            return false
        }
        checkedMeetingDeskBlockIDs.insert(blockID)
        return true
    }

    func suggestion(
        sessions: [Session],
        engineState: PomodoroState,
        currentSessionID: UUID?,
        now: Date,
        calendar: Calendar,
        dayStartHour: Int
    ) -> PostureSuggestion {
        let entries = todayPostureEntries(
            sessions: sessions,
            engineState: engineState,
            currentSessionID: currentSessionID,
            now: now,
            calendar: calendar,
            dayStartHour: dayStartHour
        )
        guard let last = entries.last else {
            return PostureSuggestion(position: .sitting, strength: .gentle, consecutiveSittingCount: 0)
        }
        if last.position == .standing {
            return PostureSuggestion(position: .sitting, strength: .gentle, consecutiveSittingCount: 0)
        }
        var consecutiveSitting = 0
        for entry in entries.reversed() {
            if entry.position == .sitting {
                consecutiveSitting += 1
            } else {
                break
            }
        }
        let strength: PostureNudgeStrength = consecutiveSitting >= 2 ? .firm : .gentle
        return PostureSuggestion(
            position: .standing,
            strength: strength,
            consecutiveSittingCount: consecutiveSitting
        )
    }

    func dailyBalance(
        sessions: [Session],
        engineState: PomodoroState,
        currentSessionID: UUID?,
        now: Date,
        calendar: Calendar,
        dayStartHour: Int
    ) -> DailyPostureBalance {
        let entries = todayPostureEntries(
            sessions: sessions,
            engineState: engineState,
            currentSessionID: currentSessionID,
            now: now,
            calendar: calendar,
            dayStartHour: dayStartHour
        )
        let sitting = entries.filter { $0.position == .sitting }.count
        let standing = entries.filter { $0.position == .standing }.count
        return DailyPostureBalance(sittingCount: sitting, standingCount: standing)
    }

    private func todayPostureEntries(
        sessions: [Session],
        engineState: PomodoroState,
        currentSessionID: UUID?,
        now: Date,
        calendar: Calendar,
        dayStartHour: Int
    ) -> [PostureEntry] {
        let runningID: UUID? = {
            if case .runningTask = engineState { return currentSessionID }
            return nil
        }()
        let awaitingSealID: UUID? = (engineState == .taskCompletePrompt) ? currentSessionID : nil

        var entries: [PostureEntry] = sessions.compactMap { session in
            guard session.id != runningID,
                  let position = session.deskPosition,
                  session.completed || session.id == awaitingSealID,
                  calendar.isDateInLogicalToday(session.start, now: now, dayStartHour: dayStartHour) else {
                return nil
            }
            return PostureEntry(timestamp: session.end ?? session.start, position: position)
        }

        let todayMeetings = meetingPostureEntries.filter {
            calendar.isDateInLogicalToday($0.timestamp, now: now, dayStartHour: dayStartHour)
        }
        entries.append(contentsOf: todayMeetings)
        entries.sort { $0.timestamp < $1.timestamp }
        return entries
    }
}
