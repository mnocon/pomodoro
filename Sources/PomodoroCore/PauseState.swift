import Foundation

/// Presets for temporarily pausing idle/focus nudges.
/// Extensible for downstream schedule-aware presets (e.g. `.until(meetingEnd)` in #6)
/// while keeping daytime pauses independent of the Bedtime Guard (#7).
public enum PausePreset: Equatable, Hashable {
    case minutes(Int)
    case restOfToday
    case until(Date)
    case untilNextMeetingEnds

    public static let fifteenMinutes: PausePreset = .minutes(15)
    public static let thirtyMinutes: PausePreset = .minutes(30)
    public static let oneHour: PausePreset = .minutes(60)
}

/// Active pause window owned by `PomodoroCoordinator`.
public struct PauseState: Equatable {
    public let preset: PausePreset
    public let until: Date
    /// Daytime pause presets suppress idle/focus nudges only; Bedtime Guard (#7)
    /// evaluates independently of daytime pauses.
    public let isDaytimePause: Bool

    public init(preset: PausePreset, until: Date, isDaytimePause: Bool = true) {
        self.preset = preset
        self.until = until
        self.isDaytimePause = isDaytimePause
    }
}
