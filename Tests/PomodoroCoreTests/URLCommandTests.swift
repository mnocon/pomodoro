import Foundation
import Testing
import PomodoroCore

@Suite("URLCommands")
struct URLCommandTests {
    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func makeDate(
        year: Int = 2026,
        month: Int = 5,
        day: Int = 10,
        hour: Int = 10,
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
        config: Config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, longBreakDuration: 15 * 60)
    ) -> PomodoroCoordinator {
        PomodoroCoordinator(
            config: config,
            store: InMemorySessionStore(),
            preferences: InMemoryPreferencesStore(),
            clock: { clock.now },
            calendar: makeCalendar()
        )
    }

    @Test("pomodorobar://start and pomodorobar://end-meeting parse case-insensitively with trailing slashes and drive coordinator transitions")
    func startAndEndMeetingCommands() throws {
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://start"))) == .start)
        #expect(URLCommand(url: try #require(URL(string: "POMODOROBAR://START/"))) == .start)
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://end-meeting"))) == .endMeeting)
        #expect(URLCommand(url: try #require(URL(string: "PomodoroBar://End-Meeting///"))) == .endMeeting)

        let clock = VirtualClock(start: makeDate(hour: 10, minute: 10))
        let coordinator = makeCoordinator(clock: clock)

        // Safe no-op when not in a meeting
        let endedWhenNoMeeting = coordinator.handleURL(try #require(URL(string: "pomodorobar://end-meeting")))
        #expect(endedWhenNoMeeting == true)
        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState == nil)

        // Active meeting ends early and shows post-meeting breather HUD
        let workCal = CalendarInfo(id: "work", title: "Work", sourceTitle: "Google", isEnabledByDefault: true)
        let meeting = CalendarEventSnapshot(
            id: "m1",
            title: "Standup",
            startDate: makeDate(hour: 10, minute: 0),
            endDate: makeDate(hour: 10, minute: 30),
            calendarID: "work",
            isAllDay: false,
            availability: .busy,
            selfAttendeeStatus: .accepted
        )
        coordinator.updateCalendarSnapshot(authorizationStatus: .authorized, calendars: [workCal], events: [meeting])
        #expect(coordinator.isInMeeting == true)

        let ended = coordinator.handleURL(try #require(URL(string: "pomodorobar://end-meeting/")))
        #expect(ended == true)
        #expect(coordinator.isInMeeting == false)
        #expect(coordinator.hudState?.kind == .postMeetingBreather)

        // Start pomodoro via URL clears breather and begins countdown
        let started = coordinator.handleURL(try #require(URL(string: "POMODOROBAR://start")))
        #expect(started == true)
        #expect(coordinator.state == .runningTask(endDate: clock.now.addingTimeInterval(25 * 60)))
        #expect(coordinator.hudState == nil)
    }

    @Test("pomodorobar://break starts a regular break or a long break with ?long=true or ?long=1")
    func breakCommands() throws {
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break"))) == .startBreak(long: false))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break/"))) == .startBreak(long: false))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break?long=false"))) == .startBreak(long: false))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break?long=0"))) == .startBreak(long: false))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break?long=maybe"))) == .startBreak(long: false))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break?long=true"))) == .startBreak(long: true))
        #expect(URLCommand(url: try #require(URL(string: "POMODOROBAR://BREAK/?LONG=TRUE"))) == .startBreak(long: true))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://break?long=1"))) == .startBreak(long: true))

        // Regular break from idle
        let clock = VirtualClock(start: makeDate(hour: 11, minute: 0))
        let coordinator = makeCoordinator(clock: clock)
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://break"))) == true)
        #expect(coordinator.state == .onBreak(endDate: clock.now.addingTimeInterval(5 * 60)))

        // End break and complete a pomodoro, then start long break via ?long=true
        coordinator.handleAction(.endBreak)
        coordinator.handleAction(.requestStartPomodoro)
        clock.advance(by: 25 * 60)
        coordinator.tick()
        #expect(coordinator.state == .taskCompletePrompt)

        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://break?long=true"))) == true)
        #expect(coordinator.state == .onBreak(endDate: clock.now.addingTimeInterval(15 * 60)))
        #expect(coordinator.sessions.count == 1)
        #expect(coordinator.sessions.first?.completed == true)

        // End break and start long break from idle via ?long=1
        coordinator.handleAction(.endBreak)
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://break?long=1"))) == true)
        #expect(coordinator.state == .onBreak(endDate: clock.now.addingTimeInterval(15 * 60)))
    }

    @Test("pomodorobar://pause pauses for N minutes (defaulting to 30 on omitted or invalid minutes) and pomodorobar://resume ends pause")
    func pauseAndResumeCommands() throws {
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes=45"))) == .pause(minutes: 45))
        #expect(URLCommand(url: try #require(URL(string: "POMODOROBAR://PAUSE/?MINUTES=15"))) == .pause(minutes: 15))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause"))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes=abc"))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes=0"))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes=-10"))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes="))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes=99999999999999999999999"))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://pause?minutes=9223372036854775807"))) == .pause(minutes: 30))
        #expect(URLCommand(url: try #require(URL(string: "pomodorobar://resume"))) == .resume)
        #expect(URLCommand(url: try #require(URL(string: "POMODOROBAR://RESUME/"))) == .resume)

        let clock = VirtualClock(start: makeDate(hour: 12, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        // Resume when not paused is a safe no-op
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://resume"))) == true)
        #expect(coordinator.isPaused == false)

        // Pause for custom duration
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://pause?minutes=45"))) == true)
        #expect(coordinator.isPaused == true)
        #expect(coordinator.pauseState?.until == clock.now.addingTimeInterval(45 * 60))
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 45m")

        // Resume immediately clears pause
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://resume"))) == true)
        #expect(coordinator.isPaused == false)
        #expect(coordinator.menuBarState.title == "🍅")

        // Pause with invalid minutes defaults safely to 30m
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://pause?minutes=notanumber"))) == true)
        #expect(coordinator.isPaused == true)
        #expect(coordinator.pauseState?.until == clock.now.addingTimeInterval(30 * 60))
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 30m")

        // Pause with huge Int.max minutes defaults safely without overflow
        #expect(coordinator.handleURL(try #require(URL(string: "pomodorobar://pause?minutes=9223372036854775807"))) == true)
        #expect(coordinator.pauseState?.until == clock.now.addingTimeInterval(30 * 60))
        #expect(coordinator.menuBarState.title == "🍅 ⏸ 30m")
    }

    @Test("Unrecognized schemes, unknown commands, unexpected paths, and malformed inputs are ignored safely without altering state")
    func invalidURLsAreIgnoredSafely() throws {
        let invalidURLStrings = [
            "https://start",
            "http://pomodorobar/start",
            "other://end-meeting",
            "file:///tmp/start",
            "pomodorobar://",
            "pomodorobar:///",
            "pomodorobar://?minutes=15",
            "pomodorobar://unknown",
            "pomodorobar://quit",
            "pomodorobar://end_meeting",
            "pomodorobar://start/extra",
            "pomodorobar://end-meeting/now",
            "pomodorobar://unknown?%ZZ",
            "pomodorobar://unknown?===",
        ]

        let clock = VirtualClock(start: makeDate(hour: 14, minute: 0))
        let coordinator = makeCoordinator(clock: clock)

        var stateChangedCount = 0
        var effects: [CoordinatorEffect] = []
        coordinator.onStateChanged = { stateChangedCount += 1 }
        coordinator.onEffect = { effects.append($0) }

        let initialMenuBar = coordinator.menuBarState

        for raw in invalidURLStrings {
            let url = try #require(URL(string: raw), "Expected Foundation URL for \(raw)")
            #expect(URLCommand(url: url) == nil, "Expected nil command for \(raw)")
            #expect(coordinator.handleURL(url) == false, "Expected handleURL == false for \(raw)")
        }

        #expect(coordinator.state == .idle)
        #expect(coordinator.hudState == nil)
        #expect(coordinator.isPaused == false)
        #expect(coordinator.sessions.isEmpty)
        #expect(coordinator.menuBarState == initialMenuBar)
        #expect(stateChangedCount == 0)
        #expect(effects.isEmpty)
    }
}
