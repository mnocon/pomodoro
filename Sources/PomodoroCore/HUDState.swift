import Foundation

/// Visual escalation stage for non-blocking floating HUD prompts.
public enum EscalationStage: Int, Equatable, Comparable, CaseIterable {
    /// 0:00–1:30 — compact non-blocking pill.
    case stage1 = 1
    /// 1:30–4:00 — prominent frosted card with periodic gentle nudge pulse.
    case stage2 = 2
    /// 4:00+ — prominent card plus a thin, click-through screen-edge glow.
    case stage3 = 3

    public static func < (lhs: EscalationStage, rhs: EscalationStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Visual color tone for the HUD card and Stage 3 click-through edge glow.
public enum HUDTone: Equatable {
    /// Default cool/vibrant accent tone for focus, break, and posture nudges.
    case accent
    /// Warm amber tone reserved for bedtime wind-down and late-night guard (#7).
    case warmAmber
}

/// Semantic kind of floating HUD prompt currently displayed.
public enum HUDKind: Equatable {
    case taskHeadsUp
    case breakHeadsUp
    case meetingHeadsUp
    case taskDone
    case breakDone
    case startNag
    case deskPositionCheck(expected: DeskPosition, detected: DeskPosition?)
    case deskPositionUndetected
    case windDown
    case bedtime
    case preMeetingBreather
    case postMeetingBreather
}

/// Declarative action button rendered by the floating HUD.
public struct HUDActionButton: Equatable {
    public enum Role: Equatable {
        case primary
        case secondary
        case subtle
    }

    public let title: String
    public let role: Role
    public let action: CoordinatorAction

    public init(title: String, role: Role, action: CoordinatorAction) {
        self.title = title
        self.role = role
        self.action = action
    }
}

/// Complete observable snapshot rendered by the non-activating floating HUD.
public struct HUDState: Equatable {
    public let kind: HUDKind
    public let stage: EscalationStage
    public let tone: HUDTone
    public let title: String
    public let subtitle: String?
    /// Remaining countdown seconds for heads-up pills; nil for completion/idle prompts.
    public let remainingSeconds: TimeInterval?
    /// Elapsed overtime (or ignored prompt duration) in seconds for Stage 1–3 prompts.
    public let overtimeSeconds: TimeInterval?
    /// Increments periodically during Stage 2+ to trigger a gentle visual pulse.
    public let nudgePulseCount: Int
    /// Whether the thin click-through screen-edge glow should be shown (Stage 3).
    public let showsEdgeGlow: Bool
    /// Ordered action buttons shown on the pill/card.
    public let actions: [HUDActionButton]
    /// Dismiss action for the close button (nil when prompt cannot be dismissed).
    public let dismissAction: CoordinatorAction?
    /// Context metadata for tests and downstream tickets.
    public let awayDuration: TimeInterval?
    public let completedPosition: DeskPosition?
    public let nextExpectedPosition: DeskPosition?
    public let postureNudgeStrength: PostureNudgeStrength?
    public let canSaveSample: Bool
    public let busyMessage: String?

    public init(
        kind: HUDKind,
        stage: EscalationStage = .stage1,
        tone: HUDTone = .accent,
        title: String,
        subtitle: String? = nil,
        remainingSeconds: TimeInterval? = nil,
        overtimeSeconds: TimeInterval? = nil,
        nudgePulseCount: Int = 0,
        showsEdgeGlow: Bool = false,
        actions: [HUDActionButton] = [],
        dismissAction: CoordinatorAction? = .promptDismiss,
        awayDuration: TimeInterval? = nil,
        completedPosition: DeskPosition? = nil,
        nextExpectedPosition: DeskPosition? = nil,
        postureNudgeStrength: PostureNudgeStrength? = nil,
        canSaveSample: Bool = false,
        busyMessage: String? = nil
    ) {
        self.kind = kind
        self.stage = stage
        self.tone = tone
        self.title = title
        self.subtitle = subtitle
        self.remainingSeconds = remainingSeconds
        self.overtimeSeconds = overtimeSeconds
        self.nudgePulseCount = nudgePulseCount
        self.showsEdgeGlow = showsEdgeGlow
        self.actions = actions
        self.dismissAction = dismissAction
        self.awayDuration = awayDuration
        self.completedPosition = completedPosition
        self.nextExpectedPosition = nextExpectedPosition
        self.postureNudgeStrength = postureNudgeStrength
        self.canSaveSample = canSaveSample
        self.busyMessage = busyMessage
    }

    public var isSuggestingSkipBreak: Bool {
        kind == .taskDone && awayDuration != nil
    }
}

/// Built-in soft macOS sound cues emitted as side-effect intents by the coordinator.
public enum SoundCue: Equatable {
    case headsUp
    case taskComplete
    case breakComplete
    case windDown
    case bedtime
}
