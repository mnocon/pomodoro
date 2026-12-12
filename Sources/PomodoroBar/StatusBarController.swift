import AppKit
import PomodoroCore

/// Owns the NSStatusItem: renders `MenuBarState` snapshots from `PomodoroCoordinator`
/// and dispatches user actions back to the coordinator.
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let config: Config
    private var currentState: MenuBarState

    private let headerItem = NSMenuItem()
    private let balanceHeaderItem = NSMenuItem()
    private let resumeItem = NSMenuItem()
    private let endMeetingEarlyItem = NSMenuItem()
    private let standingDuringMeetingItem = NSMenuItem()
    private let startItem = NSMenuItem()
    private let fitToMeetingItem = NSMenuItem()
    private let stopItem = NSMenuItem()
    private let extendItem = NSMenuItem()
    private let breakItem = NSMenuItem()
    private let pauseItem = NSMenuItem()
    private let pause15Item = NSMenuItem()
    private let pause30Item = NSMenuItem()
    private let pause60Item = NSMenuItem()
    private let pauseUntilNextMeetingEndsItem = NSMenuItem()
    private let pauseRestOfTodayItem = NSMenuItem()
    private let calendarsItem = NSMenuItem()
    private let calendarsSubmenu = NSMenu()
    private let soundsItem = NSMenuItem()
    private let loginItem = NSMenuItem()
    private let deskPositionItem = NSMenuItem()

    private let deskStatusItem = NSMenuItem()
    private let deskNextTargetItem = NSMenuItem()
    private let deskSamplesCountItem = NSMenuItem()
    private let pauseDeskChecksItem = NSMenuItem()
    private let markSittingItem = NSMenuItem()
    private let markStandingItem = NSMenuItem()

    var onAction: ((CoordinatorAction) -> Void)?
    var onShowSummary: (() -> Void)?
    var onOpenCalendarSettings: (() -> Void)?

    // Desk position callbacks
    var lastDetectedPosition: () -> DeskPosition? = { nil }
    var sampleCounts: () -> (sitting: Int, standing: Int) = { (0, 0) }
    var onDetectDeskPosition: (() -> Void)?
    var onCaptureDeskSample: ((DeskPosition) -> Void)?
    var onOpenSamplesFolder: (() -> Void)?

    init(initialState: MenuBarState, config: Config) {
        self.currentState = initialState
        self.config = config
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusItem.button?.font = NSFont.monospacedDigitSystemFont(
            ofSize: NSFont.systemFontSize, weight: .regular)
        statusItem.menu = buildMenu()
        render(initialState)
    }

    func render(_ state: MenuBarState) {
        currentState = state
        statusItem.button?.title = state.title
        headerItem.title = state.headerText
        balanceHeaderItem.title = state.postureBalanceText
    }

    // MARK: - Menu

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        headerItem.isEnabled = false
        menu.addItem(headerItem)
        balanceHeaderItem.isEnabled = false
        menu.addItem(balanceHeaderItem)
        menu.addItem(.separator())

        resumeItem.title = "Resume"
        resumeItem.target = self
        resumeItem.action = #selector(resumePause)
        resumeItem.isHidden = true
        menu.addItem(resumeItem)

        endMeetingEarlyItem.title = "End Meeting Early"
        endMeetingEarlyItem.target = self
        endMeetingEarlyItem.action = #selector(endMeetingEarly)
        endMeetingEarlyItem.isHidden = true
        menu.addItem(endMeetingEarlyItem)

        standingDuringMeetingItem.title = "Standing During Meeting 🧍"
        standingDuringMeetingItem.target = self
        standingDuringMeetingItem.action = #selector(confirmStandingDuringMeeting)
        standingDuringMeetingItem.isHidden = true
        menu.addItem(standingDuringMeetingItem)

        startItem.title = "Start Pomodoro"
        startItem.target = self
        startItem.action = #selector(startPomodoro)
        startItem.keyEquivalent = "p"
        startItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(startItem)

        fitToMeetingItem.target = self
        fitToMeetingItem.action = #selector(startFitToMeeting)
        fitToMeetingItem.isHidden = true
        menu.addItem(fitToMeetingItem)

        stopItem.title = "Stop Pomodoro"
        stopItem.target = self
        stopItem.action = #selector(stopPomodoro)
        menu.addItem(stopItem)

        extendItem.title = "Extend +\(config.extendLabel)"
        extendItem.target = self
        extendItem.action = #selector(extendCurrent)
        extendItem.keyEquivalent = "s"
        extendItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(extendItem)

        breakItem.target = self
        breakItem.action = #selector(breakAction)
        menu.addItem(breakItem)

        pauseItem.title = "Pause"
        pauseItem.submenu = buildPauseMenu()
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        deskPositionItem.title = "Desk Position"
        deskPositionItem.submenu = buildDeskPositionMenu()
        menu.addItem(deskPositionItem)

        calendarsSubmenu.autoenablesItems = false
        calendarsItem.title = "Calendars"
        calendarsItem.submenu = calendarsSubmenu
        menu.addItem(calendarsItem)

        let summaryItem = NSMenuItem(title: "History…",
                                     action: #selector(showSummary), keyEquivalent: "")
        summaryItem.target = self
        menu.addItem(summaryItem)

        menu.addItem(.separator())

        soundsItem.title = "Sounds"
        soundsItem.target = self
        soundsItem.action = #selector(toggleSounds)
        menu.addItem(soundsItem)

        loginItem.title = "Start at Login"
        loginItem.target = self
        loginItem.action = #selector(toggleLoginItem)
        menu.addItem(loginItem)

        let quitItem = NSMenuItem(title: "Quit PomodoroBar",
                                  action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func buildPauseMenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        pause15Item.title = "15 min"
        pause15Item.target = self
        pause15Item.action = #selector(pause15Min)
        submenu.addItem(pause15Item)

        pause30Item.title = "30 min"
        pause30Item.target = self
        pause30Item.action = #selector(pause30Min)
        submenu.addItem(pause30Item)

        pause60Item.title = "1 hour"
        pause60Item.target = self
        pause60Item.action = #selector(pause1Hour)
        submenu.addItem(pause60Item)

        pauseUntilNextMeetingEndsItem.title = "Until Next Meeting Ends"
        pauseUntilNextMeetingEndsItem.target = self
        pauseUntilNextMeetingEndsItem.action = #selector(pauseUntilNextMeetingEnds)
        pauseUntilNextMeetingEndsItem.isHidden = true
        submenu.addItem(pauseUntilNextMeetingEndsItem)

        submenu.addItem(.separator())

        pauseRestOfTodayItem.title = "Rest of Today"
        pauseRestOfTodayItem.target = self
        pauseRestOfTodayItem.action = #selector(pauseRestOfToday)
        submenu.addItem(pauseRestOfTodayItem)

        return submenu
    }

    private func buildDeskPositionMenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        deskStatusItem.isEnabled = false
        submenu.addItem(deskStatusItem)

        deskNextTargetItem.isEnabled = false
        submenu.addItem(deskNextTargetItem)

        deskSamplesCountItem.isEnabled = false
        submenu.addItem(deskSamplesCountItem)

        submenu.addItem(.separator())

        let detectNow = NSMenuItem(title: "Detect Desk Position Now",
                                   action: #selector(detectDeskPositionNow),
                                   keyEquivalent: "")
        detectNow.target = self
        submenu.addItem(detectNow)

        pauseDeskChecksItem.title = "Pause Desk Checks Today"
        pauseDeskChecksItem.target = self
        pauseDeskChecksItem.action = #selector(togglePauseDeskChecksToday)
        submenu.addItem(pauseDeskChecksItem)

        submenu.addItem(.separator())

        let saveSitting = NSMenuItem(title: "Save Current View as Sitting 🪑",
                                     action: #selector(saveCurrentAsSitting),
                                     keyEquivalent: "")
        saveSitting.target = self
        submenu.addItem(saveSitting)

        let saveStanding = NSMenuItem(title: "Save Current View as Standing 🧍",
                                      action: #selector(saveCurrentAsStanding),
                                      keyEquivalent: "")
        saveStanding.target = self
        submenu.addItem(saveStanding)

        submenu.addItem(.separator())

        markSittingItem.title = "Mark Current Pomodoro as Sitting 🪑"
        markSittingItem.target = self
        markSittingItem.action = #selector(markCurrentSitting)
        submenu.addItem(markSittingItem)

        markStandingItem.title = "Mark Current Pomodoro as Standing 🧍"
        markStandingItem.target = self
        markStandingItem.action = #selector(markCurrentStanding)
        submenu.addItem(markStandingItem)

        submenu.addItem(.separator())

        let openFolder = NSMenuItem(title: "Open Reference Photos Folder…",
                                    action: #selector(openSamplesFolder),
                                    keyEquivalent: "")
        openFolder.target = self
        submenu.addItem(openFolder)

        return submenu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        headerItem.title = currentState.headerText
        balanceHeaderItem.title = currentState.postureBalanceText

        let currentPos = currentState.currentSessionPosition ?? lastDetectedPosition()
        deskStatusItem.title = "Last detected: \(currentPos?.label ?? "Unknown")"
        let suggestion = currentState.postureSuggestion
        if suggestion.strength == .firm {
            deskNextTargetItem.title = "Next pomodoro target: \(suggestion.position.label) (\(suggestion.consecutiveSittingCount) sitting in a row)"
        } else {
            deskNextTargetItem.title = "Next pomodoro target: \(suggestion.position.label)"
        }
        let counts = sampleCounts()
        deskSamplesCountItem.title = "Reference photos: \(counts.sitting) 🪑, \(counts.standing) 🧍"
        pauseDeskChecksItem.state = currentState.isDeskChecksPausedToday ? .on : .off

        markSittingItem.isEnabled = currentState.canOverrideSessionPosition
        markStandingItem.isEnabled = currentState.canOverrideSessionPosition

        soundsItem.state = currentState.soundsEnabled ? .on : .off

        // Refresh on every open: the user can also toggle it in System Settings.
        loginItem.isEnabled = LoginItemManager.isAvailable
        loginItem.state = LoginItemManager.isEnabled ? .on : .off
        loginItem.toolTip = LoginItemManager.isAvailable ? nil
            : "Available only when running from PomodoroBar.app (scripts/make-app.sh)"

        startItem.isEnabled = currentState.canStart
        if let fit = currentState.fitToMeetingOption {
            fitToMeetingItem.title = fit.title
            fitToMeetingItem.isHidden = false
            fitToMeetingItem.isEnabled = true
        } else {
            fitToMeetingItem.isHidden = true
            fitToMeetingItem.isEnabled = false
        }
        stopItem.isEnabled = currentState.canStop
        extendItem.isEnabled = currentState.canExtend
        breakItem.title = currentState.breakActionTitle
        breakItem.isEnabled = currentState.canTakeBreak

        resumeItem.isHidden = !currentState.isPaused
        resumeItem.isEnabled = currentState.isPaused

        endMeetingEarlyItem.isHidden = !currentState.canEndMeetingEarly
        endMeetingEarlyItem.isEnabled = currentState.canEndMeetingEarly

        standingDuringMeetingItem.isHidden = !currentState.isInMeeting
        standingDuringMeetingItem.isEnabled = currentState.isInMeeting
        standingDuringMeetingItem.state = currentState.isStandingConfirmedForActiveMeeting ? .on : .off

        let activePreset = currentState.pauseState?.preset
        pause15Item.state = (activePreset == .fifteenMinutes) ? .on : .off
        pause30Item.state = (activePreset == .thirtyMinutes) ? .on : .off
        pause60Item.state = (activePreset == .oneHour) ? .on : .off
        pauseUntilNextMeetingEndsItem.isHidden = !currentState.canPauseUntilNextMeetingEnds
        pauseUntilNextMeetingEndsItem.isEnabled = currentState.canPauseUntilNextMeetingEnds
        pauseUntilNextMeetingEndsItem.state = (activePreset == .untilNextMeetingEnds) ? .on : .off
        pauseRestOfTodayItem.state = (activePreset == .restOfToday) ? .on : .off

        rebuildCalendarsMenu()
    }

    private func rebuildCalendarsMenu() {
        calendarsSubmenu.removeAllItems()
        switch currentState.calendarAuthorizationStatus {
        case .denied, .restricted:
            let statusItem = NSMenuItem(title: "Calendar Access Denied", action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            calendarsSubmenu.addItem(statusItem)

            let openSettings = NSMenuItem(
                title: "Open Calendar Privacy Settings…",
                action: #selector(openCalendarSettings),
                keyEquivalent: ""
            )
            openSettings.target = self
            calendarsSubmenu.addItem(openSettings)

        case .notDetermined:
            let statusItem = NSMenuItem(title: "Requesting Calendar Access…", action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            calendarsSubmenu.addItem(statusItem)

        case .authorized:
            let calendars = currentState.availableCalendars.sorted { lhs, rhs in
                let cmp = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return (lhs.sourceTitle ?? "") < (rhs.sourceTitle ?? "")
            }
            if calendars.isEmpty {
                let emptyItem = NSMenuItem(title: "No Calendars Available", action: nil, keyEquivalent: "")
                emptyItem.isEnabled = false
                calendarsSubmenu.addItem(emptyItem)
                return
            }
            let titleCounts = Dictionary(grouping: calendars, by: \.title).mapValues(\.count)
            for cal in calendars {
                let displayTitle: String
                if (titleCounts[cal.title] ?? 0) > 1, let source = cal.sourceTitle, !source.isEmpty {
                    displayTitle = "\(cal.title) (\(source))"
                } else {
                    displayTitle = cal.title
                }
                let item = NSMenuItem(
                    title: displayTitle,
                    action: #selector(toggleCalendarItem(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = cal.id
                item.state = currentState.selectedCalendarIDs.contains(cal.id) ? .on : .off
                calendarsSubmenu.addItem(item)
            }
        }
    }

    // MARK: - Actions

    @objc private func resumePause() { onAction?(.resume) }
    @objc private func endMeetingEarly() { onAction?(.endMeetingEarly) }
    @objc private func confirmStandingDuringMeeting() { onAction?(.confirmStandingForMeeting) }
    @objc private func startFitToMeeting() { onAction?(.startFitToMeeting) }
    @objc private func pause15Min() { onAction?(.pause(.fifteenMinutes)) }
    @objc private func pause30Min() { onAction?(.pause(.thirtyMinutes)) }
    @objc private func pause1Hour() { onAction?(.pause(.oneHour)) }
    @objc private func pauseUntilNextMeetingEnds() { onAction?(.pause(.untilNextMeetingEnds)) }
    @objc private func pauseRestOfToday() { onAction?(.pause(.restOfToday)) }

    @objc private func toggleCalendarItem(_ sender: NSMenuItem) {
        guard let calendarID = sender.representedObject as? String else { return }
        onAction?(.toggleCalendarSelection(calendarID))
    }

    @objc private func openCalendarSettings() { onOpenCalendarSettings?() }

    @objc private func startPomodoro() { onAction?(.requestStartPomodoro) }
    @objc private func stopPomodoro() { onAction?(.stop) }
    @objc private func extendCurrent() { onAction?(.extend) }

    @objc private func breakAction() {
        if case .onBreak = currentState.pomodoroState {
            onAction?(.endBreak)
        } else {
            onAction?(.startBreak)
        }
    }

    @objc private func showSummary() { onShowSummary?() }

    @objc private func detectDeskPositionNow() { onDetectDeskPosition?() }
    @objc private func togglePauseDeskChecksToday() { onAction?(.toggleDeskChecksPausedToday) }
    @objc private func saveCurrentAsSitting() { onCaptureDeskSample?(.sitting) }
    @objc private func saveCurrentAsStanding() { onCaptureDeskSample?(.standing) }
    @objc private func markCurrentSitting() { onAction?(.overrideCurrentSessionPosition(.sitting)) }
    @objc private func markCurrentStanding() { onAction?(.overrideCurrentSessionPosition(.standing)) }
    @objc private func openSamplesFolder() { onOpenSamplesFolder?() }

    @objc private func toggleSounds() { onAction?(.toggleSounds) }
    @objc private func toggleLoginItem() { try? LoginItemManager.setEnabled(!LoginItemManager.isEnabled) }
    @objc private func quit() { NSApp.terminate(nil) }
}
