import AppKit
import CoreGraphics
import Foundation
import PomodoroCore

/// Thin OS-edge monitor that periodically samples seconds-since-last-input via
/// CGEventSource (no Accessibility permissions needed) and forwards sleep/wake
/// notifications to `PomodoroCoordinator`.
final class ActivityMonitor {
    private let pollInterval: TimeInterval
    private var timer: Timer?

    var onActivitySample: ((TimeInterval) -> Void)?
    var onSleep: ((TimeInterval) -> Void)?
    var onWake: (() -> Void)?

    init(config: Config) {
        self.pollInterval = config.pollInterval
    }

    func start() {
        let t = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.onActivitySample?(self.secondsSinceLastInput())
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.onSleep?(self.secondsSinceLastInput())
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onWake?()
        }
    }

    func secondsSinceLastInput() -> TimeInterval {
        // kCGAnyInputEventType has no Swift constant; ~0 is its raw value.
        if let anyInput = CGEventType(rawValue: ~UInt32(0)) {
            return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        }
        let types: [CGEventType] = [
            .keyDown, .mouseMoved, .leftMouseDown,
            .rightMouseDown, .scrollWheel, .leftMouseDragged
        ]
        return types
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }
}
