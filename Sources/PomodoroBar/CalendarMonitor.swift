import EventKit
import Foundation
import PomodoroCore

/// Thin OS-edge adapter wrapping `EKEventStore`.
/// Requests Calendar read access gracefully, observes `.EKEventStoreChanged`,
/// and pushes normalized `[CalendarInfo]` and `[CalendarEventSnapshot]` values
/// into `PomodoroCore` on the main queue.
final class CalendarMonitor {
    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "dev.marek.pomodorobar.calendar", qos: .utility)
    private var changeObserver: NSObjectProtocol?
    private var refreshTimer: Timer?
    private var isStarted = false

    var onUpdate: ((CalendarAuthorizationStatus, [CalendarInfo], [CalendarEventSnapshot]) -> Void)?

    func start() {
        guard !isStarted else { return }
        isStarted = true

        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: nil
        ) { [weak self] _ in
            self?.refresh()
        }

        let timer = Timer(timeInterval: 5 * 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer

        requestAccessIfNeededAndRefresh()
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let observer = changeObserver {
            NotificationCenter.default.removeObserver(observer)
            changeObserver = nil
        }
        isStarted = false
    }

    func refresh() {
        let status = currentAuthorizationStatus()
        guard status == .authorized else {
            emit(status: status, calendars: [], events: [])
            return
        }
        fetchAndEmit()
    }

    private func requestAccessIfNeededAndRefresh() {
        switch currentAuthorizationStatus() {
        case .authorized:
            fetchAndEmit()
        case .notDetermined:
            emit(status: .notDetermined, calendars: [], events: [])
            if #available(macOS 14.0, *) {
                store.requestFullAccessToEvents { [weak self] granted, _ in
                    guard let self else { return }
                    if granted {
                        self.fetchAndEmit()
                    } else {
                        self.emit(status: self.currentAuthorizationStatus(), calendars: [], events: [])
                    }
                }
            } else {
                store.requestAccess(to: .event) { [weak self] granted, _ in
                    guard let self else { return }
                    if granted {
                        self.fetchAndEmit()
                    } else {
                        self.emit(status: self.currentAuthorizationStatus(), calendars: [], events: [])
                    }
                }
            }
        case .denied:
            emit(status: .denied, calendars: [], events: [])
        case .restricted:
            emit(status: .restricted, calendars: [], events: [])
        }
    }

    private func currentAuthorizationStatus() -> CalendarAuthorizationStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted, .writeOnly:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    private func fetchAndEmit() {
        queue.async { [weak self] in
            guard let self else { return }
            let ekCalendars = self.store.calendars(for: .event)
            let calendars: [CalendarInfo] = ekCalendars.map { cal in
                CalendarInfo(
                    id: cal.calendarIdentifier,
                    title: cal.title,
                    sourceTitle: cal.source?.title,
                    isEnabledByDefault: cal.type != .birthday
                )
            }

            let now = Date()
            let windowStart = now.addingTimeInterval(-12 * 3600)
            let windowEnd = now.addingTimeInterval(48 * 3600)
            let predicate = self.store.predicateForEvents(
                withStart: windowStart,
                end: windowEnd,
                calendars: ekCalendars
            )
            let ekEvents = self.store.events(matching: predicate)
            let snapshots: [CalendarEventSnapshot] = ekEvents.compactMap { event in
                guard let start = event.startDate,
                      let end = event.endDate,
                      let calID = event.calendar?.calendarIdentifier else {
                    return nil
                }
                let baseID = event.eventIdentifier ?? UUID().uuidString
                let occurrenceID = "\(baseID)@\(Int(start.timeIntervalSince1970))"
                return CalendarEventSnapshot(
                    id: occurrenceID,
                    title: event.title ?? "",
                    startDate: start,
                    endDate: end,
                    calendarID: calID,
                    isAllDay: event.isAllDay,
                    availability: Self.mapAvailability(event.availability),
                    selfAttendeeStatus: Self.mapSelfAttendeeStatus(event)
                )
            }

            self.emit(status: .authorized, calendars: calendars, events: snapshots)
        }
    }

    private func emit(
        status: CalendarAuthorizationStatus,
        calendars: [CalendarInfo],
        events: [CalendarEventSnapshot]
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(status, calendars, events)
        }
    }

    private static func mapAvailability(_ availability: EKEventAvailability) -> EventAvailability {
        switch availability {
        case .busy: return .busy
        case .free: return .free
        case .tentative: return .tentative
        case .unavailable: return .unavailable
        case .notSupported: return .notSupported
        @unknown default: return .notSupported
        }
    }

    private static func mapSelfAttendeeStatus(_ event: EKEvent) -> EventAttendeeStatus {
        guard let selfAttendee = event.attendees?.first(where: { $0.isCurrentUser }) else {
            return .none
        }
        switch selfAttendee.participantStatus {
        case .accepted: return .accepted
        case .declined: return .declined
        case .tentative: return .tentative
        case .pending: return .pending
        case .unknown, .delegated, .completed, .inProcess: return .unknown
        @unknown default: return .unknown
        }
    }
}
