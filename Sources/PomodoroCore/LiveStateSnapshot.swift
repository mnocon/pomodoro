import Foundation

/// Serializable timer state name exported in `state.json`.
public enum LiveTimerState: String, Codable, Equatable {
    case idle
    case runningTask
    case taskCompletePrompt
    case onBreak
    case breakCompletePrompt
}

/// Live state snapshot derived from `PomodoroCoordinator` for external consumers
/// (such as the Stream Deck Neo plugin).
public struct LiveStateSnapshot: Codable, Equatable {
    public let state: LiveTimerState
    public let startedAt: Date?
    public let endDate: Date?
    public let totalSeconds: TimeInterval?
    public let isPaused: Bool
    public let isInMeeting: Bool
    public let updatedAt: Date

    public init(
        state: LiveTimerState,
        startedAt: Date?,
        endDate: Date?,
        totalSeconds: TimeInterval?,
        isPaused: Bool,
        isInMeeting: Bool,
        updatedAt: Date
    ) {
        self.state = state
        self.startedAt = startedAt
        self.endDate = endDate
        self.totalSeconds = totalSeconds
        self.isPaused = isPaused
        self.isInMeeting = isInMeeting
        self.updatedAt = updatedAt
    }

    public static func idle(at now: Date) -> LiveStateSnapshot {
        LiveStateSnapshot(
            state: .idle,
            startedAt: nil,
            endDate: nil,
            totalSeconds: nil,
            isPaused: false,
            isInMeeting: false,
            updatedAt: now
        )
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case startedAt
        case endDate
        case totalSeconds
        case isPaused
        case isInMeeting
        case updatedAt
    }

    /// Always encode optional fields as explicit `null` so external JSON consumers
    /// see a consistent schema in every state.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endDate, forKey: .endDate)
        try container.encode(totalSeconds, forKey: .totalSeconds)
        try container.encode(isPaused, forKey: .isPaused)
        try container.encode(isInMeeting, forKey: .isInMeeting)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// Compares all semantic state fields, ignoring `updatedAt`.
    public func matchesState(of other: LiveStateSnapshot) -> Bool {
        state == other.state
            && startedAt == other.startedAt
            && endDate == other.endDate
            && totalSeconds == other.totalSeconds
            && isPaused == other.isPaused
            && isInMeeting == other.isInMeeting
    }
}

/// Atomically writes `LiveStateSnapshot` as JSON to
/// `~/Library/Application Support/PomodoroBar/state.json` (or an injected path for tests).
/// Skips redundant disk writes on countdown ticks when semantic state has not changed.
public final class LiveStateWriter {
    public let fileURL: URL
    private var lastWrittenSnapshot: LiveStateSnapshot?

    public static func defaultFileURL() -> URL {
        JSONSessionStore.supportDirectory().appendingPathComponent("state.json")
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    @discardableResult
    public func write(_ snapshot: LiveStateSnapshot, force: Bool = false) -> Bool {
        if !force, let previous = lastWrittenSnapshot, previous.matchesState(of: snapshot) {
            return false
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        guard let data = try? encoder.encode(snapshot) else {
            return false
        }

        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            try data.write(to: fileURL, options: .atomic)
            lastWrittenSnapshot = snapshot
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func writeIdle(at date: Date = Date()) -> Bool {
        write(.idle(at: date), force: true)
    }
}
