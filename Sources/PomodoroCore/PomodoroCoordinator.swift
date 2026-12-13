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
    case sendNtfyNotification(NtfyNotification)
}

public final class PomodoroCoordinator {
    public let config: Config
    private let store: SessionStoring
    private let preferences: PreferencesStoring
    private let engine: PomodoroEngine
    private let bedtimeSchedule: BedtimeSchedule
    private let hudBuilder: HUDBuilder
    private let clock: Clock
    private let calendar: Calendar
    private let isDeskCalibrated: () -> Bool
    private let isModalDialogShowing: () -> Bool

    private var postureTracker = PostureTracker()
    private var meetingTracker = MeetingTracker()

    private var activeAccumulated: TimeInterval = 0
    private var snoozeUntil: Date = .distantPast
    private var activePause: PauseState?
    private var lastPauseDisplayTitle: String?
    private var longestAway: TimeInterval = 0
    private var lastIdleSeconds: TimeInterval = 0
    private var sleepStart: (date: Date, idle: TimeInterval)?
    private var dismissedHeadsUpEndDate: Date?
    private var headsUpSoundPlayedEndDate: Date?
    private var startNagShownAt: Date?
    private var overtimeUnattended = false
    private var lastOvertimeActiveDate: Date?
    private var sleptAcrossCompletion = false
    private var longBreakResetSessionIDs: Set<UUID> = []
    private var windDownSoundPlayedForLogicalDay: Date?
    private var windDownWrapUpOfferedForLogicalDay: Date?
    private var windDownDismissedForLogicalDay: Date?
    private var bedtimeShownAt: Date?
    private var bedtimeSnoozeUntil: Date = .distantPast
    private var isTerminating = false

    public private(set) var hudState: HUDState?

    public var onStateChanged: (() -> Void)?
    public var onEffect: ((CoordinatorEffect) -> Void)?

    public init(
        config: Config,
        store: SessionStoring,
        preferences: PreferencesStoring = InMemoryPreferencesStore(),
        clock: @escaping Clock = Date.init,
        calendar: Calendar = .current,
        isDeskCalibrated: @escaping () -> Bool = { false },
        isModalDialogShowing: @escaping () -> Bool = { false }
    ) {
        self.config = config
        self.store = store
        self.preferences = preferences
        self.clock = clock
        self.calendar = calendar
        self.isDeskCalibrated = isDeskCalibrated
        self.isModalDialogShowing = isModalDialogShowing
        self.bedtimeSchedule = BedtimeSchedule(config: config, calendar: calendar)
        self.hudBuilder = HUDBuilder(config: config, bedtimeSchedule: self.bedtimeSchedule)
        self.engine = PomodoroEngine(config: config, store: store, clock: clock)

        wireEngine()
    }

    // MARK: - Observable State

    public var state: PomodoroState { engine.state }
    public var currentSession: Session? { engine.currentSession }
    public var sessions: [Session] { store.sessions }
    public var remaining: TimeInterval? { engine.remaining() }
    public var soundsEnabled: Bool { preferences.soundsEnabled }

    public var calendarAuthorizationStatus: CalendarAuthorizationStatus { meetingTracker.authorizationStatus }
    public var availableCalendars: [CalendarInfo] { meetingTracker.availableCalendars }

    public var pauseState: PauseState? {
        guard let pause = activePause, clock() < pause.until else { return nil }
        return pause
    }

    public var isPaused: Bool { pauseState != nil }
    public var bedtimePhase: BedtimePhase { bedtimeSchedule.phase(at: clock()) }

    private var isBedtimePhase: Bool {
        if case .bedtime = bedtimePhase { return true }
        return false
    }

    public var isDeskChecksPausedToday: Bool {
        guard let pausedUntil = preferences.deskChecksPausedUntil else { return false }
        return clock() < pausedUntil
    }

    public var selectedCalendarIDs: Set<String> {
        meetingTracker.selectedCalendarIDs(preferences: preferences)
    }

    public var meetingBlocks: [MeetingBlock] {
        meetingTracker.meetingBlocks(preferences: preferences)
    }

    public var activeMeetingBlock: MeetingBlock? {
        meetingTracker.activeMeetingBlock(at: clock(), preferences: preferences)
    }

    public var nextMeetingBlock: MeetingBlock? {
        meetingTracker.nextMeetingBlock(at: clock(), preferences: preferences)
    }

    public var isInMeeting: Bool { activeMeetingBlock != nil }

    public var liveStateSnapshot: LiveStateSnapshot {
        let now = clock()
        if isTerminating {
            return .idle(at: now)
        }
        let state: LiveTimerState
        let startedAt: Date?
        let endDate: Date?
        switch engine.state {
        case .idle:
            (state, startedAt, endDate) = (.idle, nil, nil)
        case .runningTask(let end):
            (state, startedAt, endDate) = (
                .runningTask,
                engine.currentIntervalStartDate ?? engine.currentSession?.start ?? now,
                end
            )
        case .taskCompletePrompt:
            (state, startedAt, endDate) = (.taskCompletePrompt, nil, nil)
        case .onBreak(let end):
            (state, startedAt, endDate) = (
                .onBreak,
                engine.currentIntervalStartDate ?? now,
                end
            )
        case .breakCompletePrompt:
            (state, startedAt, endDate) = (.breakCompletePrompt, nil, nil)
        }
        let totalSeconds = startedAt.flatMap { start in
            endDate.map { max(0, $0.timeIntervalSince(start)) }
        }
        return LiveStateSnapshot(
            state: state,
            startedAt: startedAt,
            endDate: endDate,
            totalSeconds: totalSeconds,
            isPaused: isPaused,
            isInMeeting: isInMeeting,
            updatedAt: now
        )
    }

    public var fitToMeetingOption: FitToMeetingOption? {
        let now = clock()
        return meetingTracker.fitToMeetingOption(
            at: now,
            engineState: engine.state,
            bedtimePhase: bedtimeSchedule.phase(at: now),
            preferences: preferences
        )
    }

    /// Number of strictly consecutive completed pomodoros in the current logical day
    /// since the last long break or abandoned session.
    public var consecutiveCompletedPomodoros: Int {
        let now = clock()
        let runningID: UUID? = {
            if case .runningTask = engine.state { return engine.currentSession?.id }
            return nil
        }()
        let currentCompletedID: UUID? = (engine.state == .taskCompletePrompt) ? engine.currentSession?.id : nil
        let todaySessions = store.sessions
            .filter {
                $0.id != runningID &&
                calendar.isDateInLogicalToday($0.start, now: now, dayStartHour: config.dayStartHour)
            }
            .sorted { $0.start < $1.start }

        var count = 0
        for session in todaySessions.reversed() {
            guard !longBreakResetSessionIDs.contains(session.id) else { break }
            guard session.completed || session.id == currentCompletedID else { break }
            count += 1
        }
        return count
    }

    public var shouldOfferLongBreak: Bool {
        config.longBreakCadence > 0 && consecutiveCompletedPomodoros >= config.longBreakCadence
    }

    public func expectedDeskPosition() -> DeskPosition {
        postureSuggestion().position
    }

    public func postureSuggestion() -> PostureSuggestion {
        postureTracker.suggestion(
            sessions: store.sessions,
            engineState: engine.state,
            currentSessionID: engine.currentSession?.id,
            now: clock(),
            calendar: calendar,
            dayStartHour: config.dayStartHour
        )
    }

    public func recordMeetingPosture(_ position: DeskPosition, at timestamp: Date? = nil) {
        postureTracker.recordMeetingPosture(position, at: timestamp ?? clock())
        onStateChanged?()
    }

    public func dailyPostureBalance() -> DailyPostureBalance {
        postureTracker.dailyBalance(
            sessions: store.sessions,
            engineState: engine.state,
            currentSessionID: engine.currentSession?.id,
            now: clock(),
            calendar: calendar,
            dayStartHour: config.dayStartHour
        )
    }

    public var menuBarState: MenuBarState {
        let activeMeeting = activeMeetingBlock
        return MenuBarFormatter.buildMenuBarState(
            config: config,
            bedtimeSchedule: bedtimeSchedule,
            now: clock(),
            pomodoroState: engine.state,
            remainingSeconds: engine.remaining(),
            overtimeSeconds: engine.overtime(),
            currentSessionPosition: engine.currentSession?.deskPosition,
            postureSuggestion: postureSuggestion(),
            dailyPostureBalance: dailyPostureBalance(),
            soundsEnabled: preferences.soundsEnabled,
            pauseState: pauseState,
            isDeskChecksPausedToday: isDeskChecksPausedToday,
            activeMeeting: activeMeeting,
            nextMeeting: nextMeetingBlock,
            fitToMeetingOption: fitToMeetingOption,
            isStandingConfirmedForActiveMeeting: activeMeeting.map { postureTracker.isStandingConfirmed(for: $0.id) } ?? false,
            calendarAuthorizationStatus: meetingTracker.authorizationStatus,
            availableCalendars: meetingTracker.availableCalendars,
            selectedCalendarIDs: selectedCalendarIDs
        )
    }

    public static func formatPauseRemaining(_ interval: TimeInterval) -> String {
        MenuBarFormatter.formatPauseRemaining(interval)
    }

    public static func formatMeetingRemaining(_ interval: TimeInterval) -> String {
        MenuBarFormatter.formatMeetingRemaining(interval)
    }

    public static func formatDuration(_ interval: TimeInterval) -> String {
        MenuBarFormatter.formatDuration(interval)
    }

    public static func formatOvertime(_ interval: TimeInterval) -> String {
        MenuBarFormatter.formatOvertime(interval)
    }

    // MARK: - External Event Inputs

    public func updateCalendarSnapshot(
        authorizationStatus: CalendarAuthorizationStatus = .authorized,
        calendars: [CalendarInfo],
        events: [CalendarEventSnapshot]
    ) {
        meetingTracker.authorizationStatus = authorizationStatus
        meetingTracker.availableCalendars = calendars
        if authorizationStatus == .authorized {
            if preferences.selectedCalendarIDs == nil, !calendars.isEmpty {
                preferences.selectedCalendarIDs = Set(calendars.filter(\.isEnabledByDefault).map(\.id))
            }
            meetingTracker.rawEvents = events
        } else {
            meetingTracker.rawEvents = []
        }
        refreshMeetingState(allowBreatherOnEnd: false, forceNotify: true)
    }

    public func updateCalendarEvents(_ events: [CalendarEventSnapshot]) {
        if meetingTracker.authorizationStatus == .notDetermined {
            meetingTracker.authorizationStatus = .authorized
        }
        meetingTracker.rawEvents = events
        refreshMeetingState(allowBreatherOnEnd: false, forceNotify: true)
    }

    public func tick() {
        refreshPauseOnTick()
        refreshMeetingState(allowBreatherOnEnd: true, forceNotify: false)
        engine.tick()
        updateBedtimeGuardOnTick()
        updateHUDOnTick()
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
               !isInMeeting,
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
                if meetingTracker.dismissedPreMeetingBreatherBlockID != preMeeting.meeting.id {
                    hudState = hudBuilder.makePreMeetingBreatherHUD(
                        meeting: preMeeting.meeting,
                        remainingSeconds: preMeeting.remaining
                    )
                    onStateChanged?()
                }
            } else {
                startNagShownAt = now
                hudState = hudBuilder.makeStartNagHUD(
                    elapsedSeconds: 0,
                    nextExpectedPosition: postureSuggestion().position,
                    fitToMeetingOption: fitToMeetingOption,
                    hasUpcomingOrActiveMeeting: (activeMeetingBlock ?? nextMeetingBlock) != nil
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
        case .endBreak:
            handleAction(.endBreak)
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
            execute(HUDActionRouter.primaryHotkeyCommand(hud: hudState, engineState: engine.state))
        case .secondaryHotkey:
            execute(HUDActionRouter.secondaryHotkeyCommand(hud: hudState, engineState: engine.state))
        case .toggleSounds:
            preferences.soundsEnabled.toggle()
            onStateChanged?()
        case .pause(let preset):
            applyPause(preset)
        case .resume:
            resumeFromPause()
        case .promptPrimary:
            guard let kind = hudState?.kind else { return }
            execute(HUDActionRouter.policy(for: kind).promptPrimary)
        case .promptSecondary:
            guard let kind = hudState?.kind else { return }
            execute(HUDActionRouter.policy(for: kind).promptSecondary)
        case .promptDismiss:
            guard let kind = hudState?.kind else {
                engine.dismissPrompt()
                return
            }
            execute(HUDActionRouter.policy(for: kind).promptDismiss)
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
            } else if hudState?.kind == .deskPositionUndetected {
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
            isTerminating = true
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
                let isRecheck: Bool = {
                    if case .recheck = result.purpose { return true }
                    return false
                }()
                if result.isCalibrated,
                   !postureTracker.isSilenced(for: sessionID),
                   !isInMeeting,
                   hudState?.kind != .taskHeadsUp,
                   hudState?.kind != .meetingHeadsUp,
                   (engine.currentSession?.deskPosition == nil || isRecheck) {
                    hudState = hudBuilder.makeDeskPositionUndetectedHUD(
                        nextExpectedPosition: postureSuggestion().position
                    )
                    onStateChanged?()
                } else if isRecheck, case .deskPositionCheck = hudState?.kind {
                    hudState = nil
                    onStateChanged?()
                }
                return
            }
            engine.setDeskPosition(detected, for: sessionID)
            onEffect?(.reloadHistory)

            let suggestion = postureSuggestion()
            if detected == suggestion.position {
                if case .deskPositionCheck = hudState?.kind {
                    hudState = nil
                } else if hudState?.kind == .deskPositionUndetected {
                    hudState = nil
                }
            } else if !postureTracker.isSilenced(for: sessionID),
                      !isInMeeting,
                      hudState?.kind != .taskHeadsUp,
                      hudState?.kind != .meetingHeadsUp {
                hudState = hudBuilder.makeDeskPositionCheckHUD(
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
                hudState = hudBuilder.makeTaskDoneHUD(
                    overtimeSeconds: engine.overtime() ?? current.overtimeSeconds ?? 0,
                    awayDuration: current.awayDuration,
                    completedPosition: detected,
                    nextExpectedPosition: postureSuggestion().position,
                    offersLongBreak: shouldOfferLongBreak,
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

    // MARK: - Centralized HUD Command Execution

    private func execute(_ command: HUDCommand) {
        switch command {
        case .noOp:
            break
        case .startPomodoro:
            requestStartPomodoro()
        case .startBreak:
            startBreakRespectingPreMeeting()
        case .extendTimer:
            engine.extend()
        case .dismissEnginePrompt:
            engine.dismissPrompt()
        case .snoozeStartNag:
            snoozeNag()
            startNagShownAt = nil
            hudState = nil
            onStateChanged?()
        case .snoozePostMeetingBreather:
            snoozeNag()
            hudState = nil
            onStateChanged?()
        case .dismissHeadsUp:
            if case .runningTask(let end) = engine.state {
                dismissedHeadsUpEndDate = end
            } else if case .onBreak(let end) = engine.state {
                dismissedHeadsUpEndDate = end
            }
            hudState = nil
            onStateChanged?()
        case .dismissMeetingHeadsUp:
            meetingTracker.dismissedMeetingHeadsUpBlockID = nextMeetingBlock?.id
            hudState = nil
            onStateChanged?()
        case .dismissPreMeetingBreather:
            meetingTracker.dismissedPreMeetingBreatherBlockID = nextMeetingBlock?.id
            activeAccumulated = 0
            hudState = nil
            onStateChanged?()
        case .dismissPostMeetingBreather:
            activeAccumulated = 0
            hudState = nil
            onStateChanged?()
        case .dismissWindDown:
            windDownDismissedForLogicalDay = bedtimeSchedule.logicalDay(for: clock())
            hudState = nil
            onStateChanged?()
        case .clearHUDOnly:
            hudState = nil
            onStateChanged?()
        case .recheckDeskPosition:
            recheckDeskPosition()
        case .stayInCurrentPosture:
            stayInCurrentPosture()
        case .dismissDeskUndetected:
            if let session = engine.currentSession {
                postureTracker.silenceForSession(session.id)
            }
            hudState = nil
            onStateChanged?()
        case .wrapAndTakeBreak:
            wrapAndTakeBreak()
        case .confirmStandingForMeeting:
            confirmStandingForMeeting()
        case .startWrapUp:
            startWrapUp()
        case .snoozeBedtime:
            snoozeBedtime()
        }
    }

    // MARK: - Engine Wiring & Lifecycle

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
            self.postureTracker.resetSessionSilence()
            self.onEffect?(.reloadHistory)
            self.onStateChanged?()
            if session.deskPosition == nil, self.shouldRunAutomaticDeskChecks() {
                self.onEffect?(.requestDeskCheck(.sessionStart(session.id)))
            }
        }
        engine.onMidpointReached = { [weak self] session in
            guard let self else { return }
            guard !self.postureTracker.isSilenced(for: session.id) else { return }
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
            if isInMeeting || isBedtimePhase {
                hudState = nil
                engine.dismissPrompt()
                return
            }
            let scheduled = engine.overtimeStartDate ?? clock()
            let wasUnattended = sleptAcrossCompletion
                || sleepStart != nil
                || lastIdleSeconds >= config.overtimeIdleThreshold
            sleptAcrossCompletion = false
            overtimeUnattended = wasUnattended
            lastOvertimeActiveDate = wasUnattended ? nil : scheduled

            let away = longestAwaySoFar()
            hudState = hudBuilder.makeTaskDoneHUD(
                overtimeSeconds: engine.overtime() ?? 0,
                awayDuration: away >= config.awayThreshold ? away : nil,
                completedPosition: engine.currentSession?.deskPosition,
                nextExpectedPosition: postureSuggestion().position,
                offersLongBreak: shouldOfferLongBreak
            )
            emitSoundIfEnabled(.taskComplete)
            onEffect?(.reloadHistory)
            onStateChanged?()
            if let sessionID = engine.currentSession?.id, shouldRunAutomaticDeskChecks() {
                onEffect?(.requestDeskCheck(.sessionComplete(sessionID)))
            }
            return
        case .breakCompletePrompt:
            overtimeUnattended = false
            lastOvertimeActiveDate = nil
            if isInMeeting || isBedtimePhase {
                hudState = nil
                engine.dismissPrompt()
                return
            }
            let nextPosition = postureSuggestion().position
            hudState = hudBuilder.makeBreakDoneHUD(
                overtimeSeconds: engine.overtime() ?? 0,
                nextExpectedPosition: nextPosition
            )
            emitSoundIfEnabled(.breakComplete)
            if isAFKForBreakEndNtfy() {
                onEffect?(.sendNtfyNotification(.breakEnded(nextExpectedPosition: nextPosition)))
            }
        case .runningTask, .onBreak:
            hudState = nil
            startNagShownAt = nil
            bedtimeShownAt = nil
            activePause = nil
            lastPauseDisplayTitle = nil
            dismissedHeadsUpEndDate = nil
            headsUpSoundPlayedEndDate = nil
            meetingTracker.resetHeadsUpTracking()
            overtimeUnattended = false
            lastOvertimeActiveDate = nil
            sleptAcrossCompletion = false
            activeAccumulated = 0
            if case .onBreak = newState {
                lastIdleSeconds = 0
            }
        case .idle:
            overtimeUnattended = false
            lastOvertimeActiveDate = nil
            sleptAcrossCompletion = false
            if let kind = hudState?.kind, !HUDActionRouter.policy(for: kind).survivesIdleTransition {
                hudState = nil
            }
        }
        onEffect?(.reloadHistory)
        onStateChanged?()
    }

    // MARK: - Pause, Meetings, Posture & Bedtime Helpers

    private func refreshMeetingState(allowBreatherOnEnd: Bool, forceNotify: Bool) {
        let now = clock()
        let currentActive = activeMeetingBlock
        let previousActive = meetingTracker.lastObservedActiveMeeting
        var changed = forceNotify
        var meetingBlockToCheck: String?

        if let active = currentActive {
            let newTitle = MenuBarFormatter.meetingMenuBarTitle(remaining: active.remaining(at: now))
            if previousActive == nil {
                meetingTracker.lastObservedActiveMeeting = active
                activeAccumulated = 0
                startNagShownAt = nil
                bedtimeShownAt = nil
                if hudState != nil {
                    hudState = nil
                }
                switch engine.state {
                case .runningTask:
                    engine.completeCurrentTask()
                case .taskCompletePrompt, .breakCompletePrompt:
                    engine.dismissPrompt()
                case .onBreak(let breakEnd) where breakEnd <= now:
                    engine.stop()
                case .onBreak, .idle:
                    break
                }
                if isDeskCalibrated(),
                   !isDeskChecksPausedToday,
                   postureTracker.claimAutomaticMeetingCheck(blockID: active.id) {
                    meetingBlockToCheck = active.id
                }
                changed = true
            }
            if newTitle != meetingTracker.lastMeetingDisplayTitle || previousActive?.id != active.id {
                meetingTracker.lastMeetingDisplayTitle = newTitle
                changed = true
            }
            meetingTracker.lastObservedActiveMeeting = active
        } else {
            if let ended = previousActive {
                meetingTracker.lastObservedActiveMeeting = nil
                meetingTracker.lastMeetingDisplayTitle = nil
                activeAccumulated = 0
                changed = true
                if allowBreatherOnEnd,
                   engine.state == .idle,
                   !isPaused,
                   bedtimeSchedule.phase(at: now) == .daytime {
                    hudState = hudBuilder.makePostMeetingBreatherHUD(
                        endedMeeting: ended,
                        nextExpectedPosition: postureSuggestion().position
                    )
                }
            } else {
                meetingTracker.lastMeetingDisplayTitle = nil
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
        let currentTitle = MenuBarFormatter.pauseMenuBarTitle(for: pause, remaining: pause.until.timeIntervalSince(now))
        if currentTitle != lastPauseDisplayTitle {
            lastPauseDisplayTitle = currentTitle
            onStateChanged?()
        }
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
            guard !isInMeeting else { return }
            if hudState?.kind == .startNag || hudState?.kind == .preMeetingBreather {
                startNagShownAt = nil
                hudState = nil
            }
            var changed = false
            let canWrapUp = (engine.state == .idle && remainingUntilBedtime > 0)
            if windDownSoundPlayedForLogicalDay != logicalDay {
                windDownSoundPlayedForLogicalDay = logicalDay
                if canWrapUp && windDownDismissedForLogicalDay != logicalDay {
                    windDownWrapUpOfferedForLogicalDay = logicalDay
                    hudState = hudBuilder.makeWindDownHUD(
                        remainingUntilBedtime: remainingUntilBedtime,
                        canStartWrapUp: true
                    )
                } else if hudState == nil && windDownDismissedForLogicalDay != logicalDay {
                    hudState = hudBuilder.makeWindDownHUD(
                        remainingUntilBedtime: remainingUntilBedtime,
                        canStartWrapUp: false
                    )
                }
                emitSoundIfEnabled(.windDown)
                changed = true
            } else if canWrapUp,
                      windDownDismissedForLogicalDay != logicalDay,
                      windDownWrapUpOfferedForLogicalDay != logicalDay,
                      hudState == nil || hudState?.kind == .windDown {
                windDownWrapUpOfferedForLogicalDay = logicalDay
                hudState = hudBuilder.makeWindDownHUD(
                    remainingUntilBedtime: remainingUntilBedtime,
                    canStartWrapUp: true
                )
                changed = true
            }
            if changed {
                onStateChanged?()
            }
        case .bedtime(let secondsPastBedtime):
            guard !isInMeeting else { return }
            if engine.state == .taskCompletePrompt || engine.state == .breakCompletePrompt {
                engine.dismissPrompt()
            }
            if hudState?.kind == .startNag
                || hudState?.kind == .windDown
                || hudState?.kind == .preMeetingBreather
                || hudState?.kind == .postMeetingBreather {
                startNagShownAt = nil
                hudState = nil
                onStateChanged?()
            }
            guard engine.state == .idle else { return }
            if hudState?.kind == .bedtime, let shownAt = bedtimeShownAt {
                let elapsed = max(0, now.timeIntervalSince(shownAt))
                let updated = hudBuilder.makeBedtimeHUD(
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

    private func updateHUDOnTick() {
        switch engine.state {
        case .runningTask, .onBreak:
            updateHeadsUpIfNeeded()
        case .taskCompletePrompt:
            if let current = hudState, current.kind == .taskDone {
                let updated = hudBuilder.makeTaskDoneHUD(
                    overtimeSeconds: engine.overtime() ?? 0,
                    awayDuration: current.awayDuration,
                    completedPosition: current.completedPosition,
                    nextExpectedPosition: current.nextExpectedPosition ?? postureSuggestion().position,
                    offersLongBreak: shouldOfferLongBreak,
                    busyMessage: current.busyMessage
                )
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            }
        case .breakCompletePrompt:
            if let current = hudState, current.kind == .breakDone {
                let updated = hudBuilder.makeBreakDoneHUD(
                    overtimeSeconds: engine.overtime() ?? 0,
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
                    if meetingTracker.dismissedPreMeetingBreatherBlockID == preMeeting.meeting.id {
                        hudState = nil
                    } else {
                        hudState = hudBuilder.makePreMeetingBreatherHUD(
                            meeting: preMeeting.meeting,
                            remainingSeconds: preMeeting.remaining
                        )
                    }
                    onStateChanged?()
                } else {
                    let updated = hudBuilder.makeStartNagHUD(
                        elapsedSeconds: max(0, now.timeIntervalSince(shownAt)),
                        nextExpectedPosition: current.nextExpectedPosition ?? postureSuggestion().position,
                        fitToMeetingOption: fitToMeetingOption,
                        hasUpcomingOrActiveMeeting: (activeMeetingBlock ?? nextMeetingBlock) != nil,
                        busyMessage: current.busyMessage
                    )
                    if hudState != updated {
                        hudState = updated
                        onStateChanged?()
                    }
                }
            } else if hudState?.kind == .preMeetingBreather {
                if let preMeeting = preMeetingBreatherContext(at: now) {
                    let updated = hudBuilder.makePreMeetingBreatherHUD(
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
                let updated = hudBuilder.makeWindDownHUD(remainingUntilBedtime: remaining, canStartWrapUp: true)
                if hudState != updated {
                    hudState = updated
                    onStateChanged?()
                }
            }
        }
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
                    if meetingTracker.dismissedMeetingHeadsUpBlockID != nextMeeting.id {
                        let updated = hudBuilder.makeMeetingHeadsUpHUD(meeting: nextMeeting, remainingSeconds: untilMeeting)
                        if meetingTracker.meetingHeadsUpSoundPlayedBlockID != nextMeeting.id {
                            meetingTracker.meetingHeadsUpSoundPlayedBlockID = nextMeeting.id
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
            updateTimerHeadsUp(kind: .taskHeadsUp, endDate: end, now: now)
        case .onBreak(let end):
            updateTimerHeadsUp(kind: .breakHeadsUp, endDate: end, now: now)
        default:
            break
        }
    }

    private func updateTimerHeadsUp(kind: HUDKind, endDate: Date, now: Date) {
        guard config.headsUpSeconds > 0 else { return }
        guard dismissedHeadsUpEndDate != endDate else { return }
        let remaining = endDate.timeIntervalSince(now)
        if remaining > 0 && remaining <= config.headsUpSeconds {
            let updated = hudBuilder.makeHeadsUpHUD(kind: kind, remainingSeconds: remaining)
            if headsUpSoundPlayedEndDate != endDate {
                headsUpSoundPlayedEndDate = endDate
                emitSoundIfEnabled(.headsUp)
            }
            if hudState != updated {
                hudState = updated
                onStateChanged?()
            }
        } else if hudState?.kind == kind {
            hudState = nil
            onStateChanged?()
        }
    }

    // MARK: - Action Handlers

    private func requestStartPomodoro() {
        switch engine.state {
        case .idle, .breakCompletePrompt, .taskCompletePrompt:
            engine.startTask(initialPosition: nil)
        case .runningTask, .onBreak:
            return
        }
    }

    private func startBreakRespectingPreMeeting() {
        if hudState?.kind == .preMeetingBreather,
           let preMeeting = preMeetingBreatherContext(at: clock()) {
            engine.startBreak(duration: min(config.breakDuration, preMeeting.remaining))
        } else {
            engine.startBreak()
        }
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
        hudState = hudBuilder.makeBedtimeHUD(
            secondsPastBedtime: secondsPastBedtime,
            escalationElapsed: 0
        )
        emitSoundIfEnabled(.bedtime)
        onStateChanged?()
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
        postureTracker.silenceForSession(session.id)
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
        } else if hudState?.kind == .deskPositionUndetected {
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
            } else if hudState?.kind == .deskPositionUndetected {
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
        meetingTracker.earlyEndedEventIDs.formUnion(current.eventIDs)
        if activePause?.preset == .untilNextMeetingEnds {
            activePause = nil
            lastPauseDisplayTitle = nil
        }
        meetingTracker.lastObservedActiveMeeting = nil
        meetingTracker.lastMeetingDisplayTitle = nil
        activeAccumulated = 0
        bedtimeShownAt = nil
        if bedtimeSchedule.phase(at: clock()) == .daytime {
            if engine.state == .idle && !isPaused {
                hudState = hudBuilder.makePostMeetingBreatherHUD(
                    endedMeeting: current,
                    nextExpectedPosition: postureSuggestion().position
                )
            }
            onStateChanged?()
        } else {
            onStateChanged?()
            updateBedtimeGuardOnTick()
        }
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

    private func confirmStandingForMeeting() {
        let now = clock()
        if let active = activeMeetingBlock {
            creditStandingForMeeting(blockID: active.id, at: now)
        } else if let next = nextMeetingBlock {
            creditStandingForMeeting(blockID: next.id, at: now)
            if hudState?.kind == .preMeetingBreather {
                meetingTracker.dismissedPreMeetingBreatherBlockID = next.id
                activeAccumulated = 0
                hudState = nil
                onStateChanged?()
            }
        }
    }

    private func creditStandingForMeeting(blockID: String, at timestamp: Date) {
        if postureTracker.creditStandingForMeeting(blockID: blockID, at: timestamp) {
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
        case .untilNextMeetingEnds:
            guard let target = (activeMeetingBlock ?? nextMeetingBlock)?.endDate, target > now else {
                return
            }
            until = target
        }

        let newPause = PauseState(preset: preset, until: until)
        activePause = newPause
        lastPauseDisplayTitle = MenuBarFormatter.pauseMenuBarTitle(for: newPause, remaining: until.timeIntervalSince(now))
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

    private func shouldRunAutomaticDeskChecks() -> Bool {
        isDeskCalibrated() && !isDeskChecksPausedToday && !isInMeeting
    }

    private func setPromptBusy(_ message: String?) {
        guard let current = hudState else { return }
        hudState = hudBuilder.withBusyMessage(message, on: current)
        onStateChanged?()
    }

    private func longestAwaySoFar() -> TimeInterval {
        var current = lastIdleSeconds
        if let sleep = sleepStart {
            current = max(current, sleep.idle + clock().timeIntervalSince(sleep.date))
        }
        return max(longestAway, current)
    }

    private func emitSoundIfEnabled(_ cue: SoundCue) {
        guard preferences.soundsEnabled else { return }
        onEffect?(.playSound(cue))
    }

    private func isAFKForBreakEndNtfy() -> Bool {
        guard config.breakEndNtfyAfkThreshold > 0 else { return true }
        return sleepStart != nil || lastIdleSeconds >= config.breakEndNtfyAfkThreshold
    }

    private func preMeetingBreatherContext(at now: Date) -> (meeting: MeetingBlock, remaining: TimeInterval)? {
        meetingTracker.preMeetingBreatherContext(
            at: now,
            bedtimePhase: bedtimeSchedule.phase(at: now),
            preferences: preferences
        )
    }
}
