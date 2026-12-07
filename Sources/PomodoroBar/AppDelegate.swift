import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config: Config!
    private var store: SessionStore!
    private var engine: PomodoroEngine!
    private var statusBar: StatusBarController!
    private var hotkey: HotkeyManager!
    private var prompts: FullscreenPromptController!
    private var activity: ActivityMonitor!
    private var summary: SummaryWindowController!
    private var dialogs: SessionDialogController!
    private var deskDetector: DeskPositionDetector!

    private var isCheckingPosition = false
    private var lastCapturedJPEG: Data?

    func applicationDidFinishLaunching(_ notification: Notification) {
        config = Config.load()
        store = SessionStore()
        engine = PomodoroEngine(config: config, store: store)
        statusBar = StatusBarController(engine: engine, config: config)
        prompts = FullscreenPromptController(config: config)
        summary = SummaryWindowController()
        summary.dayStartHour = config.dayStartHour
        dialogs = SessionDialogController()
        hotkey = HotkeyManager()
        activity = ActivityMonitor(config: config)
        deskDetector = DeskPositionDetector()

        wireComponents()
        activity.start()

        // Wake from sleep: evaluate the timer immediately so an expired
        // task/break flips to its prompt without waiting for the next tick.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.engine.forceTick()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.appWillTerminate()
    }

    private func wireComponents() {
        engine.onStateChanged = { [weak self] state in
            self?.handleStateChange(state)
        }
        engine.onTick = { [weak self] in
            self?.statusBar.update()
        }
        engine.onSessionStarted = { [weak self] session in
            guard let self else { return }
            self.activity.resetAway() // extensions keep accumulating
            self.statusBar.update()
            self.summary.reloadIfVisible()
            // If started without an initial position (e.g. uncalibrated), still
            // attempt a background check in case samples exist.
            if session.deskPosition == nil, self.deskDetector.isCalibrated {
                self.checkAndUpdatePosition(for: session.id, refreshTaskDonePrompt: false)
            }
        }
        engine.onMidpointReached = { [weak self] session in
            self?.checkAndUpdatePosition(for: session.id, refreshTaskDonePrompt: false)
        }
        engine.onSessionSealed = { [weak self] _, _ in
            // Reason/task & outcome popups removed — keep historical data only.
            self?.summary.reloadIfVisible()
            self?.statusBar.update()
        }

        statusBar.onShowSummary = { [weak self] in
            self?.summary.show()
        }
        statusBar.onRequestStartPomodoro = { [weak self] in
            self?.requestStartTask()
        }
        statusBar.lastDetectedPosition = { [weak self] in
            self?.deskDetector.lastDetectedPosition
        }
        statusBar.sampleCounts = { [weak self] in
            self?.deskDetector.sampleCounts ?? (0, 0)
        }
        statusBar.onDetectDeskPosition = { [weak self] in
            self?.detectDeskPositionManually()
        }
        statusBar.onCaptureDeskSample = { [weak self] position in
            self?.captureDeskSampleManually(as: position)
        }
        statusBar.onOverrideCurrentSessionPosition = { [weak self] position in
            guard let self, let session = self.engine.currentSession else { return }
            self.engine.setDeskPosition(position, for: session.id)
            self.statusBar.update()
            self.summary.reloadIfVisible()
        }
        statusBar.onOpenSamplesFolder = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(self.deskDetector.samplesDirectoryURL)
        }

        hotkey.onHotkey = { [weak self] in
            guard let self else { return }
            if case .deskPositionCheck = self.prompts.currentKind {
                self.requestStartTask()
                return
            }
            if self.prompts.isSuggestingSkipBreak {
                self.requestStartTask()
                return
            }
            switch self.engine.state {
            case .idle, .breakCompletePrompt:
                self.requestStartTask()
            case .taskCompletePrompt:
                self.engine.startBreak()
            case .runningTask, .onBreak:
                break
            }
        }

        summary.allSessions = { [weak self] in
            self?.store.sessions ?? []
        }
        summary.currentSessionID = { [weak self] in
            self?.engine.currentSession?.id
        }

        activity.shouldNag = { [weak self] in
            guard let self else { return false }
            return self.engine.state == .idle
                && !self.prompts.isVisible
                && !self.dialogs.isShowing
                && !self.isCheckingPosition
        }
        activity.shouldTrackAway = { [weak self] in
            if case .runningTask = self?.engine.state { return true }
            return false
        }
        activity.onSustainedActivity = { [weak self] in
            guard let self else { return }
            self.prompts.show(.startNag, nextExpectedPosition: self.engine.expectedDeskPosition())
        }

        prompts.onPrimary = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .taskDone:
                self.engine.startBreak()
            case .breakDone, .startNag, .deskPositionCheck:
                self.requestStartTask()
            }
        }
        prompts.onSecondary = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .taskDone, .breakDone:
                self.engine.extend()
            case .startNag:
                self.activity.snooze()
                self.prompts.hide()
            case .deskPositionCheck(let expected, let detected):
                let actual = detected ?? expected.opposite
                self.engine.startTask(initialPosition: actual)
            }
        }
        prompts.onSkipBreak = { [weak self] in
            self?.requestStartTask()
        }
        prompts.onSaveSampleAndStart = { [weak self] position in
            guard let self else { return }
            if let jpeg = self.lastCapturedJPEG {
                _ = self.deskDetector.saveSample(jpegData: jpeg, as: position)
            }
            self.engine.startTask(initialPosition: position)
        }
        prompts.onDismiss = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .taskDone, .breakDone:
                self.engine.dismissPrompt()
            case .startNag:
                self.activity.snooze()
                self.prompts.hide()
            case .deskPositionCheck:
                if self.engine.state == .taskCompletePrompt || self.engine.state == .breakCompletePrompt {
                    self.engine.dismissPrompt()
                } else {
                    self.activity.snooze()
                    self.prompts.hide()
                }
            }
        }
    }

    // MARK: - Desk Position Check & Gate

    /// Checks the camera for the current desk position before starting a pomodoro.
    /// If the desk hasn't moved to the expected position (alternating after each
    /// session, starting with Sitting after 6 AM), shows a fullscreen confirmation
    /// prompt with "Check Again & Start" and "Stay Sitting/Standing".
    private func requestStartTask() {
        switch engine.state {
        case .idle, .breakCompletePrompt, .taskCompletePrompt:
            break
        case .runningTask, .onBreak:
            return
        }
        guard !isCheckingPosition else { return }
        isCheckingPosition = true

        if prompts.isVisible {
            prompts.setBusy("📷 Checking desk position…")
        }

        let expected = engine.expectedDeskPosition()
        deskDetector.detect { [weak self] result in
            guard let self else { return }
            self.isCheckingPosition = false
            self.prompts.setBusy(nil)
            self.lastCapturedJPEG = result.jpegData

            // Do not block if uncalibrated or if the camera couldn't capture a frame.
            guard result.isCalibrated, result.jpegData != nil else {
                self.engine.startTask(initialPosition: nil)
                return
            }

            if result.position == expected {
                self.engine.startTask(initialPosition: expected)
            } else {
                self.prompts.show(
                    .deskPositionCheck(expected: expected, detected: result.position),
                    canSaveSample: result.jpegData != nil
                )
            }
        }
    }

    private func checkAndUpdatePosition(for sessionID: UUID, refreshTaskDonePrompt: Bool) {
        deskDetector.detect { [weak self] result in
            guard let self, let detected = result.position else { return }
            self.engine.setDeskPosition(detected, for: sessionID)
            self.statusBar.update()
            self.summary.reloadIfVisible()
            if refreshTaskDonePrompt, self.prompts.currentKind == .taskDone {
                let away = self.activity.longestAwaySoFar()
                self.prompts.show(
                    .taskDone,
                    awayDuration: away >= self.config.awayThreshold ? away : nil,
                    completedPosition: detected,
                    nextExpectedPosition: self.engine.expectedDeskPosition()
                )
            }
        }
    }

    private func detectDeskPositionManually() {
        deskDetector.detect { [weak self] result in
            guard let self else { return }
            if let pos = result.position, let session = self.engine.currentSession {
                self.engine.setDeskPosition(pos, for: session.id)
            }
            self.statusBar.update()
            self.summary.reloadIfVisible()

            let distanceDetail = [
                result.sittingDistance.map { String(format: "Sitting distance: %.3f", $0) },
                result.standingDistance.map { String(format: "Standing distance: %.3f", $0) }
            ].compactMap { $0 }.joined(separator: "\n")

            if let error = result.errorMessage {
                self.dialogs.showError(title: "Camera Check Failed", message: error)
            } else if !result.isCalibrated {
                self.dialogs.showError(
                    title: "Desk Position Not Calibrated",
                    message: "Save at least one Sitting and one Standing sample from the Desk Position menu."
                )
            } else if let pos = result.position {
                self.dialogs.showError(
                    title: "Detected: \(pos.label)",
                    message: "Next pomodoro target: \(self.engine.expectedDeskPosition().label)\n\n\(distanceDetail)"
                )
            } else {
                self.dialogs.showError(
                    title: "Desk Position Uncertain",
                    message: "Current lighting or angle didn't closely match existing samples.\n"
                        + "Use 'Save Current View as Sitting/Standing' in the Desk Position menu to add a sample.\n\n\(distanceDetail)"
                )
            }
        }
    }

    private func captureDeskSampleManually(as position: DeskPosition) {
        deskDetector.captureAndSaveSample(as: position) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let url):
                if let session = self.engine.currentSession {
                    self.engine.setDeskPosition(position, for: session.id)
                }
                self.statusBar.update()
                self.summary.reloadIfVisible()
                self.dialogs.showError(
                    title: "Saved \(position.label) Sample",
                    message: "Saved reference photo:\n\(url.lastPathComponent)"
                )
            case .failure(let error):
                self.dialogs.showError(
                    title: "Could Not Save Sample",
                    message: error.localizedDescription
                )
            }
        }
    }

    // MARK: - State transitions

    private func handleStateChange(_ state: PomodoroState) {
        statusBar.update()
        summary.reloadIfVisible()

        switch state {
        case .taskCompletePrompt:
            let away = activity.longestAwaySoFar()
            let completedPos = engine.currentSession?.deskPosition
            prompts.show(
                .taskDone,
                awayDuration: away >= config.awayThreshold ? away : nil,
                completedPosition: completedPos,
                nextExpectedPosition: engine.expectedDeskPosition()
            )
            // Also re-check position at completion in case the user moved the
            // desk during the second half of the pomodoro.
            if let sessionID = engine.currentSession?.id, deskDetector.isCalibrated {
                checkAndUpdatePosition(for: sessionID, refreshTaskDonePrompt: true)
            }
        case .breakCompletePrompt:
            prompts.show(.breakDone, nextExpectedPosition: engine.expectedDeskPosition())
        case .runningTask, .onBreak:
            prompts.hide()
            activity.reset()
        case .idle:
            // Leave a startNag or deskPositionCheck prompt alone while idle;
            // completion prompts are closed by their own transitions.
            if prompts.currentKind != .startNag,
               case .deskPositionCheck = prompts.currentKind {
                // keep deskPositionCheck open
            } else if prompts.currentKind != .startNag {
                prompts.hide()
            }
        }
    }
}
