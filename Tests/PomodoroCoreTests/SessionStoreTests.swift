import Foundation
import Testing
import PomodoroCore

@Suite("JSONSessionStore")
struct SessionStoreTests {
    private func makeTempFileURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomodoroCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sessions.json")
    }

    @Test("Persists sessions across reloads, recovers crashed open sessions, and prunes older than 30 days")
    func roundTripRecoveryAndRetentionPruning() throws {
        let fileURL = try makeTempFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let oldDate = now.addingTimeInterval(-31 * 24 * 3600)
        let recentDate = now.addingTimeInterval(-2 * 3600)
        let openDate = now.addingTimeInterval(-10 * 60)

        let oldSession = Session(
            start: oldDate,
            end: oldDate.addingTimeInterval(25 * 60),
            completed: true,
            deskPosition: .sitting
        )
        let recentSession = Session(
            start: recentDate,
            end: recentDate.addingTimeInterval(25 * 60),
            completed: true,
            goal: "Ship core seam",
            goalAchieved: true,
            endComment: "Clean",
            nocodbTaskID: 42,
            taskModeAtStart: true,
            deskPosition: .standing
        )
        let crashedOpenSession = Session(
            start: openDate,
            end: nil,
            completed: true, // even if true on disk, end == nil must be recovered as completed == false
            deskPosition: .sitting
        )

        let writer = JSONSessionStore(fileURL: fileURL, clock: { now })
        writer.append(oldSession)
        writer.append(recentSession)
        writer.append(crashedOpenSession)

        // Reload in a fresh store instance at `now`.
        let reader = JSONSessionStore(fileURL: fileURL, clock: { now })
        #expect(reader.sessions.count == 2)
        #expect(!reader.sessions.contains(where: { $0.id == oldSession.id }))

        let reloadedRecent = try #require(reader.sessions.first(where: { $0.id == recentSession.id }))
        #expect(reloadedRecent == recentSession)

        let reloadedOpen = try #require(reader.sessions.first(where: { $0.id == crashedOpenSession.id }))
        #expect(reloadedOpen.end == nil)
        #expect(reloadedOpen.completed == false)
    }

    @Test("Coordinator persists completed sessions through JSONSessionStore")
    func coordinatorPersistsCompletedSessionToDisk() throws {
        let fileURL = try makeTempFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let clock = VirtualClock(start: Date(timeIntervalSince1970: 1_780_000_000))
        let store = JSONSessionStore(fileURL: fileURL, clock: { clock.now })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60),
            store: store,
            clock: { clock.now },
            calendar: calendar,
            deskCheckGateEnabled: false
        )

        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        coordinator.handleAction(.startBreak)

        let reloaded = JSONSessionStore(fileURL: fileURL, clock: { clock.now })
        #expect(reloaded.sessions.count == 1)
        #expect(reloaded.sessions[0].completed == true)
        #expect(reloaded.sessions[0].deskPosition == .standing)
        #expect(reloaded.sessions[0].end == Date(timeIntervalSince1970: 1_780_000_000 + 25 * 60))
    }
}
