import Foundation

public enum PromptKind: Equatable {
    case taskDone
    case breakDone
    case startNag
    case deskPositionCheck(expected: DeskPosition, detected: DeskPosition?)
}

public struct PromptState: Equatable {
    public let kind: PromptKind
    public let awayDuration: TimeInterval?
    public let completedPosition: DeskPosition?
    public let nextExpectedPosition: DeskPosition?
    public let canSaveSample: Bool
    public let busyMessage: String?

    public init(
        kind: PromptKind,
        awayDuration: TimeInterval? = nil,
        completedPosition: DeskPosition? = nil,
        nextExpectedPosition: DeskPosition? = nil,
        canSaveSample: Bool = false,
        busyMessage: String? = nil
    ) {
        self.kind = kind
        self.awayDuration = awayDuration
        self.completedPosition = completedPosition
        self.nextExpectedPosition = nextExpectedPosition
        self.canSaveSample = canSaveSample
        self.busyMessage = busyMessage
    }

    public var isSuggestingSkipBreak: Bool {
        kind == .taskDone && awayDuration != nil
    }
}

public struct MenuBarState: Equatable {
    public let title: String
    public let headerText: String
    public let pomodoroState: PomodoroState
    public let remainingSeconds: TimeInterval?
    public let currentSessionPosition: DeskPosition?
    public let nextExpectedPosition: DeskPosition
    public let canStart: Bool
    public let canStop: Bool
    public let canExtend: Bool
    public let canTakeBreak: Bool
    public let breakActionTitle: String
    public let canOverrideSessionPosition: Bool
}

public enum CoordinatorAction: Equatable {
    case startPomodoro(initialPosition: DeskPosition? = nil)
    case requestStartPomodoro
    case startBreak
    case endBreak
    case stop
    case extend
    case skipBreak
    case primaryHotkey
    case promptPrimary
    case promptSecondary
    case promptDismiss
    case saveSampleAndStart(DeskPosition)
    case overrideCurrentSessionPosition(DeskPosition)
    case appWillTerminate
}

public enum CoordinatorEffect: Equatable {
    case requestDeskCheck(DeskCheckPurpose)
    case saveLastCapturedSample(DeskPosition)
    case reloadHistory
}

public final class PomodoroCoordinator {
    public let config: Config
    private let store: SessionStoring
    private let engine: PomodoroEngine
    private let clock: Clock
    private let deskCheckGateEnabled: Bool
    private let isDeskCalibrated: () -> Bool
    private let isModalDialogShowing: () -> Bool

    private var activeAccumulated: TimeInterval = 0
    private var snoozeUntil: Date = .distantPast
    private var longestAway: TimeInterval = 0
    private var lastIdleSeconds: TimeInterval = 0
    private var sleepStart: (date: Date, idle: TimeInterval)?
    private var pendingPreStartExpectedPosition: DeskPosition?

    public private(set) var promptState: PromptState?
    public private(set) var isCheckingDeskPosition = false

    public var onStateChanged: (() -> Void)?
    public var onEffect: ((CoordinatorEffect) -> Void)?

    public init(
        config: Config,
        store: SessionStoring,
        clock: @escaping Clock = Date.init,
        calendar: Calendar = .current,
        deskCheckGateEnabled: Bool = true,
        isDeskCalibrated: @escaping () -> Bool = { false },
        isModalDialogShowing: @escaping () -> Bool = { false }
    ) {
        self.config = config
        self.store = store
        self.clock = clock
        self.deskCheckGateEnabled = deskCheckGateEnabled
        self.isDeskCalibrated = isDeskCalibrated
        self.isModalDialogShowing = isModalDialogShowing
        self.engine = PomodoroEngine(config: config, store: store, clock: clock, calendar: calendar)

        wireEngine()
    }

    public var state: PomodoroState { engine.state }
    public var currentSession: Session? { engine.currentSession }
    public var sessions: [Session] { store.sessions }
    public var remaining: TimeInterval? { engine.remaining() }

    public func expectedDeskPosition() -> DeskPosition {
        engine.expectedDeskPosition()
    }

    public var menuBarState: MenuBarState {
        let currentState = engine.state
        let remainingSecs = engine.remaining()
        let nextTarget = engine.expectedDeskPosition()
        let currentPos = engine.currentSession?.deskPosition

        let title: String
        let header: String
        let canStart: Bool
        let canStop: Bool
        let canExtend: Bool
        let canTakeBreak: Bool
        let breakActionTitle: String
        let canOverride: Bool

        switch currentState {
        case .idle:
            title = "🍅"
            header = "Idle — next target: \(nextTarget.label)"
            canStart = true
            canStop = false
            canExtend = false
            canTakeBreak = true
            breakActionTitle = "Start Break"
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
            title = "🍅 ✓"
            header = "Pomodoro complete"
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
            title = "☕️ ✓"
            header = "Break finished — next: \(nextTarget.label)"
            canStart = true
            canStop = false
            canExtend = true
            canTakeBreak = false
            breakActionTitle = "Start Break"
            canOverride = false
        }

        return MenuBarState(
            title: title,
            headerText: header,
            pomodoroState: currentState,
            remainingSeconds: remainingSecs,
            currentSessionPosition: currentPos,
            nextExpectedPosition: nextTarget,
            canStart: canStart,
            canStop: canStop,
            canExtend: canExtend,
            canTakeBreak: canTakeBreak,
            breakActionTitle: breakActionTitle,
            canOverrideSessionPosition: canOverride
        )
    }

    public static func formatDuration(_ interval: TimeInterval) -> String {
        let total = Int(ceil(max(0, interval)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    public func tick() {
        engine.tick()
    }

    public func handleActivitySample(idleSeconds: TimeInterval) {
        lastIdleSeconds = idleSeconds
        if case .runningTask = engine.state {
            longestAway = max(longestAway, idleSeconds)
        }

        let shouldNag = engine.state == .idle
            && promptState == nil
            && !isModalDialogShowing()
            && !isCheckingDeskPosition
        guard shouldNag, clock() >= snoozeUntil else {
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
            promptState = PromptState(
                kind: .startNag,
                nextExpectedPosition: engine.expectedDeskPosition()
            )
            onStateChanged?()
        }
    }

    public func handleSleep(idleSeconds: TimeInterval) {
        lastIdleSeconds = idleSeconds
        sleepStart = (clock(), idleSeconds)
    }

    public func handleWake() {
        if let sleep = sleepStart {
            sleepStart = nil
            if case .runningTask = engine.state {
                let away = sleep.idle + clock().timeIntervalSince(sleep.date)
                longestAway = max(longestAway, away)
            }
        }
        tick()
    }

    public func handleAction(_ action: CoordinatorAction) {
        switch action {
        case .startPomodoro(let initialPosition):
            engine.startTask(initialPosition: initialPosition)
        case .requestStartPomodoro:
            requestStartPomodoro()
        case .startBreak:
            engine.startBreak()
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
        case .promptPrimary:
            handlePromptPrimary()
        case .promptSecondary:
            handlePromptSecondary()
        case .promptDismiss:
            handlePromptDismiss()
        case .saveSampleAndStart(let position):
            onEffect?(.saveLastCapturedSample(position))
            engine.startTask(initialPosition: position)
        case .overrideCurrentSessionPosition(let position):
            guard let session = engine.currentSession else { return }
            engine.setDeskPosition(position, for: session.id)
            onEffect?(.reloadHistory)
            onStateChanged?()
        case .appWillTerminate:
            engine.appWillTerminate()
        }
    }

    public func handleDeskDetectionResult(_ result: DeskDetectionOutcome) {
        switch result.purpose {
        case .preStartGate:
            isCheckingDeskPosition = false
            setPromptBusy(nil)
            let expected = pendingPreStartExpectedPosition ?? engine.expectedDeskPosition()
            pendingPreStartExpectedPosition = nil

            guard result.isCalibrated, result.hasCapturedFrame else {
                engine.startTask(initialPosition: nil)
                return
            }

            if result.position == expected {
                engine.startTask(initialPosition: expected)
            } else {
                promptState = PromptState(
                    kind: .deskPositionCheck(expected: expected, detected: result.position),
                    canSaveSample: result.hasCapturedFrame
                )
                onStateChanged?()
            }

        case .sessionStart(let sessionID), .midpoint(let sessionID):
            guard let detected = result.position else { return }
            engine.setDeskPosition(detected, for: sessionID)
            onEffect?(.reloadHistory)
            onStateChanged?()

        case .sessionComplete(let sessionID):
            guard let detected = result.position else { return }
            engine.setDeskPosition(detected, for: sessionID)
            if promptState?.kind == .taskDone {
                let away = longestAwaySoFar()
                promptState = PromptState(
                    kind: .taskDone,
                    awayDuration: away >= config.awayThreshold ? away : nil,
                    completedPosition: detected,
                    nextExpectedPosition: engine.expectedDeskPosition()
                )
            }
            onEffect?(.reloadHistory)
            onStateChanged?()
        }
    }

    private func requestStartPomodoro() {
        switch engine.state {
        case .idle, .breakCompletePrompt, .taskCompletePrompt:
            break
        case .runningTask, .onBreak:
            return
        }
        guard deskCheckGateEnabled else {
            engine.startTask(initialPosition: nil)
            return
        }
        guard !isCheckingDeskPosition else { return }
        isCheckingDeskPosition = true
        pendingPreStartExpectedPosition = engine.expectedDeskPosition()
        if promptState != nil {
            setPromptBusy("📷 Checking desk position…")
        }
        onEffect?(.requestDeskCheck(.preStartGate))
    }

    private func setPromptBusy(_ message: String?) {
        guard let current = promptState else { return }
        promptState = PromptState(
            kind: current.kind,
            awayDuration: current.awayDuration,
            completedPosition: current.completedPosition,
            nextExpectedPosition: current.nextExpectedPosition,
            canSaveSample: current.canSaveSample,
            busyMessage: message
        )
        onStateChanged?()
    }

    private func handlePrimaryHotkey() {
        if case .deskPositionCheck = promptState?.kind {
            requestStartPomodoro()
            return
        }
        if promptState?.isSuggestingSkipBreak == true {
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

    private func handlePromptPrimary() {
        guard let kind = promptState?.kind else { return }
        switch kind {
        case .taskDone:
            engine.startBreak()
        case .breakDone, .startNag, .deskPositionCheck:
            requestStartPomodoro()
        }
    }

    private func handlePromptSecondary() {
        guard let kind = promptState?.kind else { return }
        switch kind {
        case .taskDone, .breakDone:
            engine.extend()
        case .startNag:
            snoozeNag()
            promptState = nil
            onStateChanged?()
        case .deskPositionCheck(let expected, let detected):
            let actual = detected ?? expected.opposite
            engine.startTask(initialPosition: actual)
        }
    }

    private func handlePromptDismiss() {
        guard let kind = promptState?.kind else {
            engine.dismissPrompt()
            return
        }
        switch kind {
        case .taskDone, .breakDone:
            engine.dismissPrompt()
        case .startNag:
            snoozeNag()
            promptState = nil
            onStateChanged?()
        case .deskPositionCheck:
            if engine.state == .taskCompletePrompt || engine.state == .breakCompletePrompt {
                engine.dismissPrompt()
            } else {
                snoozeNag()
                promptState = nil
                onStateChanged?()
            }
        }
    }

    private func snoozeNag() {
        snoozeUntil = clock().addingTimeInterval(config.snoozeDuration)
        activeAccumulated = 0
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
            self.onEffect?(.reloadHistory)
            self.onStateChanged?()
            if session.deskPosition == nil, self.isDeskCalibrated() {
                self.onEffect?(.requestDeskCheck(.sessionStart(session.id)))
            }
        }
        engine.onMidpointReached = { [weak self] session in
            guard let self else { return }
            if self.isDeskCalibrated() {
                self.onEffect?(.requestDeskCheck(.midpoint(session.id)))
            }
        }
        engine.onSessionSealed = { [weak self] _, _ in
            guard let self else { return }
            self.onEffect?(.reloadHistory)
            self.onStateChanged?()
        }
    }

    private func handleEngineStateChange(_ newState: PomodoroState) {
        switch newState {
        case .taskCompletePrompt:
            let away = longestAwaySoFar()
            promptState = PromptState(
                kind: .taskDone,
                awayDuration: away >= config.awayThreshold ? away : nil,
                completedPosition: engine.currentSession?.deskPosition,
                nextExpectedPosition: engine.expectedDeskPosition()
            )
            onEffect?(.reloadHistory)
            onStateChanged?()
            if let sessionID = engine.currentSession?.id, isDeskCalibrated() {
                onEffect?(.requestDeskCheck(.sessionComplete(sessionID)))
            }
            return
        case .breakCompletePrompt:
            promptState = PromptState(
                kind: .breakDone,
                nextExpectedPosition: engine.expectedDeskPosition()
            )
        case .runningTask, .onBreak:
            promptState = nil
            activeAccumulated = 0
        case .idle:
            if promptState?.kind != .startNag,
               case .deskPositionCheck = promptState?.kind {
                // Keep deskPositionCheck open while idle.
            } else if promptState?.kind != .startNag {
                promptState = nil
            }
        }
        onEffect?(.reloadHistory)
        onStateChanged?()
    }
}
