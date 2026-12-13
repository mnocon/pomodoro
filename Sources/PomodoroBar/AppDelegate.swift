import AppKit
import PomodoroCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config: Config!
    private var store: JSONSessionStore!
    private var preferences: UserDefaultsPreferencesStore!
    private var stateWriter: LiveStateWriter!
    private var coordinator: PomodoroCoordinator!
    private var statusBar: StatusBarController!
    private var hotkey: HotkeyManager!
    private var hud: FloatingHUDController!
    private var soundPlayer: SoundPlayer!
    private var ntfyClient: NtfyClient!
    private var activity: ActivityMonitor!
    private var calendarMonitor: CalendarMonitor!
    private var summary: SummaryWindowController!
    private var dialogs: SessionDialogController!
    private var deskDetector: DeskPositionDetector!
    private var tickTimer: Timer?

    private var lastCapturedJPEG: Data?
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        config = Config.load()
        store = JSONSessionStore()
        preferences = UserDefaultsPreferencesStore()
        stateWriter = LiveStateWriter()
        dialogs = SessionDialogController()
        deskDetector = DeskPositionDetector()
        soundPlayer = SoundPlayer()
        ntfyClient = NtfyClient(timeout: config.ntfyTimeout)

        coordinator = PomodoroCoordinator(
            config: config,
            store: store,
            preferences: preferences,
            isDeskCalibrated: { [weak self] in self?.deskDetector.isCalibrated ?? false },
            isModalDialogShowing: { [weak self] in self?.dialogs.isShowing ?? false }
        )

        statusBar = StatusBarController(initialState: coordinator.menuBarState, config: config)
        hud = FloatingHUDController()
        summary = SummaryWindowController()
        summary.dayStartHour = config.dayStartHour
        hotkey = HotkeyManager()
        activity = ActivityMonitor(config: config)
        calendarMonitor = CalendarMonitor()

        wireComponents()
        stateWriter.write(coordinator.liveStateSnapshot)
        startTickTimer()
        activity.start()
        calendarMonitor.start()
        flushPendingURLs()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let coordinator else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        for url in urls {
            _ = coordinator.handleURL(url)
        }
    }

    private func flushPendingURLs() {
        guard !pendingURLs.isEmpty else { return }
        let urls = pendingURLs
        pendingURLs.removeAll()
        for url in urls {
            _ = coordinator.handleURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        tickTimer?.invalidate()
        tickTimer = nil
        calendarMonitor?.stop()
        coordinator.handleAction(.appWillTerminate)
        stateWriter?.writeIdle()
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
            self.hud.render(self.coordinator.hudState)
            self.stateWriter.write(self.coordinator.liveStateSnapshot)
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
        statusBar.onOpenCalendarSettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
        }

        hotkey.onPrimaryHotkey = { [weak self] in
            self?.coordinator.handleAction(.primaryHotkey)
        }
        hotkey.onSecondaryHotkey = { [weak self] in
            self?.coordinator.handleAction(.secondaryHotkey)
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
            self?.calendarMonitor.refresh()
            self?.coordinator.handleWake()
        }

        calendarMonitor.onUpdate = { [weak self] status, calendars, events in
            self?.coordinator.updateCalendarSnapshot(
                authorizationStatus: status,
                calendars: calendars,
                events: events
            )
        }

        hud.onAction = { [weak self] action in
            self?.coordinator.handleAction(action)
        }
    }

    // MARK: - Effects & Manual OS Actions

    private func handleEffect(_ effect: CoordinatorEffect) {
        switch effect {
        case .requestDeskCheck(let purpose):
            deskDetector.detect { [weak self] result in
                guard let self else { return }
                switch purpose {
                case .sessionStart, .recheck, .midpoint:
                    self.lastCapturedJPEG = result.jpegData
                case .sessionComplete, .meeting:
                    break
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

        case .playSound(let cue):
            soundPlayer.play(cue)

        case .reloadHistory:
            summary.reloadIfVisible()

        case .sendNtfyNotification(let notification):
            ntfyClient.send(notification)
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
