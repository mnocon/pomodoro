import AppKit
import PomodoroCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config: Config!
    private var store: JSONSessionStore!
    private var coordinator: PomodoroCoordinator!
    private var statusBar: StatusBarController!
    private var hotkey: HotkeyManager!
    private var prompts: FullscreenPromptController!
    private var activity: ActivityMonitor!
    private var summary: SummaryWindowController!
    private var dialogs: SessionDialogController!
    private var deskDetector: DeskPositionDetector!
    private var tickTimer: Timer?

    private var lastCapturedJPEG: Data?

    func applicationDidFinishLaunching(_ notification: Notification) {
        config = Config.load()
        store = JSONSessionStore()
        dialogs = SessionDialogController()
        deskDetector = DeskPositionDetector()

        coordinator = PomodoroCoordinator(
            config: config,
            store: store,
            deskCheckGateEnabled: true,
            isDeskCalibrated: { [weak self] in self?.deskDetector.isCalibrated ?? false },
            isModalDialogShowing: { [weak self] in self?.dialogs.isShowing ?? false }
        )

        statusBar = StatusBarController(initialState: coordinator.menuBarState, config: config)
        prompts = FullscreenPromptController(config: config)
        summary = SummaryWindowController()
        summary.dayStartHour = config.dayStartHour
        hotkey = HotkeyManager()
        activity = ActivityMonitor(config: config)

        wireComponents()
        startTickTimer()
        activity.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        tickTimer?.invalidate()
        tickTimer = nil
        coordinator.handleAction(.appWillTerminate)
    }

    private func startTickTimer() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.coordinator.tick()
        }
        // .common mode so the countdown keeps ticking while the status menu is open.
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func wireComponents() {
        coordinator.onStateChanged = { [weak self] in
            guard let self else { return }
            self.statusBar.render(self.coordinator.menuBarState)
            self.prompts.render(self.coordinator.promptState)
        }

        coordinator.onEffect = { [weak self] effect in
            self?.handleEffect(effect)
        }

        statusBar.onAction = { [weak self] action in
            self?.coordinator.handleAction(action)
        }
        statusBar.onShowSummary = { [weak self] in
            self?.summary.show()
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
        statusBar.onOpenSamplesFolder = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(self.deskDetector.samplesDirectoryURL)
        }

        hotkey.onHotkey = { [weak self] in
            self?.coordinator.handleAction(.primaryHotkey)
        }

        summary.allSessions = { [weak self] in
            self?.coordinator.sessions ?? []
        }
        summary.currentSessionID = { [weak self] in
            self?.coordinator.currentSession?.id
        }

        activity.onActivitySample = { [weak self] idleSeconds in
            self?.coordinator.handleActivitySample(idleSeconds: idleSeconds)
        }
        activity.onSleep = { [weak self] idleSeconds in
            self?.coordinator.handleSleep(idleSeconds: idleSeconds)
        }
        activity.onWake = { [weak self] in
            self?.coordinator.handleWake()
        }

        prompts.onPrimary = { [weak self] _ in
            self?.coordinator.handleAction(.promptPrimary)
        }
        prompts.onSecondary = { [weak self] _ in
            self?.coordinator.handleAction(.promptSecondary)
        }
        prompts.onSkipBreak = { [weak self] in
            self?.coordinator.handleAction(.skipBreak)
        }
        prompts.onSaveSampleAndStart = { [weak self] position in
            self?.coordinator.handleAction(.saveSampleAndStart(position))
        }
        prompts.onDismiss = { [weak self] _ in
            self?.coordinator.handleAction(.promptDismiss)
        }
    }

    // MARK: - Effects & Manual OS Actions

    private func handleEffect(_ effect: CoordinatorEffect) {
        switch effect {
        case .requestDeskCheck(let purpose):
            deskDetector.detect { [weak self] result in
                guard let self else { return }
                if case .preStartGate = purpose {
                    self.lastCapturedJPEG = result.jpegData
                }
                self.coordinator.handleDeskDetectionResult(
                    DeskDetectionOutcome(
                        position: result.position,
                        isCalibrated: result.isCalibrated,
                        hasCapturedFrame: result.jpegData != nil,
                        purpose: purpose
                    )
                )
            }

        case .saveLastCapturedSample(let position):
            if let jpeg = lastCapturedJPEG {
                _ = deskDetector.saveSample(jpegData: jpeg, as: position)
            }

        case .reloadHistory:
            summary.reloadIfVisible()
        }
    }

    private func detectDeskPositionManually() {
        deskDetector.detect { [weak self] result in
            guard let self else { return }
            if let pos = result.position {
                self.coordinator.handleAction(.overrideCurrentSessionPosition(pos))
            }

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
                    message: "Next pomodoro target: \(self.coordinator.expectedDeskPosition().label)\n\n\(distanceDetail)"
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
                self.coordinator.handleAction(.overrideCurrentSessionPosition(position))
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
}
