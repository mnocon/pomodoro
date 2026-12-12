import Foundation
import Testing
import PomodoroCore

@Suite("CalendarMeetings")
struct CalendarMeetingTests {
    @Test("Filters events to selected calendars, timed Busy non-declined meetings, merges adjacent/overlapping blocks, and persists selection")
    func filtersMergesAndPersistsCalendarSelection() throws {
        let suiteName = "dev.marek.pomodorobar.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = UserDefaultsPreferencesStore(defaults: defaults)
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 0))
        let coordinator = makeCoordinator(clock: clock, preferences: prefs)

        let workCal = CalendarInfo(id: "cal-work", title: "Work", sourceTitle: "Google", isEnabledByDefault: true)
        let personalCal = CalendarInfo(id: "cal-personal", title: "Personal", sourceTitle: "iCloud", isEnabledByDefault: true)
        let birthdaysCal = CalendarInfo(id: "cal-birthdays", title: "Birthdays", sourceTitle: "Other", isEnabledByDefault: false)

        let events: [CalendarEventSnapshot] = [
            // Valid timed busy meeting (accepted) on work calendar: 10:00–10:30
            CalendarEventSnapshot(
                id: "e1",
                title: "Standup",
                startDate: makeDate(hour: 10, minute: 0),
                endDate: makeDate(hour: 10, minute: 30),
                calendarID: "cal-work",
                isAllDay: false,
                availability: .busy,
                selfAttendeeStatus: .accepted
            ),
            // Adjacent (back-to-back) busy meeting (no self attendee): 10:30–11:00 -> merges with e1
            CalendarEventSnapshot(
                id: "e2",
                title: "Design Review",
                startDate: makeDate(hour: 10, minute: 30),
                endDate: makeDate(hour: 11, minute: 0),
                calendarID: "cal-work",
                isAllDay: false,
                availability: .busy,
                selfAttendeeStatus: .none
            ),
            // Overlapping busy meeting (tentative attendee, still not declined): 10:45–11:15 -> merges into 10:00–11:15
            CalendarEventSnapshot(
                id: "e3",
                title: "Quick Sync",
                startDate: makeDate(hour: 10, minute: 45),
                endDate: makeDate(hour: 11, minute: 15),
                calendarID: "cal-work",
                isAllDay: false,
                availability: .busy,
                selfAttendeeStatus: .tentative
            ),
            // Ignored: all-day event
            CalendarEventSnapshot(
                id: "e-allday",
                title: "Company Holiday",
                startDate: makeDate(hour: 0, minute: 0),
                endDate: makeDate(hour: 23, minute: 59),
                calendarID: "cal-work",
                isAllDay: true,
                availability: .busy,
                selfAttendeeStatus: .none
            ),
            // Ignored: Free / transparent block
            CalendarEventSnapshot(
                id: "e-free",
                title: "Lunch Reminder",
                startDate: makeDate(hour: 12, minute: 0),
                endDate: makeDate(hour: 13, minute: 0),
                calendarID: "cal-work",
                isAllDay: false,
                availability: .free,
                selfAttendeeStatus: .accepted
            ),
            // Ignored: declined invite
            CalendarEventSnapshot(
                id: "e-declined",
                title: "Optional All-Hands",
                startDate: makeDate(hour: 13, minute: 0),
                endDate: makeDate(hour: 14, minute: 0),
                calendarID: "cal-work",
                isAllDay: false,
                availability: .busy,
                selfAttendeeStatus: .declined
            ),
            // Separate later meeting on personal calendar: 14:00–14:30
            CalendarEventSnapshot(
                id: "e-personal",
                title: "Dentist",
                startDate: makeDate(hour: 14, minute: 0),
                endDate: makeDate(hour: 14, minute: 30),
                calendarID: "cal-personal",
                isAllDay: false,
                availability: .busy,
                selfAttendeeStatus: .none
            ),
            // Ignored by default because birthdays calendar is not enabled by default
            CalendarEventSnapshot(
                id: "e-bday",
                title: "Alex's Birthday",
                startDate: makeDate(hour: 15, minute: 0),
                endDate: makeDate(hour: 16, minute: 0),
                calendarID: "cal-birthdays",
                isAllDay: false,
                availability: .busy,
                selfAttendeeStatus: .none
            ),
        ]

        coordinator.updateCalendarSnapshot(
            authorizationStatus: .authorized,
            calendars: [workCal, personalCal, birthdaysCal],
            events: events
        )

        // First authorization defaults to calendars with isEnabledByDefault == true.
        #expect(coordinator.selectedCalendarIDs == Set(["cal-work", "cal-personal"]))
        #expect(prefs.selectedCalendarIDs == Set(["cal-work", "cal-personal"]))
        #expect(coordinator.meetingBlocks.count == 2)

        let merged = coordinator.meetingBlocks[0]
        #expect(merged.startDate == makeDate(hour: 10, minute: 0))
        #expect(merged.endDate == makeDate(hour: 11, minute: 15))
        #expect(merged.eventIDs == ["e1", "e2", "e3"])
        #expect(merged.title == "Standup")

        let second = coordinator.meetingBlocks[1]
        #expect(second.startDate == makeDate(hour: 14, minute: 0))
        #expect(second.endDate == makeDate(hour: 14, minute: 30))
        #expect(second.eventIDs == ["e-personal"])

        // Uncheck personal calendar and verify it persists across a fresh coordinator & UserDefaultsPreferencesStore.
        coordinator.handleAction(.toggleCalendarSelection("cal-personal"))
        #expect(coordinator.selectedCalendarIDs == Set(["cal-work"]))
        #expect(coordinator.meetingBlocks.count == 1)

        let reloadedPrefs = UserDefaultsPreferencesStore(defaults: defaults)
        let reloadedCoordinator = makeCoordinator(clock: clock, preferences: reloadedPrefs)
        reloadedCoordinator.updateCalendarSnapshot(
            authorizationStatus: .authorized,
            calendars: [workCal, personalCal, birthdaysCal],
            events: events
        )
        #expect(reloadedCoordinator.selectedCalendarIDs == Set(["cal-work"]))
        #expect(reloadedCoordinator.meetingBlocks.count == 1)

        // Unchecking the last remaining calendar persists an empty set (does NOT reset to defaults on relaunch).
        reloadedCoordinator.handleAction(.toggleCalendarSelection("cal-work"))
        #expect(reloadedCoordinator.selectedCalendarIDs.isEmpty)
        #expect(reloadedCoordinator.meetingBlocks.isEmpty)

        let thirdCoordinator = makeCoordinator(clock: clock, preferences: UserDefaultsPreferencesStore(defaults: defaults))
        thirdCoordinator.updateCalendarSnapshot(
            authorizationStatus: .authorized,
            calendars: [workCal, personalCal, birthdaysCal],
            events: events
        )
        #expect(thirdCoordinator.selectedCalendarIDs.isEmpty)
        #expect(thirdCoordinator.meetingBlocks.isEmpty)
    }

    @Test("Active meeting silences idle, focus, and posture nudges and displays remaining minutes in menu bar")
    func activeMeetingSilencesAllNudgesAndShowsMenuBarStatus() {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 20))
        var effects: [CoordinatorEffect] = []
        var stateChanges = 0
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(
                taskDuration: 10 * 60,
                breakDuration: 5 * 60,
                activityWindow: 10,
                pollInterval: 5,
                headsUpSeconds: 2 * 60
            ),
            isDeskCalibrated: { true }
        )
        coordinator.onEffect = { effects.append($0) }
        coordinator.onStateChanged = { stateChanges += 1 }

        let workCal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Architecture Sync",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(calendars: [workCal], events: [meeting])

        // Before 10:00: not in meeting, nextMeetingBlock is populated, idle nag triggers normally.
        #expect(coordinator.menuBarState.isInMeeting == false)
        #expect(coordinator.menuBarState.canEndMeetingEarly == false)
        #expect(coordinator.nextMeetingBlock?.id == "m1")

        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        #expect(coordinator.hudState?.kind == .startNag)

        // Advance to 10:00: meeting starts -> startNag cleared, menu bar shows 📅 In meeting (30m left).
        clock.advance(by: 40 * 60)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.activeMeetingBlock?.id == "m1")
        #expect(coordinator.hudState == nil)
        #expect(coordinator.menuBarState.isInMeeting == true)
        #expect(coordinator.menuBarState.canEndMeetingEarly == true)
        #expect(coordinator.menuBarState.title == "📅 In meeting (30m left)")

        // Sustained activity during meeting must NOT trigger idle nag.
        for _ in 0..<5 {
            coordinator.handleActivitySample(idleSeconds: 0)
        }
        #expect(coordinator.hudState == nil)

        // Advancing 5 minutes updates remaining minutes in menu bar and emits onStateChanged.
        let changesBefore = stateChanges
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.menuBarState.title == "📅 In meeting (25m left)")
        #expect(stateChanges > changesBefore)

        // Focus heads-up and posture nudges are also silenced during an active meeting.
        effects.removeAll()
        coordinator.handleAction(.startPomodoro(initialPosition: nil))
        // No automatic background desk check emitted during meeting.
        #expect(!effects.contains(where: {
            if case .requestDeskCheck = $0 { return true }
            return false
        }))
        // Even if a stale desk detection callback arrives, posture mismatch pill is suppressed.
        if let sessionID = coordinator.currentSession?.id {
            coordinator.handleDeskDetectionResult(
                DeskDetectionOutcome(
                    position: .standing,
                    isCalibrated: true,
                    hasCapturedFrame: true,
                    purpose: .sessionStart(sessionID)
                )
            )
            #expect(coordinator.hudState == nil)
        }
        // Advancing to 1 minute before task end (inside 2-minute heads-up window): heads-up & sound suppressed.
        clock.advance(by: 9 * 60)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.headsUp)))
    }

    @Test("Merged back-to-back meetings stay silent across the boundary and show a calm Stage 1 post-meeting breather pill on natural end")
    func naturalMeetingEndPresentsCalmPostMeetingBreatherPill() throws {
        let clock = VirtualClock(start: makeDate(hour: 10, minute: 0))
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, activityWindow: 10, pollInterval: 5)
        )

        let cal = CalendarInfo(id: "work", title: "Work")
        let events = [
            CalendarEventSnapshot(
                id: "b1",
                title: "Standup",
                startDate: makeDate(hour: 10, minute: 0),
                endDate: makeDate(hour: 10, minute: 30),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "b2",
                title: "1:1",
                startDate: makeDate(hour: 10, minute: 30),
                endDate: makeDate(hour: 11, minute: 0),
                calendarID: "work"
            ),
        ]
        coordinator.updateCalendarSnapshot(calendars: [cal], events: events)
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.menuBarState.title == "📅 In meeting (60m left)")

        // Crossing 10:30 boundary inside merged block must NOT trigger breather.
        clock.advance(by: 30 * 60)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.hudState == nil)
        #expect(coordinator.menuBarState.title == "📅 In meeting (30m left)")

        // Crossing 11:00 ends the merged block naturally -> Stage 1 post-meeting breather pill.
        clock.advance(by: 30 * 60)
        coordinator.tick()
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.menuBarState.title == "🍅")

        let hud = try #require(coordinator.hudState)
        #expect(hud.kind == .postMeetingBreather)
        #expect(hud.stage == .stage1)
        #expect(hud.showsEdgeGlow == false)
        #expect(hud.actions.map(\.title) == ["Break 5m", "Start Focus", "Pause 15m"])
        #expect(hud.actions.map(\.action) == [.startBreak, .requestStartPomodoro, .pause(.fifteenMinutes)])

        // Remains calm at Stage 1 even after several minutes and active input (no cold idle nag).
        clock.advance(by: 5 * 60)
        coordinator.tick()
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)
        #expect(coordinator.hudState?.showsEdgeGlow == false)

        // Clicking [Break 5m] starts a break and clears the breather pill.
        coordinator.handleAction(hud.actions[0].action)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 11, minute: 10)))
        #expect(coordinator.hudState == nil)

        // Verify [Pause 15m] and [Start Focus] also clear breather cleanly on a second meeting.
        coordinator.handleAction(.endBreak)
        let afternoon = CalendarEventSnapshot(
            id: "b3",
            title: "Sprint Planning",
            startDate: makeDate(hour: 12, minute: 0),
            endDate: makeDate(hour: 12, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarEvents([afternoon])
        clock.now = makeDate(hour: 12, minute: 10)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)

        clock.now = makeDate(hour: 12, minute: 30)
        coordinator.tick()
        #expect(coordinator.hudState?.kind == .postMeetingBreather)

        coordinator.handleAction(.pause(.fifteenMinutes))
        #expect(coordinator.isPaused == true)
        #expect(coordinator.hudState == nil)
    }

    @Test("End Meeting Early suppresses the remainder of the current merged block in memory without affecting later meetings")
    func endMeetingEarlySuppressesCurrentMergedBlockAndShowsBreather() throws {
        let clock = VirtualClock(start: makeDate(hour: 10, minute: 15))
        let coordinator = makeCoordinator(clock: clock)

        let cal = CalendarInfo(id: "work", title: "Work")
        let events = [
            CalendarEventSnapshot(
                id: "m1",
                title: "Sync 1",
                startDate: makeDate(hour: 10, minute: 0),
                endDate: makeDate(hour: 10, minute: 30),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "m2",
                title: "Sync 2",
                startDate: makeDate(hour: 10, minute: 30),
                endDate: makeDate(hour: 11, minute: 0),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "m3",
                title: "Later Review",
                startDate: makeDate(hour: 11, minute: 30),
                endDate: makeDate(hour: 12, minute: 0),
                calendarID: "work"
            ),
        ]
        coordinator.updateCalendarSnapshot(calendars: [cal], events: events)
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.activeMeetingBlock?.eventIDs == ["m1", "m2"])
        #expect(coordinator.nextMeetingBlock?.id == "m3")

        // End meeting early at 10:15 -> immediately leaves meeting mode and shows breather pill.
        coordinator.handleAction(.endMeetingEarly)
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.activeMeetingBlock == nil)
        #expect(coordinator.menuBarState.isInMeeting == false)
        #expect(coordinator.menuBarState.canEndMeetingEarly == false)
        #expect(coordinator.menuBarState.title == "🍅")
        #expect(coordinator.hudState?.kind == .postMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)

        // Dismiss breather and advance into the second half (10:40) of the early-ended merged block;
        // even after a calendar refresh with the unmodified events, the suppressed block stays suppressed.
        coordinator.handleAction(.promptDismiss)
        #expect(coordinator.hudState == nil)
        clock.now = makeDate(hour: 10, minute: 40)
        coordinator.updateCalendarEvents(events)
        coordinator.tick()
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.activeMeetingBlock == nil)
        #expect(coordinator.nextMeetingBlock?.id == "m3")

        // Calling endMeetingEarly when not in a meeting is a safe no-op.
        coordinator.handleAction(.endMeetingEarly)
        #expect(coordinator.hudState == nil)

        // Later separate meeting m3 still activates normally at 11:30.
        clock.now = makeDate(hour: 11, minute: 30)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.activeMeetingBlock?.id == "m3")
        #expect(coordinator.menuBarState.title == "📅 In meeting (30m left)")
    }

    @Test("Until next meeting ends pause preset targets active or upcoming meeting end and clears on natural or early meeting end")
    func pauseUntilNextMeetingEndsPreset() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 45))
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60, activityWindow: 10, pollInterval: 5)
        )

        // No meetings yet: preset unavailable and calling it is a no-op.
        #expect(coordinator.menuBarState.canPauseUntilNextMeetingEnds == false)
        coordinator.handleAction(.pause(.untilNextMeetingEnds))
        #expect(coordinator.isPaused == false)

        let cal = CalendarInfo(id: "work", title: "Work")
        let events = [
            CalendarEventSnapshot(
                id: "u1",
                title: "Standup",
                startDate: makeDate(hour: 10, minute: 0),
                endDate: makeDate(hour: 10, minute: 30),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "u2",
                title: "Deep Dive",
                startDate: makeDate(hour: 10, minute: 30),
                endDate: makeDate(hour: 11, minute: 0),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "u3",
                title: "Afternoon Sync",
                startDate: makeDate(hour: 12, minute: 0),
                endDate: makeDate(hour: 12, minute: 30),
                calendarID: "work"
            ),
        ]
        coordinator.updateCalendarSnapshot(calendars: [cal], events: events)
        #expect(coordinator.menuBarState.canPauseUntilNextMeetingEnds == true)

        // Idle startNag HUD exposes "Until meeting ends" when an upcoming meeting exists.
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        let nagHUD = try #require(coordinator.hudState)
        #expect(nagHUD.actions.contains(where: { $0.action == .pause(.untilNextMeetingEnds) }))

        // Pause until next meeting ends at 09:45 -> pauses until 11:00 (end of merged u1+u2 block).
        coordinator.handleAction(.pause(.untilNextMeetingEnds))
        #expect(coordinator.isPaused == true)
        #expect(coordinator.pauseState?.preset == .untilNextMeetingEnds)
        #expect(coordinator.pauseState?.until == makeDate(hour: 11, minute: 0))
        #expect(coordinator.hudState == nil)
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 1h 15m")

        // Sustained activity before meeting is suppressed while paused.
        coordinator.handleActivitySample(idleSeconds: 0)
        coordinator.handleActivitySample(idleSeconds: 0)
        #expect(coordinator.hudState == nil)

        // At 10:00 meeting begins -> menu bar displays meeting status.
        clock.now = makeDate(hour: 10, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.menuBarState.title == "📅 In meeting (60m left)")

        // At 11:00 meeting ends -> pause expires and post-meeting breather appears.
        clock.now = makeDate(hour: 11, minute: 0)
        coordinator.tick()
        #expect(coordinator.isPaused == false)
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)

        // Dismiss breather and advance into active afternoon meeting (12:10):
        // pausing until next meeting ends targets 12:30, and End Meeting Early clears both meeting and pause.
        coordinator.handleAction(.promptDismiss)
        clock.now = makeDate(hour: 12, minute: 10)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.menuBarState.canPauseUntilNextMeetingEnds == true)

        coordinator.handleAction(.pause(.untilNextMeetingEnds))
        #expect(coordinator.pauseState?.until == makeDate(hour: 12, minute: 30))

        coordinator.handleAction(.endMeetingEarly)
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.isPaused == false)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)
    }

    @Test("Denied calendar access degrades gracefully, unchecking active calendar exits without breather, and completions stay silent in meetings")
    func deniedAccessUncheckingActiveCalendarAndSilentCompletionInMeeting() {
        let clock = VirtualClock(start: makeDate(hour: 10, minute: 0))
        let prefs = InMemoryPreferencesStore(selectedCalendarIDs: Set(["work"]))
        var effects: [CoordinatorEffect] = []
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 5 * 60, breakDuration: 5 * 60),
            preferences: prefs
        )
        coordinator.onEffect = { effects.append($0) }

        // Denied access clears meetings, exposes status, and does not clobber saved calendar selection.
        coordinator.updateCalendarSnapshot(authorizationStatus: .denied, calendars: [], events: [])
        #expect(coordinator.menuBarState.calendarAuthorizationStatus == .denied)
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.menuBarState.canPauseUntilNextMeetingEnds == false)
        #expect(prefs.selectedCalendarIDs == Set(["work"]))

        // Re-authorize with an active meeting 10:00–10:30.
        let cal = CalendarInfo(id: "work", title: "Work")
        let meeting = CalendarEventSnapshot(
            id: "s1",
            title: "All-Hands",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work"
        )
        coordinator.updateCalendarSnapshot(authorizationStatus: .authorized, calendars: [cal], events: [meeting])
        #expect(coordinator.isInMeeting == true)

        // If a timer finishes mid-meeting, completion HUD and sound stay silenced.
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        effects.removeAll()
        clock.advance(by: 5 * 60)
        coordinator.tick()
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.taskComplete)))

        // Unchecking the active calendar exits meeting mode cleanly without showing a post-meeting breather.
        coordinator.handleAction(.stop)
        coordinator.handleAction(.toggleCalendarSelection("work"))
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.hudState == nil)
    }

    @Test("Meetings overlapping taskCompletePrompt, breakCompletePrompt, or onBreak ending mid-meeting resolve cleanly to idle and show post-meeting breather on end")
    func meetingsOverlappingPromptsOrMidMeetingBreakResolveToIdleAndShowBreather() throws {
        let clock = VirtualClock(start: makeDate(hour: 9, minute: 30))
        var effects: [CoordinatorEffect] = []
        let coordinator = makeCoordinator(
            clock: clock,
            config: Config(taskDuration: 25 * 60, breakDuration: 5 * 60)
        )
        coordinator.onEffect = { effects.append($0) }

        let cal = CalendarInfo(id: "work", title: "Work")
        let events = [
            CalendarEventSnapshot(
                id: "m1",
                title: "Standup",
                startDate: makeDate(hour: 10, minute: 0),
                endDate: makeDate(hour: 10, minute: 30),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "m2",
                title: "Design Sync",
                startDate: makeDate(hour: 11, minute: 0),
                endDate: makeDate(hour: 11, minute: 30),
                calendarID: "work"
            ),
            CalendarEventSnapshot(
                id: "m3",
                title: "Retro",
                startDate: makeDate(hour: 12, minute: 0),
                endDate: makeDate(hour: 12, minute: 30),
                calendarID: "work"
            ),
        ]
        coordinator.updateCalendarSnapshot(calendars: [cal], events: events)

        // 1. Meeting m1 starts while in .taskCompletePrompt (finished at 09:55, ignored until 10:00).
        coordinator.handleAction(.startPomodoro(initialPosition: .sitting))
        clock.now = makeDate(hour: 9, minute: 55)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)
        #expect(coordinator.hudState?.kind == .taskDone)

        clock.now = makeDate(hour: 10, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState == nil)
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions[0].completed == true)

        // When m1 ends at 10:30: zero stranded overtime, menu bar shows 🍅, Stage 1 post-meeting breather appears.
        clock.now = makeDate(hour: 10, minute: 30)
        coordinator.tick()
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.state == .idle)
        #expect(coordinator.menuBarState.title == "🍅")
        #expect(coordinator.menuBarState.overtimeSeconds == nil)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)
        coordinator.handleAction(.promptDismiss)

        // 2. Meeting m2 starts while in .breakCompletePrompt (break finished at 10:55, ignored until 11:00).
        clock.now = makeDate(hour: 10, minute: 50)
        coordinator.handleAction(.startBreak)
        clock.now = makeDate(hour: 10, minute: 55)
        coordinator.tick()
        #expect(coordinator.state == .breakCompletePrompt)
        #expect(coordinator.hudState?.kind == .breakDone)

        clock.now = makeDate(hour: 11, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState == nil)

        // When m2 ends at 11:30: zero stranded overtime, Stage 1 post-meeting breather appears.
        clock.now = makeDate(hour: 11, minute: 30)
        coordinator.tick()
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.state == .idle)
        #expect(coordinator.menuBarState.title == "🍅")
        #expect(coordinator.menuBarState.overtimeSeconds == nil)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)
        coordinator.handleAction(.promptDismiss)

        // 3. .onBreak started at 11:58 (ends 12:03) finishes mid-meeting during m3 (12:00-12:30).
        clock.now = makeDate(hour: 11, minute: 58)
        coordinator.handleAction(.startBreak)
        #expect(coordinator.state == .onBreak(endDate: makeDate(hour: 12, minute: 3)))

        clock.now = makeDate(hour: 12, minute: 0)
        coordinator.tick()
        #expect(coordinator.isInMeeting == true)
        #expect(coordinator.hudState == nil)

        effects.removeAll()
        clock.now = makeDate(hour: 12, minute: 3)
        coordinator.tick()
        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState == nil)
        #expect(!effects.contains(.playSound(.breakComplete)))

        // When m3 ends at 12:30: zero stranded overtime, Stage 1 post-meeting breather appears.
        clock.now = makeDate(hour: 12, minute: 30)
        coordinator.tick()
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.state == .idle)
        #expect(coordinator.menuBarState.title == "🍅")
        #expect(coordinator.menuBarState.overtimeSeconds == nil)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)
        #expect(coordinator.hudState?.stage == .stage1)
    }
}
