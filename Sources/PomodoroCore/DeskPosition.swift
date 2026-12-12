import Foundation

public enum DeskPosition: String, Codable, CaseIterable, Equatable {
    case sitting
    case standing

    public var label: String {
        switch self {
        case .sitting: return "🪑 Sitting"
        case .standing: return "🧍 Standing"
        }
    }

    public var shortTitle: String {
        switch self {
        case .sitting: return "Sitting"
        case .standing: return "Standing"
        }
    }

    public var opposite: DeskPosition {
        switch self {
        case .sitting: return .standing
        case .standing: return .sitting
        }
    }
}

public enum DeskCheckPurpose: Equatable {
    case sessionStart(UUID)
    case recheck(UUID)
    case midpoint(UUID)
    case sessionComplete(UUID)
    case meeting(String)
}

public enum PostureNudgeStrength: Equatable {
    /// Gentle suggestion (e.g., after 1 sitting session, or suggesting sitting after standing).
    case gentle
    /// Firmer standing nudge after 2+ consecutive sitting sessions in the logical day.
    case firm
}

public struct DailyPostureBalance: Equatable {
    public let sittingCount: Int
    public let standingCount: Int

    public init(sittingCount: Int, standingCount: Int) {
        self.sittingCount = sittingCount
        self.standingCount = standingCount
    }

    public var summaryText: String {
        "Today: \(sittingCount) 🪑 · \(standingCount) 🧍"
    }
}

/// Timestamped posture event (from a completed pomodoro or a credited meeting).
public struct PostureEntry: Equatable {
    public let timestamp: Date
    public let position: DeskPosition

    public init(timestamp: Date, position: DeskPosition) {
        self.timestamp = timestamp
        self.position = position
    }
}

public struct PostureSuggestion: Equatable {
    public let position: DeskPosition
    public let strength: PostureNudgeStrength
    public let consecutiveSittingCount: Int

    public init(
        position: DeskPosition,
        strength: PostureNudgeStrength,
        consecutiveSittingCount: Int
    ) {
        self.position = position
        self.strength = strength
        self.consecutiveSittingCount = consecutiveSittingCount
    }
}

public struct DeskDetectionOutcome: Equatable {
    public let position: DeskPosition?
    public let isCalibrated: Bool
    public let hasCapturedFrame: Bool
    public let purpose: DeskCheckPurpose

    public init(
        position: DeskPosition?,
        isCalibrated: Bool,
        hasCapturedFrame: Bool = true,
        purpose: DeskCheckPurpose
    ) {
        self.position = position
        self.isCalibrated = isCalibrated
        self.hasCapturedFrame = hasCapturedFrame
        self.purpose = purpose
    }
}
