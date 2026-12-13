import Foundation
import Testing
import PomodoroCore

@Suite("Ntfy")
struct NtfyTests {
    @Test("NtfyConfig generates random marek-pomodoro-<hex> topics, persists to disk, reloads without overwriting, and builds publishURL")
    func ntfyConfigPersistenceAndTopicGeneration() throws {
        let topic1 = NtfyConfig.generateTopic()
        let topic2 = NtfyConfig.generateTopic()
        #expect(topic1.hasPrefix("marek-pomodoro-"))
        #expect(topic1.count == "marek-pomodoro-".count + 12)
        #expect(topic1 != topic2)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pomodorobar-ntfy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent(NtfyConfig.fileName)

        // Missing file -> creates ntfy.json with generated topic.
        let created = try #require(NtfyConfig.loadOrCreate(at: fileURL, topicGenerator: { "marek-pomodoro-abc123def456" }))
        #expect(created == NtfyConfig(serverURL: "https://ntfy.sh", topic: "marek-pomodoro-abc123def456", enabled: true))
        #expect(created.publishURL?.absoluteString == "https://ntfy.sh/marek-pomodoro-abc123def456")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        // Existing file -> reloads persisted topic instead of generating a new one.
        let reloaded = try #require(NtfyConfig.loadOrCreate(at: fileURL, topicGenerator: { "marek-pomodoro-shouldnotuse" }))
        #expect(reloaded == created)

        // Malformed JSON -> returns nil and preserves the file intact.
        let invalidPayload = "{ not valid json"
        try invalidPayload.write(to: fileURL, atomically: true, encoding: .utf8)
        #expect(NtfyConfig.loadOrCreate(at: fileURL) == nil)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == invalidPayload)

        // Empty topic or serverURL -> nil publishURL.
        #expect(NtfyConfig(serverURL: "https://ntfy.sh", topic: "   ").publishURL == nil)
        #expect(NtfyConfig(serverURL: "", topic: "marek-pomodoro-abc123").publishURL == nil)
    }

    @Test("Config provides AFK threshold and timeout defaults and loads UserDefaults overrides")
    func configNtfyDefaultsAndOverrides() throws {
        let defaults = Config()
        #expect(defaults.breakEndNtfyAfkThreshold == 30)
        #expect(defaults.ntfyTimeout == 5)

        let suiteName = "dev.marek.pomodorobar.tests.ntfy.\(UUID().uuidString)"
        let ud = try #require(UserDefaults(suiteName: suiteName))
        defer { ud.removePersistentDomain(forName: suiteName) }

        ud.set(45.0, forKey: "breakEndNtfyAfkSeconds")
        ud.set(8.0, forKey: "ntfyTimeoutSeconds")
        let loaded = Config.load(from: ud)
        #expect(loaded.breakEndNtfyAfkThreshold == 45)
        #expect(loaded.ntfyTimeout == 8)
    }

    @Test("Break completion emits high-priority ntfy notification with next desk posture only when AFK, even if sounds are muted")
    func breakEndEmitsNtfyOnlyWhenAFK() throws {
        let clock = VirtualClock(start: makeDate(hour: 10, minute: 0))
        let prefs = InMemoryPreferencesStore(soundsEnabled: false)
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, breakEndNtfyAfkThreshold: 30),
            preferences: prefs
        )
        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Complete a sitting pomodoro so next expected posture is Standing.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)

        // Start break and stay active at the computer (idle < 30s) -> NO ntfy notification.
        coordinator.handleAction(.startBreak)
        clock.advance(by: 4 * 60)
        coordinator.handleActivitySample(idleSeconds: 10)
        clock.advance(by: 60)
        coordinator.tick()

        #expect(coordinator.state == .breakCompletePrompt)
        let activeNtfy = effects.compactMap { effect -> NtfyNotification? in
            if case .sendNtfyNotification(let n) = effect { return n }
            return nil
        }
        #expect(activeNtfy.isEmpty)

        // Extend break (+5m), then walk away (idle >= 30s) -> high-priority ntfy fires with Standing posture,
        // even though sounds are muted.
        effects.removeAll()
        coordinator.handleAction(.extend)
        clock.advance(by: 4 * 60)
        coordinator.handleActivitySample(idleSeconds: 240)
        clock.advance(by: 60)
        coordinator.tick()

        #expect(coordinator.state == .breakCompletePrompt)
        let afkNtfy = effects.compactMap { effect -> NtfyNotification? in
            if case .sendNtfyNotification(let n) = effect { return n }
            return nil
        }
        #expect(afkNtfy == [
            NtfyNotification(
                title: "Break's over",
                message: "Time to get back — next pomodoro: 🧍 Standing",
                priority: 4,
                tags: ["tomato"]
            )
        ])
        #expect(!effects.contains(.playSound(.breakComplete)))
    }

    @Test("Break ending during an active meeting or past bedtime suppresses ntfy even when AFK")
    func breakEndSuppressesNtfyInMeetingOrPastBedtime() throws {
        // 1. Break ending past 22:30 bedtime while AFK -> no ntfy.
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 27))
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(breakDuration: 5 * 60, breakEndNtfyAfkThreshold: 30)
        )
        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleAction(.startBreak)
        coordinator.handleActivitySample(idleSeconds: 120)
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 32)
        coordinator.tick()

        #expect(coordinator.state == .idle)
        let bedtimeNtfy = effects.filter {
            if case .sendNtfyNotification = $0 { return true }
            return false
        }
        #expect(bedtimeNtfy.isEmpty)

        // 2. Break ending during an active meeting while AFK -> no ntfy.
        effects.removeAll()
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 10, minute: 57)
        let cal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Standup",
            startDate: makeDate(year: 2026, month: 5, day: 12, hour: 11, minute: 0),
            endDate: makeDate(year: 2026, month: 5, day: 12, hour: 11, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [cal], events: [meeting])
        coordinator.handleAction(.startBreak)
        coordinator.handleActivitySample(idleSeconds: 120)
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 11, minute: 2)
        coordinator.tick()

        let meetingNtfy = effects.filter {
            if case .sendNtfyNotification = $0 { return true }
            return false
        }
        #expect(meetingNtfy.isEmpty)
    }
}
