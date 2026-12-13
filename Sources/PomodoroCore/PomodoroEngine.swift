import Foundation

public typealias Clock = () -> Date

public enum PomodoroState: Equatable {
    case idle
    case runningTask(endDate: Date)
    case taskCompletePrompt
    case onBreak(endDate: Date)
    case breakCompletePrompt
}

/// Pure timer/session state machine driven deterministically by `clock()` and `tick()`.
public final class PomodoroEngine {
    private let config: Config
    private let store: SessionStoring
    private let clock: Clock

    public private(set) var currentSession: Session?
    public private(set) var overtimeStartDate: Date?
    public private(set) var currentIntervalStartDate: Date?
    private var currentTaskDuration: TimeInterval?
    private var pendingFinish: Date?
    private var midpointCheckedSessionID: UUID?

    public private(set) var state: PomodoroState = .idle {
        didSet { onStateChanged?(state) }
    }

    public var onStateChanged: ((PomodoroState) -> Void)?
    public var onTick: (() -> Void)?
    public var onSessionStarted: ((Session) -> Void)?
    public var onMidpointReached: ((Session) -> Void)?
    public var onSessionSealed: ((Session, _ interactive: Bool) -> Void)?
    public var resolveCompletedFinishDate: ((_ scheduledFinish: Date, _ now: Date) -> Date)?

    public init(
        config: Config,
        store: SessionStoring,
        clock: @escaping Clock = Date.init
    ) {
        self.config = config
        self.store = store
        self.clock = clock
    }

    public func startTask(initialPosition: DeskPosition? = nil, duration: TimeInterval? = nil) {
        switch state {
        case .idle, .breakCompletePrompt:
            beginTask(initialPosition: initialPosition, duration: duration)
        case .taskCompletePrompt:
            sealSession(completed: true)
            beginTask(initialPosition: initialPosition, duration: duration)
        case .runningTask, .onBreak:
            break
        }
    }

    public func startBreak(duration: TimeInterval? = nil) {
        let length = duration ?? config.breakDuration
        switch state {
        case .taskCompletePrompt:
            sealSession(completed: true)
            let now = clock()
            overtimeStartDate = nil
            currentIntervalStartDate = now
            state = .onBreak(endDate: now.addingTimeInterval(length))
        case .idle:
            let now = clock()
            overtimeStartDate = nil
            currentIntervalStartDate = now
            state = .onBreak(endDate: now.addingTimeInterval(length))
        default:
            break
        }
    }

    public func stop() {
        switch state {
        case .runningTask:
            sealSession(completed: false)
            currentIntervalStartDate = nil
            state = .idle
        case .onBreak, .breakCompletePrompt:
            overtimeStartDate = nil
            currentIntervalStartDate = nil
            state = .idle
        case .taskCompletePrompt:
            sealSession(completed: true)
            overtimeStartDate = nil
            currentIntervalStartDate = nil
            state = .idle
        case .idle:
            break
        }
    }

    /// Completes and saves the currently running pomodoro cleanly at the current clock time
    /// without entering `.taskCompletePrompt` (used for Wrap & Take Break and meeting auto-complete).
    public func completeCurrentTask() {
        guard case .runningTask = state else { return }
        sealSession(completed: true)
        overtimeStartDate = nil
        currentIntervalStartDate = nil
        state = .idle
    }

    public func extend() {
        let increment = config.extendIncrement
        switch state {
        case .runningTask(let end):
            state = .runningTask(endDate: end.addingTimeInterval(increment))
        case .onBreak(let end):
            state = .onBreak(endDate: end.addingTimeInterval(increment))
        case .taskCompletePrompt:
            let now = clock()
            pendingFinish = nil
            overtimeStartDate = nil
            if currentIntervalStartDate == nil {
                currentIntervalStartDate = currentSession?.start ?? now
            }
            state = .runningTask(endDate: now.addingTimeInterval(increment))
        case .breakCompletePrompt:
            let now = clock()
            overtimeStartDate = nil
            if currentIntervalStartDate == nil {
                currentIntervalStartDate = now
            }
            state = .onBreak(endDate: now.addingTimeInterval(increment))
        case .idle:
            break
        }
    }

    public func dismissPrompt() {
        switch state {
        case .taskCompletePrompt:
            sealSession(completed: true)
            overtimeStartDate = nil
            currentIntervalStartDate = nil
            state = .idle
        case .breakCompletePrompt:
            overtimeStartDate = nil
            currentIntervalStartDate = nil
            state = .idle
        default:
            break
        }
    }

    public func appWillTerminate() {
        switch state {
        case .runningTask:
            sealSession(completed: false, interactive: false)
        case .taskCompletePrompt:
            sealSession(completed: true, interactive: false)
        default:
            break
        }
        currentIntervalStartDate = nil
    }

    public func setDeskPosition(_ position: DeskPosition, for id: UUID) {
        if var session = currentSession, session.id == id {
            session.deskPosition = position
            currentSession = session
            store.update(session)
        } else if var sealed = store.sessions.first(where: { $0.id == id }) {
            sealed.deskPosition = position
            store.update(sealed)
        }
    }

    public func tick() {
        let now = clock()
        switch state {
        case .runningTask(let end):
            if end.timeIntervalSince(now) <= 0 {
                pendingFinish = end
                overtimeStartDate = end
                state = .taskCompletePrompt
            } else {
                let midpointDuration = (currentTaskDuration ?? config.taskDuration) / 2
                if let session = currentSession,
                   midpointCheckedSessionID != session.id,
                   now.timeIntervalSince(session.start) >= midpointDuration {
                    midpointCheckedSessionID = session.id
                    onMidpointReached?(session)
                }
                onTick?()
            }
        case .onBreak(let end):
            if end.timeIntervalSince(now) <= 0 {
                overtimeStartDate = end
                state = .breakCompletePrompt
            } else {
                onTick?()
            }
        case .taskCompletePrompt, .breakCompletePrompt:
            onTick?()
        case .idle:
            break
        }
    }

    public func remaining() -> TimeInterval? {
        let now = clock()
        switch state {
        case .runningTask(let end), .onBreak(let end):
            return max(0, end.timeIntervalSince(now))
        default:
            return nil
        }
    }

    public func overtime() -> TimeInterval? {
        guard let start = overtimeStartDate else { return nil }
        switch state {
        case .taskCompletePrompt, .breakCompletePrompt:
            return max(0, clock().timeIntervalSince(start))
        default:
            return nil
        }
    }

    private func beginTask(initialPosition: DeskPosition? = nil, duration: TimeInterval? = nil) {
        let now = clock()
        let length = duration ?? config.taskDuration
        overtimeStartDate = nil
        let session = Session(
            id: UUID(),
            start: now,
            end: nil,
            completed: false,
            goal: nil,
            goalAchieved: nil,
            endComment: nil,
            nocodbTaskID: nil,
            taskModeAtStart: false,
            deskPosition: initialPosition
        )
        currentSession = session
        currentIntervalStartDate = now
        currentTaskDuration = length
        midpointCheckedSessionID = nil
        store.append(session)
        state = .runningTask(endDate: now.addingTimeInterval(length))
        onSessionStarted?(session)
    }

    private func sealSession(completed: Bool, interactive: Bool = true) {
        guard var session = currentSession else { return }
        let now = clock()
        if completed {
            if let scheduled = pendingFinish {
                session.end = resolveCompletedFinishDate?(scheduled, now) ?? scheduled
            } else {
                session.end = now
            }
        } else {
            session.end = now
        }
        session.completed = completed
        store.update(session)
        currentSession = nil
        currentTaskDuration = nil
        pendingFinish = nil
        midpointCheckedSessionID = nil
        onSessionSealed?(session, interactive)
    }
}
