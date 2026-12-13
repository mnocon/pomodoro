import Foundation
import Testing
import PomodoroCore

@Suite("LiveStateSnapshot")
struct LiveStateSnapshotTests {
    @Test("Coordinator liveStateSnapshot accurately reflects all timer states, extensions, pause, meeting, and termination")
    func snapshotReflectsAllStatesAndExtensions() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        // Initial idle
        let idle = coordinator.liveStateSnapshot
        #expect(idle.state == .idle)
        #expect(idle.startedAt == nil)
        #expect(idle.endDate == nil)
        #expect(idle.totalSeconds == nil)
        #expect(idle.isPaused == false)
        #expect(idle.isInMeeting == false)
        #expect(idle.updatedAt == makeDate(hour: 9, minute: 0))

        // Running task (25m)
        coordinator.handleAction(.requestStartPomodoro)
        let running = coordinator.liveStateSnapshot
        #expect(running.state == .runningTask)
        #expect(running.startedAt == makeDate(hour: 9, minute: 0))
        #expect(running.endDate == makeDate(hour: 9, minute: 25))
        #expect(running.totalSeconds == 1500.0)
        #expect(running.isPaused == false)
        #expect(running.isInMeeting == false)

        // Extend active task (+5m -> 30m total)
        clock.advance(by: 10 * 60)
        coordinator.handleAction(.extend)
        let extendedTask = coordinator.liveStateSnapshot
        #expect(extendedTask.state == .runningTask)
        #expect(extendedTask.startedAt == makeDate(hour: 9, minute: 0))
        #expect(extendedTask.endDate == makeDate(hour: 9, minute: 30))
        #expect(extendedTask.totalSeconds == 1800.0)
        #expect(extendedTask.updatedAt == makeDate(hour: 9, minute: 10))

        // Complete task -> taskCompletePrompt
        clock.advance(by: 20 * 60)
        coordinator.tick()
        let taskComplete = coordinator.liveStateSnapshot
        #expect(taskComplete.state == .taskCompletePrompt)
        #expect(taskComplete.startedAt == nil)
        #expect(taskComplete.endDate == nil)
        #expect(taskComplete.totalSeconds == nil)

        // Extend from taskCompletePrompt after 2m overtime -> runningTask with full elapsed + remaining duration
        clock.advance(by: 2 * 60)
        coordinator.handleAction(.extend)
        let reopenedTask = coordinator.liveStateSnapshot
        #expect(reopenedTask.state == .runningTask)
        #expect(reopenedTask.startedAt == makeDate(hour: 9, minute: 0))
        #expect(reopenedTask.endDate == makeDate(hour: 9, minute: 37))
        #expect(reopenedTask.totalSeconds == 2220.0)

        // Complete again, then start 5m break
        clock.advance(by: 5 * 60)
        coordinator.tick()
        coordinator.handleAction(.startBreak)
        let onBreak = coordinator.liveStateSnapshot
        #expect(onBreak.state == .onBreak)
        #expect(onBreak.startedAt == makeDate(hour: 9, minute: 37))
        #expect(onBreak.endDate == makeDate(hour: 9, minute: 42))
        #expect(onBreak.totalSeconds == 300.0)

        // Extend active break (+5m -> 10m total)
        clock.advance(by: 2 * 60)
        coordinator.handleAction(.extend)
        let extendedBreak = coordinator.liveStateSnapshot
        #expect(extendedBreak.state == .onBreak)
        #expect(extendedBreak.startedAt == makeDate(hour: 9, minute: 37))
        #expect(extendedBreak.endDate == makeDate(hour: 9, minute: 47))
        #expect(extendedBreak.totalSeconds == 600.0)

        // Finish break -> breakCompletePrompt
        clock.advance(by: 8 * 60)
        coordinator.tick()
        let breakComplete = coordinator.liveStateSnapshot
        #expect(breakComplete.state == .breakCompletePrompt)
        #expect(breakComplete.startedAt == nil)
        #expect(breakComplete.endDate == nil)
        #expect(breakComplete.totalSeconds == nil)

        // Extend from breakCompletePrompt after 1m overtime -> onBreak
        clock.advance(by: 1 * 60)
        coordinator.handleAction(.extend)
        let reopenedBreak = coordinator.liveStateSnapshot
        #expect(reopenedBreak.state == .onBreak)
        #expect(reopenedBreak.startedAt == makeDate(hour: 9, minute: 37))
        #expect(reopenedBreak.endDate == makeDate(hour: 9, minute: 53))
        #expect(reopenedBreak.totalSeconds == 960.0)

        // End break -> idle
        coordinator.handleAction(.endBreak)
        #expect(coordinator.liveStateSnapshot.state == .idle)
        #expect(coordinator.liveStateSnapshot.startedAt == nil)
        #expect(coordinator.liveStateSnapshot.endDate == nil)
        #expect(coordinator.liveStateSnapshot.totalSeconds == nil)

        // Nag-pause while idle
        coordinator.handleAction(.pause(.minutes(30)))
        #expect(coordinator.liveStateSnapshot.state == .idle)
        #expect(coordinator.liveStateSnapshot.isPaused == true)

        coordinator.handleAction(.resume)
        #expect(coordinator.liveStateSnapshot.isPaused == false)

        // Active calendar meeting while idle
        let workCal = CalendarInfo(id: "work", title: "Work", sourceTitle: "Google", isEnabledByDefault: true)
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Standup",
            startDate: makeDate(hour: 9, minute: 45),
            endDate: makeDate(hour: 10, minute: 15),
            calendarID: "work",
            isAllDay: false,
            availability: .busy,
            selfAttendeeStatus: .accepted
        )
        coordinator.updateCalendarSnapshot(authorizationStatus: .authorized, calendars: [workCal], events: [meeting])
        #expect(coordinator.liveStateSnapshot.state == .idle)
        #expect(coordinator.liveStateSnapshot.isInMeeting == true)

        coordinator.handleAction(.endMeetingEarly)
        #expect(coordinator.liveStateSnapshot.isInMeeting == false)

        // appWillTerminate while running reports idle snapshot
        coordinator.handleAction(.requestStartPomodoro)
        #expect(coordinator.liveStateSnapshot.state == .runningTask)
        coordinator.handleAction(.appWillTerminate)
        let terminated = coordinator.liveStateSnapshot
        #expect(terminated.state == .idle)
        #expect(terminated.startedAt == nil)
        #expect(terminated.endDate == nil)
        #expect(terminated.totalSeconds == nil)
        #expect(terminated.isPaused == false)
        #expect(terminated.isInMeeting == false)
    }

    @Test("LiveStateWriter writes atomic ISO-8601 JSON with explicit nulls, deduplicates unchanged ticks, and marks idle on termination")
    func atomicFileWritesSchemaDeduplicationAndTermination() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomodoroLiveStateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("state.json")
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock)
        let writer = LiveStateWriter(fileURL: fileURL)

        coordinator.onStateChanged = {
            writer.write(coordinator.liveStateSnapshot)
        }

        // Initial idle write
        #expect(writer.write(coordinator.liveStateSnapshot) == true)

        func readJSONObject() throws -> [String: Any] {
            let data = try Data(contentsOf: fileURL)
            let parsed = try JSONSerialization.jsonObject(with: data, options: [])
            return try #require(parsed as? [String: Any])
        }

        let initialJSON = try readJSONObject()
        #expect(Set(initialJSON.keys) == Set([
            "state", "startedAt", "endDate", "totalSeconds", "isPaused", "isInMeeting", "updatedAt"
        ]))
        #expect(initialJSON["state"] as? String == "idle")
        #expect(initialJSON["startedAt"] is NSNull)
        #expect(initialJSON["endDate"] is NSNull)
        #expect(initialJSON["totalSeconds"] is NSNull)
        #expect(initialJSON["isPaused"] as? Bool == false)
        #expect(initialJSON["isInMeeting"] as? Bool == false)
        #expect(initialJSON["updatedAt"] as? String == "2026-05-10T09:00:00Z")

        // Start task -> writes runningTask snapshot
        coordinator.handleAction(.requestStartPomodoro)
        let runningJSON = try readJSONObject()
        #expect(runningJSON["state"] as? String == "runningTask")
        #expect(runningJSON["startedAt"] as? String == "2026-05-10T09:00:00Z")
        #expect(runningJSON["endDate"] as? String == "2026-05-10T09:25:00Z")
        #expect((runningJSON["totalSeconds"] as? NSNumber)?.doubleValue == 1500.0)
        #expect(runningJSON["updatedAt"] as? String == "2026-05-10T09:00:00Z")

        // Regular countdown tick does not rewrite file when semantic state is unchanged
        clock.advance(by: 10)
        coordinator.tick()
        let afterTickJSON = try readJSONObject()
        #expect(afterTickJSON["updatedAt"] as? String == "2026-05-10T09:00:00Z")

        // Extending changes endDate & totalSeconds -> rewrites atomically
        coordinator.handleAction(.extend)
        let extendedJSON = try readJSONObject()
        #expect(extendedJSON["state"] as? String == "runningTask")
        #expect(extendedJSON["startedAt"] as? String == "2026-05-10T09:00:00Z")
        #expect(extendedJSON["endDate"] as? String == "2026-05-10T09:30:00Z")
        #expect((extendedJSON["totalSeconds"] as? NSNumber)?.doubleValue == 1800.0)
        #expect(extendedJSON["updatedAt"] as? String == "2026-05-10T09:00:10Z")

        // Clean termination marks idle on disk
        clock.advance(by: 5)
        coordinator.handleAction(.appWillTerminate)
        #expect(writer.writeIdle(at: clock.now) == true)

        let terminatedJSON = try readJSONObject()
        #expect(terminatedJSON["state"] as? String == "idle")
        #expect(terminatedJSON["startedAt"] is NSNull)
        #expect(terminatedJSON["endDate"] is NSNull)
        #expect(terminatedJSON["totalSeconds"] is NSNull)
        #expect(terminatedJSON["isPaused"] as? Bool == false)
        #expect(terminatedJSON["isInMeeting"] as? Bool == false)
        #expect(terminatedJSON["updatedAt"] as? String == "2026-05-10T09:00:15Z")

        // Atomic write leaves no leftover temp files in directory
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(dirContents == ["state.json"])

        // Round-trip decode with JSONDecoder(.iso8601)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LiveStateSnapshot.self, from: Data(contentsOf: fileURL))
        #expect(decoded == .idle(at: makeDate(hour: 9, minute: 0, second: 15)))
    }
}
