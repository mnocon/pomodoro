import Foundation

/// High-level command resolved from a HUD interaction (hotkey, prompt button, or dismiss).
internal enum HUDCommand: Equatable {
    case noOp
    case startPomodoro
    case startBreak
    case extendTimer
    case dismissEnginePrompt
    case snoozeStartNag
    case snoozePostMeetingBreather
    case dismissHeadsUp
    case dismissMeetingHeadsUp
    case dismissPreMeetingBreather
    case dismissPostMeetingBreather
    case dismissWindDown
    case clearHUDOnly
    case recheckDeskPosition
    case stayInCurrentPosture
    case dismissDeskUndetected
    case wrapAndTakeBreak
    case confirmStandingForMeeting
    case startWrapUp
    case snoozeBedtime
}

/// Centralized per-`HUDKind` interaction policy collapsing repeated `HUDKind` switches
/// across hotkeys, prompt buttons, dismiss, and idle-transition preservation.
internal struct HUDKindPolicy {
    /// Override for primary hotkey; `nil` falls through to engine-state default.
    let primaryHotkey: HUDCommand?
    /// Action for secondary hotkey when the engine is `.idle`.
    let idleSecondaryHotkey: HUDCommand
    let promptPrimary: HUDCommand
    let promptSecondary: HUDCommand
    let promptDismiss: HUDCommand
    /// Whether this HUD kind remains visible when the engine transitions to `.idle`.
    let survivesIdleTransition: Bool
}

internal enum HUDActionRouter {
    static func policy(for kind: HUDKind) -> HUDKindPolicy {
        switch kind {
        case .taskHeadsUp, .breakHeadsUp:
            return HUDKindPolicy(
                primaryHotkey: nil,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .extendTimer,
                promptSecondary: .extendTimer,
                promptDismiss: .dismissHeadsUp,
                survivesIdleTransition: false
            )
        case .meetingHeadsUp:
            return HUDKindPolicy(
                primaryHotkey: .wrapAndTakeBreak,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .wrapAndTakeBreak,
                promptSecondary: .noOp,
                promptDismiss: .dismissMeetingHeadsUp,
                survivesIdleTransition: false
            )
        case .taskDone:
            return HUDKindPolicy(
                primaryHotkey: nil,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .startBreak,
                promptSecondary: .extendTimer,
                promptDismiss: .dismissEnginePrompt,
                survivesIdleTransition: false
            )
        case .breakDone:
            return HUDKindPolicy(
                primaryHotkey: nil,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .startPomodoro,
                promptSecondary: .extendTimer,
                promptDismiss: .dismissEnginePrompt,
                survivesIdleTransition: false
            )
        case .startNag:
            return HUDKindPolicy(
                primaryHotkey: nil,
                idleSecondaryHotkey: .snoozeStartNag,
                promptPrimary: .startPomodoro,
                promptSecondary: .snoozeStartNag,
                promptDismiss: .snoozeStartNag,
                survivesIdleTransition: true
            )
        case .deskPositionCheck:
            return HUDKindPolicy(
                primaryHotkey: .recheckDeskPosition,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .recheckDeskPosition,
                promptSecondary: .stayInCurrentPosture,
                promptDismiss: .clearHUDOnly,
                survivesIdleTransition: false
            )
        case .deskPositionUndetected:
            return HUDKindPolicy(
                primaryHotkey: nil,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .noOp,
                promptSecondary: .noOp,
                promptDismiss: .dismissDeskUndetected,
                survivesIdleTransition: false
            )
        case .windDown:
            return HUDKindPolicy(
                primaryHotkey: .startWrapUp,
                idleSecondaryHotkey: .noOp,
                promptPrimary: .startWrapUp,
                promptSecondary: .noOp,
                promptDismiss: .dismissWindDown,
                survivesIdleTransition: true
            )
        case .bedtime:
            return HUDKindPolicy(
                primaryHotkey: .noOp,
                idleSecondaryHotkey: .snoozeBedtime,
                promptPrimary: .snoozeBedtime,
                promptSecondary: .snoozeBedtime,
                promptDismiss: .noOp,
                survivesIdleTransition: true
            )
        case .preMeetingBreather:
            return HUDKindPolicy(
                primaryHotkey: .startBreak,
                idleSecondaryHotkey: .dismissPreMeetingBreather,
                promptPrimary: .startBreak,
                promptSecondary: .confirmStandingForMeeting,
                promptDismiss: .dismissPreMeetingBreather,
                survivesIdleTransition: true
            )
        case .postMeetingBreather:
            return HUDKindPolicy(
                primaryHotkey: .startBreak,
                idleSecondaryHotkey: .snoozePostMeetingBreather,
                promptPrimary: .startBreak,
                promptSecondary: .startPomodoro,
                promptDismiss: .dismissPostMeetingBreather,
                survivesIdleTransition: true
            )
        }
    }

    static func primaryHotkeyCommand(hud: HUDState?, engineState: PomodoroState) -> HUDCommand {
        if let hud {
            if hud.kind == .windDown {
                if engineState == .idle { return .startWrapUp }
            } else if let override = policy(for: hud.kind).primaryHotkey {
                return override
            }
            if hud.isSuggestingSkipBreak {
                return .startPomodoro
            }
        }
        switch engineState {
        case .idle, .breakCompletePrompt:
            return .startPomodoro
        case .taskCompletePrompt:
            return .startBreak
        case .runningTask, .onBreak:
            return .noOp
        }
    }

    static func secondaryHotkeyCommand(hud: HUDState?, engineState: PomodoroState) -> HUDCommand {
        switch engineState {
        case .runningTask, .onBreak, .taskCompletePrompt, .breakCompletePrompt:
            return .extendTimer
        case .idle:
            guard let kind = hud?.kind else { return .noOp }
            return policy(for: kind).idleSecondaryHotkey
        }
    }
}
