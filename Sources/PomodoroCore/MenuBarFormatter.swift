import Foundation

/// Pure formatting helpers and snapshot builder for `MenuBarState`.
internal enum MenuBarFormatter {
    static func formatDuration(_ interval: TimeInterval) -> String {
        let total = Int(ceil(max(0, interval)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func formatOvertime(_ interval: TimeInterval) -> String {
        let total = Int(floor(max(0, interval)))
        return String(format: "+%02d:%02d", total / 60, total % 60)
    }

    static func formatPauseRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = max(1, Int(ceil(max(0, interval) / 60)))
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
        }
        return "\(totalMinutes)m"
    }

    static func pauseMenuBarTitle(for pause: PauseState, remaining: TimeInterval) -> String {
        if pause.preset == .restOfToday {
            return "🍅 ⏸ Today"
        }
        return "🍅 ⏸ \(formatPauseRemaining(remaining))"
    }

    static func pauseHeaderText(for pause: PauseState, remaining: TimeInterval) -> String {
        if pause.preset == .restOfToday {
            return "Paused for rest of today"
        }
        return "Paused — \(formatPauseRemaining(remaining)) left"
    }

    static func formatMeetingRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = max(1, Int(ceil(max(0, interval) / 60)))
        return "\(totalMinutes)m"
    }

    static func meetingMenuBarTitle(remaining: TimeInterval) -> String {
        "📅 In meeting (\(formatMeetingRemaining(remaining)) left)"
    }

    static func meetingHeaderText(for block: MeetingBlock, remaining: TimeInterval) -> String {
        let rem = formatMeetingRemaining(remaining)
        if block.title.isEmpty {
            return "In meeting (\(rem) left)"
        }
        return "In meeting: \(block.title) (\(rem) left)"
    }

    static func wrapUpDurationLabel(_ interval: TimeInterval) -> String {
        if interval >= 60 {
            return "\(Int(ceil(interval / 60)))m"
        }
        return "\(max(1, Int(ceil(interval))))s"
    }

    static func buildMenuBarState(
        config: Config,
        bedtimeSchedule: BedtimeSchedule,
        now: Date,
        pomodoroState: PomodoroState,
        remainingSeconds: TimeInterval?,
        overtimeSeconds: TimeInterval?,
        currentSessionPosition: DeskPosition?,
        postureSuggestion: PostureSuggestion,
        dailyPostureBalance: DailyPostureBalance,
        soundsEnabled: Bool,
        pauseState: PauseState?,
        isDeskChecksPausedToday: Bool,
        activeMeeting: MeetingBlock?,
        nextMeeting: MeetingBlock?,
        fitToMeetingOption: FitToMeetingOption?,
        isStandingConfirmedForActiveMeeting: Bool,
        calendarAuthorizationStatus: CalendarAuthorizationStatus,
        availableCalendars: [CalendarInfo],
        selectedCalendarIDs: Set<String>
    ) -> MenuBarState {
        let nextTarget = postureSuggestion.position
        let pauseRemaining = pauseState.map { max(0, $0.until.timeIntervalSince(now)) }
        let meetingRemaining = activeMeeting.map { $0.remaining(at: now) }

        var title: String
        var header: String
        let canStart: Bool
        let canStop: Bool
        let canExtend: Bool
        let canTakeBreak: Bool
        let breakActionTitle: String
        let canOverride: Bool

        switch pomodoroState {
        case .idle:
            if let pause = pauseState {
                title = pauseMenuBarTitle(for: pause, remaining: pauseRemaining ?? 0)
                header = pauseHeaderText(for: pause, remaining: pauseRemaining ?? 0)
            } else {
                title = "🍅"
                switch bedtimeSchedule.phase(at: now) {
                case .daytime:
                    header = "Idle — next target: \(nextTarget.label)"
                case .windDown:
                    header = "Wind down — bedtime at \(config.bedtimeTimeLabel)"
                case .bedtime(let secondsPast):
                    header = "Bedtime — \(bedtimeSchedule.pastBedtimeLabel(secondsPastBedtime: secondsPast))"
                }
            }
            canStart = true
            canStop = false
            canExtend = false
            canTakeBreak = true
            breakActionTitle = "Take Break Now"
            canOverride = false
        case .runningTask:
            let formatted = formatDuration(remainingSeconds ?? 0)
            let pos = currentSessionPosition.map { " (\($0.label))" } ?? ""
            title = "🍅 \(formatted)"
            header = "Focusing\(pos) — \(formatted) left"
            canStart = false
            canStop = true
            canExtend = true
            canTakeBreak = false
            breakActionTitle = "Start Break"
            canOverride = true
        case .taskCompletePrompt:
            let formatted = formatOvertime(overtimeSeconds ?? 0)
            title = "🍅 \(formatted)"
            header = "Pomodoro complete (\(formatted))"
            canStart = true
            canStop = false
            canExtend = true
            canTakeBreak = true
            breakActionTitle = "Start Break"
            canOverride = false
        case .onBreak:
            let formatted = formatDuration(remainingSeconds ?? 0)
            title = "☕️ \(formatted)"
            header = "On break — \(formatted) left (next: \(nextTarget.label))"
            canStart = false
            canStop = false
            canExtend = true
            canTakeBreak = true
            breakActionTitle = "End Break"
            canOverride = false
        case .breakCompletePrompt:
            let formatted = formatOvertime(overtimeSeconds ?? 0)
            title = "☕️ \(formatted)"
            header = "Break finished (\(formatted)) — next: \(nextTarget.label)"
            canStart = true
            canStop = false
            canExtend = true
            canTakeBreak = false
            breakActionTitle = "Start Break"
            canOverride = false
        }

        if let meeting = activeMeeting {
            let remaining = meetingRemaining ?? 0
            title = meetingMenuBarTitle(remaining: remaining)
            header = meetingHeaderText(for: meeting, remaining: remaining)
        }

        return MenuBarState(
            title: title,
            headerText: header,
            pomodoroState: pomodoroState,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: overtimeSeconds,
            currentSessionPosition: currentSessionPosition,
            nextExpectedPosition: nextTarget,
            postureSuggestion: postureSuggestion,
            dailyPostureBalance: dailyPostureBalance,
            postureBalanceText: dailyPostureBalance.summaryText,
            canStart: canStart,
            canStop: canStop,
            canExtend: canExtend,
            canTakeBreak: canTakeBreak,
            breakActionTitle: breakActionTitle,
            canOverrideSessionPosition: canOverride,
            soundsEnabled: soundsEnabled,
            isPaused: pauseState != nil,
            pauseState: pauseState,
            pauseRemainingSeconds: pauseRemaining,
            isDeskChecksPausedToday: isDeskChecksPausedToday,
            isInMeeting: activeMeeting != nil,
            activeMeetingBlock: activeMeeting,
            nextMeetingBlock: nextMeeting,
            meetingRemainingSeconds: meetingRemaining,
            canEndMeetingEarly: activeMeeting != nil,
            canPauseUntilNextMeetingEnds: (activeMeeting ?? nextMeeting) != nil,
            fitToMeetingOption: fitToMeetingOption,
            isStandingConfirmedForActiveMeeting: isStandingConfirmedForActiveMeeting,
            calendarAuthorizationStatus: calendarAuthorizationStatus,
            availableCalendars: availableCalendars,
            selectedCalendarIDs: selectedCalendarIDs
        )
    }
}
