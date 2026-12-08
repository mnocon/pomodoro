import Foundation
import Testing
import PomodoroCore

final class VirtualClock {
    var now: Date

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.now = start
    }

    func advance(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

@Suite("PomodoroCoordinator")
struct PomodoroCoordinatorTests {
    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func makeDate(
        year: Int = 2026,
        month: Int = 5,
        day: Int = 10,
        hour: Int = 9,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        let components = DateComponents(
            calendar: makeCalendar(),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        )
        return components.date!
    }

    private func makeCoordinator(
        clock: VirtualClock,
        config: Config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, extendIncrement: 5 * 60),
        store: SessionStoring = InMemorySessionStore(),
        deskCheckGateEnabled: Bool = false
    ) -> PomodoroCoordinator {
        PomodoroCoordinator(
            config: config,
            store: store,
            clock: { clock.now },
            calendar: makeCalendar(),
            deskCheckGateEnabled: deskCheckGateEnabled
        )
    }

    @Test("Starting a pomodoro counts down and completes into task-done prompt")
    func startPomodoroCountsDownAndCompletesIntoPrompt() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        #expect(coordinator.state == .idle)
        #expect(coordinator.menuBarState.title == "🍅")
        #expect(coordinator.promptState == nil)

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))

        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 25)))
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.currentSession?.deskPosition == .sitting)
        #expect(coordinator.currentSession?.completed == false)
        #expect(coordinator.currentSession?.end == nil)
        #expect(coordinator.menuBarState.title == "🍅 25:00")

        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(coordinator.menuBarState.title == "🍅 15:00")
        #expect(coordinator.promptState == nil)

        clock.advance(by: 15 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.menuBarState.title == "🍅 ✓")
        #expect(coordinator.promptState?.kind == .taskDone)
        #expect(coordinator.promptState?.completedPosition == .sitting)
        #expect(coordinator.promptState?.nextExpectedPosition == .standing)
    }

    @Test("Starting a break seals completed pomodoro with scheduled finish time and counts down to break-done")
    func startBreakSealsCompletedSessionAndCountsDown() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)

        // User takes 2 minutes to click Start Break; sealed end should still be scheduled 09:25.
        clock.advance(by: 2 * 60)
        coordinator.handleAction(.startBreak)

        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 32)))
        #expect(coordinator.promptState == nil)
        #expect(coordinator.currentSession == nil)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == true)
        #expect(coordinator.sessions[0].end == makeDate(hour: 9, minute: 25))
        #expect(coordinator.menuBarState.title == "☕️ 05:00")
        #expect(coordinator.menuBarState.breakActionTitle == "End Break")

        clock.advance(by: 5 * 60)
        coordinator.tick()

        #expect(coordinator.state == .breakCompletePrompt)
        #expect(coordinator.menuBarState.title == "☕️ ✓")
        #expect(coordinator.promptState?.kind == .breakDone)
        #expect(coordinator.promptState?.nextExpectedPosition == .standing)

        // Starting a break from idle and ending it early returns to idle.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.state == .idle)
        coordinator.handleAction(.startBreak)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 37)))
        coordinator.handleAction(.endBreak)
        #expect(coordinator.state == .idle)
    }

    @Test("Extending pushes active end dates and reopens completion prompts without duplicating sessions")
    func extendTaskAndBreakAndReopenFromPrompts() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        // Extend while running task: pushes scheduled end by extendIncrement (5m).
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        let originalSessionID = coordinator.currentSession?.id
        coordinator.handleAction(.extend)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 30)))
        #expect(coordinator.sessions.count == 1)

        // Complete task at 09:30, wait 1m, then extend from taskCompletePrompt -> reopens same session until 09:36.
        clock.advance(by: 30 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        clock.advance(by: 60)
        coordinator.handleAction(.extend)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 36)))
        #expect(coordinator.promptState == nil)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.currentSession?.id == originalSessionID)

        // Finish at 09:36 and start break -> session end should be 09:36 (new scheduled finish).
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        coordinator.handleAction(.startBreak)
        #expect(coordinator.sessions[0].end == makeDate(hour: 9, minute: 36))
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 41)))

        // Extend while on break -> 09:46.
        coordinator.handleAction(.extend)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 46)))

        // Complete break at 09:46, then extend from breakCompletePrompt -> 09:51.
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)
        coordinator.handleAction(.extend)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 51)))
        #expect(coordinator.promptState == nil)
    }

    @Test("Stopping abandons running task, completes finished prompt, and appWillTerminate seals cleanly")
    func stopAbandonsRunningTaskAndTerminationSeals() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        // Stop mid-task -> abandoned at current clock time.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 7 * 60)
        coordinator.handleAction(.stop)

        #expect(coordinator.state == .idle)
        #expect(coordinator.currentSession == nil)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == false)
        #expect(coordinator.sessions[0].end == makeDate(hour: 9, minute: 7))

        // Stop while on taskCompletePrompt -> sealed as completed at scheduled end.
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        clock.advance(by: 3 * 60)
        coordinator.handleAction(.stop)

        #expect(coordinator.state == .idle)
        #expect(coordinator.promptState == nil)
        #expect(coordinator.sessions.count == 2)
        #expect(coordinator.sessions[1].completed == true)
        #expect(coordinator.sessions[1].end == makeDate(hour: 9, minute: 32))

        // appWillTerminate while running -> seals as incomplete.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 4 * 60)
        coordinator.handleAction(.appWillTerminate)

        #expect(coordinator.sessions.count == 3)
        #expect(coordinator.sessions[2].completed == false)
        #expect(coordinator.sessions[2].end == makeDate(hour: 9, minute: 39))
    }

    @Test("Primary hotkey and prompt actions advance cleanly through the focus/break cycle")
    func primaryHotkeyAndPromptActions() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock, deskCheckGateEnabled: false)

        // Hotkey from idle starts pomodoro.
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 25)))

        // Hotkey while running is a no-op.
        clock.advance(by: 5 * 60)
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 25)))

        // Finish pomodoro -> promptSecondary extends, then finish again -> primaryHotkey starts break.
        clock.advance(by: 20 * 60)
        coordinator.tick()
        #expect(coordinator.promptState?.kind == .taskDone)
        coordinator.handleAction(.promptSecondary)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 30)))

        clock.advance(by: 5 * 60)
        coordinator.tick()
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 35)))

        // Finish break -> primaryHotkey starts next pomodoro.
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.promptState?.kind == .breakDone)
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 10, minute: 0)))

        // Finish pomodoro -> skipBreak starts next pomodoro directly (sealing previous).
        clock.advance(by: 25 * 60)
        coordinator.tick()
        coordinator.handleAction(.skipBreak)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 10, minute: 25)))
        #expect(coordinator.sessions.count == 3)
        #expect(coordinator.sessions[1].completed == true)
    }

    @Test("Sustained idle activity triggers start-nag prompt and snooze suppresses it until expiry")
    func sustainedIdleActivityNagsAndSnoozes() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(activityWindow: 15, snoozeDuration: 60, pollInterval: 5)
        let coordinator = makeCoordinator(clock: clock, config: config)

        // 2 active polls (10s) -> not enough yet.
        coordinator.handleActivitySample(idleSeconds: 1)
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.promptState == nil)

        // Idle gap resets accumulation.
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 10)
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.promptState == nil)

        // Third consecutive active poll (15s) -> startNag appears.
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.promptState?.kind == .startNag)
        #expect(coordinator.promptState?.nextExpectedPosition == .sitting)

        // Snooze via secondary action -> hides prompt and suppresses for 60s.
        coordinator.handleAction(.promptSecondary)
        #expect(coordinator.promptState == nil)

        for _ in 0..<6 {
            clock.advance(by: 5)
            coordinator.handleActivitySample(idleSeconds: 1)
        }
        #expect(coordinator.promptState == nil)

        // Past 60s snooze -> 3 active polls trigger nag again.
        clock.advance(by: 35)
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.promptState?.kind == .startNag)
    }

    @Test("Long away stretch or sleep during pomodoro suggests skipping break and wake flips expired timer")
    func awayStretchAndSleepSuggestSkipBreakAndWakeTicks() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, awayThreshold: 5 * 60)
        let coordinator = makeCoordinator(clock: clock, config: config)

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))

        // Sleep for 6 minutes mid-pomodoro, then wake -> away >= 5m.
        clock.advance(by: 10 * 60)
        coordinator.handleSleep(idleSeconds: 10)
        clock.advance(by: 6 * 60)
        coordinator.handleWake()

        // Sleep through the end of the pomodoro and wake -> flips immediately to taskCompletePrompt.
        clock.advance(by: 10 * 60)
        coordinator.handleWake()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.promptState?.kind == .taskDone)
        #expect(coordinator.promptState?.isSuggestingSkipBreak == true)
        #expect((coordinator.promptState?.awayDuration ?? 0) >= 6 * 60)

        // Primary hotkey while suggesting skip-break starts next pomodoro directly.
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 51)))
    }

    @Test("Desk position gate prompts on mismatch, allows override/sample save, and updates at midpoint & completion")
    func deskPositionGateAndMidpointAndCompletionChecks() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 20 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(),
            clock: { clock.now },
            calendar: makeCalendar(),
            deskCheckGateEnabled: true,
            isDeskCalibrated: { true }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Request start -> emits pre-start gate check.
        coordinator.handleAction(.requestStartPomodoro)
        #expect(coordinator.isCheckingDeskPosition == true)
        #expect(effects.contains(.requestDeskCheck(.preStartGate)))

        // Camera reports standing when expected is sitting -> shows mismatch prompt.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, hasCapturedFrame: true, purpose: .preStartGate)
        )
        #expect(coordinator.isCheckingDeskPosition == false)
        #expect(coordinator.state == .idle)
        #expect(coordinator.promptState?.kind == .deskPositionCheck(expected: .sitting, detected: .standing))
        #expect(coordinator.promptState?.canSaveSample == true)

        // User saves sample as sitting and starts -> emits save effect and starts task as sitting.
        effects.removeAll()
        coordinator.handleAction(.saveSampleAndStart(.sitting))
        #expect(effects.contains(.saveLastCapturedSample(.sitting)))
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 20)))
        #expect(coordinator.currentSession?.deskPosition == .sitting)
        let sessionID = coordinator.currentSession!.id

        // Halfway through (10m) -> midpoint desk check effect emitted.
        effects.removeAll()
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(effects.contains(.requestDeskCheck(.midpoint(sessionID))))

        // Midpoint camera detects standing -> session position updated.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, hasCapturedFrame: true, purpose: .midpoint(sessionID))
        )
        #expect(coordinator.currentSession?.deskPosition == .standing)

        // Manual override back to sitting.
        coordinator.handleAction(.overrideCurrentSessionPosition(.sitting))
        #expect(coordinator.currentSession?.deskPosition == .sitting)

        // Complete task at 20m -> emits completion desk check; result updates promptState.
        effects.removeAll()
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(effects.contains(.requestDeskCheck(.sessionComplete(sessionID))))

        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionComplete(sessionID))
        )
        #expect(coordinator.currentSession?.deskPosition == .standing)
        #expect(coordinator.promptState?.completedPosition == .standing)
        #expect(coordinator.promptState?.nextExpectedPosition == .sitting)
    }

    @Test("Uncalibrated desk check does not block starting a pomodoro")
    func uncalibratedDeskCheckStartsWithoutBlocking() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 25 * 60),
            store: InMemorySessionStore(),
            clock: { clock.now },
            calendar: makeCalendar(),
            deskCheckGateEnabled: true,
            isDeskCalibrated: { false }
        )

        coordinator.handleAction(.requestStartPomodoro)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: nil, isCalibrated: false, hasCapturedFrame: false, purpose: .preStartGate)
        )
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 25)))
        #expect(coordinator.currentSession?.deskPosition == nil)
    }
}
