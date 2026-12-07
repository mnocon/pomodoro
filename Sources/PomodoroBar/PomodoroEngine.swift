import Foundation

enum PomodoroState: Equatable {
    case idle
    case runningTask(endDate: Date)
    case taskCompletePrompt
    case onBreak(endDate: Date)
    case breakCompletePrompt
}

/// Single source of truth for the pomodoro lifecycle. All UI observes it
/// through the three callbacks; all user actions funnel into its methods.
final class PomodoroEngine {
    private let config: Config
    private let store: SessionStore
    private var timer: Timer?

    /// The in-flight work session; created at task start, sealed (end +
    /// completed written) when the task lifecycle truly ends. Extensions
    /// keep it open.
    private(set) var currentSession: Session?

    /// When a task's timer expires we remember the scheduled end so that a
    /// Mac that slept through it still records the true finish time.
    private var pendingFinish: Date?
    /// Tracks whether the mid-session desk position check has already fired
    /// for the current session.
    private var midpointCheckedSessionID: UUID?

    private(set) var state: PomodoroState = .idle {
        didSet { stateDidChange() }
    }

    var onStateChanged: ((PomodoroState) -> Void)?
    var onTick: (() -> Void)?
    /// Fired when a new session is created (not on extensions).
    var onSessionStarted: ((Session) -> Void)?
    /// Fired once halfway through a running task so the desk position can be re-checked.
    var onMidpointReached: ((Session) -> Void)?
    /// `interactive` is false when sealing during app termination, where no
    /// follow-up dialog can be shown.
    var onSessionSealed: ((Session, _ interactive: Bool) -> Void)?
    /// Whether task mode is active right now; recorded on every new session.
    var isTaskModeActive: (() -> Bool)?

    init(config: Config, store: SessionStore) {
        self.config = config
        self.store = store
    }

    // MARK: - Actions

    func startTask(initialPosition: DeskPosition? = nil) {
        switch state {
        case .idle, .breakCompletePrompt:
            beginTask(initialPosition: initialPosition)
        case .taskCompletePrompt:
            sealSession(completed: true)
            beginTask(initialPosition: initialPosition)
        case .runningTask, .onBreak:
            break
        }
    }

    func startBreak() {
        switch state {
        case .taskCompletePrompt:
            sealSession(completed: true)
            state = .onBreak(endDate: Date().addingTimeInterval(config.breakDuration))
        case .idle:
            state = .onBreak(endDate: Date().addingTimeInterval(config.breakDuration))
        default:
            break
        }
    }

    /// Stop whatever is running: abandon a task, end a break, close a prompt.
    func stop() {
        switch state {
        case .runningTask:
            sealSession(completed: false)
            state = .idle
        case .onBreak, .breakCompletePrompt:
            state = .idle
        case .taskCompletePrompt:
            sealSession(completed: true)
            state = .idle
        case .idle:
            break
        }
    }

    /// Extend the current task/break, or reopen one from its completion prompt.
    func extend() {
        let increment = config.extendIncrement
        switch state {
        case .runningTask(let end):
            state = .runningTask(endDate: end.addingTimeInterval(increment))
        case .onBreak(let end):
            state = .onBreak(endDate: end.addingTimeInterval(increment))
        case .taskCompletePrompt:
            pendingFinish = nil
            state = .runningTask(endDate: Date().addingTimeInterval(increment))
        case .breakCompletePrompt:
            state = .onBreak(endDate: Date().addingTimeInterval(increment))
        case .idle:
            break
        }
    }

    /// Esc on a completion prompt: acknowledge it and go idle.
    func dismissPrompt() {
        switch state {
        case .taskCompletePrompt:
            sealSession(completed: true)
            state = .idle
        case .breakCompletePrompt:
            state = .idle
        default:
            break
        }
    }

    /// Context-aware global hotkey: always advances to the next focus state.
    func hotkeyPressed() {
        switch state {
        case .idle:
            startTask()
        case .taskCompletePrompt:
            startBreak()
        case .breakCompletePrompt:
            startTask()
        case .runningTask, .onBreak:
            break
        }
    }

    func appWillTerminate() {
        switch state {
        case .runningTask:
            sealSession(completed: false, interactive: false)
        case .taskCompletePrompt:
            sealSession(completed: true, interactive: false)
        default:
            break
        }
    }

    /// Attach a goal to a session. Normally it is the in-flight one, but the
    /// session may have been sealed while the goal dialog was still open.
    func setGoal(_ goal: String?, for id: UUID) {
        let trimmed = goal?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty == false) ? trimmed : nil
        if var session = currentSession, session.id == id {
            // Must live on the engine's copy too, or sealSession would
            // overwrite the stored goal with nil.
            session.goal = value
            currentSession = session
            store.update(session)
        } else if value != nil, var sealed = store.sessions.first(where: { $0.id == id }) {
            sealed.goal = value
            store.update(sealed)
        }
    }

    /// Attach the picked NocoDB task to a session, mirroring `setGoal`: the
    /// task's title doubles as the session goal so History renders unchanged.
    func setTask(_ task: NocoDBTask, for id: UUID) {
        if var session = currentSession, session.id == id {
            session.nocodbTaskID = task.id
            session.goal = task.title
            currentSession = session
            store.update(session)
        } else if var sealed = store.sessions.first(where: { $0.id == id }) {
            sealed.nocodbTaskID = task.id
            sealed.goal = task.title
            store.update(sealed)
        }
    }

    /// Record or update the desk position for a session (in-flight or already sealed).
    func setDeskPosition(_ position: DeskPosition, for id: UUID) {
        if var session = currentSession, session.id == id {
            session.deskPosition = position
            currentSession = session
            store.update(session)
        } else if var sealed = store.sessions.first(where: { $0.id == id }) {
            sealed.deskPosition = position
            store.update(sealed)
        }
    }

    /// Expected desk position for the next pomodoro:
    /// - First pomodoro of the logical day (after `config.dayStartHour`, 6 AM) starts `.sitting`.
    /// - Every subsequent pomodoro today alternates from the most recent recorded position today.
    func expectedDeskPosition(now: Date = Date()) -> DeskPosition {
        let runningID: UUID? = {
            if case .runningTask = state { return currentSession?.id }
            return nil
        }()
        let todaySessions = store.sessions
            .filter {
                $0.id != runningID &&
                Calendar.current.isDateInLogicalToday($0.start, now: now, dayStartHour: config.dayStartHour)
            }
            .sorted { $0.start < $1.start }

        if let lastPosition = todaySessions.compactMap(\.deskPosition).last {
            return lastPosition.opposite
        }
        return .sitting
    }

    /// The task dialog was cancelled (or could not be answered): the session
    /// never really started, so discard it rather than record a stub.
    func abortSession(id: UUID) {
        guard let session = currentSession, session.id == id else { return }
        currentSession = nil
        pendingFinish = nil
        midpointCheckedSessionID = nil
        store.remove(id: session.id)
        state = .idle
    }

    /// Force an immediate timer evaluation (used after wake from sleep).
    func forceTick() {
        tick()
    }

    func remaining() -> TimeInterval? {
        switch state {
        case .runningTask(let end), .onBreak(let end):
            return max(0, end.timeIntervalSinceNow)
        default:
            return nil
        }
    }

    // MARK: - Internals

    private func beginTask(initialPosition: DeskPosition? = nil) {
        let session = Session(id: UUID(), start: Date(), end: nil, completed: false,
                              goal: nil, goalAchieved: nil, endComment: nil,
                              nocodbTaskID: nil,
                              taskModeAtStart: isTaskModeActive?() ?? false,
                              deskPosition: initialPosition)
        currentSession = session
        midpointCheckedSessionID = nil
        store.append(session)
        state = .runningTask(endDate: Date().addingTimeInterval(config.taskDuration))
        onSessionStarted?(session)
    }

    private func sealSession(completed: Bool, interactive: Bool = true) {
        guard var session = currentSession else { return }
        session.end = completed ? (pendingFinish ?? Date()) : Date()
        session.completed = completed
        store.update(session)
        currentSession = nil
        pendingFinish = nil
        midpointCheckedSessionID = nil
        onSessionSealed?(session, interactive)
    }

    private func stateDidChange() {
        switch state {
        case .runningTask, .onBreak:
            startTimerIfNeeded()
        default:
            timer?.invalidate()
            timer = nil
        }
        onStateChanged?(state)
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // .common mode so the countdown keeps ticking while the status menu is open.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        switch state {
        case .runningTask(let end):
            if end.timeIntervalSinceNow <= 0 {
                pendingFinish = end
                state = .taskCompletePrompt
            } else {
                if let session = currentSession,
                   midpointCheckedSessionID != session.id,
                   Date().timeIntervalSince(session.start) >= config.taskDuration / 2 {
                    midpointCheckedSessionID = session.id
                    onMidpointReached?(session)
                }
                onTick?()
            }
        case .onBreak(let end):
            if end.timeIntervalSinceNow <= 0 {
                state = .breakCompletePrompt
            } else {
                onTick?()
            }
        default:
            break
        }
    }
}
