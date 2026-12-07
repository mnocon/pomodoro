import AppKit
import CoreGraphics
import Foundation

/// Watches for user input while no pomodoro is running and, after a sustained
/// stretch of activity, asks for the "start a pomodoro" nag to be shown.
/// It also measures the longest stretch without input during a pomodoro, so
/// a break already taken mid-pomodoro can be recognised.
/// Uses CGEventSource.secondsSinceLastEventType, which needs no permissions.
final class ActivityMonitor {
    private let config: Config
    private var timer: Timer?
    private var activeAccumulated: TimeInterval = 0
    private var snoozeUntil: Date = .distantPast

    /// Longest idle stretch seen since `resetAway()`.
    private var longestAway: TimeInterval = 0
    /// Set while the Mac sleeps: (when it went to sleep, idle time by then).
    private var sleepStart: (date: Date, idle: TimeInterval)?

    /// Should return true only when the engine is idle and no prompt is up.
    var shouldNag: (() -> Bool)?
    var onSustainedActivity: (() -> Void)?
    /// Whether away time should be measured right now (a pomodoro is running).
    var shouldTrackAway: (() -> Bool)?

    init(config: Config) {
        self.config = config
    }

    func start() {
        let t = Timer(timeInterval: config.pollInterval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // Sleep counts as away time; don't rely on the idle counter to span it.
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.sleepStart = (Date(), self.secondsSinceLastInput())
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let sleep = self.sleepStart else { return }
            self.sleepStart = nil
            if self.shouldTrackAway?() == true {
                let away = sleep.idle + Date().timeIntervalSince(sleep.date)
                self.longestAway = max(self.longestAway, away)
            }
        }
    }

    /// Start measuring afresh (a new pomodoro began).
    func resetAway() {
        longestAway = 0
    }

    /// Longest idle stretch since the last reset, including one still going on.
    func longestAwaySoFar() -> TimeInterval {
        var current = secondsSinceLastInput()
        // Just woke and the wake notification hasn't arrived yet.
        if let sleep = sleepStart {
            current = max(current, sleep.idle + Date().timeIntervalSince(sleep.date))
        }
        return max(longestAway, current)
    }

    func snooze() {
        snoozeUntil = Date().addingTimeInterval(config.snoozeDuration)
        activeAccumulated = 0
    }

    func reset() {
        activeAccumulated = 0
    }

    private func poll() {
        if shouldTrackAway?() == true {
            longestAway = max(longestAway, secondsSinceLastInput())
        }
        guard shouldNag?() == true, Date() >= snoozeUntil else {
            activeAccumulated = 0
            return
        }
        if secondsSinceLastInput() < config.pollInterval {
            activeAccumulated += config.pollInterval
        } else {
            activeAccumulated = 0
        }
        if activeAccumulated >= config.activityWindow {
            activeAccumulated = 0
            onSustainedActivity?()
        }
    }

    private func secondsSinceLastInput() -> TimeInterval {
        // kCGAnyInputEventType has no Swift constant; ~0 is its raw value.
        if let anyInput = CGEventType(rawValue: ~UInt32(0)) {
            return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        }
        let types: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown,
                                    .rightMouseDown, .scrollWheel, .leftMouseDragged]
        return types
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }
}
