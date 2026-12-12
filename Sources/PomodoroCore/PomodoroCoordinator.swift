import Foundation

public struct MenuBarState: Equatable {
    public let title: String
    public let headerText: String
    public let pomodoroState: PomodoroState
    public let remainingSeconds: TimeInterval?
    public let overtimeSeconds: TimeInterval?
    public let currentSessionPosition: DeskPosition?
    public let nextExpectedPosition: DeskPosition
    public let postureSuggestion: PostureSuggestion
    public let dailyPostureBalance: DailyPostureBalance
    public let postureBalanceText: String
    public let canStart: Bool
    public let canStop: Bool
    public let canExtend: Bool
    public let canTakeBreak: Bool
    public let breakActionTitle: String
    public let canOverrideSessionPosition: Bool
    public let soundsEnabled: Bool
    public let isPaused: Bool
    public let pauseState: PauseState?
    public let pauseRemainingSeconds: TimeInterval?
    public let isDeskChecksPausedToday: Bool
    public let isInMeeting: Bool
    public let activeMeetingBlock: MeetingBlock?
    public let nextMeetingBlock: MeetingBlock?
    public let meetingRemainingSeconds: TimeInterval?
    public let canEndMeetingEarly: Bool
    public let canPauseUntilNextMeetingEnds: Bool
    public let fitToMeetingOption: FitToMeetingOption?
    public let isStandingConfirmedForActiveMeeting: Bool
    public let calendarAuthorizationStatus: CalendarAuthorizationStatus
    public let availableCalendars: [CalendarInfo]
    public let selectedCalendarIDs: Set<String>
}

public enum CoordinatorAction: Equatable {
    case startPomodoro(initialPosition: DeskPosition? = nil)
    case requestStartPomodoro
    case startBreak
    case startLongBreak
    case endBreak
    case stop
    case extend
    case skipBreak
    case primaryHotkey
    case secondaryHotkey
    case toggleSounds
    case pause(PausePreset)
    case resume
    case promptPrimary
    case promptSecondary
    case promptDismiss
    case recheckDeskPosition
    case stayInCurrentPosture
    case saveDeskSample(DeskPosition)
    case overrideCurrentSessionPosition(DeskPosition)
    case toggleDeskChecksPausedToday
    case startWrapUp
    case snoozeBedtime
    case toggleCalendarSelection(String)
    case endMeetingEarly
    case wrapAndTakeBreak
    case startFitToMeeting
    case confirmStandingForMeeting
    case appWillTerminate
}

public enum CoordinatorEffect: Equatable {
    case requestDeskCheck(DeskCheckPurpose)
    case playSound(SoundCue)
    case saveLastCapturedSample(DeskPosition)
    case reloadHistory
}

public final class PomodoroCoordinator {
    public let config: Config
    private let store: SessionStoring
    private let preferences: PreferencesStoring
    private let engine: PomodoroEngine
    private let bedtimeSchedule: BedtimeSchedule
    private let clock: Clock
    private let calendar: Calendar
    private let isDeskCalibrated: () -> Bool
    private let isModalDialogShowing: () -> Bool

    private var activeAccumulated: TimeInterval = 0
    private var snoozeUntil: Date = .distantPast
    private var activePause: PauseState?
    private var lastPauseDisplayTitle: String?
    private var longestAway: TimeInterval = 0
    private var lastIdleSeconds: TimeInterval = 0
    private var sleepStart: (date: Date, idle: TimeInterval)?
    private var dismissedHeadsUpEndDate: Date?
    private var headsUpSoundPlayedEndDate: Date?
    private var dismissedMeetingHeadsUpBlockID: String?
    private var meetingHeadsUpSoundPlayedBlockID: String?
    private var dismissedPreMeetingBreatherBlockID: String?
    private var startNagShownAt: Date?
    private var overtimeUnattended = false
    private var lastOvertimeActiveDate: Date?
    private var sleptAcrossCompletion = false
    private var longBreakResetSessionIDs: Set<UUID> = []
    private var postureNudgeSilencedForSessionID: UUID?
    private var meetingPostureEntries: [PostureEntry] = []
    private var windDownTriggeredForLogicalDay: Date?
    private var runningWrapUpSessionID: UUID?
    private var bedtimeShownAt: Date?
    private var bedtimeSnoozeUntil: Date = .distantPast
    private var rawCalendarEvents: [CalendarEventSnapshot] = []
    private var earlyEndedEventIDs: Set<String> = []
    private var lastObservedActiveMeeting: MeetingBlock?
    private var lastMeetingDisplayTitle: String?
    private var checkedMeetingDeskBlockIDs: Set<String> = []
    private var creditedStandingMeetingBlockIDs: Set<String> = []
    public private(set) var calendarAuthorizationStatus: CalendarAuthorizationStatus = .notDetermined
    public private(set) var availableCalendars: [CalendarInfo] = []

    public private(set) var hudState: HUDState?

    public var onStateChanged: (() -> Void)?
    public var onEffect: ((CoordinatorEffect) -> Void)?

    public init(
        config: Config,
        store: SessionStoring,
        preferences: PreferencesStoring = InMemoryPreferencesStore(),
        clock: @escaping Clock = Date.init,
        calendar: Calendar = .current,
        deskCheckGateEnabled: Bool = true,
        isDeskCalibrated: @escaping () -> Bool = { false },
        isModalDialogShowing: @escaping () -> Bool = { false }
    ) {
        self.config = config
        self.store = store
        self.preferences = preferences
        self.clock = clock
        self.calendar = calendar
        let _ = deskCheckGateEnabled
        self.isDeskCalibrated = isDeskCalibrated
        self.isModalDialogShowing = isModalDialogShowing
        self.bedtimeSchedule = BedtimeSchedule(config: config, calendar: calendar)
        self.engine = PomodoroEngine(config: config, store: store, clock: clock, calendar: calendar)

        wireEngine()
    }

    public var state: PomodoroState { engine.state }
    public var currentSession: Session? { engine.currentSession }
    public var sessions: [Session] { store.sessions }
    public var remaining: TimeInterval? { engine.remaining() }
    public var soundsEnabled: Bool { preferences.soundsEnabled }

    public var pauseState: PauseState? {
        guard let pause = activePause, clock() < pause.until else { return nil }
        return pause
    }

    public var isPaused: Bool { pauseState != nil }
    public var bedtimePhase: BedtimePhase { bedtimeSchedule.phase(at: clock()) }

    public var isDeskChecksPausedToday: Bool {
        guard let pausedUntil = preferences.deskChecksPausedUntil else { return false }
        return clock() < pausedUntil
    }

    public var selectedCalendarIDs: Set<String> {
        if let saved = preferences.selectedCalendarIDs {
            return saved
        }
        return Set(availableCalendars.filter(\.isEnabledByDefault).map(\.id))
    }

    public var meetingBlocks: [MeetingBlock] {
        guard calendarAuthorizationStatus == .authorized else { return [] }
        return MeetingSchedule.buildBlocks(
            from: rawCalendarEvents,
            selectedCalendarIDs: selectedCalendarIDs,
            suppressedEventIDs: earlyEndedEventIDs
        )
    }

    public var activeMeetingBlock: MeetingBlock? {
        let now = clock()
        return meetingBlocks.first { $0.contains(now) }
    }

    public var nextMeetingBlock: MeetingBlock? {
        let now = clock()
        return meetingBlocks.first { $0.startDate > now }
    }

    public var isInMeeting: Bool {
        activeMeetingBlock != nil
    }

    public var fitToMeetingOption: FitToMeetingOption? {
        let now = clock()
        guard engine.state == .idle,
              !isInMeeting,
              bedtimeSchedule.phase(at: now) == .daytime,
              let nextMeeting = nextMeetingBlock else {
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

    public func updateCalendarSnapshot(
        authorizationStatus: CalendarAuthorizationStatus = .authorized,
        calendars: [CalendarInfo],
        events: [CalendarEventSnapshot]
    ) {
        self.calendarAuthorizationStatus = authorizationStatus
        self.availableCalendars = calendars
        if authorizationStatus == .authorized {
            if preferences.selectedCalendarIDs == nil, !calendars.isEmpty {
                preferences.selectedCalendarIDs = Set(calendars.filter(\.isEnabledByDefault).map(\.id))
            }
            self.rawCalendarEvents = events
        } else {
            self.rawCalendarEvents = []
        }
        refreshMeetingState(allowBreatherOnEnd: false, forceNotify: true)
    }

    public func updateCalendarEvents(_ events: [CalendarEventSnapshot]) {
        if calendarAuthorizationStatus == .notDetermined {
            calendarAuthorizationStatus = .authorized
        }
        rawCalendarEvents = events
        refreshMeetingState(allowBreatherOnEnd: false, forceNotify: true)
    }

    /// Number of completed pomodoros in the current logical day since the last long break.
    public var consecutiveCompletedPomodoros: Int {
        let now = clock()
        let currentCompletedID: UUID? = (engine.state == .taskCompletePrompt) ? engine.currentSession?.id : nil
        return store.sessions.filter { session in
            guard !longBreakResetSessionIDs.contains(session.id) else { return false }
            guard calendar.isDateInLogicalToday(session.start, now: now, dayStartHour: config.dayStartHour) else {
                return false
            }
            return session.completed || session.id == currentCompletedID
        }.count
    }

    public var shouldOfferLongBreak: Bool {
        config.longBreakCadence > 0 && consecutiveCompletedPomodoros >= config.longBreakCadence
    }

    public func expectedDeskPosition() -> DeskPosition {
        postureSuggestion().position
    }

    /// Soft streak posture suggestion for the logical day (since `config.dayStartHour`).
    /// Includes completed sessions and any credited meeting postures (#8).
    public func postureSuggestion() -> PostureSuggestion {
        let entries = todayPostureEntries(now: clock())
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

    /// Credits posture (e.g. `.standing` during a calendar meeting in #8) toward the
    /// logical day's Sit ↔ Stand rhythm and daily balance.
    public func recordMeetingPosture(_ position: DeskPosition, at timestamp: Date? = nil) {
        let when = timestamp ?? clock()
        meetingPostureEntries.append(PostureEntry(timestamp: when, position: position))
        onStateChanged?()
    }

    /// Sitting vs standing balance for the current logical day (since `config.dayStartHour`),
    /// including completed pomodoros and credited standing meetings (#8).
    public func dailyPostureBalance() -> DailyPostureBalance {
        let entries = todayPostureEntries(now: clock())
        let sitting = entries.filter { $0.position == .sitting }.count
        let standing = entries.filter { $0.position == .standing }.count
        return DailyPostureBalance(sittingCount: sitting, standingCount: standing)
    }

    private func todayPostureEntries(now: Date) -> [PostureEntry] {
        let runningID: UUID? = {
            if case .runningTask = engine.state { return engine.currentSession?.id }
            return nil
        }()
        let awaitingSealID: UUID? = (engine.state == .taskCompletePrompt) ? engine.currentSession?.id : nil

        var entries: [PostureEntry] = store.sessions.compactMap { session in
            guard session.id != runningID,
                  let position = session.deskPosition,
                  session.completed || session.id == awaitingSealID,
                  calendar.isDateInLogicalToday(session.start, now: now, dayStartHour: config.dayStartHour) else {
                return nil
            }
            return PostureEntry(timestamp: session.end ?? session.start, position: position)
        }

        let todayMeetings = meetingPostureEntries.filter {
            calendar.isDateInLogicalToday($0.timestamp, now: now, dayStartHour: config.dayStartHour)
        }
        entries.append(contentsOf: todayMeetings)
        entries.sort { $0.timestamp < $1.timestamp }
        return entries
    }

    public var menuBarState: MenuBarState {
        let currentState = engine.state
        let remainingSecs = engine.remaining()
        let overtimeSecs = engine.overtime()
        let suggestion = postureSuggestion()
        let nextTarget = suggestion.position
        let balance = dailyPostureBalance()
        let currentPos = engine.currentSession?.deskPosition
        let now = clock()
        let currentPause = pauseState
        let pauseRemaining = currentPause.map { max(0, $0.until.timeIntervalSince(now)) }
        let activeMeeting = activeMeetingBlock
        let nextMeeting = nextMeetingBlock
        let meetingRemaining = activeMeeting.map { $0.remaining(at: now) }

        var title: String
        var header: String
        let canStart: Bool
        let canStop: Bool
        let canExtend: Bool
        let canTakeBreak: Bool
        let breakActionTitle: String
        let canOverride: Bool

        switch currentState {
        case .idle:
            if let pause = currentPause {
                title = Self.pauseMenuBarTitle(for: pause, remaining: pauseRemaining ?? 0)
                header = Self.pauseHeaderText(for: pause, remaining: pauseRemaining ?? 0)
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
            let formatted = Self.formatDuration(remainingSecs ?? 0)
            let pos = currentPos.map { " (\($0.label))" } ?? ""
            title = "🍅 \(formatted)"
            header = "Focusing\(pos) — \(formatted) left"
            canStart = false
            canStop = true
            canExtend = true
            canTakeBreak = false
            breakActionTitle = "Start Break"
            canOverride = true
        case .taskCompletePrompt:
            let formatted = Self.formatOvertime(overtimeSecs ?? 0)
            title = "🍅 \(formatted)"
            header = "Pomodoro complete (\(formatted))"
            canStart = true
            canStop = false
            canExtend = true
            canTakeBreak = true
            breakActionTitle = "Start Break"
            canOverride = false
        case .onBreak:
            let formatted = Self.formatDuration(remainingSecs ?? 0)
            title = "☕️ \(formatted)"
            header = "On break — \(formatted) left (next: \(nextTarget.label))"
            canStart = false
            canStop = false
            canExtend = true
            canTakeBreak = true
            breakActionTitle = "End Break"
            canOverride = false
        case .breakCompletePrompt:
            let formatted = Self.formatOvertime(overtimeSecs ?? 0)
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
            title = Self.meetingMenuBarTitle(remaining: remaining)
            header = Self.meetingHeaderText(for: meeting, remaining: remaining)
        }

        return MenuBarState(
            title: title,
            headerText: header,
            pomodoroState: currentState,
            remainingSeconds: remainingSecs,
            overtimeSeconds: overtimeSecs,
            currentSessionPosition: currentPos,
            nextExpectedPosition: nextTarget,
            postureSuggestion: suggestion,
            dailyPostureBalance: balance,
            postureBalanceText: balance.summaryText,
            canStart: canStart,
            canStop: canStop,
            canExtend: canExtend,
            canTakeBreak: canTakeBreak,
            breakActionTitle: breakActionTitle,
            canOverrideSessionPosition: canOverride,
            soundsEnabled: preferences.soundsEnabled,
            isPaused: currentPause != nil,
            pauseState: currentPause,
            pauseRemainingSeconds: pauseRemaining,
            isDeskChecksPausedToday: isDeskChecksPausedToday,
            isInMeeting: activeMeeting != nil,
            activeMeetingBlock: activeMeeting,
            nextMeetingBlock: nextMeeting,
            meetingRemainingSeconds: meetingRemaining,
            canEndMeetingEarly: activeMeeting != nil,
            canPauseUntilNextMeetingEnds: (activeMeeting ?? nextMeeting) != nil,
            fitToMeetingOption: fitToMeetingOption,
            isStandingConfirmedForActiveMeeting: activeMeeting.map { creditedStandingMeetingBlockIDs.contains($0.id) } ?? false,
            calendarAuthorizationStatus: calendarAuthorizationStatus,
            availableCalendars: availableCalendars,
            selectedCalendarIDs: selectedCalendarIDs
        )
    }

    public static func formatPauseRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = max(1, Int(ceil(max(0, interval) / 60)))
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
        }
        return "\(totalMinutes)m"
    }

    private static func pauseMenuBarTitle(for pause: PauseState, remaining: TimeInterval) -> String {
        if pause.preset == .restOfToday {
            return "🍅 ⏸ Today"
        }
        return "🍅 ⏸ \(formatPauseRemaining(remaining))"
    }

    private static func pauseHeaderText(for pause: PauseState, remaining: TimeInterval) -> String {
        if pause.preset == .restOfToday {
            return "Paused for rest of today"
        }
        return "Paused — \(formatPauseRemaining(remaining)) left"
    }

    public static func formatMeetingRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = max(1, Int(ceil(max(0, interval) / 60)))
        return "\(totalMinutes)m"
    }

    private static func meetingMenuBarTitle(remaining: TimeInterval) -> String {
        "📅 In meeting (\(formatMeetingRemaining(remaining)) left)"
    }

    private static func meetingHeaderText(for block: MeetingBlock, remaining: TimeInterval) -> String {
        let rem = formatMeetingRemaining(remaining)
        if block.title.isEmpty {
            return "In meeting (\(rem) left)"
        }
        return "In meeting: \(block.title) (\(rem) left)"
    }

    public static func formatDuration(_ interval: TimeInterval) -> String {
        let total = Int(ceil(max(0, interval)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    public static func formatOvertime(_ interval: TimeInterval) -> String {
        let total = Int(floor(max(0, interval)))
        return String(format: "+%02d:%02d", total / 60, total % 60)
    }

    public func tick() {
        refreshPauseOnTick()
        refreshMeetingState(allowBreatherOnEnd: true, forceNotify: false)
        engine.tick()
        updateBedtimeGuardOnTick()
        updateHUDOnTick()
    }

    private func refreshMeetingState(allowBreatherOnEnd: Bool, forceNotify: Bool) {
        let now = clock()
        let currentActive = activeMeetingBlock
        let previousActive = lastObservedActiveMeeting
        var changed = forceNotify

        var meetingBlockToCheck: String?

        if let active = currentActive {
            let newTitle = Self.meetingMenuBarTitle(remaining: active.remaining(at: now))
            if previousActive == nil {
                lastObservedActiveMeeting = active
                activeAccumulated = 0
                startNagShownAt = nil
                if hudState != nil {
                    hudState = nil
                }
                if case .runningTask = engine.state {
                    engine.completeCurrentTask()
                } else if case .onBreak(let breakEnd) = engine.state, breakEnd <= now {
                    engine.stop()
                }
                if isDeskCalibrated(),
                   !isDeskChecksPausedToday,
                   !checkedMeetingDeskBlockIDs.contains(active.id),
                   !creditedStandingMeetingBlockIDs.contains(active.id) {
                    checkedMeetingDeskBlockIDs.insert(active.id)
                    meetingBlockToCheck = active.id
                }
                changed = true
            }
            if newTitle != lastMeetingDisplayTitle || previousActive?.id != active.id {
                lastMeetingDisplayTitle = newTitle
                changed = true
            }
            lastObservedActiveMeeting = active
        } else {
            if let ended = previousActive {
                lastObservedActiveMeeting = nil
                lastMeetingDisplayTitle = nil
                activeAccumulated = 0
                changed = true
                if allowBreatherOnEnd, engine.state == .idle, !isPaused {
                    hudState = makePostMeetingBreatherHUD(
                        endedMeeting: ended,
                        nextExpectedPosition: postureSuggestion().position
                    )
                }
            } else {
                lastMeetingDisplayTitle = nil
            }
        }

        if changed {
            onStateChanged?()
        }
        if let blockID = meetingBlockToCheck {
            onEffect?(.requestDeskCheck(.meeting(blockID)))
        }
    }

    private func refreshPauseOnTick() {
        guard let pause = activePause else {
            lastPauseDisplayTitle = nil
            return
        }
        let now = clock()
        if now >= pause.until {
            activePause = nil
            lastPauseDisplayTitle = nil
            activeAccumulated = 0
            onStateChanged?()
            return
        }
        let currentTitle = Self.pauseMenuBarTitle(for: pause, remaining: pause.until.timeIntervalSince(now))
        if currentTitle != lastPauseDisplayTitle {
            lastPauseDisplayTitle = currentTitle
            onStateChanged?()
        }
    }

    public func handleActivitySample(idleSeconds: TimeInterval) {
        lastIdleSeconds = idleSeconds
        if case .runningTask = engine.state {
            longestAway = max(longestAway, idleSeconds)
        } else if engine.state == .taskCompletePrompt {
            if idleSeconds >= config.overtimeIdleThreshold {
                overtimeUnattended = true
            } else if !overtimeUnattended {
                lastOvertimeActiveDate = clock().addingTimeInterval(-idleSeconds)
            }
        }

        if let pause = activePause, clock() >= pause.until {
            activePause = nil
            lastPauseDisplayTitle = nil
            onStateChanged?()
        }

        let now = clock()
        let phase = bedtimeSchedule.phase(at: now)
        if case .bedtime(let secondsPastBedtime) = phase {
            activeAccumulated = 0
            if engine.state == .idle,
               hudState?.kind != .bedtime,
               now >= bedtimeSnoozeUntil,
               sleepStart == nil,
               idleSeconds < config.pollInterval,
               !isModalDialogShowing() {
                armBedtimeHUD(now: now, secondsPastBedtime: secondsPastBedtime)
            }
            return
        }

        let shouldNag = engine.state == .idle
            && hudState == nil
            && !isPaused
            && !isInMeeting
            && !isModalDialogShowing()
            && phase == .daytime
        guard shouldNag, now >= snoozeUntil else {
            activeAccumulated = 0
            return
        }

        if idleSeconds < config.pollInterval {
            activeAccumulated += config.pollInterval
        } else {
            activeAccumulated = 0
        }

        if activeAccumulated >= config.activityWindow {
            activeAccumulated = 0
            if let preMeeting = preMeetingBreatherContext(at: now) {
                if dismissedPreMeetingBreatherBlockID != preMeeting.meeting.id {
                    hudState = makePreMeetingBreatherHUD(
                        meeting: preMeeting.meeting,
                        remainingSeconds: preMeeting.remaining
                    )
                    onStateChanged?()
                }
            } else {
                startNagShownAt = now
                hudState = makeStartNagHUD(
                    elapsedSeconds: 0,
                    nextExpectedPosition: postureSuggestion().position
                )
                onStateChanged?()
            }
        }
    }

    public func handleSleep(idleSeconds: TimeInterval) {
        lastIdleSeconds = idleSeconds
        sleepStart = (clock(), idleSeconds)
        if engine.state == .taskCompletePrompt {
            overtimeUnattended = true
        }
        if hudState?.kind == .bedtime {
            bedtimeShownAt = nil
            hudState = nil
            onStateChanged?()
        }
    }

    public func handleWake() {
        if let sleep = sleepStart {
            sleepStart = nil
            let now = clock()
            if case .runningTask(let end) = engine.state {
                let away = sleep.idle + now.timeIntervalSince(sleep.date)
                longestAway = max(longestAway, away)
                if now >= end {
                    sleptAcrossCompletion = true
                }
            } else if engine.state == .taskCompletePrompt {
                overtimeUnattended = true
            }
        }
        tick()
    }

    @discardableResult
    public func handleURL(_ url: URL) -> Bool {
        guard let command = URLCommand(url: url) else {
            return false
        }
        switch command {
        case .endMeeting:
            handleAction(.endMeetingEarly)
        case .start:
            handleAction(.requestStartPomodoro)
        case .startBreak(let long):
            handleAction(long ? .startLongBreak : .startBreak)
        case .pause(let minutes):
            handleAction(.pause(.minutes(minutes)))
        case .resume:
            handleAction(.resume)
        }
        return true
    }

    public func handleAction(_ action: CoordinatorAction) {
        switch action {
        case .startPomodoro(let initialPosition):
            engine.startTask(initialPosition: initialPosition)
        case .requestStartPomodoro:
            requestStartPomodoro()
        case .startBreak:
            startBreakRespectingPreMeeting()
        case .startLongBreak:
            startLongBreak()
        case .endBreak:
            if case .onBreak = engine.state {
                engine.stop()
            }
        case .stop:
            engine.stop()
        case .extend:
            engine.extend()
        case .skipBreak:
            requestStartPomodoro()
        case .primaryHotkey:
            handlePrimaryHotkey()
        case .secondaryHotkey:
            handleSecondaryHotkey()
        case .toggleSounds:
            preferences.soundsEnabled.toggle()
            onStateChanged?()
        case .pause(let preset):
            applyPause(preset)
        case .resume:
            resumeFromPause()
        case .promptPrimary:
            handlePromptPrimary()
        case .promptSecondary:
            handlePromptSecondary()
        case .promptDismiss:
            handlePromptDismiss()
        case .recheckDeskPosition:
            recheckDeskPosition()
        case .stayInCurrentPosture:
            stayInCurrentPosture()
        case .saveDeskSample(let position):
            saveDeskSample(position)
        case .overrideCurrentSessionPosition(let position):
            guard let session = engine.currentSession else { return }
            engine.setDeskPosition(position, for: session.id)
            if case .deskPositionCheck = hudState?.kind {
                hudState = nil
            }
            onEffect?(.reloadHistory)
            onStateChanged?()
        case .toggleDeskChecksPausedToday:
            toggleDeskChecksPausedToday()
        case .startWrapUp:
            startWrapUp()
        case .snoozeBedtime:
            snoozeBedtime()
        case .toggleCalendarSelection(let calendarID):
            toggleCalendarSelection(calendarID)
        case .endMeetingEarly:
            endMeetingEarly()
        case .wrapAndTakeBreak:
            wrapAndTakeBreak()
        case .startFitToMeeting:
            startFitToMeeting()
        case .confirmStandingForMeeting:
            confirmStandingForMeeting()
        case .appWillTerminate:
            engine.appWillTerminate()
        }
    }

    public func handleDeskDetectionResult(_ result: DeskDetectionOutcome) {
        switch result.purpose {
        case .sessionStart(let sessionID), .recheck(let sessionID), .midpoint(let sessionID):
            guard case .runningTask = engine.state, engine.currentSession?.id == sessionID else {
                return
            }
            if case .recheck = result.purpose {
                setPromptBusy(nil)
            } else if isDeskChecksPausedToday {
                return
            }
            guard result.isCalibrated, let detected = result.position else {
                if case .recheck = result.purpose, case .deskPositionCheck = hudState?.kind {
                    hudState = nil
                    onStateChanged?()
                }
                return
            }
            engine.setDeskPosition(detected, for: sessionID)
            onEffect?(.reloadHistory)

            let suggestion = postureSuggestion()
            let isSilenced = (postureNudgeSilencedForSessionID == sessionID)
            if detected == suggestion.position {
                if case .deskPositionCheck = hudState?.kind {
                    hudState = nil
                }
            } else if !isSilenced, !isInMeeting, hudState?.kind != .taskHeadsUp, hudState?.kind != .meetingHeadsUp {
                hudState = makeDeskPositionCheckHUD(
                    suggestion: suggestion,
                    detected: detected,
                    canSaveSample: result.hasCapturedFrame
                )
            }
            onStateChanged?()

        case .sessionComplete(let sessionID):
            guard result.isCalibrated, let detected = result.position else { return }
            engine.setDeskPosition(detected, for: sessionID)
            if engine.state == .taskCompletePrompt,
               engine.currentSession?.id == sessionID,
               let current = hudState,
               current.kind == .taskDone {
                hudState = makeTaskDoneHUD(
                    overtimeSeconds: engine.overtime() ?? current.overtimeSeconds ?? 0,
                    awayDuration: current.awayDuration,
                    completedPosition: detected,
                    nextExpectedPosition: postureSuggestion().position,
                    busyMessage: current.busyMessage
                )
            }
            onEffect?(.reloadHistory)
            onStateChanged?()

        case .meeting(let blockID):
            guard !isDeskChecksPausedToday else { return }
            guard result.isCalibrated, result.position == .standing else { return }
            creditStandingForMeeting(blockID: blockID, at: clock())
        }
    }

    private func requestStartPomodoro() {
        switch engine.state {
        case .idle, .breakCompletePrompt, .taskCompletePrompt:
            engine.startTask(initialPosition: nil)
        case .runningTask, .onBreak:
            return
        }
    }

    private func recheckDeskPosition() {
        guard case .runningTask = engine.state, let session = engine.currentSession else { return }
        if hudState != nil {
            setPromptBusy("📷 Checking desk position…")
        }
        onEffect?(.requestDeskCheck(.recheck(session.id)))
    }

    private func stayInCurrentPosture() {
        guard case .runningTask = engine.state, let session = engine.currentSession else { return }
        if case .deskPositionCheck(let expected, let detected) = hudState?.kind {
            let actual = detected ?? expected.opposite
            engine.setDeskPosition(actual, for: session.id)
        }
        postureNudgeSilencedForSessionID = session.id
        hudState = nil
        onEffect?(.reloadHistory)
        onStateChanged?()
    }

    private func saveDeskSample(_ position: DeskPosition) {
        onEffect?(.saveLastCapturedSample(position))
        if let session = engine.currentSession {
            engine.setDeskPosition(position, for: session.id)
        }
        if case .deskPositionCheck = hudState?.kind {
            hudState = nil
        }
        onEffect?(.reloadHistory)
        onStateChanged?()
    }

    private func toggleDeskChecksPausedToday() {
        if isDeskChecksPausedToday {
            preferences.deskChecksPausedUntil = nil
        } else {
            preferences.deskChecksPausedUntil = calendar.nextLogicalDayStart(
                after: clock(),
                dayStartHour: config.dayStartHour
            )
            if case .deskPositionCheck = hudState?.kind {
                hudState = nil
            }
        }
        onStateChanged?()
    }

    private func toggleCalendarSelection(_ calendarID: String) {
        var selection = selectedCalendarIDs
        if selection.contains(calendarID) {
            selection.remove(calendarID)
        } else {
            selection.insert(calendarID)
        }
        preferences.selectedCalendarIDs = selection
        refreshMeetingState(allowBreatherOnEnd: false, forceNotify: true)
    }

    private func endMeetingEarly() {
        guard let current = activeMeetingBlock else { return }
        earlyEndedEventIDs.formUnion(current.eventIDs)
        if activePause?.preset == .untilNextMeetingEnds {
            activePause = nil
            lastPauseDisplayTitle = nil
        }
        lastObservedActiveMeeting = nil
        lastMeetingDisplayTitle = nil
        activeAccumulated = 0
        if engine.state == .idle && !isPaused {
            hudState = makePostMeetingBreatherHUD(
                endedMeeting: current,
                nextExpectedPosition: postureSuggestion().position
            )
        }
        onStateChanged?()
    }

    private func shouldRunAutomaticDeskChecks() -> Bool {
        isDeskCalibrated() && !isDeskChecksPausedToday && !isInMeeting
    }

    private func setPromptBusy(_ message: String?) {
        guard let current = hudState else { return }
        hudState = HUDState(
            kind: current.kind,
            stage: current.stage,
            tone: current.tone,
            title: current.title,
            subtitle: current.subtitle,
            remainingSeconds: current.remainingSeconds,
            overtimeSeconds: current.overtimeSeconds,
            nudgePulseCount: current.nudgePulseCount,
            showsEdgeGlow: current.showsEdgeGlow,
            actions: current.actions,
            dismissAction: current.dismissAction,
            awayDuration: current.awayDuration,
            completedPosition: current.completedPosition,
            nextExpectedPosition: current.nextExpectedPosition,
            postureNudgeStrength: current.postureNudgeStrength,
            canSaveSample: current.canSaveSample,
            busyMessage: message
        )
        onStateChanged?()
    }

    private func handlePrimaryHotkey() {
        if hudState?.kind == .bedtime {
            return
        }
        if hudState?.kind == .windDown, engine.state == .idle {
            startWrapUp()
            return
        }
        if case .deskPositionCheck = hudState?.kind {
            recheckDeskPosition()
            return
        }
        if hudState?.kind == .postMeetingBreather || hudState?.kind == .preMeetingBreather {
            startBreakRespectingPreMeeting()
            return
        }
        if hudState?.kind == .meetingHeadsUp {
            wrapAndTakeBreak()
            return
        }
        if hudState?.isSuggestingSkipBreak == true {
            requestStartPomodoro()
            return
        }
        switch engine.state {
        case .idle, .breakCompletePrompt:
            requestStartPomodoro()
        case .taskCompletePrompt:
            engine.startBreak()
        case .runningTask, .onBreak:
            break
        }
    }

    private func handleSecondaryHotkey() {
        switch engine.state {
        case .runningTask, .onBreak, .taskCompletePrompt, .breakCompletePrompt:
            engine.extend()
        case .idle:
            guard let kind = hudState?.kind else { return }
            switch kind {
            case .startNag:
                snoozeNag()
                startNagShownAt = nil
                hudState = nil
                onStateChanged?()
            case .bedtime:
                snoozeBedtime()
            case .postMeetingBreather:
                snoozeNag()
                hudState = nil
                onStateChanged?()
            case .preMeetingBreather:
                dismissedPreMeetingBreatherBlockID = nextMeetingBlock?.id
                activeAccumulated = 0
                hudState = nil
                onStateChanged?()
            default:
                break
            }
        }
    }

    private func handlePromptPrimary() {
        guard let kind = hudState?.kind else { return }
        switch kind {
        case .taskDone, .postMeetingBreather, .preMeetingBreather:
            startBreakRespectingPreMeeting()
        case .breakDone, .startNag:
            requestStartPomodoro()
        case .deskPositionCheck:
            recheckDeskPosition()
        case .taskHeadsUp, .breakHeadsUp:
            engine.extend()
        case .meetingHeadsUp:
            wrapAndTakeBreak()
        case .windDown:
            startWrapUp()
        case .bedtime:
            snoozeBedtime()
        }
    }

    private func handlePromptSecondary() {
        guard let kind = hudState?.kind else { return }
        switch kind {
        case .taskDone, .breakDone, .taskHeadsUp, .breakHeadsUp:
            engine.extend()
        case .startNag:
            snoozeNag()
            startNagShownAt = nil
            hudState = nil
            onStateChanged?()
        case .deskPositionCheck:
            stayInCurrentPosture()
        case .windDown, .meetingHeadsUp:
            break
        case .preMeetingBreather:
            confirmStandingForMeeting()
        case .bedtime:
            snoozeBedtime()
        case .postMeetingBreather:
            requestStartPomodoro()
        }
    }

    private func handlePromptDismiss() {
        guard let kind = hudState?.kind else {
            engine.dismissPrompt()
            return
        }
        switch kind {
        case .taskDone, .breakDone:
            engine.dismissPrompt()
        case .startNag:
            snoozeNag()
            startNagShownAt = nil
            hudState = nil
            onStateChanged?()
        case .taskHeadsUp, .breakHeadsUp:
            if case .runningTask(let end) = engine.state {
                dismissedHeadsUpEndDate = end
            } else if case .onBreak(let end) = engine.state {
                dismissedHeadsUpEndDate = end
            }
            hudState = nil
            onStateChanged?()
        case .meetingHeadsUp:
            dismissedMeetingHeadsUpBlockID = nextMeetingBlock?.id
            hudState = nil
            onStateChanged?()
        case .deskPositionCheck:
            hudState = nil
            onStateChanged?()
        case .windDown:
            hudState = nil
            onStateChanged?()
        case .bedtime:
            // Past bedtime cannot be dismissed or bypassed — only +10m snooze is permitted.
            break
        case .postMeetingBreather:
            activeAccumulated = 0
            hudState = nil
            onStateChanged?()
        case .preMeetingBreather:
            dismissedPreMeetingBreatherBlockID = nextMeetingBlock?.id
            activeAccumulated = 0
            hudState = nil
            onStateChanged?()
        }
    }

    private func snoozeNag() {
        snoozeUntil = clock().addingTimeInterval(config.snoozeDuration)
        activeAccumulated = 0
    }

    private func applyPause(_ preset: PausePreset) {
        let now = clock()
        let until: Date
        switch preset {
        case .minutes(let minutes):
            until = now.addingTimeInterval(TimeInterval(max(1, minutes)) * 60)
        case .restOfToday:
            until = calendar.nextLogicalDayStart(after: now, dayStartHour: config.dayStartHour)
        case .until(let target):
            guard target > now else { return }
            until = target
        case .untilNextMeetingEnds:
            guard let target = (activeMeetingBlock ?? nextMeetingBlock)?.endDate, target > now else {
                return
            }
            until = target
        }

        let newPause = PauseState(preset: preset, until: until, isDaytimePause: true)
        activePause = newPause
        lastPauseDisplayTitle = Self.pauseMenuBarTitle(for: newPause, remaining: until.timeIntervalSince(now))
        activeAccumulated = 0

        if engine.state == .taskCompletePrompt || engine.state == .breakCompletePrompt {
            engine.dismissPrompt()
        }
        if hudState?.kind == .startNag
            || hudState?.kind == .postMeetingBreather
            || hudState?.kind == .preMeetingBreather {
            startNagShownAt = nil
            hudState = nil
        }
        onStateChanged?()
    }

    private func resumeFromPause() {
        guard activePause != nil else { return }
        activePause = nil
        lastPauseDisplayTitle = nil
        activeAccumulated = 0
        onStateChanged?()
    }

    private func startLongBreak() {
        switch engine.state {
        case .taskCompletePrompt, .idle:
            engine.startBreak(duration: config.longBreakDuration)
            longBreakResetSessionIDs.formUnion(store.sessions.map(\.id))
            onStateChanged?()
        default:
            break
        }
    }

    private func longestAwaySoFar() -> TimeInterval {
        var current = lastIdleSeconds
        if let sleep = sleepStart {
            current = max(current, sleep.idle + clock().timeIntervalSince(sleep.date))
        }
        return max(longestAway, current)
    }

    private func wireEngine() {
        engine.onStateChanged = { [weak self] newState in
            self?.handleEngineStateChange(newState)
        }
        engine.onTick = { [weak self] in
            self?.onStateChanged?()
        }
        engine.onSessionStarted = { [weak self] session in
            guard let self else { return }
            self.longestAway = 0
            self.lastIdleSeconds = 0
            self.postureNudgeSilencedForSessionID = nil
            self.onEffect?(.reloadHistory)
            self.onStateChanged?()
            if session.deskPosition == nil, self.shouldRunAutomaticDeskChecks() {
                self.onEffect?(.requestDeskCheck(.sessionStart(session.id)))
            }
        }
        engine.onMidpointReached = { [weak self] session in
            guard let self else { return }
            guard self.postureNudgeSilencedForSessionID != session.id else { return }
            if self.shouldRunAutomaticDeskChecks() {
                self.onEffect?(.requestDeskCheck(.midpoint(session.id)))
            }
        }
        engine.onSessionSealed = { [weak self] _, _ in
            guard let self else { return }
            self.onEffect?(.reloadHistory)
            self.onStateChanged?()
        }
        engine.resolveCompletedFinishDate = { [weak self] scheduledFinish, now in
            guard let self else { return scheduledFinish }
            guard !self.overtimeUnattended,
                  let lastActive = self.lastOvertimeActiveDate,
                  now.timeIntervalSince(lastActive) < self.config.overtimeIdleThreshold else {
                return scheduledFinish
            }
            return max(scheduledFinish, now)
        }
    }

    private func handleEngineStateChange(_ newState: PomodoroState) {
        switch newState {
        case .taskCompletePrompt:
            if let wrapUpID = runningWrapUpSessionID,
               engine.currentSession?.id == wrapUpID,
               case .bedtime = bedtimeSchedule.phase(at: clock()) {
                return
            }
            let scheduled = engine.overtimeStartDate ?? clock()
            let wasUnattended = sleptAcrossCompletion
                || sleepStart != nil
                || lastIdleSeconds >= config.overtimeIdleThreshold
            sleptAcrossCompletion = false
            overtimeUnattended = wasUnattended
            lastOvertimeActiveDate = wasUnattended ? nil : scheduled

            if isInMeeting {
                hudState = nil
            } else {
                let away = longestAwaySoFar()
                hudState = makeTaskDoneHUD(
                    overtimeSeconds: engine.overtime() ?? 0,
                    awayDuration: away >= config.awayThreshold ? away : nil,
                    completedPosition: engine.currentSession?.deskPosition,
                    nextExpectedPosition: postureSuggestion().position
                )
                emitSoundIfEnabled(.taskComplete)
            }
            onEffect?(.reloadHistory)
            onStateChanged?()
            if let sessionID = engine.currentSession?.id, shouldRunAutomaticDeskChecks() {
                onEffect?(.requestDeskCheck(.sessionComplete(sessionID)))
            }
            return
        case .breakCompletePrompt:
            overtimeUnattended = false
            lastOvertimeActiveDate = nil
            if isInMeeting {
                hudState = nil
            } else {
                hudState = makeBreakDoneHUD(
                    overtimeSeconds: engine.overtime() ?? 0,
                    nextExpectedPosition: postureSuggestion().position
                )
                emitSoundIfEnabled(.breakComplete)
            }
        case .runningTask, .onBreak:
            hudState = nil
            startNagShownAt = nil
            bedtimeShownAt = nil
            activePause = nil
            lastPauseDisplayTitle = nil
            dismissedHeadsUpEndDate = nil
            headsUpSoundPlayedEndDate = nil
            dismissedMeetingHeadsUpBlockID = nil
            meetingHeadsUpSoundPlayedBlockID = nil
            overtimeUnattended = false
            lastOvertimeActiveDate = nil
            sleptAcrossCompletion = false
            activeAccumulated = 0
        case .idle:
            overtimeUnattended = false
            lastOvertimeActiveDate = nil
            sleptAcrossCompletion = false
            runningWrapUpSessionID = nil
            if hudState?.kind != .startNag
                && hudState?.kind != .windDown
                && hudState?.kind != .bedtime
                && hudState?.kind != .preMeetingBreather
                && hudState?.kind != .postMeetingBreather {
                hudState = nil
            }
        }
        onEffect?(.reloadHistory)
        onStateChanged?()
    }

    // MARK: - Heads-Up, Overtime & HUD Builders

    private func updateHUDOnTick() {
        switch engine.state {
        case .runningTask, .onBreak:
            updateHeadsUpIfNeeded()
        case .taskCompletePrompt:
            if let current = hudState, current.kind == .taskDone {
                let overtime = engine.overtime() ?? 0
                let updated = makeTaskDoneHUD(
                    overtimeSeconds: overtime,
                    awayDuration: current.awayDuration,
                    completedPosition: current.completedPosition,
                    nextExpectedPosition: current.nextExpectedPosition ?? postureSuggestion().position,
                    busyMessage: current.busyMessage
                )
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            }
        case .breakCompletePrompt:
            if let current = hudState, current.kind == .breakDone {
                let overtime = engine.overtime() ?? 0
                let updated = makeBreakDoneHUD(
                    overtimeSeconds: overtime,
                    nextExpectedPosition: current.nextExpectedPosition ?? postureSuggestion().position,
                    busyMessage: current.busyMessage
                )
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            }
        case .idle:
            let now = clock()
            if let current = hudState, current.kind == .startNag, let shownAt = startNagShownAt {
                if let preMeeting = preMeetingBreatherContext(at: now) {
                    startNagShownAt = nil
                    if dismissedPreMeetingBreatherBlockID == preMeeting.meeting.id {
                        hudState = nil
                    } else {
                        hudState = makePreMeetingBreatherHUD(
                            meeting: preMeeting.meeting,
                            remainingSeconds: preMeeting.remaining
                        )
                    }
                    onStateChanged?()
                } else {
                    let elapsed = max(0, now.timeIntervalSince(shownAt))
                    let updated = makeStartNagHUD(
                        elapsedSeconds: elapsed,
                        nextExpectedPosition: current.nextExpectedPosition ?? postureSuggestion().position,
                        busyMessage: current.busyMessage
                    )
                    if hudState != updated {
                        hudState = updated
                        onStateChanged?()
                    }
                }
            } else if hudState?.kind == .preMeetingBreather {
                if let preMeeting = preMeetingBreatherContext(at: now) {
                    let updated = makePreMeetingBreatherHUD(
                        meeting: preMeeting.meeting,
                        remainingSeconds: preMeeting.remaining
                    )
                    if hudState != updated {
                        hudState = updated
                        onStateChanged?()
                    }
                } else {
                    hudState = nil
                    onStateChanged?()
                }
            } else if hudState?.kind == .windDown,
                      case .windDown(let remaining) = bedtimeSchedule.phase(at: now) {
                let updated = makeWindDownHUD(remainingUntilBedtime: remaining, canStartWrapUp: true)
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            }
        }
    }

    private func startWrapUp() {
        let now = clock()
        guard case .windDown(let remainingUntilBedtime) = bedtimeSchedule.phase(at: now),
              remainingUntilBedtime > 0 else {
            return
        }
        let duration = min(config.taskDuration, remainingUntilBedtime)
        switch engine.state {
        case .idle, .breakCompletePrompt, .taskCompletePrompt:
            engine.startTask(initialPosition: nil, duration: duration)
            runningWrapUpSessionID = engine.currentSession?.id
        case .runningTask, .onBreak:
            return
        }
    }

    private func snoozeBedtime() {
        guard hudState?.kind == .bedtime else { return }
        bedtimeSnoozeUntil = clock().addingTimeInterval(config.bedtimeSnoozeSeconds)
        bedtimeShownAt = nil
        hudState = nil
        onStateChanged?()
    }

    private func armBedtimeHUD(now: Date, secondsPastBedtime: TimeInterval) {
        bedtimeShownAt = now
        startNagShownAt = nil
        hudState = makeBedtimeHUD(
            secondsPastBedtime: secondsPastBedtime,
            escalationElapsed: 0
        )
        emitSoundIfEnabled(.bedtime)
        onStateChanged?()
    }

    private func updateBedtimeGuardOnTick() {
        let now = clock()
        let logicalDay = bedtimeSchedule.logicalDay(for: now)
        switch bedtimeSchedule.phase(at: now) {
        case .daytime:
            bedtimeSnoozeUntil = .distantPast
            if hudState?.kind == .windDown || hudState?.kind == .bedtime {
                bedtimeShownAt = nil
                hudState = nil
                onStateChanged?()
            }
        case .windDown(let remainingUntilBedtime):
            if hudState?.kind == .startNag || hudState?.kind == .preMeetingBreather {
                startNagShownAt = nil
                hudState = nil
            }
            if windDownTriggeredForLogicalDay != logicalDay {
                windDownTriggeredForLogicalDay = logicalDay
                let canWrapUp = (engine.state == .idle && remainingUntilBedtime > 0)
                if engine.state == .idle || hudState == nil {
                    hudState = makeWindDownHUD(
                        remainingUntilBedtime: remainingUntilBedtime,
                        canStartWrapUp: canWrapUp
                    )
                }
                emitSoundIfEnabled(.windDown)
                onStateChanged?()
            }
        case .bedtime(let secondsPastBedtime):
            if engine.state == .taskCompletePrompt,
               let wrapUpID = runningWrapUpSessionID,
               engine.currentSession?.id == wrapUpID {
                runningWrapUpSessionID = nil
                engine.dismissPrompt()
            }
            if hudState?.kind == .startNag || hudState?.kind == .windDown || hudState?.kind == .preMeetingBreather {
                startNagShownAt = nil
                hudState = nil
                onStateChanged?()
            }
            guard engine.state == .idle else { return }
            if hudState?.kind == .bedtime, let shownAt = bedtimeShownAt {
                let elapsed = max(0, now.timeIntervalSince(shownAt))
                let updated = makeBedtimeHUD(
                    secondsPastBedtime: secondsPastBedtime,
                    escalationElapsed: elapsed
                )
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            } else if now >= bedtimeSnoozeUntil,
                      sleepStart == nil,
                      lastIdleSeconds < config.pollInterval,
                      !isModalDialogShowing() {
                armBedtimeHUD(now: now, secondsPastBedtime: secondsPastBedtime)
            }
        }
    }

    private func makeBedtimeHUD(
        secondsPastBedtime: TimeInterval,
        escalationElapsed: TimeInterval
    ) -> HUDState {
        let metrics = escalationMetrics(for: escalationElapsed)
        return HUDState(
            kind: .bedtime,
            stage: metrics.stage,
            tone: .warmAmber,
            title: "Bedtime",
            subtitle: bedtimeSchedule.pastBedtimeLabel(secondsPastBedtime: secondsPastBedtime),
            remainingSeconds: nil,
            overtimeSeconds: secondsPastBedtime,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: [
                HUDActionButton(
                    title: "+\(config.bedtimeSnoozeShortLabel)",
                    role: .primary,
                    action: .snoozeBedtime
                )
            ],
            dismissAction: nil
        )
    }

    private func makeWindDownHUD(remainingUntilBedtime: TimeInterval, canStartWrapUp: Bool) -> HUDState {
        var actions: [HUDActionButton] = []
        if canStartWrapUp, remainingUntilBedtime > 0 {
            let duration = min(config.taskDuration, remainingUntilBedtime)
            let label = Self.wrapUpDurationLabel(duration)
            actions.append(
                HUDActionButton(title: "Wrap up (\(label))", role: .primary, action: .startWrapUp)
            )
        }
        return HUDState(
            kind: .windDown,
            stage: .stage1,
            tone: .warmAmber,
            title: "Wind down — bedtime at \(config.bedtimeTimeLabel)",
            subtitle: "Wrap up your evening before \(config.bedtimeTimeLabel)",
            remainingSeconds: remainingUntilBedtime,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: actions,
            dismissAction: .promptDismiss
        )
    }

    private static func wrapUpDurationLabel(_ interval: TimeInterval) -> String {
        if interval >= 60 {
            return "\(Int(ceil(interval / 60)))m"
        }
        return "\(max(1, Int(ceil(interval))))s"
    }

    private func escalationMetrics(for elapsed: TimeInterval) -> (stage: EscalationStage, nudgePulseCount: Int, showsEdgeGlow: Bool) {
        let clamped = max(0, elapsed)
        let stage: EscalationStage
        if clamped >= config.stage3EscalationSeconds {
            stage = .stage3
        } else if clamped >= config.stage2EscalationSeconds {
            stage = .stage2
        } else {
            stage = .stage1
        }
        let nudgePulseCount: Int
        if clamped >= config.stage2EscalationSeconds {
            let interval = max(1, config.nudgePulseInterval)
            nudgePulseCount = 1 + Int((clamped - config.stage2EscalationSeconds) / interval)
        } else {
            nudgePulseCount = 0
        }
        return (stage, nudgePulseCount, stage == .stage3)
    }

    private func emitSoundIfEnabled(_ cue: SoundCue) {
        guard preferences.soundsEnabled else { return }
        onEffect?(.playSound(cue))
    }

    private func startFitToMeeting() {
        guard let option = fitToMeetingOption else { return }
        engine.startTask(initialPosition: nil, duration: option.focusDuration)
    }

    private func wrapAndTakeBreak() {
        guard case .runningTask = engine.state else { return }
        let now = clock()
        let nextMeeting = nextMeetingBlock
        engine.completeCurrentTask()
        let breakDuration: TimeInterval
        if let meeting = nextMeeting {
            let untilMeeting = meeting.startDate.timeIntervalSince(now)
            guard untilMeeting > 0 else { return }
            breakDuration = min(config.breakDuration, untilMeeting)
        } else {
            breakDuration = config.breakDuration
        }
        engine.startBreak(duration: breakDuration)
    }

    private func updateHeadsUpIfNeeded() {
        let now = clock()
        if isInMeeting {
            if hudState?.kind == .taskHeadsUp || hudState?.kind == .breakHeadsUp || hudState?.kind == .meetingHeadsUp {
                hudState = nil
                onStateChanged?()
            }
            return
        }
        switch engine.state {
        case .runningTask(let end):
            if config.meetingHeadsUpSeconds > 0, let nextMeeting = nextMeetingBlock {
                let untilMeeting = nextMeeting.startDate.timeIntervalSince(now)
                if untilMeeting > 0 && untilMeeting <= config.meetingHeadsUpSeconds {
                    if dismissedMeetingHeadsUpBlockID != nextMeeting.id {
                        let updated = makeMeetingHeadsUpHUD(meeting: nextMeeting, remainingSeconds: untilMeeting)
                        if meetingHeadsUpSoundPlayedBlockID != nextMeeting.id {
                            meetingHeadsUpSoundPlayedBlockID = nextMeeting.id
                            emitSoundIfEnabled(.headsUp)
                        }
                        if hudState != updated {
                            hudState = updated
                            onStateChanged?()
                        }
                        return
                    }
                } else if hudState?.kind == .meetingHeadsUp {
                    hudState = nil
                    onStateChanged?()
                }
            } else if hudState?.kind == .meetingHeadsUp {
                hudState = nil
                onStateChanged?()
            }

            guard config.headsUpSeconds > 0 else { return }
            guard dismissedHeadsUpEndDate != end else { return }
            let remaining = end.timeIntervalSince(now)
            if remaining > 0 && remaining <= config.headsUpSeconds {
                let updated = makeHeadsUpHUD(kind: .taskHeadsUp, remainingSeconds: remaining)
                if headsUpSoundPlayedEndDate != end {
                    headsUpSoundPlayedEndDate = end
                    emitSoundIfEnabled(.headsUp)
                }
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            } else if hudState?.kind == .taskHeadsUp {
                hudState = nil
                onStateChanged?()
            }
        case .onBreak(let end):
            guard config.headsUpSeconds > 0 else { return }
            guard dismissedHeadsUpEndDate != end else { return }
            let remaining = end.timeIntervalSince(now)
            if remaining > 0 && remaining <= config.headsUpSeconds {
                let updated = makeHeadsUpHUD(kind: .breakHeadsUp, remainingSeconds: remaining)
                if headsUpSoundPlayedEndDate != end {
                    headsUpSoundPlayedEndDate = end
                    emitSoundIfEnabled(.headsUp)
                }
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            } else if hudState?.kind == .breakHeadsUp {
                hudState = nil
                onStateChanged?()
            }
        default:
            break
        }
    }

    private func makeMeetingHeadsUpHUD(meeting: MeetingBlock, remainingSeconds: TimeInterval) -> HUDState {
        let formatted = Self.formatDuration(remainingSeconds)
        return HUDState(
            kind: .meetingHeadsUp,
            stage: .stage1,
            tone: .accent,
            title: "Meeting in \(formatted)",
            subtitle: meeting.title.isEmpty ? nil : meeting.title,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(title: "Wrap & Take Break", role: .primary, action: .wrapAndTakeBreak)
            ],
            dismissAction: .promptDismiss
        )
    }

    private func makeHeadsUpHUD(kind: HUDKind, remainingSeconds: TimeInterval) -> HUDState {
        let formatted = Self.formatDuration(remainingSeconds)
        let title = (kind == .taskHeadsUp)
            ? "Focus ending in \(formatted)"
            : "Break ending in \(formatted)"
        return HUDState(
            kind: kind,
            stage: .stage1,
            tone: .accent,
            title: title,
            subtitle: nil,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(title: "+\(config.extendShortLabel)", role: .secondary, action: .extend)
            ],
            dismissAction: .promptDismiss
        )
    }

    private func makeTaskDoneHUD(
        overtimeSeconds: TimeInterval = 0,
        awayDuration: TimeInterval?,
        completedPosition: DeskPosition?,
        nextExpectedPosition: DeskPosition,
        busyMessage: String? = nil
    ) -> HUDState {
        let suggestingSkip = awayDuration != nil
        let offersLongBreak = shouldOfferLongBreak
        var actions: [HUDActionButton] = []
        if suggestingSkip {
            actions.append(HUDActionButton(title: "Skip Break", role: .primary, action: .skipBreak))
            actions.append(HUDActionButton(title: "Break (\(Config.compactDurationLabel(config.breakDuration)))", role: .secondary, action: .promptPrimary))
            if offersLongBreak {
                actions.append(HUDActionButton(title: "Long Break (\(config.longBreakShortLabel))", role: .secondary, action: .startLongBreak))
            }
        } else {
            actions.append(HUDActionButton(title: "Break (\(Config.compactDurationLabel(config.breakDuration)))", role: .primary, action: .promptPrimary))
            if offersLongBreak {
                actions.append(HUDActionButton(title: "Long Break (\(config.longBreakShortLabel))", role: .secondary, action: .startLongBreak))
            }
            actions.append(HUDActionButton(title: "+\(config.extendShortLabel)", role: .secondary, action: .promptSecondary))
            actions.append(HUDActionButton(title: "Skip Break", role: .subtle, action: .skipBreak))
        }
        let subtitle: String
        if let away = awayDuration {
            let mins = Int(away) / 60
            subtitle = "Away \(mins)m during session — ready for \(nextExpectedPosition.label)"
        } else {
            var parts: [String] = []
            if let completed = completedPosition {
                parts.append("Completed \(completed.label)")
            }
            parts.append("Next: \(nextExpectedPosition.label)")
            subtitle = parts.joined(separator: " · ")
        }
        let metrics = escalationMetrics(for: overtimeSeconds)
        return HUDState(
            kind: .taskDone,
            stage: metrics.stage,
            tone: .accent,
            title: "Pomodoro complete",
            subtitle: subtitle,
            overtimeSeconds: overtimeSeconds,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: actions,
            dismissAction: .promptDismiss,
            awayDuration: awayDuration,
            completedPosition: completedPosition,
            nextExpectedPosition: nextExpectedPosition,
            busyMessage: busyMessage
        )
    }

    private func makeBreakDoneHUD(
        overtimeSeconds: TimeInterval = 0,
        nextExpectedPosition: DeskPosition,
        busyMessage: String? = nil
    ) -> HUDState {
        let metrics = escalationMetrics(for: overtimeSeconds)
        return HUDState(
            kind: .breakDone,
            stage: metrics.stage,
            tone: .accent,
            title: "Break over",
            subtitle: "Next target: \(nextExpectedPosition.label)",
            overtimeSeconds: overtimeSeconds,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: [
                HUDActionButton(title: "Start Pomodoro", role: .primary, action: .promptPrimary),
                HUDActionButton(title: "+\(config.extendShortLabel)", role: .secondary, action: .promptSecondary),
            ],
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition,
            busyMessage: busyMessage
        )
    }

    private func makeStartNagHUD(
        elapsedSeconds: TimeInterval = 0,
        nextExpectedPosition: DeskPosition,
        busyMessage: String? = nil
    ) -> HUDState {
        let metrics = escalationMetrics(for: elapsedSeconds)
        var actions: [HUDActionButton] = [
            HUDActionButton(title: "Start Focus", role: .primary, action: .promptPrimary),
        ]
        if let fit = fitToMeetingOption {
            actions.append(
                HUDActionButton(title: fit.title, role: .secondary, action: .startFitToMeeting)
            )
        }
        actions.append(contentsOf: [
            HUDActionButton(title: "Pause 15m", role: .secondary, action: .pause(.fifteenMinutes)),
            HUDActionButton(title: "30m", role: .subtle, action: .pause(.thirtyMinutes)),
            HUDActionButton(title: "1h", role: .subtle, action: .pause(.oneHour)),
        ])
        if (activeMeetingBlock ?? nextMeetingBlock) != nil {
            actions.append(
                HUDActionButton(title: "Until meeting ends", role: .subtle, action: .pause(.untilNextMeetingEnds))
            )
        }
        actions.append(
            HUDActionButton(title: "Rest of today", role: .subtle, action: .pause(.restOfToday))
        )
        return HUDState(
            kind: .startNag,
            stage: metrics.stage,
            tone: .accent,
            title: "No pomodoro running",
            subtitle: "Suggested: \(nextExpectedPosition.label)",
            overtimeSeconds: elapsedSeconds,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: actions,
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition,
            busyMessage: busyMessage
        )
    }

    private func makeDeskPositionCheckHUD(
        suggestion: PostureSuggestion,
        detected: DeskPosition,
        canSaveSample: Bool
    ) -> HUDState {
        let expected = suggestion.position
        var actions: [HUDActionButton] = [
            HUDActionButton(title: "I'm \(expected.shortTitle) — Re-check", role: .primary, action: .recheckDeskPosition),
            HUDActionButton(title: "Stay \(detected.shortTitle)", role: .secondary, action: .stayInCurrentPosture),
        ]
        if canSaveSample {
            actions.append(HUDActionButton(title: "Save \(expected.shortTitle) Sample", role: .subtle, action: .saveDeskSample(expected)))
        }
        let stage: EscalationStage
        let title: String
        let subtitle: String
        switch suggestion.strength {
        case .firm:
            stage = .stage2
            title = "Time to stand (\(suggestion.consecutiveSittingCount) sitting in a row)"
            subtitle = "You've sat for \(suggestion.consecutiveSittingCount) sessions in a row · Detected \(detected.label)"
        case .gentle:
            stage = .stage1
            title = expected == .standing ? "Stand for this session?" : "Sit for this session?"
            if expected == .standing, suggestion.consecutiveSittingCount == 1 {
                subtitle = "1 sitting session in a row · Detected \(detected.label)"
            } else {
                subtitle = "Detected \(detected.label) · Suggested \(expected.label)"
            }
        }
        return HUDState(
            kind: .deskPositionCheck(expected: expected, detected: detected),
            stage: stage,
            tone: .accent,
            title: title,
            subtitle: subtitle,
            showsEdgeGlow: false,
            actions: actions,
            dismissAction: .promptDismiss,
            nextExpectedPosition: expected,
            postureNudgeStrength: suggestion.strength,
            canSaveSample: canSaveSample
        )
    }

    private func confirmStandingForMeeting() {
        let now = clock()
        if let active = activeMeetingBlock {
            creditStandingForMeeting(blockID: active.id, at: now)
        } else if let next = nextMeetingBlock {
            creditStandingForMeeting(blockID: next.id, at: now)
            if hudState?.kind == .preMeetingBreather {
                dismissedPreMeetingBreatherBlockID = next.id
                activeAccumulated = 0
                hudState = nil
                onStateChanged?()
            }
        }
    }

    private func creditStandingForMeeting(blockID: String, at timestamp: Date) {
        guard !creditedStandingMeetingBlockIDs.contains(blockID) else { return }
        creditedStandingMeetingBlockIDs.insert(blockID)
        recordMeetingPosture(.standing, at: timestamp)
    }

    private func startBreakRespectingPreMeeting() {
        if hudState?.kind == .preMeetingBreather,
           let preMeeting = preMeetingBreatherContext(at: clock()) {
            engine.startBreak(duration: min(config.breakDuration, preMeeting.remaining))
        } else {
            engine.startBreak()
        }
    }

    private func preMeetingBreatherContext(at now: Date) -> (meeting: MeetingBlock, remaining: TimeInterval)? {
        guard !isInMeeting,
              bedtimeSchedule.phase(at: now) == .daytime,
              let nextMeeting = nextMeetingBlock else {
            return nil
        }
        let remaining = nextMeeting.startDate.timeIntervalSince(now)
        guard remaining > 0 && remaining < 10 * 60 else { return nil }
        return (nextMeeting, remaining)
    }

    private func makePreMeetingBreatherHUD(
        meeting: MeetingBlock,
        remainingSeconds: TimeInterval
    ) -> HUDState {
        let remLabel = Self.formatMeetingRemaining(remainingSeconds)
        let title = "Meeting in \(remLabel) — take a breather"
        let subtitle: String
        if meeting.title.isEmpty {
            subtitle = "Stretch, grab water, or stand for the upcoming call"
        } else {
            subtitle = "\(meeting.title) · Stretch, grab water, or stand for the call"
        }
        return HUDState(
            kind: .preMeetingBreather,
            stage: .stage1,
            tone: .accent,
            title: title,
            subtitle: subtitle,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(title: "Take Break", role: .primary, action: .startBreak),
                HUDActionButton(title: "Standing for Call", role: .secondary, action: .confirmStandingForMeeting),
                HUDActionButton(title: "Until meeting ends", role: .subtle, action: .pause(.untilNextMeetingEnds)),
            ],
            dismissAction: .promptDismiss
        )
    }

    private func makePostMeetingBreatherHUD(
        endedMeeting: MeetingBlock,
        nextExpectedPosition: DeskPosition
    ) -> HUDState {
        let subtitle: String
        if endedMeeting.title.isEmpty {
            subtitle = "Take a quick breather · Next: \(nextExpectedPosition.label)"
        } else {
            subtitle = "\(endedMeeting.title) · Next: \(nextExpectedPosition.label)"
        }
        return HUDState(
            kind: .postMeetingBreather,
            stage: .stage1,
            tone: .accent,
            title: "Meeting ended",
            subtitle: subtitle,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(
                    title: "Break \(Config.compactDurationLabel(config.breakDuration))",
                    role: .primary,
                    action: .startBreak
                ),
                HUDActionButton(
                    title: "Start Focus",
                    role: .secondary,
                    action: .requestStartPomodoro
                ),
                HUDActionButton(
                    title: "Pause 15m",
                    role: .subtle,
                    action: .pause(.fifteenMinutes)
                ),
            ],
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition
        )
    }
}
