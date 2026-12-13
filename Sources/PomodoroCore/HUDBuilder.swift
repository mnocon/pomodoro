import Foundation

/// Pure declarative builders for every `HUDState` snapshot and escalation tier.
internal struct HUDBuilder {
    let config: Config
    let bedtimeSchedule: BedtimeSchedule

    func escalationMetrics(
        for elapsed: TimeInterval
    ) -> (stage: EscalationStage, nudgePulseCount: Int, showsEdgeGlow: Bool) {
        let clamped = max(0, elapsed)
        let stage: EscalationStage
        if clamped >= config.stage3EscalationSeconds {
            stage = .stage3
        } else if clamped >= config.stage2EscalationSeconds {
            stage = .stage2
        } else {
            stage = .stage1
        }
        let nudgePulseCount: Int
        if clamped >= config.stage2EscalationSeconds {
            let interval = max(1, config.nudgePulseInterval)
            nudgePulseCount = 1 + Int((clamped - config.stage2EscalationSeconds) / interval)
        } else {
            nudgePulseCount = 0
        }
        return (stage, nudgePulseCount, stage == .stage3)
    }

    func withBusyMessage(_ message: String?, on current: HUDState) -> HUDState {
        HUDState(
            kind: current.kind,
            stage: current.stage,
            tone: current.tone,
            title: current.title,
            subtitle: current.subtitle,
            remainingSeconds: current.remainingSeconds,
            overtimeSeconds: current.overtimeSeconds,
            nudgePulseCount: current.nudgePulseCount,
            showsEdgeGlow: current.showsEdgeGlow,
            actions: current.actions,
            dismissAction: current.dismissAction,
            awayDuration: current.awayDuration,
            completedPosition: current.completedPosition,
            nextExpectedPosition: current.nextExpectedPosition,
            postureNudgeStrength: current.postureNudgeStrength,
            canSaveSample: current.canSaveSample,
            busyMessage: message
        )
    }

    func makeBedtimeHUD(
        secondsPastBedtime: TimeInterval,
        escalationElapsed: TimeInterval
    ) -> HUDState {
        let metrics = escalationMetrics(for: escalationElapsed)
        return HUDState(
            kind: .bedtime,
            stage: metrics.stage,
            tone: .warmAmber,
            title: "Bedtime",
            subtitle: bedtimeSchedule.pastBedtimeLabel(secondsPastBedtime: secondsPastBedtime),
            remainingSeconds: nil,
            overtimeSeconds: secondsPastBedtime,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: [
                HUDActionButton(
                    title: "+\(config.bedtimeSnoozeShortLabel)",
                    role: .primary,
                    action: .snoozeBedtime
                )
            ],
            dismissAction: nil
        )
    }

    func makeWindDownHUD(remainingUntilBedtime: TimeInterval, canStartWrapUp: Bool) -> HUDState {
        var actions: [HUDActionButton] = []
        if canStartWrapUp, remainingUntilBedtime > 0 {
            let duration = min(config.taskDuration, remainingUntilBedtime)
            let label = MenuBarFormatter.wrapUpDurationLabel(duration)
            actions.append(
                HUDActionButton(title: "Wrap up (\(label))", role: .primary, action: .startWrapUp)
            )
        }
        return HUDState(
            kind: .windDown,
            stage: .stage1,
            tone: .warmAmber,
            title: "Wind down — bedtime at \(config.bedtimeTimeLabel)",
            subtitle: "Wrap up your evening before \(config.bedtimeTimeLabel)",
            remainingSeconds: remainingUntilBedtime,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: actions,
            dismissAction: .promptDismiss
        )
    }

    func makeMeetingHeadsUpHUD(meeting: MeetingBlock, remainingSeconds: TimeInterval) -> HUDState {
        let formatted = MenuBarFormatter.formatDuration(remainingSeconds)
        return HUDState(
            kind: .meetingHeadsUp,
            stage: .stage1,
            tone: .accent,
            title: "Meeting in \(formatted)",
            subtitle: meeting.title.isEmpty ? nil : meeting.title,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(title: "Wrap & Take Break", role: .primary, action: .wrapAndTakeBreak)
            ],
            dismissAction: .promptDismiss
        )
    }

    func makeHeadsUpHUD(kind: HUDKind, remainingSeconds: TimeInterval) -> HUDState {
        let formatted = MenuBarFormatter.formatDuration(remainingSeconds)
        let title = (kind == .taskHeadsUp)
            ? "Focus ending in \(formatted)"
            : "Break ending in \(formatted)"
        return HUDState(
            kind: kind,
            stage: .stage1,
            tone: .accent,
            title: title,
            subtitle: nil,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(title: "+\(config.extendShortLabel)", role: .secondary, action: .extend)
            ],
            dismissAction: .promptDismiss
        )
    }

    func makeTaskDoneHUD(
        overtimeSeconds: TimeInterval = 0,
        awayDuration: TimeInterval?,
        completedPosition: DeskPosition?,
        nextExpectedPosition: DeskPosition,
        offersLongBreak: Bool,
        busyMessage: String? = nil
    ) -> HUDState {
        let suggestingSkip = awayDuration != nil
        var actions: [HUDActionButton] = []
        if suggestingSkip {
            actions.append(HUDActionButton(title: "Skip Break", role: .primary, action: .skipBreak))
            actions.append(HUDActionButton(title: "Break (\(Config.compactDurationLabel(config.breakDuration)))", role: .secondary, action: .promptPrimary))
            if offersLongBreak {
                actions.append(HUDActionButton(title: "Long Break (\(config.longBreakShortLabel))", role: .secondary, action: .startLongBreak))
            }
        } else {
            actions.append(HUDActionButton(title: "Break (\(Config.compactDurationLabel(config.breakDuration)))", role: .primary, action: .promptPrimary))
            if offersLongBreak {
                actions.append(HUDActionButton(title: "Long Break (\(config.longBreakShortLabel))", role: .secondary, action: .startLongBreak))
            }
            actions.append(HUDActionButton(title: "+\(config.extendShortLabel)", role: .secondary, action: .promptSecondary))
            actions.append(HUDActionButton(title: "Skip Break", role: .subtle, action: .skipBreak))
        }
        let subtitle: String
        if let away = awayDuration {
            let mins = Int(away) / 60
            subtitle = "Away \(mins)m during session — ready for \(nextExpectedPosition.label)"
        } else {
            var parts: [String] = []
            if let completed = completedPosition {
                parts.append("Completed \(completed.label)")
            }
            parts.append("Next: \(nextExpectedPosition.label)")
            subtitle = parts.joined(separator: " · ")
        }
        let metrics = escalationMetrics(for: overtimeSeconds)
        return HUDState(
            kind: .taskDone,
            stage: metrics.stage,
            tone: .accent,
            title: "Pomodoro complete",
            subtitle: subtitle,
            overtimeSeconds: overtimeSeconds,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: actions,
            dismissAction: .promptDismiss,
            awayDuration: awayDuration,
            completedPosition: completedPosition,
            nextExpectedPosition: nextExpectedPosition,
            busyMessage: busyMessage
        )
    }

    func makeBreakDoneHUD(
        overtimeSeconds: TimeInterval = 0,
        nextExpectedPosition: DeskPosition,
        busyMessage: String? = nil
    ) -> HUDState {
        let metrics = escalationMetrics(for: overtimeSeconds)
        return HUDState(
            kind: .breakDone,
            stage: metrics.stage,
            tone: .accent,
            title: "Break over",
            subtitle: "Next target: \(nextExpectedPosition.label)",
            overtimeSeconds: overtimeSeconds,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: [
                HUDActionButton(title: "Start Pomodoro", role: .primary, action: .promptPrimary),
                HUDActionButton(title: "+\(config.extendShortLabel)", role: .secondary, action: .promptSecondary),
            ],
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition,
            busyMessage: busyMessage
        )
    }

    func makeStartNagHUD(
        elapsedSeconds: TimeInterval = 0,
        nextExpectedPosition: DeskPosition,
        fitToMeetingOption: FitToMeetingOption?,
        hasUpcomingOrActiveMeeting: Bool,
        busyMessage: String? = nil
    ) -> HUDState {
        let metrics = escalationMetrics(for: elapsedSeconds)
        var actions: [HUDActionButton] = [
            HUDActionButton(title: "Start Focus", role: .primary, action: .promptPrimary),
        ]
        if let fit = fitToMeetingOption {
            actions.append(
                HUDActionButton(title: fit.title, role: .secondary, action: .startFitToMeeting)
            )
        }
        actions.append(contentsOf: [
            HUDActionButton(title: "Pause 15m", role: .secondary, action: .pause(.fifteenMinutes)),
            HUDActionButton(title: "30m", role: .subtle, action: .pause(.thirtyMinutes)),
            HUDActionButton(title: "1h", role: .subtle, action: .pause(.oneHour)),
        ])
        if hasUpcomingOrActiveMeeting {
            actions.append(
                HUDActionButton(title: "Until meeting ends", role: .subtle, action: .pause(.untilNextMeetingEnds))
            )
        }
        actions.append(
            HUDActionButton(title: "Rest of today", role: .subtle, action: .pause(.restOfToday))
        )
        return HUDState(
            kind: .startNag,
            stage: metrics.stage,
            tone: .accent,
            title: "No pomodoro running",
            subtitle: "Suggested: \(nextExpectedPosition.label)",
            overtimeSeconds: elapsedSeconds,
            nudgePulseCount: metrics.nudgePulseCount,
            showsEdgeGlow: metrics.showsEdgeGlow,
            actions: actions,
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition,
            busyMessage: busyMessage
        )
    }

    func makeDeskPositionCheckHUD(
        suggestion: PostureSuggestion,
        detected: DeskPosition,
        canSaveSample: Bool
    ) -> HUDState {
        let expected = suggestion.position
        var actions: [HUDActionButton] = [
            HUDActionButton(title: "I'm \(expected.shortTitle) — Re-check", role: .primary, action: .recheckDeskPosition),
            HUDActionButton(title: "Stay \(detected.shortTitle)", role: .secondary, action: .stayInCurrentPosture),
        ]
        if canSaveSample {
            actions.append(HUDActionButton(title: "Save \(expected.shortTitle) Sample", role: .subtle, action: .saveDeskSample(expected)))
        }
        let stage: EscalationStage
        let title: String
        let subtitle: String
        switch suggestion.strength {
        case .firm:
            stage = .stage2
            title = "Time to stand (\(suggestion.consecutiveSittingCount) sitting in a row)"
            subtitle = "You've sat for \(suggestion.consecutiveSittingCount) sessions in a row · Detected \(detected.label)"
        case .gentle:
            stage = .stage1
            title = expected == .standing ? "Stand for this session?" : "Sit for this session?"
            if expected == .standing, suggestion.consecutiveSittingCount == 1 {
                subtitle = "1 sitting session in a row · Detected \(detected.label)"
            } else {
                subtitle = "Detected \(detected.label) · Suggested \(expected.label)"
            }
        }
        return HUDState(
            kind: .deskPositionCheck(expected: expected, detected: detected),
            stage: stage,
            tone: .accent,
            title: title,
            subtitle: subtitle,
            showsEdgeGlow: false,
            actions: actions,
            dismissAction: .promptDismiss,
            nextExpectedPosition: expected,
            postureNudgeStrength: suggestion.strength,
            canSaveSample: canSaveSample
        )
    }

    func makeDeskPositionUndetectedHUD(
        nextExpectedPosition: DeskPosition
    ) -> HUDState {
        HUDState(
            kind: .deskPositionUndetected,
            stage: .stage1,
            tone: .accent,
            title: "Desk position undetected",
            subtitle: "Suggested: \(nextExpectedPosition.label)",
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(
                    title: DeskPosition.sitting.label,
                    role: .secondary,
                    action: .overrideCurrentSessionPosition(.sitting)
                ),
                HUDActionButton(
                    title: DeskPosition.standing.label,
                    role: .secondary,
                    action: .overrideCurrentSessionPosition(.standing)
                ),
            ],
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition
        )
    }

    func makePreMeetingBreatherHUD(
        meeting: MeetingBlock,
        remainingSeconds: TimeInterval
    ) -> HUDState {
        let remLabel = MenuBarFormatter.formatMeetingRemaining(remainingSeconds)
        let title = "Meeting in \(remLabel) — take a breather"
        let subtitle: String
        if meeting.title.isEmpty {
            subtitle = "Stretch, grab water, or stand for the upcoming call"
        } else {
            subtitle = "\(meeting.title) · Stretch, grab water, or stand for the call"
        }
        return HUDState(
            kind: .preMeetingBreather,
            stage: .stage1,
            tone: .accent,
            title: title,
            subtitle: subtitle,
            remainingSeconds: remainingSeconds,
            overtimeSeconds: nil,
            nudgePulseCount: 0,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(title: "Take Break", role: .primary, action: .startBreak),
                HUDActionButton(title: "Standing for Call", role: .secondary, action: .confirmStandingForMeeting),
                HUDActionButton(title: "Until meeting ends", role: .subtle, action: .pause(.untilNextMeetingEnds)),
            ],
            dismissAction: .promptDismiss
        )
    }

    func makePostMeetingBreatherHUD(
        endedMeeting: MeetingBlock,
        nextExpectedPosition: DeskPosition
    ) -> HUDState {
        let subtitle: String
        if endedMeeting.title.isEmpty {
            subtitle = "Take a quick breather · Next: \(nextExpectedPosition.label)"
        } else {
            subtitle = "\(endedMeeting.title) · Next: \(nextExpectedPosition.label)"
        }
        return HUDState(
            kind: .postMeetingBreather,
            stage: .stage1,
            tone: .accent,
            title: "Meeting ended",
            subtitle: subtitle,
            showsEdgeGlow: false,
            actions: [
                HUDActionButton(
                    title: "Break \(Config.compactDurationLabel(config.breakDuration))",
                    role: .primary,
                    action: .startBreak
                ),
                HUDActionButton(
                    title: "Start Focus",
                    role: .secondary,
                    action: .requestStartPomodoro
                ),
                HUDActionButton(
                    title: "Pause 15m",
                    role: .subtle,
                    action: .pause(.fifteenMinutes)
                ),
            ],
            dismissAction: .promptDismiss,
            nextExpectedPosition: nextExpectedPosition
        )
    }
}
