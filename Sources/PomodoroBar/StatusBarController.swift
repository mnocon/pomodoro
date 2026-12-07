import AppKit

/// Owns the NSStatusItem: live countdown in the menu bar title plus the menu.
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let engine: PomodoroEngine
    private let config: Config

    private let headerItem = NSMenuItem()
    private let startItem = NSMenuItem()
    private let stopItem = NSMenuItem()
    private let extendItem = NSMenuItem()
    private let breakItem = NSMenuItem()
    private let loginItem = NSMenuItem()
    private let deskPositionItem = NSMenuItem()

    private let deskStatusItem = NSMenuItem()
    private let deskNextTargetItem = NSMenuItem()
    private let deskSamplesCountItem = NSMenuItem()
    private let markSittingItem = NSMenuItem()
    private let markStandingItem = NSMenuItem()

    var onShowSummary: (() -> Void)?
    var onRequestStartPomodoro: (() -> Void)?

    // Desk position callbacks
    var lastDetectedPosition: () -> DeskPosition? = { nil }
    var sampleCounts: () -> (sitting: Int, standing: Int) = { (0, 0) }
    var onDetectDeskPosition: (() -> Void)?
    var onCaptureDeskSample: ((DeskPosition) -> Void)?
    var onOverrideCurrentSessionPosition: ((DeskPosition) -> Void)?
    var onOpenSamplesFolder: (() -> Void)?

    // Task mode hooks retained so existing code stays intact while hidden from the menu.
    var taskModeSetting: () -> TaskModeSetting = { .off }
    var isTaskModeActive: () -> Bool = { false }
    var taskList: () -> [NocoDBTask] = { [] }
    var onSelectTaskMode: ((TaskModeSetting) -> Void)?
    var onRefreshTasks: (() -> Void)?
    var onStartTask: ((NocoDBTask) -> Void)?

    init(engine: PomodoroEngine, config: Config) {
        self.engine = engine
        self.config = config
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusItem.button?.font = NSFont.monospacedDigitSystemFont(
            ofSize: NSFont.systemFontSize, weight: .regular)
        statusItem.menu = buildMenu()
        update()
    }

    /// Refresh the status bar title and menu header from the engine state.
    func update() {
        statusItem.button?.title = title(for: engine.state)
        headerItem.title = headerText()
    }

    // MARK: - Menu

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        startItem.title = "Start Pomodoro"
        startItem.target = self
        startItem.action = #selector(startPomodoro)
        startItem.keyEquivalent = "p"
        startItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(startItem)

        stopItem.title = "Stop Pomodoro"
        stopItem.target = self
        stopItem.action = #selector(stopPomodoro)
        menu.addItem(stopItem)

        extendItem.title = "Extend +\(config.extendLabel)"
        extendItem.target = self
        extendItem.action = #selector(extendCurrent)
        menu.addItem(extendItem)

        breakItem.target = self
        breakItem.action = #selector(breakAction)
        menu.addItem(breakItem)

        menu.addItem(.separator())

        deskPositionItem.title = "Desk Position"
        deskPositionItem.submenu = buildDeskPositionMenu()
        menu.addItem(deskPositionItem)

        let summaryItem = NSMenuItem(title: "History…",
                                     action: #selector(showSummary), keyEquivalent: "")
        summaryItem.target = self
        menu.addItem(summaryItem)

        menu.addItem(.separator())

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
        headerItem.title = headerText()

        let currentPos = engine.currentSession?.deskPosition ?? lastDetectedPosition()
        deskStatusItem.title = "Last detected: \(currentPos?.label ?? "Unknown")"
        deskNextTargetItem.title = "Next pomodoro target: \(engine.expectedDeskPosition().label)"
        let counts = sampleCounts()
        deskSamplesCountItem.title = "Reference photos: \(counts.sitting) 🪑, \(counts.standing) 🧍"

        let isRunningTask: Bool = {
            if case .runningTask = engine.state { return true }
            return false
        }()
        markSittingItem.isEnabled = isRunningTask
        markStandingItem.isEnabled = isRunningTask

        // Refresh on every open: the user can also toggle it in System Settings.
        loginItem.isEnabled = LoginItemManager.isAvailable
        loginItem.state = LoginItemManager.isEnabled ? .on : .off
        loginItem.toolTip = LoginItemManager.isAvailable ? nil
            : "Available only when running from PomodoroBar.app (scripts/make-app.sh)"

        switch engine.state {
        case .idle:
            startItem.isEnabled = true
            stopItem.isEnabled = false
            extendItem.isEnabled = false
            breakItem.title = "Start Break"
            breakItem.isEnabled = true
        case .runningTask:
            startItem.isEnabled = false
            stopItem.isEnabled = true
            extendItem.isEnabled = true
            breakItem.title = "Start Break"
            breakItem.isEnabled = false
        case .taskCompletePrompt:
            startItem.isEnabled = true
            stopItem.isEnabled = false
            extendItem.isEnabled = true
            breakItem.title = "Start Break"
            breakItem.isEnabled = true
        case .onBreak:
            startItem.isEnabled = false
            stopItem.isEnabled = false
            extendItem.isEnabled = true
            breakItem.title = "End Break"
            breakItem.isEnabled = true
        case .breakCompletePrompt:
            startItem.isEnabled = true
            stopItem.isEnabled = false
            extendItem.isEnabled = true
            breakItem.title = "Start Break"
            breakItem.isEnabled = false
        }
    }

    // MARK: - Actions

    @objc private func startPomodoro() {
        if let onRequestStartPomodoro {
            onRequestStartPomodoro()
        } else {
            engine.startTask()
        }
    }

    @objc private func stopPomodoro() { engine.stop() }
    @objc private func extendCurrent() { engine.extend() }

    @objc private func breakAction() {
        if case .onBreak = engine.state {
            engine.stop()
        } else {
            engine.startBreak()
        }
    }

    @objc private func showSummary() { onShowSummary?() }

    @objc private func detectDeskPositionNow() { onDetectDeskPosition?() }
    @objc private func saveCurrentAsSitting() { onCaptureDeskSample?(.sitting) }
    @objc private func saveCurrentAsStanding() { onCaptureDeskSample?(.standing) }
    @objc private func markCurrentSitting() { onOverrideCurrentSessionPosition?(.sitting) }
    @objc private func markCurrentStanding() { onOverrideCurrentSessionPosition?(.standing) }
    @objc private func openSamplesFolder() { onOpenSamplesFolder?() }

    @objc private func toggleLoginItem() { try? LoginItemManager.setEnabled(!LoginItemManager.isEnabled) }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Formatting

    private func title(for state: PomodoroState) -> String {
        switch state {
        case .idle:
            return "🍅"
        case .runningTask:
            return "🍅 " + Self.format(engine.remaining() ?? 0)
        case .taskCompletePrompt:
            return "🍅 ✓"
        case .onBreak:
            return "☕️ " + Self.format(engine.remaining() ?? 0)
        case .breakCompletePrompt:
            return "☕️ ✓"
        }
    }

    private func headerText() -> String {
        switch engine.state {
        case .idle:
            return "Idle — next target: \(engine.expectedDeskPosition().label)"
        case .runningTask:
            let pos = engine.currentSession?.deskPosition.map { " (\($0.label))" } ?? ""
            return "Focusing\(pos) — \(Self.format(engine.remaining() ?? 0)) left"
        case .taskCompletePrompt:
            return "Pomodoro complete"
        case .onBreak:
            return "On break — \(Self.format(engine.remaining() ?? 0)) left (next: \(engine.expectedDeskPosition().label))"
        case .breakCompletePrompt:
            return "Break finished — next: \(engine.expectedDeskPosition().label)"
        }
    }

    static func format(_ interval: TimeInterval) -> String {
        let total = Int(ceil(max(0, interval)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
