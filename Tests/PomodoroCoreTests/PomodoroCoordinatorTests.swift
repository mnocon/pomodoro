import Foundation
import Testing
import PomodoroCore

@Suite("PomodoroCoordinator")
struct PomodoroCoordinatorTests {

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
        let coordinator = makeCoordinator(clock: clock)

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

    @Test("Starting a pomodoro runs immediately while background desk check nudges non-blockingly on mismatch")
    func nonBlockingStartAndBackgroundMismatchNudgeWithRecheckAndSampleSave() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 20 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Request start -> timer starts IMMEDIATELY without blocking on webcam capture.
        coordinator.handleAction(.requestStartPomodoro)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 20)))
        #expect(coordinator.hudState == nil)
        let sessionID = try #require(coordinator.currentSession?.id)
        #expect(effects.contains(.requestDeskCheck(.sessionStart(sessionID))))

        // Background camera detects standing when suggested is sitting -> non-blocking HUD pill while timer keeps running.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .standing,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .sessionStart(sessionID)
            )
        )
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 20)))
        #expect(coordinator.currentSession?.deskPosition == .standing)
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .sitting, detected: .standing))
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)
        #expect(coordinator.hudState?.canSaveSample == true)
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .recheckDeskPosition }) == true)
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "Stay Standing" && $0.action == .stayInCurrentPosture }) == true)
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .saveDeskSample(.sitting) }) == true)

        // User adjusts posture and clicks Re-check -> emits .recheck(sessionID), timer keeps running.
        effects.removeAll()
        clock.advance(by: 30)
        coordinator.handleAction(.recheckDeskPosition)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 20)))
        #expect(effects.contains(.requestDeskCheck(.recheck(sessionID))))
        #expect(coordinator.hudState?.busyMessage != nil)

        // Re-check confirms sitting -> pill dismisses and session position updates to sitting.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .sitting,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .recheck(sessionID)
            )
        )
        #expect(coordinator.hudState == nil)
        #expect(coordinator.currentSession?.deskPosition == .sitting)

        // Halfway through (10m) -> midpoint check fires; if mismatched, user can save sample while timer keeps running.
        effects.removeAll()
        clock.advance(by: 9 * 60 + 30)
        coordinator.tick()
        #expect(effects.contains(.requestDeskCheck(.midpoint(sessionID))))

        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .standing,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .midpoint(sessionID)
            )
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .sitting, detected: .standing))

        effects.removeAll()
        coordinator.handleAction(.saveDeskSample(.sitting))
        #expect(effects.contains(.saveLastCapturedSample(.sitting)))
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 20)))
        #expect(coordinator.currentSession?.deskPosition == .sitting)
        #expect(coordinator.hudState == nil)
    }

    @Test("Uncalibrated desk check starts immediately without emitting camera requests")
    func uncalibratedDeskCheckStartsWithoutBlocking() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 25 * 60),
            store: InMemorySessionStore(),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { false }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleAction(.requestStartPomodoro)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 25)))
        #expect(coordinator.currentSession?.deskPosition == nil)
        #expect(coordinator.hudState == nil)
        #expect(effects.contains(where: { if case .requestDeskCheck = $0 { return true }; return false }) == false)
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
            calendar: makeCalendar()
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
            calendar: makeCalendar()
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
        #expect(coordinator.menuBarState.title == "🍅 ⏸ Today")

        // Still paused during daytime (21:00); idle start-nag activity is suppressed.
        clock.now = makeDate(year: 2026, month: 5, day: 10, hour: 21, minute: 0)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ Today")
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState == nil)

        // Still paused at 05:59 next morning; daytime start-nag remains suppressed while Bedtime Guard stays active.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 5, minute: 59)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ Today")
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind != .startNag)
        #expect(coordinator.hudState?.kind == .bedtime)

        // At 06:00 next morning -> pause expires cleanly and bedtime clears.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 6, minute: 0)
        coordinator.tick()
        #expect(coordinator.isPaused == false)
        #expect(coordinator.hudState == nil)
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

    @Test("Long-break consecutive streak resets on an abandoned pomodoro")
    func longBreakStreakResetsOnAbandonedPomodoro() {
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 10, hour: 9, minute: 0))
        let config = Config(
            taskDuration: 25 * 60,
            breakDuration: 5 * 60,
            longBreakDuration: 15 * 60,
            longBreakCadence: 3,
            dayStartHour: 6
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        // Complete 2 pomodoros in a row -> streak = 2.
        for _ in 0..<2 {
            coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
            clock.advance(by: 25 * 60)
            coordinator.tick()
            coordinator.handleAction(.promptDismiss)
            clock.advance(by: 5 * 60)
        }
        #expect(coordinator.consecutiveCompletedPomodoros == 2)

        // Start a 3rd pomodoro, then abandon it via stop (completed == false) -> streak resets to 0.
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.advance(by: 5 * 60)
        coordinator.handleAction(.stop)
        #expect(coordinator.sessions.last?.completed == false)
        #expect(coordinator.consecutiveCompletedPomodoros == 0)

        // Complete the next pomodoro -> streak is 1 (not 3), so Long Break must NOT be offered.
        clock.advance(by: 60)
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.consecutiveCompletedPomodoros == 1)
        #expect(coordinator.shouldOfferLongBreak == false)
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == false)
        coordinator.handleAction(.promptDismiss)

        // Completing 2 more consecutive pomodoros (3 consecutive since the abandon) DOES offer Long Break.
        for _ in 0..<2 {
            clock.advance(by: 60)
            coordinator.handleAction(.startPomodoro(initialPosition: .standing))
            clock.advance(by: 25 * 60)
            coordinator.tick()
            if coordinator.consecutiveCompletedPomodoros < 3 {
                coordinator.handleAction(.promptDismiss)
            }
        }
        #expect(coordinator.consecutiveCompletedPomodoros == 3)
        #expect(coordinator.shouldOfferLongBreak == true)
        #expect(coordinator.hudState?.actions.contains(where: { $0.action == .startLongBreak }) == true)
    }

    @Test("Clicking Stay Sitting silences posture nudging for the rest of the current session including midpoint re-nags")
    func staySittingSilencesPostureNudgingAndSuppressesMidpointRenags() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let priorSitting = Session(
            start: makeDate(hour: 8, minute: 0),
            end: makeDate(hour: 8, minute: 25),
            completed: true,
            deskPosition: .sitting
        )
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 20 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(sessions: [priorSitting]),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Start session -> suggested is standing (after 1 prior sitting session).
        coordinator.handleAction(.requestStartPomodoro)
        let sessionID = try #require(coordinator.currentSession?.id)

        // Background check finds user sitting -> mismatch pill appears with "Stay Sitting".
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .sitting,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .sessionStart(sessionID)
            )
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .standing, detected: .sitting))
        #expect(coordinator.hudState?.actions.contains(where: { $0.title == "Stay Sitting" && $0.action == .stayInCurrentPosture }) == true)

        // Click Stay Sitting -> pill dismisses, timer keeps running, position remains sitting.
        coordinator.handleAction(.stayInCurrentPosture)
        #expect(coordinator.hudState == nil)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 20)))
        #expect(coordinator.currentSession?.deskPosition == .sitting)

        // Advance to midpoint (10m) -> midpoint desk check is suppressed (no midpoint re-nag).
        effects.removeAll()
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(effects.contains(.requestDeskCheck(.midpoint(sessionID))) == false)
        #expect(coordinator.hudState == nil)

        // Even if an in-flight midpoint detection arrives while silenced, no posture nudge pill appears.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .sitting,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .midpoint(sessionID)
            )
        )
        #expect(coordinator.hudState == nil)

        // Next session starts fresh: silencing does not leak into the following session.
        clock.advance(by: 10 * 60)
        coordinator.tick()
        coordinator.handleAction(.skipBreak)
        let nextSessionID = try #require(coordinator.currentSession?.id)
        #expect(nextSessionID != sessionID)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .sitting,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .sessionStart(nextSessionID)
            )
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .standing, detected: .sitting))
    }

    @Test("Soft streak escalates from gentle after 1 sitting session to firm after 2+, resets on standing or meeting credit and next logical day")
    func softStreakEscalationAndMeetingStandingCreditAndLogicalDayReset() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let store = InMemorySessionStore()
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60),
            store: store,
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )

        // Start of logical day: suggests sitting gently.
        #expect(coordinator.postureSuggestion() == PostureSuggestion(position: .sitting, strength: .gentle, consecutiveSittingCount: 0))

        // Complete 1 sitting session -> gentle standing suggestion (Stage 1).
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.advance(by: 25 * 60)
        coordinator.tick()
        coordinator.handleAction(.stop) // seals completed session #1

        #expect(coordinator.postureSuggestion() == PostureSuggestion(position: .standing, strength: .gentle, consecutiveSittingCount: 1))

        // Start session #2, detect sitting -> gentle Stage 1 nudge.
        clock.advance(by: 5 * 60)
        coordinator.handleAction(.requestStartPomodoro)
        let s2ID = try #require(coordinator.currentSession?.id)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .sitting, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionStart(s2ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .standing, detected: .sitting))
        #expect(coordinator.hudState?.postureNudgeStrength == .gentle)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // User chooses Stay Sitting and completes session #2 (now 2 consecutive sitting sessions!).
        coordinator.handleAction(.stayInCurrentPosture)
        clock.advance(by: 25 * 60)
        coordinator.tick()
        coordinator.handleAction(.stop)

        #expect(coordinator.postureSuggestion() == PostureSuggestion(position: .standing, strength: .firm, consecutiveSittingCount: 2))

        // Start session #3, detect sitting -> firmer standing nudge (Stage 2 card, still non-blocking, no edge glow).
        clock.advance(by: 5 * 60)
        coordinator.handleAction(.requestStartPomodoro)
        let s3ID = try #require(coordinator.currentSession?.id)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .sitting, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionStart(s3ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .standing, detected: .sitting))
        #expect(coordinator.hudState?.postureNudgeStrength == .firm)
        #expect(coordinator.hudState?.stage == .stage2)
        #expect(coordinator.hudState?.showsEdgeGlow == false)
        #expect(coordinator.hudState?.title.contains("2") == true)

        // Abandon session #3 (doesn't count as completed), then credit standing during a meeting (for #8).
        coordinator.handleAction(.stop)
        clock.advance(by: 15 * 60)
        coordinator.recordMeetingPosture(.standing)

        // Crediting a standing meeting resets the sitting streak and flips next suggestion to sitting!
        #expect(coordinator.postureSuggestion() == PostureSuggestion(position: .sitting, strength: .gentle, consecutiveSittingCount: 0))
        #expect(coordinator.expectedDeskPosition() == .sitting)

        // Next session sitting matches suggestion -> no posture nudge!
        clock.advance(by: 5 * 60)
        coordinator.handleAction(.requestStartPomodoro)
        let s4ID = try #require(coordinator.currentSession?.id)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .sitting, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionStart(s4ID))
        )
        #expect(coordinator.hudState == nil)

        // Finish 2 sitting sessions late in the day, then cross 06:00 next logical day -> streak resets.
        clock.advance(by: 25 * 60)
        coordinator.tick()
        coordinator.handleAction(.stop)

        clock.now = makeDate(day: 11, hour: 5, minute: 30) // still logical May 10
        #expect(coordinator.postureSuggestion().consecutiveSittingCount == 1)

        clock.now = makeDate(day: 11, hour: 6, minute: 0) // new logical day May 11
        #expect(coordinator.postureSuggestion() == PostureSuggestion(position: .sitting, strength: .gentle, consecutiveSittingCount: 0))
    }

    @Test("Unrecognized webcam views show a compact undetected toast to choose position, and Pause Desk Checks Today suppresses checks until 06:00 next logical day")
    func nilDetectionShowsUndetectedToastAndPauseDeskChecksTodaySuppressesUntilNextLogicalDay() throws {
        let suiteName = "dev.marek.pomodorobar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = VirtualClock(start: makeDate(day: 10, hour: 10, minute: 0))
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 20 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(),
            preferences: UserDefaultsPreferencesStore(defaults: defaults),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Start session -> nil detection shows compact Stage 1 toast asking for current position.
        coordinator.handleAction(.requestStartPomodoro)
        let s1ID = try #require(coordinator.currentSession?.id)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: nil, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionStart(s1ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionUndetected)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)
        #expect(coordinator.hudState?.title == "Desk position undetected")
        #expect(coordinator.hudState?.actions.map(\.action) == [
            .overrideCurrentSessionPosition(.sitting),
            .overrideCurrentSessionPosition(.standing),
        ])
        #expect(coordinator.state == .runningTask(endDate: makeDate(day: 10, hour: 10, minute: 20)))
        #expect(coordinator.currentSession?.deskPosition == nil)

        // Picking Sitting records position and dismisses the toast; midpoint nil does not re-toast.
        coordinator.handleAction(.overrideCurrentSessionPosition(.sitting))
        #expect(coordinator.currentSession?.deskPosition == .sitting)
        #expect(coordinator.hudState == nil)

        clock.advance(by: 10 * 60)
        coordinator.tick()
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: nil, isCalibrated: true, hasCapturedFrame: true, purpose: .midpoint(s1ID))
        )
        #expect(coordinator.hudState == nil)

        // Show a mismatch pill, then toggle Pause Desk Checks Today -> dismisses pill and suppresses all checks.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, hasCapturedFrame: true, purpose: .midpoint(s1ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .sitting, detected: .standing))

        coordinator.handleAction(.toggleDeskChecksPausedToday)
        #expect(coordinator.isDeskChecksPausedToday == true)
        #expect(coordinator.menuBarState.isDeskChecksPausedToday == true)
        #expect(coordinator.hudState == nil)

        // Completing session while paused does NOT emit completion desk check.
        effects.removeAll()
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(effects.contains(where: { if case .requestDeskCheck = $0 { return true }; return false }) == false)
        coordinator.handleAction(.stop)

        // Reloading coordinator from same UserDefaults remembers paused state on the same logical day (even at 01:30 & 05:59).
        clock.now = makeDate(day: 11, hour: 1, minute: 30)
        let reloaded = PomodoroCoordinator(
            config: Config(taskDuration: 20 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(),
            preferences: UserDefaultsPreferencesStore(defaults: defaults),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )
        var reloadedEffects: [CoordinatorEffect] = []
        reloaded.onEffect = { reloadedEffects.append($0) }

        #expect(reloaded.isDeskChecksPausedToday == true)
        #expect(reloaded.menuBarState.isDeskChecksPausedToday == true)

        reloaded.handleAction(.requestStartPomodoro)
        clock.advance(by: 10 * 60)
        reloaded.tick()
        #expect(reloadedEffects.contains(where: { if case .requestDeskCheck = $0 { return true }; return false }) == false)
        reloaded.handleAction(.stop)

        // Still paused at 05:59.
        clock.now = makeDate(day: 11, hour: 5, minute: 59)
        #expect(reloaded.isDeskChecksPausedToday == true)

        // At 06:00 (next logical day) -> automatically unpaused and desk checks resume!
        clock.now = makeDate(day: 11, hour: 6, minute: 0)
        #expect(reloaded.isDeskChecksPausedToday == false)
        #expect(reloaded.menuBarState.isDeskChecksPausedToday == false)

        reloadedEffects.removeAll()
        reloaded.handleAction(.requestStartPomodoro)
        let resumedID = try #require(reloaded.currentSession?.id)
        #expect(reloadedEffects.contains(.requestDeskCheck(.sessionStart(resumedID))))

        // Toggling pause on and back off manually works the same day.
        reloaded.handleAction(.toggleDeskChecksPausedToday)
        #expect(reloaded.isDeskChecksPausedToday == true)
        reloaded.handleAction(.toggleDeskChecksPausedToday)
        #expect(reloaded.isDeskChecksPausedToday == false)
    }

    @Test("End-of-session webcam check updates active completion HUD in place without resetting stage, overtime, actions, or re-playing sound")
    func sessionCompleteWebcamCheckUpdatesHUDInPlace() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let config = Config(
            taskDuration: 20 * 60,
            breakDuration: 5 * 60,
            stage2EscalationSeconds: 90,
            stage3EscalationSeconds: 240,
            nudgePulseInterval: 30
        )
        let coordinator = PomodoroCoordinator(
            config: config,
            store: InMemorySessionStore(),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        let sessionID = try #require(coordinator.currentSession?.id)

        // Complete pomodoro -> emits .taskComplete sound and .sessionComplete desk check.
        effects.removeAll()
        clock.advance(by: 20 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(effects.contains(.playSound(.taskComplete)))
        #expect(effects.contains(.requestDeskCheck(.sessionComplete(sessionID))))

        // Advance into Stage 2 overtime (100s) before the async webcam check completes.
        clock.advance(by: 100)
        coordinator.tick()
        let before = try #require(coordinator.hudState)
        #expect(before.kind == .taskDone)
        #expect(before.stage == .stage2)
        #expect(before.overtimeSeconds == 100)
        #expect(before.nudgePulseCount == 1)
        #expect(before.completedPosition == .sitting)
        #expect(before.nextExpectedPosition == .standing)

        // Async completion check returns standing -> updates HUD in place!
        effects.removeAll()
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(
                position: .standing,
                isCalibrated: true,
                hasCapturedFrame: true,
                purpose: .sessionComplete(sessionID)
            )
        )
        let after = try #require(coordinator.hudState)
        #expect(after.kind == before.kind)
        #expect(after.stage == before.stage)
        #expect(after.tone == before.tone)
        #expect(after.overtimeSeconds == before.overtimeSeconds)
        #expect(after.nudgePulseCount == before.nudgePulseCount)
        #expect(after.showsEdgeGlow == before.showsEdgeGlow)
        #expect(after.actions == before.actions)
        #expect(after.dismissAction == before.dismissAction)
        #expect(after.busyMessage == before.busyMessage)
        #expect(after.completedPosition == .standing)
        #expect(after.nextExpectedPosition == .sitting)
        #expect(after.subtitle?.contains("Standing") == true)
        #expect(effects.contains(.playSound(.taskComplete)) == false)

        // Nil completion check leaves active HUD completely untouched.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: nil, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionComplete(sessionID))
        )
        #expect(coordinator.hudState == after)

        // If the user already transitioned to break, a late completion check updates stored session without spawning a HUD.
        coordinator.handleAction(.startBreak)
        #expect(coordinator.hudState == nil)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .sitting, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionComplete(sessionID))
        )
        #expect(coordinator.hudState == nil)
        #expect(coordinator.sessions.first(where: { $0.id == sessionID })?.deskPosition == .sitting)
    }

    @Test("Menu bar state reports daily sit/stand balance across sessions and credited meetings and resets at 06:00")
    func dailySitStandBalanceInMenuBarState() {
        let clock = VirtualClock(start: makeDate(day: 10, hour: 15, minute: 0))
        let yesterdaySitting = Session(
            start: makeDate(day: 9, hour: 14, minute: 0),
            end: makeDate(day: 9, hour: 14, minute: 25),
            completed: true,
            deskPosition: .sitting
        )
        let todaySit1 = Session(
            start: makeDate(day: 10, hour: 9, minute: 0),
            end: makeDate(day: 10, hour: 9, minute: 25),
            completed: true,
            deskPosition: .sitting
        )
        let todayStand1 = Session(
            start: makeDate(day: 10, hour: 10, minute: 0),
            end: makeDate(day: 10, hour: 10, minute: 25),
            completed: true,
            deskPosition: .standing
        )
        let todaySit2 = Session(
            start: makeDate(day: 10, hour: 11, minute: 0),
            end: makeDate(day: 10, hour: 11, minute: 25),
            completed: true,
            deskPosition: .sitting
        )
        let todayAbandoned = Session(
            start: makeDate(day: 10, hour: 12, minute: 0),
            end: makeDate(day: 10, hour: 12, minute: 5),
            completed: false,
            deskPosition: .standing
        )
        let todaySit3 = Session(
            start: makeDate(day: 10, hour: 13, minute: 0),
            end: makeDate(day: 10, hour: 13, minute: 25),
            completed: true,
            deskPosition: .sitting
        )

        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(sessions: [yesterdaySitting, todaySit1, todayStand1, todaySit2, todayAbandoned, todaySit3]),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { false }
        )

        // 3 completed sitting + 1 completed standing today (yesterday & abandoned excluded).
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 3, standingCount: 1))
        #expect(coordinator.menuBarState.dailyPostureBalance == DailyPostureBalance(sittingCount: 3, standingCount: 1))
        #expect(coordinator.menuBarState.postureBalanceText == "Today: 3 🪑 · 1 🧍")
        #expect(coordinator.menuBarState.postureSuggestion == PostureSuggestion(position: .standing, strength: .firm, consecutiveSittingCount: 2))

        // Crediting a standing meeting brings standing count to 2 -> "Today: 3 🪑 · 2 🧍".
        coordinator.recordMeetingPosture(.standing)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 3, standingCount: 2))
        #expect(coordinator.menuBarState.postureBalanceText == "Today: 3 🪑 · 2 🧍")
        #expect(coordinator.menuBarState.postureSuggestion == PostureSuggestion(position: .sitting, strength: .gentle, consecutiveSittingCount: 0))

        // A running session is not yet counted until it finishes into taskCompletePrompt.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        #expect(coordinator.menuBarState.postureBalanceText == "Today: 3 🪑 · 2 🧍")

        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.menuBarState.postureBalanceText == "Today: 4 🪑 · 2 🧍")

        // Next logical day (06:00) resets balance to 0 / 0.
        coordinator.handleAction(.stop)
        clock.now = makeDate(day: 11, hour: 6, minute: 0)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 0, standingCount: 0))
        #expect(coordinator.menuBarState.postureBalanceText == "Today: 0 🪑 · 0 🧍")
    }

    // MARK: - Ticket #7: Daily Bedtime Wind-Down Guard (22:15 / 22:30)

    @Test("Config provides bedtime defaults (22:15 / 22:30 / 10m snooze) and loads UserDefaults/CLI overrides including zero values")
    func configBedtimeDefaultsAndUserDefaultsOverrides() throws {
        let defaults = Config()
        #expect(defaults.windDownHour == 22)
        #expect(defaults.windDownMinute == 15)
        #expect(defaults.bedtimeHour == 22)
        #expect(defaults.bedtimeMinute == 30)
        #expect(defaults.bedtimeSnoozeSeconds == 10 * 60)
        #expect(defaults.dayStartHour == 6)

        let suiteName = "dev.marek.pomodorobar.tests.bedtime.\(UUID().uuidString)"
        let ud = try #require(UserDefaults(suiteName: suiteName))
        defer { ud.removePersistentDomain(forName: suiteName) }

        ud.set(21, forKey: "windDownHour")
        ud.set(0, forKey: "windDownMinute")
        ud.set(0, forKey: "bedtimeHour")
        ud.set(0, forKey: "bedtimeMinute")
        ud.set(300.0, forKey: "bedtimeSnoozeSeconds")
        ud.set(5, forKey: "dayStartHour")

        let loaded = Config.load(from: ud)
        #expect(loaded.windDownHour == 21)
        #expect(loaded.windDownMinute == 0)
        #expect(loaded.bedtimeHour == 0)
        #expect(loaded.bedtimeMinute == 0)
        #expect(loaded.bedtimeSnoozeSeconds == 300)
        #expect(loaded.dayStartHour == 5)
    }

    @Test("At 22:15 wind-down shows Stage 1 warm amber pill with soft sound, stops 25m idle nags, and offers wrap-up timer up to 22:30")
    func windDownAt2215SuppressesIdleNagAndOffersWrapUpTimer() throws {
        // Monday May 11, 2026 at 22:14.
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 14))
        let config = Config(taskDuration: 25 * 60, activityWindow: 15, snoozeDuration: 60, pollInterval: 5)
        let coordinator = makeCoordinator(clock: clock, config: config)

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // At 22:14, daytime idle activity can still show a normal startNag.
        for _ in 0..<3 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind == .startNag)
        #expect(effects.contains(.playSound(.windDown)) == false)

        // Crossing 22:15 replaces startNag with gentle Stage 1 warm amber wind-down pill and plays sound once.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 15)
        coordinator.tick()
        let windDown = try #require(coordinator.hudState)
        #expect(windDown.kind == .windDown)
        #expect(windDown.stage == .stage1)
        #expect(windDown.tone == .warmAmber)
        #expect(windDown.showsEdgeGlow == false)
        #expect(windDown.dismissAction == .promptDismiss)
        #expect(windDown.actions.contains(where: { $0.action == .startWrapUp }))
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)

        // Subsequent ticks during wind-down do not re-play the wind-down sound.
        clock.advance(by: 60)
        coordinator.tick()
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)

        // Dismissing wind-down and continuing sustained activity after 22:15 NEVER triggers a 25m startNag.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)

        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 18)
        for _ in 0..<5 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        #expect(coordinator.hudState?.kind != .startNag)

        // Starting the wrap-up timer at 22:20 runs a 10-minute focus session capped at 22:30.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 20)
        coordinator.handleAction(.startWrapUp)
        #expect(coordinator.state == .runningTask(endDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 30)))
        #expect(coordinator.hudState == nil)
        #expect(coordinator.sessions.count == 1)
    }

    @Test("Wind-down wrap-up offer appears when becoming idle between 22:15 and 22:30 after being busy at 22:15 without replaying sound")
    func windDownWrapUpOfferAppearsWhenBecomingIdleAfterBusyAt2215() throws {
        // Scenario 1: Running pomodoro crosses 22:15 and finishes at 22:20.
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 21, minute: 55))
        let config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, activityWindow: 15, pollInterval: 5)
        let coordinator = makeCoordinator(clock: clock, config: config)

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        #expect(coordinator.state == .runningTask(endDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 20)))

        // Cross 22:15 while running task -> wind-down sound plays once.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 15)
        coordinator.tick()
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)

        // Pomodoro completes at 22:20 -> user dismisses taskDone and becomes idle with 10m left before 22:30.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 20)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.hudState?.kind == .taskDone)

        coordinator.handleAction(.promptDismiss)
        coordinator.tick()
        #expect(coordinator.state == .idle)

        let wrapUpHUD = try #require(coordinator.hudState)
        #expect(wrapUpHUD.kind == .windDown)
        #expect(wrapUpHUD.stage == .stage1)
        #expect(wrapUpHUD.tone == .warmAmber)
        #expect(wrapUpHUD.actions == [
            HUDActionButton(title: "Wrap up (10m)", role: .primary, action: .startWrapUp)
        ])
        // Wind-down sound must NOT replay when the wrap-up offer appears.
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)

        // Dismissing the wrap-up offer keeps it dismissed on subsequent ticks.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 22)
        coordinator.tick()
        #expect(coordinator.hudState == nil)

        // Scenario 2: On break across 22:15 on next day -> ending break at 22:18 offers Wrap up (12m) without replaying sound.
        effects.removeAll()
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 22, minute: 13)
        coordinator.handleAction(.startBreak)
        #expect(coordinator.state == .onBreak(endDate: makeDate(year: 2026, month: 5, day: 12, hour: 22, minute: 18)))

        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 22, minute: 15)
        coordinator.tick()
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)

        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 22, minute: 18)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)
        coordinator.handleAction(.promptDismiss)
        coordinator.tick()

        let breakWrapUp = try #require(coordinator.hudState)
        #expect(breakWrapUp.kind == .windDown)
        #expect(breakWrapUp.actions == [
            HUDActionButton(title: "Wrap up (12m)", role: .primary, action: .startWrapUp)
        ])
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)
    }

    @Test("From 22:30 until 06:00 active usage shows warm-toned Bedtime HUD with +Xm past 22:30, escalates Stage 1-3 across midnight, and clears at 06:00")
    func bedtime2230To0600EscalatesAndWrapsMidnight() throws {
        // Start away from Mac at 22:29 -> crossing 22:30 while away should not show Bedtime HUD yet.
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 29))
        let config = Config(
            pollInterval: 5,
            stage2EscalationSeconds: 90,
            stage3EscalationSeconds: 240,
            nudgePulseInterval: 30
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleActivitySample(idleSeconds: 60)
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 30)
        coordinator.tick()
        #expect(coordinator.hudState == nil)

        // User becomes active at 22:35 -> Stage 1 warm amber Bedtime HUD (+5m past 22:30) + bedtime sound.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 35)
        coordinator.handleActivitySample(idleSeconds: 1)
        let stage1 = try #require(coordinator.hudState)
        #expect(stage1.kind == .bedtime)
        #expect(stage1.tone == .warmAmber)
        #expect(stage1.stage == .stage1)
        #expect(stage1.showsEdgeGlow == false)
        #expect(stage1.subtitle == "+5m past 22:30")
        #expect(effects.filter { $0 == .playSound(.bedtime) }.count == 1)

        // 90s ignored (22:36:30) -> Stage 2 card with nudge pulse, sound not replayed.
        clock.advance(by: 90)
        coordinator.handleActivitySample(idleSeconds: 1)
        coordinator.tick()
        let stage2 = try #require(coordinator.hudState)
        #expect(stage2.kind == .bedtime)
        #expect(stage2.tone == .warmAmber)
        #expect(stage2.stage == .stage2)
        #expect(stage2.nudgePulseCount == 1)
        #expect(stage2.showsEdgeGlow == false)
        #expect(stage2.subtitle == "+6m past 22:30")
        #expect(effects.filter { $0 == .playSound(.bedtime) }.count == 1)

        // 240s ignored (22:39:00) -> Stage 3 with warm amber click-through edge glow.
        clock.advance(by: 150)
        coordinator.tick()
        let stage3 = try #require(coordinator.hudState)
        #expect(stage3.kind == .bedtime)
        #expect(stage3.tone == .warmAmber)
        #expect(stage3.stage == .stage3)
        #expect(stage3.showsEdgeGlow == true)
        #expect(stage3.subtitle == "+9m past 22:30")

        // Wraps across midnight: at 00:00 next calendar day, still Bedtime (+90m past 22:30).
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 0, minute: 0)
        coordinator.tick()
        let postMidnight = try #require(coordinator.hudState)
        #expect(postMidnight.kind == .bedtime)
        #expect(postMidnight.stage == .stage3)
        #expect(postMidnight.showsEdgeGlow == true)
        #expect(postMidnight.subtitle == "+90m past 22:30")

        // Still active at 05:59 next morning.
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 5, minute: 59)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+449m past 22:30")

        // At 06:00 logical day reset -> Bedtime HUD & edge glow clear completely.
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 6, minute: 0)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
    }

    @Test("Past 22:30 Bedtime HUD offers only +10m snooze with no dismiss or Allow tonight bypass, re-arms escalation, and supports secondary hotkey")
    func bedtimeSnoozeOnlyNoBypassAndSecondaryHotkey() throws {
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 20))
        let config = Config(
            taskDuration: 25 * 60,
            activityWindow: 15,
            pollInterval: 5,
            stage2EscalationSeconds: 90,
            stage3EscalationSeconds: 240,
            bedtimeSnoozeSeconds: 10 * 60
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Start a 10m wrap-up timer at 22:20 -> completes cleanly at 22:30, seals session, and transitions to Bedtime HUD.
        coordinator.handleAction(.startWrapUp)
        #expect(coordinator.state == .runningTask(endDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 30)))

        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 30)
        coordinator.tick()
        #expect(coordinator.state == .idle)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == true)
        #expect(coordinator.sessions[0].end == makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 30))

        let initialBedtime = try #require(coordinator.hudState)
        #expect(initialBedtime.kind == .bedtime)
        #expect(initialBedtime.stage == .stage1)
        #expect(initialBedtime.tone == .warmAmber)
        #expect(initialBedtime.subtitle == "+0m past 22:30")
        #expect(initialBedtime.dismissAction == nil)
        #expect(initialBedtime.actions == [
            HUDActionButton(title: "+10m", role: .primary, action: .snoozeBedtime)
        ])
        #expect(effects.filter { $0 == .playSound(.bedtime) }.count == 1)
        #expect(effects.contains(.playSound(.taskComplete)) == false)

        // Escalate all the way to Stage 3 (4 minutes ignored -> 22:34).
        clock.advance(by: 240)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage3)
        #expect(coordinator.hudState?.showsEdgeGlow == true)

        // Attempting to dismiss, hit primary hotkey, or invoke daytime Pause cannot bypass Bedtime HUD.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState?.kind == .bedtime)
        coordinator.handleAction(.primaryHotkey)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.state == .idle)
        coordinator.handleAction(.pause(.restOfToday))
        #expect(coordinator.hudState?.kind == .bedtime)

        // Clicking +10m snooze hides Bedtime HUD for 10 minutes (until 22:44).
        coordinator.handleAction(.snoozeBedtime)
        #expect(coordinator.hudState == nil)

        // Active usage during the 10-minute snooze does not show Bedtime HUD or startNag.
        clock.advance(by: 9 * 60)
        for _ in 0..<4 {
            coordinator.handleActivitySample(idleSeconds: 1)
            clock.advance(by: 5)
        }
        coordinator.tick()
        #expect(coordinator.hudState == nil)

        // After 10-minute snooze expires (22:44) -> re-arms fresh at Stage 1 (+14m past 22:30) and replays bedtime sound.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 44)
        coordinator.tick()
        let rearmed = try #require(coordinator.hudState)
        #expect(rearmed.kind == .bedtime)
        #expect(rearmed.stage == .stage1)
        #expect(rearmed.showsEdgeGlow == false)
        #expect(rearmed.subtitle == "+14m past 22:30")
        #expect(effects.filter { $0 == .playSound(.bedtime) }.count == 2)

        // Re-armed escalation climbs back to Stage 2 -> Stage 3.
        clock.advance(by: 90)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage2)
        clock.advance(by: 150)
        coordinator.tick()
        #expect(coordinator.hudState?.stage == .stage3)
        #expect(coordinator.hudState?.showsEdgeGlow == true)

        // Secondary hotkey (⌃⌥⌘S) also triggers +10m snooze.
        coordinator.handleAction(.secondaryHotkey)
        #expect(coordinator.hudState == nil)
        clock.advance(by: 10 * 60)
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.subtitle == "+28m past 22:30")
    }

    @Test("Bedtime guard runs every day including Saturday and Sunday and is never suppressed by daytime Pause presets")
    func bedtimeRunsOnWeekendsAndIgnoresDaytimePausePresets() throws {
        let cal = makeCalendar()
        // May 9, 2026 is Saturday; May 10, 2026 is Sunday.
        let saturdayEvening = makeDate(year: 2026, month: 5, day: 9, hour: 15, minute: 0)
        let sundayEvening = makeDate(year: 2026, month: 5, day: 10, hour: 22, minute: 5)
        #expect(cal.component(.weekday, from: saturdayEvening) == 7) // Saturday
        #expect(cal.component(.weekday, from: sundayEvening) == 1)   // Sunday

        // Saturday: pause for Rest of Today at 15:00 -> wind-down at 22:15 and bedtime at 22:30 STILL fire!
        let clock = VirtualClock(start: saturdayEvening)
        let coordinator = makeCoordinator(clock: clock, config: Config(activityWindow: 15, pollInterval: 5))
        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleAction(.pause(.restOfToday))
        #expect(coordinator.isPaused == true)

        // Saturday 22:15 -> wind-down fires despite Rest of Today pause.
        clock.now = makeDate(year: 2026, month: 5, day: 9, hour: 22, minute: 15)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.hudState?.kind == .windDown)
        #expect(coordinator.hudState?.tone == .warmAmber)
        #expect(effects.contains(.playSound(.windDown)))

        // Saturday 22:30 -> bedtime fires despite Rest of Today pause.
        clock.now = makeDate(year: 2026, month: 5, day: 9, hour: 22, minute: 30)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+0m past 22:30")
        #expect(effects.contains(.playSound(.bedtime)))

        // Sunday 06:00 -> clears bedtime and expires Saturday's pause.
        clock.now = makeDate(year: 2026, month: 5, day: 10, hour: 6, minute: 0)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
        #expect(coordinator.isPaused == false)

        // Sunday 22:05: pause for 1 hour (until 23:05) -> wind-down at 22:15 and bedtime at 22:30 STILL fire!
        effects.removeAll()
        clock.now = sundayEvening
        coordinator.handleAction(.pause(.oneHour))
        #expect(coordinator.isPaused == true)

        clock.now = makeDate(year: 2026, month: 5, day: 10, hour: 22, minute: 15)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.hudState?.kind == .windDown)
        #expect(effects.contains(.playSound(.windDown)))

        clock.now = makeDate(year: 2026, month: 5, day: 10, hour: 22, minute: 30)
        coordinator.tick()
        #expect(coordinator.isPaused == true)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+0m past 22:30")
        #expect(effects.contains(.playSound(.bedtime)))
    }

    @Test("Custom configured wind-down, bedtime (including midnight), snooze duration, and dayStartHour govern Bedtime Guard")
    func customConfiguredBedtimeSchedule() throws {
        // Test custom 21:45 wind-down / 22:00 bedtime / 5m snooze / 05:00 day start.
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 21, minute: 44))
        let config = Config(
            dayStartHour: 5,
            windDownHour: 21,
            windDownMinute: 45,
            bedtimeHour: 22,
            bedtimeMinute: 0,
            bedtimeSnoozeSeconds: 5 * 60
        )
        let coordinator = makeCoordinator(clock: clock, config: config)

        coordinator.tick()
        #expect(coordinator.hudState == nil)

        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 21, minute: 45)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .windDown)
        #expect(coordinator.hudState?.title.contains("22:00") == true)

        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 12)
        coordinator.tick()
        let bedtime = try #require(coordinator.hudState)
        #expect(bedtime.kind == .bedtime)
        #expect(bedtime.subtitle == "+12m past 22:00")
        #expect(bedtime.actions == [HUDActionButton(title: "+5m", role: .primary, action: .snoozeBedtime)])

        // +5m snooze re-arms at 22:17.
        coordinator.handleAction(.snoozeBedtime)
        #expect(coordinator.hudState == nil)
        clock.advance(by: 4 * 60 + 59)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
        clock.advance(by: 1)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+17m past 22:00")

        // Clears at configured dayStartHour (05:00).
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 4, minute: 59)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .bedtime)
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 5, minute: 0)
        coordinator.tick()
        #expect(coordinator.hudState == nil)

        // Post-midnight configured bedtime (23:45 wind-down / 00:00 bedtime).
        let midnightClock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 23, minute: 45))
        let midnightConfig = Config(
            dayStartHour: 6,
            windDownHour: 23,
            windDownMinute: 45,
            bedtimeHour: 0,
            bedtimeMinute: 0
        )
        let midnightCoordinator = makeCoordinator(clock: midnightClock, config: midnightConfig)
        midnightCoordinator.tick()
        #expect(midnightCoordinator.hudState?.kind == .windDown)

        midnightClock.now = makeDate(year: 2026, month: 5, day: 12, hour: 0, minute: 10)
        midnightCoordinator.tick()
        #expect(midnightCoordinator.hudState?.kind == .bedtime)
        #expect(midnightCoordinator.hudState?.subtitle == "+10m past 00:00")
    }

    @Test("Active meetings silence wind-down and bedtime HUD and sound mid-call, and guard engages immediately on meeting end")
    func activeMeetingsSilenceWindDownAndBedtimeUntilMeetingEnds() throws {
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 10))
        let coordinator = makeCoordinator(clock: clock, config: Config(pollInterval: 5))
        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        let cal = CalendarInfo(id: "work", title: "Work")
        let windDownCall = CalendarEventSnapshot(
            id: "late-1",
            title: "West Coast Sync",
            startDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 10),
            endDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 25),
            calendarID: "work"
        )
        let bedtimeCall = CalendarEventSnapshot(
            id: "late-2",
            title: "Incident Bridge",
            startDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 27),
            endDate: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 55),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [cal], events: [windDownCall, bedtimeCall])
        #expect(coordinator.isInMeeting == true)

        // Crossing 22:15 during an active meeting must NOT show wind-down HUD or play wind-down sound.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 15)
        coordinator.tick()
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.windDown)))

        // When call 1 ends naturally at 22:25 (still in wind-down): wind-down evaluates immediately with Wrap up (5m).
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 25)
        coordinator.tick()
        #expect(coordinator.isInMeeting == false)
        let windDownHUD = try #require(coordinator.hudState)
        #expect(windDownHUD.kind == .windDown)
        #expect(windDownHUD.actions == [
            HUDActionButton(title: "Wrap up (5m)", role: .primary, action: .startWrapUp)
        ])
        #expect(effects.filter { $0 == .playSound(.windDown) }.count == 1)

        // Call 2 begins at 22:27 -> clears wind-down HUD and silences crossing 22:30 bedtime.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 27)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.hudState == nil)

        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 35)
        coordinator.tick()
        coordinator.handleActivitySample(idleSeconds: 1)
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.bedtime)))

        // Ending call 2 early at 22:40 -> Bedtime HUD takes priority over post-meeting breather and engages immediately.
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 40)
        coordinator.handleAction(.endMeetingEarly)
        #expect(coordinator.isInMeeting == false)
        let bedtimeHUD = try #require(coordinator.hudState)
        #expect(bedtimeHUD.kind == .bedtime)
        #expect(bedtimeHUD.stage == .stage1)
        #expect(bedtimeHUD.subtitle == "+10m past 22:30")
        #expect(effects.filter { $0 == .playSound(.bedtime) }.count == 1)
    }

    @Test("Past 22:30 non-wrap-up running timers and completion prompts auto-resolve cleanly to idle so bedtime cannot be bypassed")
    func past2230NonWrapUpTimersAndCompletionPromptsAutoResolveToBedtime() throws {
        // 1. Regular 25m pomodoro started at 22:10 finishes at 22:35 -> auto-resolves to idle & Bedtime HUD.
        let clock = VirtualClock(start: makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 10))
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, pollInterval: 5)
        )
        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.now = makeDate(year: 2026, month: 5, day: 11, hour: 22, minute: 35)
        coordinator.tick()

        #expect(coordinator.state == .idle)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == true)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+5m past 22:30")
        #expect(!effects.contains(.playSound(.taskComplete)))
        #expect(effects.contains(.playSound(.bedtime)))

        // 2. Break started at 22:27 on next day finishes at 22:32 -> auto-resolves to idle & Bedtime HUD.
        effects.removeAll()
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 22, minute: 27)
        coordinator.tick()
        coordinator.handleAction(.startBreak)
        clock.now = makeDate(year: 2026, month: 5, day: 12, hour: 22, minute: 32)
        coordinator.tick()

        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+2m past 22:30")
        #expect(!effects.contains(.playSound(.breakComplete)))
        #expect(effects.contains(.playSound(.bedtime)))

        // 3. Already on .taskCompletePrompt (finished at 22:28) when crossing 22:30 -> auto-resolves to Bedtime HUD.
        effects.removeAll()
        clock.now = makeDate(year: 2026, month: 5, day: 13, hour: 22, minute: 3)
        coordinator.tick()
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.now = makeDate(year: 2026, month: 5, day: 13, hour: 22, minute: 28)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.hudState?.kind == .taskDone)

        clock.now = makeDate(year: 2026, month: 5, day: 13, hour: 22, minute: 30)
        coordinator.tick()
        #expect(coordinator.state == .idle)
        #expect(coordinator.sessions.last?.completed == true)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+0m past 22:30")

        // 4. Already on .breakCompletePrompt (finished at 22:28) when crossing 22:30 -> auto-resolves to Bedtime HUD.
        clock.now = makeDate(year: 2026, month: 5, day: 14, hour: 22, minute: 23)
        coordinator.tick()
        coordinator.handleAction(.startBreak)
        clock.now = makeDate(year: 2026, month: 5, day: 14, hour: 22, minute: 28)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)
        #expect(coordinator.hudState?.kind == .breakDone)

        clock.now = makeDate(year: 2026, month: 5, day: 14, hour: 22, minute: 30)
        coordinator.tick()
        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState?.kind == .bedtime)
        #expect(coordinator.hudState?.subtitle == "+0m past 22:30")
    }

    @Test("Dismissing undetected desk toast silences midpoint checks for the session; failed recheck falls back to undetected toast")
    func dismissUndetectedToastSilencesSessionAndRecheckNilFallsBack() throws {
        let clock = VirtualClock(start: makeDate(day: 10, hour: 10, minute: 0))
        let coordinator = PomodoroCoordinator(
            config: Config(taskDuration: 20 * 60, breakDuration: 5 * 60),
            store: InMemorySessionStore(),
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: { true }
        )

        var effects: [CoordinatorEffect] = []
        coordinator.onEffect = { effects.append($0) }

        // Session 1: undetected at start -> dismiss silences midpoint checks for this session.
        coordinator.handleAction(.requestStartPomodoro)
        let s1ID = try #require(coordinator.currentSession?.id)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: nil, isCalibrated: true, hasCapturedFrame: false, purpose: .sessionStart(s1ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionUndetected)

        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)

        effects.removeAll()
        clock.advance(by: 10 * 60)
        coordinator.tick()
        #expect(effects.contains(.requestDeskCheck(.midpoint(s1ID))) == false)
        coordinator.handleAction(.stop)

        // Session 2: mismatch check followed by a failed recheck -> falls back to undetected toast.
        coordinator.handleAction(.requestStartPomodoro)
        let s2ID = try #require(coordinator.currentSession?.id)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, hasCapturedFrame: true, purpose: .sessionStart(s2ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionCheck(expected: .sitting, detected: .standing))

        coordinator.handleAction(.recheckDeskPosition)
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: nil, isCalibrated: true, hasCapturedFrame: false, purpose: .recheck(s2ID))
        )
        #expect(coordinator.hudState?.kind == .deskPositionUndetected)
        #expect(coordinator.hudState?.busyMessage == nil)
    }
}
