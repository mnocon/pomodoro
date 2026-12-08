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
    case preStartGate
    case sessionStart(UUID)
    case midpoint(UUID)
    case sessionComplete(UUID)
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
