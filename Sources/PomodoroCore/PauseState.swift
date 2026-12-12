import Foundation

/// Presets for temporarily pausing daytime idle/focus nudges.
/// Daytime pauses remain independent of the daily Bedtime Guard (#7).
public enum PausePreset: Equatable, Hashable {
    case minutes(Int)
    case restOfToday
    case untilNextMeetingEnds

    public static let fifteenMinutes: PausePreset = .minutes(15)
    public static let thirtyMinutes: PausePreset = .minutes(30)
    public static let oneHour: PausePreset = .minutes(60)
}

/// Active pause window owned by `PomodoroCoordinator`.
public struct PauseState: Equatable {
    public let preset: PausePreset
    public let until: Date

    public init(preset: PausePreset, until: Date) {
        self.preset = preset
        self.until = until
    }
}
