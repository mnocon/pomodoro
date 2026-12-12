import Foundation
import Testing
import PomodoroCore

@Suite("SchedulePacing")
struct SchedulePacingTests {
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
        preferences: PreferencesStoring = InMemoryPreferencesStore(),
        isDeskCalibrated: @escaping () -> Bool = { false }
    ) -> PomodoroCoordinator {
        PomodoroCoordinator(
            config: config,
            store: store,
            preferences: preferences,
            clock: { clock.now },
            calendar: makeCalendar(),
            isDeskCalibrated: isDeskCalibrated
        )
    }

    @Test("Config provides 5-minute default meetingHeadsUpSeconds and loads UserDefaults/CLI override")
    func configMeetingHeadsUpSecondsDefaultAndOverride() throws {
        let defaultConfig = Config()
        #expect(defaultConfig.meetingHeadsUpSeconds == 5 * 60)

        let suiteName = "dev.marek.pomodorobar.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let loadedDefault = Config.load(from: defaults)
        #expect(loadedDefault.meetingHeadsUpSeconds == 5 * 60)

        defaults.set(420.0, forKey: "meetingHeadsUpSeconds")
        let loadedCustom = Config.load(from: defaults)
        #expect(loadedCustom.meetingHeadsUpSeconds == 420)
    }

    @Test("5-minute mid-pomodoro meeting heads-up pill offers Wrap & Take Break, saves partial session, and caps break at meeting start")
    func midPomodoroMeetingHeadsUpAndWrapAndTakeBreak() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 40))
        var effects: [CoordinatorEffect] = []
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, meetingHeadsUpSeconds: 5 * 60)
        )
        coordinator.onEffect = { effects.append($0) }

        let workCal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Design Sync",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [meeting])

        // Start a 25m pomodoro at 09:40 (ends at 10:05, overlapping 10:00 meeting).
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        #expect(coordinator.hudState == nil)

        // At 09:54 (6m before meeting) -> no meeting heads-up yet.
        clock.now = makeDate(hour: 9, minute: 54)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.headsUp)))

        // At 09:55 (5m before meeting) -> Stage 1 meetingHeadsUp pill with soft sound emitted once.
        clock.now = makeDate(hour: 9, minute: 55)
        coordinator.tick()
        let hud = try #require(coordinator.hudState)
        #expect(hud.kind == .meetingHeadsUp)
        #expect(hud.stage == .stage1)
        #expect(hud.showsEdgeGlow == false)
        #expect(hud.remainingSeconds == TimeInterval(5 * 60))
        #expect(hud.actions.map(\.title) == ["Wrap & Take Break"])
        #expect(hud.actions.map(\.action) == [.wrapAndTakeBreak])
        #expect(effects.filter { $0 == .playSound(.headsUp) }.count == 1)

        // Advancing 2 minutes to 09:57 updates remaining time without re-playing sound.
        clock.now = makeDate(hour: 9, minute: 57)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .meetingHeadsUp)
        #expect(coordinator.hudState?.remainingSeconds == TimeInterval(3 * 60))
        #expect(effects.filter { $0 == .playSound(.headsUp) }.count == 1)

        // Clicking Wrap & Take Break at 09:57 completes & saves partial session cleanly
        // and starts a break capped at meeting start (3m, ending 10:00).
        coordinator.handleAction(.wrapAndTakeBreak)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 10, minute: 0)))
        #expect(coordinator.hudState == nil)
        #expect(coordinator.sessions.count == 1)
        let saved = try #require(coordinator.sessions.first)
        #expect(saved.completed == true)
        #expect(saved.start == makeDate(hour: 9, minute: 40))
        #expect(saved.end == makeDate(hour: 9, minute: 57))
        #expect(saved.deskPosition == .sitting)

        // Dismissing a meetingHeadsUp suppresses it for the same meeting block.
        clock.now = makeDate(hour: 10, minute: 40)
        let secondMeeting = CalendarEventSnapshot(
            id: "m2",
            title: "1:1",
            startDate: makeDate(hour: 11, minute: 0),
            endDate: makeDate(hour: 11, minute: 30),
            calendarID: "work"
        )
        coordinator.handleAction(.endBreak)
        coordinator.updateCalendarEvents([secondMeeting])
        coordinator.handleAction(.startPomodoro(initialPosition: nil))
        clock.now = makeDate(hour: 10, minute: 55)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .meetingHeadsUp)
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)
        clock.now = makeDate(hour: 10, minute: 56)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
    }

    @Test("Running pomodoro auto-completes and saves partial session cleanly when a meeting begins, while explicit in-meeting start is preserved")
    func autoCompletesPartialPomodoroOnMeetingStart() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 45))
        var effects: [CoordinatorEffect] = []
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, meetingHeadsUpSeconds: 5 * 60)
        )
        coordinator.onEffect = { effects.append($0) }

        let workCal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Sprint Review",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [meeting])

        // Start a 25m pomodoro at 09:45 (scheduled to finish at 10:10).
        coordinator.handleAction(.startPomodoro(initialPosition: .standing))
        clock.now = makeDate(hour: 9, minute: 55)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .meetingHeadsUp)

        // User ignores heads-up and keeps working until 10:00 when meeting starts.
        effects.removeAll()
        clock.now = makeDate(hour: 10, minute: 0)
        coordinator.tick()

        // Partial pomodoro is auto-completed and saved cleanly; coordinator enters meeting mode silently.
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.state == .idle)
        #expect(coordinator.currentSession == nil)
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.taskComplete)))
        #expect(effects.contains(.reloadHistory))
        #expect(coordinator.menuBarState.title == "📅 In meeting (30m left)")

        #expect(coordinator.sessions.count == 1)
        let saved = try #require(coordinator.sessions.first)
        #expect(saved.completed == true)
        #expect(saved.start == makeDate(hour: 9, minute: 45))
        #expect(saved.end == makeDate(hour: 10, minute: 0))
        #expect(saved.deskPosition == .standing)

        // Explicitly starting a pomodoro while ALREADY in the meeting is NOT auto-completed on tick.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 10, minute: 25)))
        clock.now = makeDate(hour: 10, minute: 5)
        coordinator.tick()
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 10, minute: 25)))
        #expect(coordinator.sessions.count == 2)
    }

    @Test("Fit-to-meeting is offered in menu bar and idle HUD for 12-29 minutes before next meeting and ends 5 minutes before call")
    func fitToMeetingOfferedBetween12And29MinutesAndEndsFiveMinutesBeforeCall() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 30))
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, activityWindow: 10, pollInterval: 5)
        )

        let workCal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Product Sync",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [meeting])

        // 30m before meeting (09:30) -> nil (a full 25m + 5m break fits).
        #expect(coordinator.menuBarState.fitToMeetingOption == nil)

        // 29m before meeting (09:31) -> 24m + 5m break.
        clock.now = makeDate(hour: 9, minute: 31)
        let opt29 = try #require(coordinator.menuBarState.fitToMeetingOption)
        #expect(opt29.focusMinutes == 24)
        #expect(opt29.breakMinutes == 5)
        #expect(opt29.focusDuration == TimeInterval(24 * 60))
        #expect(opt29.title == "Fit to meeting (24m + 5m break)")

        // 12m before meeting (09:48) -> 7m + 5m break.
        clock.now = makeDate(hour: 9, minute: 48)
        let opt12 = try #require(coordinator.menuBarState.fitToMeetingOption)
        #expect(opt12.focusMinutes == 7)
        #expect(opt12.breakMinutes == 5)
        #expect(opt12.focusDuration == TimeInterval(7 * 60))
        #expect(opt12.title == "Fit to meeting (7m + 5m break)")

        // 11m before meeting (09:49) -> nil.
        clock.now = makeDate(hour: 9, minute: 49)
        #expect(coordinator.menuBarState.fitToMeetingOption == nil)

        // At 09:40 (20m before meeting): offered in BOTH menu bar and idle startNag HUD alongside Start Focus.
        clock.now = makeDate(hour: 9, minute: 40)
        let opt20 = try #require(coordinator.menuBarState.fitToMeetingOption)
        #expect(opt20.title == "Fit to meeting (15m + 5m break)")

        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        let hud = try #require(coordinator.hudState)
        #expect(hud.kind == .startNag)
        #expect(hud.actions.contains(where: { $0.title == "Start Focus" && $0.action == .promptPrimary }))
        #expect(hud.actions.contains(where: {
            $0.title == "Fit to meeting (15m + 5m break)" && $0.action == .startFitToMeeting
        }))

        // Triggering Fit to meeting starts a 15m focus session ending at 09:55 (5m before 10:00 call).
        coordinator.handleAction(.startFitToMeeting)
        #expect(coordinator.state == .runningTask(endDate: makeDate(hour: 9, minute: 55)))
        #expect(coordinator.hudState == nil)
        // Not offered while a focus session is already running.
        #expect(coordinator.menuBarState.fitToMeetingOption == nil)
    }

    @Test("Less than 10 minutes before a meeting suppresses full-pomodoro startNag and shows calm Stage 1 preMeetingBreather, replacing visible startNag on crossing")
    func preMeetingBreatherSuppressesStartNagUnderTenMinutes() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 52))
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, activityWindow: 10, pollInterval: 5)
        )

        let workCal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Architecture Review",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [meeting])

        // At 09:52 (8m before meeting, <10m): sustained activity does NOT show startNag;
        // instead shows calm Stage 1 preMeetingBreather pill suggesting breather/water/standing.
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        let preHUD = try #require(coordinator.hudState)
        #expect(preHUD.kind == .preMeetingBreather)
        #expect(preHUD.stage == .stage1)
        #expect(preHUD.showsEdgeGlow == false)
        #expect(preHUD.remainingSeconds == TimeInterval(8 * 60))
        let combinedCopy = (preHUD.title + " " + (preHUD.subtitle ?? "")).lowercased()
        #expect(combinedCopy.contains("water") || combinedCopy.contains("breather") || combinedCopy.contains("stretch"))
        #expect(combinedCopy.contains("stand"))

        // Remains calm at Stage 1 even after 5 minutes (no escalation to Stage 2/3, no edge glow).
        clock.now = makeDate(hour: 9, minute: 57)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .preMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)
        #expect(coordinator.hudState?.remainingSeconds == TimeInterval(3 * 60))

        // Dismissing preMeetingBreather suppresses re-showing it for the same upcoming meeting.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        #expect(coordinator.hudState == nil)

        // Now test crossing under 10m while startNag is already visible for a second meeting at 11:00.
        let meeting2 = CalendarEventSnapshot(
            id: "m2",
            title: "Team Sync",
            startDate: makeDate(hour: 11, minute: 0),
            endDate: makeDate(hour: 11, minute: 30),
            calendarID: "work"
        )
        clock.now = makeDate(hour: 10, minute: 50) // exactly 10m before 11:00
        coordinator.updateCalendarEvents([meeting2])
        coordinator.tick()
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        #expect(coordinator.hudState?.kind == .startNag)

        // Crossing under 10m (10:50:01 -> 9m 59s remaining) replaces startNag with preMeetingBreather.
        clock.now = makeDate(hour: 10, minute: 50, second: 1)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .preMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)

        // When the meeting begins at 11:00, preMeetingBreather clears silently.
        clock.now = makeDate(hour: 11, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.hudState == nil)
    }

    @Test("Automatic webcam detection of standing during a meeting credits posture idempotently and resets sitting streak")
    func automaticMeetingStandingDetectionCreditsPostureAndResetsStreak() throws {
        let clock = VirtualClock(start: makeDate(hour: 8, minute: 30))
        let store = InMemorySessionStore(sessions: [
            Session(
                id: UUID(),
                start: makeDate(hour: 8, minute: 0),
                end: makeDate(hour: 8, minute: 25),
                completed: true,
                deskPosition: .sitting
            ),
            Session(
                id: UUID(),
                start: makeDate(hour: 8, minute: 30),
                end: makeDate(hour: 8, minute: 55),
                completed: true,
                deskPosition: .sitting
            ),
        ])
        var effects: [CoordinatorEffect] = []
        let coordinator = makeCoordinator(
            clock: clock,
            store: store,
            isDeskCalibrated: { true }
        )
        coordinator.onEffect = { effects.append($0) }

        clock.now = makeDate(hour: 9, minute: 0)
        // Before meeting: 2 sitting sessions in a row -> firm standing suggestion.
        #expect(coordinator.postureSuggestion().position == .standing)
        #expect(coordinator.postureSuggestion().strength == .firm)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 2, standingCount: 0))

        let workCal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Standup",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [meeting])

        // Entering the meeting at 10:00 emits automatic background DeskCheckPurpose.meeting("m1").
        effects.removeAll()
        clock.now = makeDate(hour: 10, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(effects.contains(.requestDeskCheck(.meeting("m1"))))
        #expect(coordinator.menuBarState.isStandingConfirmedForActiveMeeting == false)

        // Sitting or unrecognized (nil) detection during a meeting stays completely silent and does not credit.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .sitting, isCalibrated: true, purpose: .meeting("m1"))
        )
        #expect(coordinator.hudState == nil)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 2, standingCount: 0))
        #expect(coordinator.menuBarState.isStandingConfirmedForActiveMeeting == false)

        // Standing detection during meeting credits .standing idempotently toward balance & resets streak.
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, purpose: .meeting("m1"))
        )
        #expect(coordinator.hudState == nil)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 2, standingCount: 1))
        #expect(coordinator.menuBarState.postureBalanceText == "Today: 2 🪑 · 1 🧍")
        #expect(coordinator.menuBarState.isStandingConfirmedForActiveMeeting == true)
        #expect(coordinator.postureSuggestion().position == .sitting)
        #expect(coordinator.postureSuggestion().consecutiveSittingCount == 0)

        // Repeated standing callback or manual confirmation for the same block is idempotent (no double credit).
        coordinator.handleDeskDetectionResult(
            DeskDetectionOutcome(position: .standing, isCalibrated: true, purpose: .meeting("m1"))
        )
        coordinator.handleAction(.confirmStandingForMeeting)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 2, standingCount: 1))

        // When the meeting ends at 10:30, post-meeting breather suggests Sitting (not Standing)
        // and keeps its 3 standard buttons intact.
        clock.now = makeDate(hour: 10, minute: 30)
        coordinator.tick()
        let postHUD = try #require(coordinator.hudState)
        #expect(postHUD.kind == .postMeetingBreather)
        #expect(postHUD.nextExpectedPosition == .sitting)
        #expect(postHUD.actions.map(\.title) == ["Break 5m", "Start Focus", "Pause 15m"])
    }

    @Test("Manual Standing for Call in preMeetingBreather and menu bar credits meeting posture idempotently and respects Pause Desk Checks Today")
    func manualMeetingStandingConfirmationAndPausedDeskChecks() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 53))
        let store = InMemorySessionStore(sessions: [
            Session(
                id: UUID(),
                start: makeDate(hour: 9, minute: 0),
                end: makeDate(hour: 9, minute: 25),
                completed: true,
                deskPosition: .sitting
            ),
        ])
        var effects: [CoordinatorEffect] = []
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, activityWindow: 10, pollInterval: 5),
            store: store,
            isDeskCalibrated: { true }
        )
        coordinator.onEffect = { effects.append($0) }

        let workCal = CalendarInfo(id: "work", title: "Work")
        let m1 = CalendarEventSnapshot(
            id: "m1",
            title: "Design Sync",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        let m2 = CalendarEventSnapshot(
            id: "m2",
            title: "1:1",
            startDate: makeDate(hour: 11, minute: 0),
            endDate: makeDate(hour: 11, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [m1, m2])

        // Under 10m before m1 -> preMeetingBreather exposes "Standing for Call" (.confirmStandingForMeeting).
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        let preHUD = try #require(coordinator.hudState)
        #expect(preHUD.kind == .preMeetingBreather)
        #expect(preHUD.actions.contains(where: {
            $0.title == "Standing for Call" && $0.action == .confirmStandingForMeeting
        }))

        // Clicking "Standing for Call" credits standing for m1, clears pill, and resets streak.
        coordinator.handleAction(.confirmStandingForMeeting)
        #expect(coordinator.hudState == nil)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 1, standingCount: 1))
        #expect(coordinator.postureSuggestion().position == .sitting)

        // When m1 begins at 10:00, standing is already confirmed so no duplicate credit or redundant check.
        effects.removeAll()
        clock.now = makeDate(hour: 10, minute: 0)
        coordinator.tick()
        #expect(coordinator.menuBarState.isStandingConfirmedForActiveMeeting == true)
        #expect(!effects.contains(.requestDeskCheck(.meeting("m1"))))
        coordinator.handleAction(.confirmStandingForMeeting)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 1, standingCount: 1))

        // Pause Desk Checks Today suppresses automatic meeting desk check for m2,
        // while manual menu confirmation during m2 still works.
        coordinator.handleAction(.toggleDeskChecksPausedToday)
        effects.removeAll()
        clock.now = makeDate(hour: 11, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(!effects.contains(.requestDeskCheck(.meeting("m2"))))
        #expect(coordinator.menuBarState.isStandingConfirmedForActiveMeeting == false)

        coordinator.handleAction(.confirmStandingForMeeting)
        #expect(coordinator.menuBarState.isStandingConfirmedForActiveMeeting == true)
        #expect(coordinator.dailyPostureBalance() == DailyPostureBalance(sittingCount: 1, standingCount: 2))
    }
}
