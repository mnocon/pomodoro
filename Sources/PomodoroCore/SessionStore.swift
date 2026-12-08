import Foundation

public struct Session: Codable, Identifiable, Equatable {
    public let id: UUID
    public let start: Date
    public var end: Date?
    public var completed: Bool
    public var goal: String?
    public var goalAchieved: Bool?
    public var endComment: String?
    /// Legacy NocoDB task ID preserved for sessions.json backwards compatibility.
    public var nocodbTaskID: Int?
    /// Legacy task mode flag preserved for sessions.json backwards compatibility.
    public var taskModeAtStart: Bool?
    /// Desk position (sitting or standing) detected for this pomodoro.
    public var deskPosition: DeskPosition?

    public init(
        id: UUID = UUID(),
        start: Date,
        end: Date? = nil,
        completed: Bool = false,
        goal: String? = nil,
        goalAchieved: Bool? = nil,
        endComment: String? = nil,
        nocodbTaskID: Int? = nil,
        taskModeAtStart: Bool? = nil,
        deskPosition: DeskPosition? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.completed = completed
        self.goal = goal
        self.goalAchieved = goalAchieved
        self.endComment = endComment
        self.nocodbTaskID = nocodbTaskID
        self.taskModeAtStart = taskModeAtStart
        self.deskPosition = deskPosition
    }
}

public protocol SessionStoring: AnyObject {
    var sessions: [Session] { get }
    func append(_ session: Session)
    func update(_ session: Session)
    func setOutcome(id: UUID, achieved: Bool?, comment: String?)
    func remove(id: UUID)
}

public final class InMemorySessionStore: SessionStoring {
    public private(set) var sessions: [Session]

    public init(sessions: [Session] = []) {
        self.sessions = sessions
    }

    public func append(_ session: Session) {
        sessions.append(session)
    }

    public func update(_ session: Session) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[index] = session
    }

    public func setOutcome(id: UUID, achieved: Bool?, comment: String?) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].goalAchieved = achieved
        sessions[index].endComment = comment
    }

    public func remove(id: UUID) {
        sessions.removeAll { $0.id == id }
    }
}

/// Persists pomodoro sessions as JSON in ~/Library/Application Support/PomodoroBar/sessions.json
/// (or at an injected file URL for testing). Prunes sessions older than 30 days on load.
public final class JSONSessionStore: SessionStoring {
    public private(set) var sessions: [Session] = []
    private let fileURL: URL
    private let clock: Clock

    /// ~/Library/Application Support/PomodoroBar, created on demand.
    public static func supportDirectory() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PomodoroBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public init(fileURL: URL? = nil, clock: @escaping Clock = Date.init) {
        self.fileURL = fileURL ?? Self.supportDirectory().appendingPathComponent("sessions.json")
        self.clock = clock
        load()
    }

    public func append(_ session: Session) {
        sessions.append(session)
        save()
    }

    public func update(_ session: Session) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[index] = session
        save()
    }

    public func setOutcome(id: UUID, achieved: Bool?, comment: String?) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].goalAchieved = achieved
        sessions[index].endComment = comment
        save()
    }

    public func remove(id: UUID) {
        sessions.removeAll { $0.id == id }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded = (try? decoder.decode([Session].self, from: data)) ?? []

        // A session left open by a crash can never complete — mark it abandoned.
        for index in loaded.indices where loaded[index].end == nil {
            loaded[index].completed = false
        }
        let cutoff = clock().addingTimeInterval(-30 * 24 * 3600)
        sessions = loaded.filter { $0.start >= cutoff }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sessions) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

public typealias SessionStore = JSONSessionStore
