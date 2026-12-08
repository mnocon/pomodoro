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
        #expect(coordinator.hudState == nil)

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
        #expect(coordinator.hudState == nil)

        clock.advance(by: 15 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.menuBarState.title == "🍅 +00:00")
        #expect(coordinator.hudState?.kind == .taskDone)
        #expect(coordinator.hudState?.completedPosition == .sitting)
        #expect(coordinator.hudState?.nextExpectedPosition == .standing)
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
        #expect(coordinator.hudState == nil)
        #expect(coordinator.currentSession == nil)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == true)
        #expect(coordinator.sessions[0].end == makeDate(hour: 9, minute: 25))
        #expect(coordinator.menuBarState.title == "☕️ 05:00")
        #expect(coordinator.menuBarState.breakActionTitle == "End Break")

        clock.advance(by: 5 * 60)
        coordinator.tick()

        #expect(coordinator.state == .breakCompletePrompt)
        #expect(coordinator.menuBarState.title == "☕️ +00:00")
        #expect(coordinator.hudState?.kind == .breakDone)
        #expect(coordinator.hudState?.nextExpectedPosition == .standing)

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
        #expect(coordinator.hudState == nil)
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
        #expect(coordinator.hudState == nil)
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
        #expect(coordinator.hudState == nil)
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
        #expect(coordinator.hudState?.kind == .taskDone)
        coordinator.handleAction(.promptSecondary)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 30)))

        clock.advance(by: 5 * 60)
        coordinator.tick()
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 35)))

        // Finish break -> primaryHotkey starts next pomodoro.
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .breakDone)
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
        #expect(coordinator.hudState == nil)

        // Idle gap resets accumulation.
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 10)
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.hudState == nil)

        // Third consecutive active poll (15s) -> startNag appears.
        clock.advance(by: 5)
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(coordinator.hudState?.nextExpectedPosition == .sitting)

        // Snooze via secondary action -> hides prompt and suppresses for 60s.
        coordinator.handleAction(.promptSecondary)
        #expect(coordinator.hudState == nil)

        for _ in 0..<6 {
            clock.advance(by: 5)
            coordinator.handleActivitySample(idleSeconds: 1)
        }
        #expect(coordinator.hudState == nil)

        // Past 60s snooze -> 3 active polls trigger nag again.
        clock.advance(by: 35)
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)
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
        #expect(coordinator.hudState?.kind == .taskDone)
        #expect(coordinator.hudState?.isSuggestingSkipBreak == true)
        #expect((coordinator.hudState?.awayDuration ?? 0) >= 6 * 60)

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
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .sitting, detected: .standing))
        #expect(coordinator.hudState?.canSaveSample == true)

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

        // Complete task at 20m -> emits completion desk check; result updates hudState.
        effects.removeAll()
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(effects.contains(.requestDeskCheck(.sessionComplete(sessionID))))

        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionComplete(sessionID))
        )
        #expect(coordinator.currentSession?.deskPosition == .standing)
        #expect(coordinator.hudState?.completedPosition == .standing)
        #expect(coordinator.hudState?.nextExpectedPosition == .sitting)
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

    @Test("2-minute heads-up pill appears before pomodoro and break end, offers +5m, and re-arms after extend")
    func twoMinuteHeadsUpAppearsForTaskAndBreakAndExtendsCleanly() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, extendIncrement: 5 * 60, headsUpSeconds: 2 * 60)
        let coordinator = makeCoordinator(clock: clock, config: config)

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))

        // At 2:01 remaining -> no heads-up yet.
        clock.advance(by: 22 * 60 + 59)
        coordinator.tick()
        #expect(coordinator.hudState == nil)

        // At 2:00 remaining -> subtle Stage 1 heads-up pill appears with [+5m].
        clock.advance(by: 1)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskHeadsUp)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)
        #expect(coordinator.hudState?.remainingSeconds == 120)
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "+5m" && $0.action == .extend }) == true)

        // 30s later -> still Stage 1 heads-up, countdown updated in place to 90s.
        clock.advance(by: 30)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskHeadsUp)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.remainingSeconds == 90)

        // Clicking [+5m] extends by 5m (now 6:30 remaining) and clears heads-up pill.
        coordinator.handleAction(.extend)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 30)))
        #expect(coordinator.hudState == nil)

        // Advance to 2:00 before new end (09:28:00) -> heads-up re-appears.
        clock.advance(by: 4 * 60 + 30)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskHeadsUp)
        #expect(coordinator.hudState?.remainingSeconds == 120)

        // Dismissing heads-up hides it for the remainder of the current window.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)
        clock.advance(by: 30)
        coordinator.tick()
        #expect(coordinator.hudState == nil)

        // Complete task and start 5m break -> break heads-up appears at 2:00 left.
        clock.advance(by: 90)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)

        coordinator.handleAction(.startBreak)
        #expect(coordinator.hudState == nil)

        clock.advance(by: 3 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .breakHeadsUp)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.remainingSeconds == 120)
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "+5m" && $0.action == .extend }) == true)
    }

    @Test("Reaching 00:00 counts smoothly into overtime (+MM:SS) for both pomodoro and break")
    func reachingZeroCountsSmoothlyIntoOvertime() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60)
        let coordinator = makeCoordinator(clock: clock, config: config)

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()

        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.hudState?.kind == .taskDone)
        #expect(coordinator.hudState?.overtimeSeconds == 0)
        #expect(coordinator.menuBarState.overtimeSeconds == 0)
        #expect(coordinator.menuBarState.title == "🍅 +00:00")

        clock.advance(by: 42)
        coordinator.tick()
        #expect(coordinator.hudState?.overtimeSeconds == 42)
        #expect(coordinator.menuBarState.overtimeSeconds == 42)
        #expect(coordinator.menuBarState.title == "🍅 +00:42")

        clock.advance(by: 48)
        coordinator.tick()
        #expect(coordinator.hudState?.overtimeSeconds == 90)
        #expect(coordinator.menuBarState.title == "🍅 +01:30")

        // Transition to break and let it run into overtime as well.
        coordinator.handleAction(.startBreak)
        clock.advance(by: 5 * 60)
        coordinator.tick()

        #expect(coordinator.state == .breakCompletePrompt)
        #expect(coordinator.hudState?.kind == .breakDone)
        #expect(coordinator.hudState?.overtimeSeconds == 0)
        #expect(coordinator.menuBarState.overtimeSeconds == 0)
        #expect(coordinator.menuBarState.title == "☕️ +00:00")

        clock.advance(by: 42)
        coordinator.tick()
        #expect(coordinator.hudState?.overtimeSeconds == 42)
        #expect(coordinator.menuBarState.overtimeSeconds == 42)
        #expect(coordinator.menuBarState.title == "☕️ +00:42")
    }

    @Test("Ignored prompts escalate across Stage 1 (0:00-1:30), Stage 2 (1:30-4:00 with nudge pulses), and Stage 3 (4:00+ edge glow)")
    func ignoredPromptsEscalateAcrossThreeStages() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(
            taskDuration: 25 * 60,
            breakDuration: 5 * 60,
            activityWindow: 15,
            pollInterval: 5,
            stage2EscalationSeconds: 90,
            stage3EscalationSeconds: 240,
            nudgePulseInterval: 30
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Task complete escalation:
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()

        // 0:00 -> Stage 1
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.nudgePulseCount == 0)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // 1:29 -> still Stage 1
        clock.advance(by: 89)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.nudgePulseCount == 0)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // 1:30 -> Stage 2 with first nudge pulse
        clock.advance(by: 1)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.nudgePulseCount == 1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // 2:00 (+30s) -> Stage 2 second nudge pulse
        clock.advance(by: 30)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.nudgePulseCount == 2)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // 3:59 -> still Stage 2 (no edge glow yet)
        clock.advance(by: 119)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // 4:00 -> Stage 3 with click-through edge glow
        clock.advance(by: 1)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage3)
        #expect(coordinator.hudState?.showsEdgeGlow == true)
        #expect(coordinator.hudState?.tone == .accent)

        // Break complete also escalates cleanly from Stage 1 -> Stage 3:
        coordinator.handleAction(.startBreak)
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .breakDone)
        #expect(coordinator.hudState?.stage == .stage1)

        clock.advance(by: 90)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.nudgePulseCount == 1)

        clock.advance(by: 150)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage3)
        #expect(coordinator.hudState?.showsEdgeGlow == true)

        // Idle startNag also escalates across Stages 1 -> 2 -> 3 when ignored:
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.state == .idle)
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(coordinator.hudState?.stage == .stage1)

        clock.advance(by: 90)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        clock.advance(by: 150)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage3)
        #expect(coordinator.hudState?.showsEdgeGlow == true)
    }

    @Test("Sealing completed session after overtime records actual active finish time, falling back to scheduled finish when idle or asleep")
    func sealingAfterOvertimeUsesActiveFinishOrScheduledFallback() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, overtimeIdleThreshold: 60)
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Case 1: User stays active during 3m of overtime -> seals at actual finish (09:28).
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)

        for _ in 0..<3 {
            clock.advance(by: 60)
            coordinator.handleActivitySample(idleSeconds: 2)
            coordinator.tick()
        }
        coordinator.handleAction(.startBreak)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == true)
        #expect(coordinator.sessions[0].end == makeDate(hour: 9, minute: 28))

        // Case 2: User is idle (>= overtimeIdleThreshold) during overtime -> falls back to scheduled finish (10:25).
        coordinator.handleAction(.endBreak)
        clock.now = makeDate(hour: 10, minute: 0)
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 25 * 60)
        coordinator.tick()

        clock.advance(by: 2 * 60)
        coordinator.handleActivitySample(idleSeconds: 65)
        clock.advance(by: 3 * 60)
        coordinator.handleActivitySample(idleSeconds: 1) // user returns and clicks
        coordinator.handleAction(.startBreak)
        #expect(coordinator.sessions.count == 2)
        #expect(coordinator.sessions[1].completed == true)
        #expect(coordinator.sessions[1].end == makeDate(hour: 10, minute: 25))

        // Case 3: Mac sleeps across scheduled finish -> falls back to scheduled finish (11:25).
        coordinator.handleAction(.endBreak)
        clock.now = makeDate(hour: 11, minute: 0)
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 24 * 60)
        coordinator.handleSleep(idleSeconds: 5)
        clock.advance(by: 16 * 60) // wakes at 11:40
        coordinator.handleWake()
        #expect(coordinator.state == .taskCompletePrompt)
        coordinator.handleAction(.stop)
        #expect(coordinator.sessions.count == 3)
        #expect(coordinator.sessions[2].completed == true)
        #expect(coordinator.sessions[2].end == makeDate(hour: 11, minute: 25))

        // Case 4: Mac sleeps after entering overtime -> falls back to scheduled finish (12:25).
        clock.now = makeDate(hour: 12, minute: 0)
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        clock.advance(by: 30)
        coordinator.handleActivitySample(idleSeconds: 1)
        coordinator.handleSleep(idleSeconds: 1)
        clock.advance(by: 10 * 60)
        coordinator.handleWake()
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.sessions.count == 4)
        #expect(coordinator.sessions[3].completed == true)
        #expect(coordinator.sessions[3].end == makeDate(hour: 12, minute: 25))
    }

    @Test("Sound cues emit once on heads-up and completions when enabled, and mute toggle suppresses and persists")
    func soundCuesEmitWhenEnabledAndMuteToggleSuppressesAndPersists() {
        let suiteName = "dev.marek.pomodorobar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, headsUpSeconds: 2 * 60)
        let prefs = UserDefaultsPreferencesStore(defaults: defaults)
        let coordinator = PomodoroCoordinator(
            config: config,
            store: InMemorySessionStore(),
            preferences: prefs,
            clock: { clock.now },
            calendar: makeCalendar(),
            deskCheckGateEnabled: false
        )

        var sounds: [SoundCue] = []
        coordinator.onEffect = { effect in
            if case .playSound(let cue) = effect {
                sounds.append(cue)
            }
        }

        // Default ON when unset in UserDefaults.
        #expect(coordinator.soundsEnabled == true)
        #expect(coordinator.menuBarState.soundsEnabled == true)

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))

        // Enter 2-min heads-up -> emits .headsUp ONCE even across repeated ticks.
        clock.advance(by: 23 * 60)
        coordinator.tick()
        clock.advance(by: 10)
        coordinator.tick()
        #expect(sounds == [.headsUp])

        // Reach 00:00 -> emits .taskComplete.
        clock.advance(by: 110)
        coordinator.tick()
        #expect(sounds == [.headsUp, .taskComplete])

        // Start break -> heads-up at 2:00 left -> breakComplete at 00:00.
        coordinator.handleAction(.startBreak)
        clock.advance(by: 3 * 60)
        coordinator.tick()
        clock.advance(by: 2 * 60)
        coordinator.tick()
        #expect(sounds == [.headsUp, .taskComplete, .headsUp, .breakComplete])

        // Toggle mute -> suppresses all subsequent sound cues and persists in UserDefaults.
        sounds.removeAll()
        coordinator.handleAction(.toggleSounds)
        #expect(coordinator.soundsEnabled == false)
        #expect(coordinator.menuBarState.soundsEnabled == false)

        // Fresh coordinator loaded against same UserDefaults remembers muted state.
        let reloaded = PomodoroCoordinator(
            config: config,
            store: InMemorySessionStore(),
            preferences: UserDefaultsPreferencesStore(defaults: defaults),
            clock: { clock.now },
            calendar: makeCalendar(),
            deskCheckGateEnabled: false
        )
        reloaded.onEffect = { effect in
            if case .playSound(let cue) = effect {
                sounds.append(cue)
            }
        }
        #expect(reloaded.soundsEnabled == false)
        #expect(reloaded.menuBarState.soundsEnabled == false)

        reloaded.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 23 * 60)
        reloaded.tick()
        clock.advance(by: 2 * 60)
        reloaded.tick()
        #expect(sounds.isEmpty)
    }

    @Test("Secondary hotkey extends running or completed timers (+5m) and snoozes idle start-nag")
    func secondaryHotkeyExtendsOrSnoozesAcrossStates() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(
            taskDuration: 25 * 60,
            breakDuration: 5 * 60,
            extendIncrement: 5 * 60,
            activityWindow: 15,
            snoozeDuration: 60,
            pollInterval: 5,
            headsUpSeconds: 2 * 60
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Idle with no prompt -> no-op.
        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState == nil)

        // Idle with startNag -> snoozes nag and hides HUD.
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)
        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.hudState == nil)
        #expect(coordinator.state == .idle)

        // Primary hotkey starts pomodoro; secondary hotkey during heads-up extends +5m and clears heads-up.
        clock.now = makeDate(hour: 9, minute: 5)
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 30)))

        clock.advance(by: 23 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskHeadsUp)

        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 35)))
        #expect(coordinator.hudState == nil)

        // Complete task -> secondary hotkey extends from taskCompletePrompt without duplicating session.
        clock.advance(by: 7 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 40)))
        #expect(coordinator.sessions.count == 1)

        // Complete task -> primary hotkey starts break -> secondary hotkey during break heads-up extends break.
        clock.advance(by: 5 * 60)
        coordinator.tick()
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 45)))

        clock.advance(by: 3 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .breakHeadsUp)
        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 50)))
        #expect(coordinator.hudState == nil)

        // Complete break -> secondary hotkey extends break from breakCompletePrompt.
        clock.advance(by: 7 * 60)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)
        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 55)))
        #expect(coordinator.hudState == nil)
    }

    @Test("Default idle nudge triggers after 2 minutes (120s) of sustained activity and escalates across Stages 1 to 3")
    func defaultTwoMinuteIdleNudgeTriggersAndEscalates() {
        let suiteName = "dev.marek.pomodorobar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let defaultConfig = Config.load(from: defaults)
        #expect(defaultConfig.activityWindow == 120)
        #expect(Config().activityWindow == 120)

        defaults.set(90.0, forKey: "activityWindowSeconds")
        #expect(Config.load(from: defaults).activityWindow == 90)

        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock, config: Config())

        // 23 active 5s polls = 115s -> still no idle nudge.
        for _ in 0..<23 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState == nil)

        // 24th active poll = 120s -> triggers Stage 1 idle startNag HUD.
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // Escalates to Stage 2 at 90s if ignored.
        clock.advance(by: 90)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // Escalates to Stage 3 with edge glow at 240s if ignored.
        clock.advance(by: 150)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(coordinator.hudState?.stage == .stage3)
        #expect(coordinator.hudState?.showsEdgeGlow == true)
    }

    @Test("Timed Pause presets (15m, 30m, 1h) suppress nudges, show remaining menu bar duration, expire cleanly, and Resume ends pause immediately")
    func timedPausePresetsSuppressNudgesExpireAndResume() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(activityWindow: 15, pollInterval: 5)
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Trigger startNag first to verify pausing dismisses it.
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)

        // Pause 30m -> clears HUD, shows paused indicator in menu bar.
        let pauseStart = clock.now
        coordinator.handleAction(.pause(.thirtyMinutes))
        #expect(coordinator.hudState == nil)
        #expect(coordinator.isPaused == true)
        #expect(coordinator.pauseState?.preset == .thirtyMinutes)
        #expect(coordinator.pauseState?.until == pauseStart.addingTimeInterval(30 * 60))
        #expect(coordinator.pauseState?.isDaytimePause == true)
        #expect(coordinator.menuBarState.isPaused == true)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 30m")

        // Advance 2m -> remaining duration updates to 28m and sustained activity stays suppressed.
        var stateChanges = 0
        coordinator.onStateChanged = { stateChanges += 1 }
        clock.advance(by: 2 * 60)
        coordinator.tick()
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 28m")
        #expect(stateChanges > 0)

        for _ in 0..<6 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState == nil)

        // Pause 15m overwrites existing pause cleanly.
        coordinator.handleAction(.pause(.fifteenMinutes))
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 15m")

        // Advance past 15m expiry -> pause clears automatically on tick and nudges resume.
        clock.advance(by: 15 * 60)
        coordinator.tick()
        #expect(coordinator.isPaused == false)
        #expect(coordinator.menuBarState.isPaused == false)
        #expect(coordinator.menuBarState.title == "🍅")

        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)

        // Pause 1h -> shows "🍅 ⏸ 1h", then one-click Resume ends pause immediately.
        coordinator.handleAction(.pause(.oneHour))
        #expect(coordinator.hudState == nil)
        #expect(coordinator.menuBarState.isPaused == true)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 1h")

        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 55m")

        coordinator.handleAction(.resume)
        #expect(coordinator.isPaused == false)
        #expect(coordinator.pauseState == nil)
        #expect(coordinator.menuBarState.isPaused == false)
        #expect(coordinator.menuBarState.title == "🍅")

        // Activity immediately accumulates again after Resume.
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)
    }

    @Test("Rest of today pause expires at next 06:00 logical day boundary and idle HUD exposes all Pause presets")
    func restOfTodayPauseAndIdleHUDPresetButtons() {
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 10, hour: 14, minute: 0))
        let config = Config(activityWindow: 15, pollInterval: 5, dayStartHour: 6)
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Trigger idle startNag HUD and verify all 4 Pause presets are offered on the HUD.
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        let hudActions = coordinator.hudState?.actions ?? []
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(hudActions.contains(where: { $0.action == .pause(.fifteenMinutes) }))
        #expect(hudActions.contains(where: { $0.action == .pause(.thirtyMinutes) }))
        #expect(hudActions.contains(where: { $0.action == .pause(.oneHour) }))
        #expect(hudActions.contains(where: { $0.action == .pause(.restOfToday) }))

        // Invoke Rest of today from the HUD action -> pauses until May 11 at 06:00.
        coordinator.handleAction(.pause(.restOfToday))
        #expect(coordinator.hudState == nil)
        #expect(coordinator.isPaused == true)
        #expect(coordinator.pauseState?.preset == .restOfToday)
        #expect(coordinator.pauseState?.until == makeDate(year: 2026, month: 5, day: 11, hour: 6, minute: 0))
        #expect(coordinator.pauseState?.isDaytimePause == true)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ Today")

        // Still paused at 05:59 next morning; activity suppressed.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 5, minute: 59)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ Today")
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState == nil)

        // At 06:00 next morning -> pause expires cleanly.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 6, minute: 0)
        coordinator.tick()
        #expect(coordinator.isPaused == false)
        #expect(coordinator.menuBarState.title == "🍅")

        // Late-night post-midnight case: pausing for Rest of today at 02:00 pauses until 06:00 the SAME morning.
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 2, minute: 0)
        coordinator.handleAction(.pause(.restOfToday))
        #expect(coordinator.pauseState?.until == makeDate(year: 2026, month: 5, day: 12, hour: 6, minute: 0))
        #expect(coordinator.menuBarState.title == "🍅 ⏸ Today")
    }

    @Test("Take Break Now in menu bar starts a timed break immediately from idle (even while paused)")
    func takeBreakNowStartsBreakFromIdleAndClearsPause() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(breakDuration: 5 * 60)
        let coordinator = makeCoordinator(clock: clock, config: config)

        // When idle, menu bar advertises "Take Break Now" and enables it.
        #expect(coordinator.state == .idle)
        #expect(coordinator.menuBarState.canTakeBreak == true)
        #expect(coordinator.menuBarState.breakActionTitle == "Take Break Now")

        // Even while paused, Take Break Now is available, clears pause, and starts timed break immediately.
        coordinator.handleAction(.pause(.thirtyMinutes))
        #expect(coordinator.isPaused == true)
        #expect(coordinator.menuBarState.canTakeBreak == true)
        #expect(coordinator.menuBarState.breakActionTitle == "Take Break Now")

        coordinator.handleAction(.startBreak)
        #expect(coordinator.isPaused == false)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 9, minute: 5)))
        #expect(coordinator.menuBarState.title == "☕️ 05:00")
        #expect(coordinator.menuBarState.breakActionTitle == "End Break")

        // Break finishes normally into breakCompletePrompt.
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)
        #expect(coordinator.hudState?.kind == .breakDone)

        // Starting a pomodoro while paused also clears pause cleanly.
        coordinator.handleAction(.promptDismiss)
        coordinator.handleAction(.pause(.fifteenMinutes))
        #expect(coordinator.isPaused == true)
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        #expect(coordinator.isPaused == false)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 30)))
    }

    @Test("Optional Long Break (15m) is offered after 3+ consecutive completed pomodoros and resets on long break or new logical day")
    func optionalLongBreakOfferedAfterThreeConsecutivePomodorosAndResets() {
        let suiteName = "dev.marek.pomodorobar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let defaultConfig = Config.load(from: defaults)
        #expect(defaultConfig.longBreakDuration == 15 * 60)
        #expect(defaultConfig.longBreakCadence == 3)

        defaults.set(20.0 * 60, forKey: "longBreakSeconds")
        defaults.set(2, forKey: "longBreakCadence")
        let customLoaded = Config.load(from: defaults)
        #expect(customLoaded.longBreakDuration == 20 * 60)
        #expect(customLoaded.longBreakCadence == 2)

        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 10, hour: 9, minute: 0))
        let config = Config(
            taskDuration: 25 * 60,
            breakDuration: 5 * 60,
            longBreakDuration: 15 * 60,
            longBreakCadence: 3,
            dayStartHour: 6
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Pomodoro #1 completes -> Break (5m) only, no Long Break.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskDone)
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "Break (5m)" }) == true)
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == false)

        coordinator.handleAction(.startBreak)
        clock.advance(by: 5 * 60)
        coordinator.tick()

        // Pomodoro #2 completes -> extend once and re-complete; still counts as 2 (no double counting).
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == false)

        coordinator.handleAction(.extend)
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == false)

        coordinator.handleAction(.startBreak)
        clock.advance(by: 5 * 60)
        coordinator.tick()

        // Pomodoro #3 completes -> offers BOTH Break (5m) and Long Break (15m)!
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskDone)
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "Break (5m)" }) == true)
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "Long Break (15m)" && $0.action == .startLongBreak }) == true)

        // User declines long break on #3 (takes short 5m break) -> #4 STILL offers Long Break (15m).
        coordinator.handleAction(.startBreak)
        clock.advance(by: 5 * 60)
        coordinator.tick()

        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "Long Break (15m)" && $0.action == .startLongBreak }) == true)

        // User takes Long Break (15m) -> starts 15m timed break, seals session #4, resets consecutive count!
        let longBreakStart = clock.now
        coordinator.handleAction(.startLongBreak)
        #expect(coordinator.state == .onBreak(endDate: longBreakStart.addingTimeInterval(15 * 60)))
        #expect(coordinator.menuBarState.title == "☕️ 15:00")
        #expect(coordinator.sessions.filter(\.completed).count == 4)

        clock.advance(by: 15 * 60)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)

        // Pomodoro #5 (first after long break) -> count reset to 1, no Long Break offered.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == false)
        coordinator.handleAction(.promptDismiss)

        // Complete 2 more (#6, #7 -> streak = 3) without taking a long break, then cross 06:00 next logical day.
        for _ in 0..<2 {
            coordinator.handleAction(.startPomodoro(initialPosition: .standing))
            clock.advance(by: 25 * 60)
            coordinator.tick()
            coordinator.handleAction(.promptDismiss)
        }

        // Next logical day at 09:00 -> streak resets cleanly so first pomodoro of new day does NOT offer Long Break.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 9, minute: 0)
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .taskDone)
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == false)
    }
}
