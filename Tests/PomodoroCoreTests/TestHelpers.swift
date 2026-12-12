import Foundation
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

func makeCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

func makeDate(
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

func makeCoordinator(
    clock: VirtualClock,
    config: Config = Config(taskDuration: 25 * 60, breakDuration: 5 * 60, extendIncrement: 5 * 60),
    store: SessionStoring = InMemorySessionStore(),
    preferences: PreferencesStoring = InMemoryPreferencesStore(),
    isDeskCalibrated: @escaping () -> Bool = { false },
    isModalDialogShowing: @escaping () -> Bool = { false }
) -> PomodoroCoordinator {
    PomodoroCoordinator(
        config: config,
        store: store,
        preferences: preferences,
        clock: { clock.now },
        calendar: makeCalendar(),
        isDeskCalibrated: isDeskCalibrated,
        isModalDialogShowing: isModalDialogShowing
    )
}
