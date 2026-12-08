import AppKit
import PomodoroCore

/// Shows a fullscreen overlay on every screen (content on the main screen,
/// dimming on the others), above full-screen apps, on all Spaces.
final class FullscreenPromptController: NSObject {
    private final class PromptWindow: NSWindow {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { // Esc — belt and braces next to cancelOperation
                onCancel?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private final class PromptButton: NSButton {
        enum Style {
            case primary
            case secondary
        }

        let style: Style
        private var isHovered = false
        private var trackingArea: NSTrackingArea?

        override var isEnabled: Bool {
            didSet {
                alphaValue = isEnabled ? 1.0 : 0.55
                needsDisplay = true
            }
        }

        init(title: String, style: Style, target: AnyObject?, action: Selector?) {
            self.style = style
            super.init(frame: .zero)
            self.title = title
            self.target = target
            self.action = action
            self.isBordered = false
            self.bezelStyle = .regularSquare
            self.font = .systemFont(ofSize: 16, weight: .semibold)
            self.wantsLayer = true
            self.layer?.masksToBounds = false
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.shadowBlurRadius = 8
            self.shadow = shadow
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var intrinsicContentSize: NSSize {
            let font = self.font ?? .systemFont(ofSize: 16, weight: .semibold)
            let textSize = (title as NSString).size(withAttributes: [.font: font])
            return NSSize(width: ceil(textSize.width) + 44, height: 44)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let insetBounds = bounds.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: insetBounds, xRadius: 11, yRadius: 11)

            let fillColor: NSColor
            let borderColor: NSColor

            switch style {
            case .primary:
                if isHighlighted {
                    fillColor = NSColor(srgbRed: 0.25, green: 0.64, blue: 1.0, alpha: 1.0)
                } else if isHovered && isEnabled {
                    fillColor = NSColor(srgbRed: 0.14, green: 0.58, blue: 1.0, alpha: 1.0)
                } else {
                    fillColor = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
                }
                borderColor = NSColor.white.withAlphaComponent(0.4)
            case .secondary:
                if isHighlighted {
                    fillColor = NSColor(srgbRed: 0.36, green: 0.38, blue: 0.42, alpha: 0.98)
                } else if isHovered && isEnabled {
                    fillColor = NSColor(srgbRed: 0.30, green: 0.32, blue: 0.36, alpha: 0.98)
                } else {
                    fillColor = NSColor(srgbRed: 0.22, green: 0.24, blue: 0.28, alpha: 0.96)
                }
                borderColor = NSColor.white.withAlphaComponent(0.6)
            }

            fillColor.setFill()
            path.fill()

            borderColor.setStroke()
            path.lineWidth = 1.5
            path.stroke()

            let font = self.font ?? .systemFont(ofSize: 16, weight: .semibold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
            ]
            let textSize = (title as NSString).size(withAttributes: attributes)
            let textRect = NSRect(
                x: bounds.midX - textSize.width / 2,
                y: bounds.midY - textSize.height / 2,
                width: textSize.width,
                height: textSize.height
            )
            (title as NSString).draw(in: textRect, withAttributes: attributes)
        }
    }

    private let config: Config
    private var windows: [PromptWindow] = []
    private(set) var currentKind: PromptKind?

    // Input guard: swallow keystrokes that are in flight when the prompt
    // appears, so typing can't blindly trigger Return/Esc. Every keystroke
    // while locked re-arms the timer; the prompt unlocks only after the
    // keyboard has been quiet for `config.promptGuard`.
    private(set) var isLocked = false
    private var isBusy = false
    private var busyMessage: String?
    private var guardTimer: Timer?
    private var keyMonitor: Any?
    private var primaryButton: NSButton?
    private var secondaryButton: NSButton?
    private var skipBreakButton: NSButton?
    private var saveSampleButton: NSButton?
    private var hintLabel: NSTextField?

    var isVisible: Bool { currentKind != nil }

    var onPrimary: ((PromptKind) -> Void)?
    var onSecondary: ((PromptKind) -> Void)?
    var onDismiss: ((PromptKind) -> Void)?
    /// "Skip Break" on the task-done prompt: start the next pomodoro now.
    var onSkipBreak: (() -> Void)?
    /// "I'm Sitting/Standing (Save Sample)" on the desk-position prompt.
    var onSaveSampleAndStart: ((DeskPosition) -> Void)?

    init(config: Config) {
        self.config = config
    }

    /// Set when the task-done prompt suggests skipping the break: how long
    /// the user was away during the pomodoro.
    private(set) var awayDuration: TimeInterval?
    private var completedPosition: DeskPosition?
    private var nextExpectedPosition: DeskPosition?
    private var canSaveSample = false
    private var renderedState: PromptState?

    /// True while the task-done prompt recommends Skip Break.
    var isSuggestingSkipBreak: Bool { currentKind == .taskDone && awayDuration != nil }

    func render(_ state: PromptState?) {
        if state == renderedState { return }
        guard let state else {
            renderedState = nil
            hide()
            return
        }
        if let previous = renderedState,
           previous.kind == state.kind,
           previous.awayDuration == state.awayDuration,
           previous.completedPosition == state.completedPosition,
           previous.nextExpectedPosition == state.nextExpectedPosition,
           previous.canSaveSample == state.canSaveSample {
            renderedState = state
            setBusy(state.busyMessage)
            return
        }
        renderedState = state
        show(
            state.kind,
            awayDuration: state.awayDuration,
            completedPosition: state.completedPosition,
            nextExpectedPosition: state.nextExpectedPosition,
            canSaveSample: state.canSaveSample
        )
        if let busy = state.busyMessage {
            setBusy(busy)
        }
    }

    func show(_ kind: PromptKind,
              awayDuration: TimeInterval? = nil,
              completedPosition: DeskPosition? = nil,
              nextExpectedPosition: DeskPosition? = nil,
              canSaveSample: Bool = false) {
        hide()
        currentKind = kind
        self.awayDuration = (kind == .taskDone) ? awayDuration : nil
        self.completedPosition = completedPosition
        self.nextExpectedPosition = nextExpectedPosition
        self.canSaveSample = canSaveSample

        let mainScreen = NSScreen.main ?? NSScreen.screens.first
        var keyWindow: PromptWindow?
        for screen in NSScreen.screens {
            let isMain = (screen == mainScreen)
            let window = makeWindow(for: screen, isMain: isMain, kind: kind)
            windows.append(window)
            if isMain { keyWindow = window }
        }

        NSApp.activate(ignoringOtherApps: true)
        for window in windows where window !== keyWindow {
            window.orderFront(nil)
        }
        keyWindow?.makeKeyAndOrderFront(nil)
        engageGuard()
    }

    func setBusy(_ message: String?) {
        isBusy = (message != nil)
        busyMessage = message
        updateGuardUI()
    }

    func hide() {
        disengageGuard()
        for window in windows {
            window.orderOut(nil)
        }
        windows = []
        currentKind = nil
        awayDuration = nil
        completedPosition = nil
        nextExpectedPosition = nil
        canSaveSample = false
        isBusy = false
        busyMessage = nil
        primaryButton = nil
        secondaryButton = nil
        skipBreakButton = nil
        saveSampleButton = nil
        hintLabel = nil
    }

    // MARK: - Input guard

    private func engageGuard() {
        isLocked = true
        updateGuardUI()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, (self.isLocked || self.isBusy), self.isVisible else { return event }
            if event.type == .keyDown, self.isLocked {
                self.restartGuardTimer() // still typing — stay locked
            }
            return nil // swallow: no Return/Esc/key-equivalent gets through
        }
        restartGuardTimer()
    }

    private func restartGuardTimer() {
        guardTimer?.invalidate()
        guardTimer = Timer.scheduledTimer(withTimeInterval: config.promptGuard, repeats: false) { [weak self] _ in
            self?.unlockGuard()
        }
    }

    private func unlockGuard() {
        isLocked = false
        if !isBusy {
            removeKeyMonitor()
        }
        guardTimer?.invalidate()
        guardTimer = nil
        updateGuardUI()
    }

    private func disengageGuard() {
        isLocked = false
        removeKeyMonitor()
        guardTimer?.invalidate()
        guardTimer = nil
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func updateGuardUI() {
        let enabled = !isLocked && !isBusy
        primaryButton?.isEnabled = enabled
        secondaryButton?.isEnabled = enabled
        skipBreakButton?.isEnabled = enabled
        saveSampleButton?.isEnabled = enabled
        if let busyMessage {
            hintLabel?.stringValue = busyMessage
        } else if isLocked {
            hintLabel?.stringValue = "⌨ Keyboard ignored while you finish typing…"
        } else {
            hintLabel?.stringValue = "Esc to dismiss"
        }
    }

    // MARK: - Window construction

    private func makeWindow(for screen: NSScreen, isMain: Bool, kind: PromptKind) -> PromptWindow {
        let window = PromptWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isOpaque = false
        window.hasShadow = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor.black.withAlphaComponent(isMain ? 0.88 : 0.6)
        window.setFrame(screen.frame, display: true)
        window.onCancel = { [weak self] in
            guard let self, !self.isLocked, !self.isBusy, let kind = self.currentKind else { return }
            self.onDismiss?(kind)
        }
        if isMain {
            window.contentView = buildContent(kind: kind)
        }
        return window
    }

    private func buildContent(kind: PromptKind) -> NSView {
        let texts = texts(for: kind)

        let title = NSTextField(labelWithString: texts.title)
        title.font = .systemFont(ofSize: 42, weight: .bold)
        title.textColor = .white
        title.alignment = .center

        let body = NSTextField(labelWithString: texts.body)
        body.font = .systemFont(ofSize: 20)
        body.textColor = NSColor.white.withAlphaComponent(0.85)
        body.alignment = .center
        body.maximumNumberOfLines = 4

        let primary = PromptButton(
            title: texts.primary,
            style: isSuggestingSkipBreak ? .secondary : .primary,
            target: self,
            action: #selector(primaryClicked)
        )
        if !isSuggestingSkipBreak { primary.keyEquivalent = "\r" }
        primaryButton = primary

        let secondary = PromptButton(
            title: texts.secondary,
            style: .secondary,
            target: self,
            action: #selector(secondaryClicked)
        )
        secondaryButton = secondary

        var buttonViews: [NSView] = [secondary, primary]
        if kind == .taskDone {
            // For when you already took your break mid-pomodoro (e.g. after
            // a meeting) and don't need another one.
            let skip = PromptButton(
                title: "Skip Break",
                style: isSuggestingSkipBreak ? .primary : .secondary,
                target: self,
                action: #selector(skipBreakClicked)
            )
            if isSuggestingSkipBreak { skip.keyEquivalent = "\r" }
            skipBreakButton = skip
            buttonViews.insert(skip, at: 1)
        } else if case .deskPositionCheck(let expected, _) = kind, canSaveSample {
            let saveBtn = PromptButton(
                title: "I'm \(expected.shortTitle) (Save Sample)",
                style: .secondary,
                target: self,
                action: #selector(saveSampleClicked)
            )
            saveSampleButton = saveBtn
            buttonViews.insert(saveBtn, at: 1)
        }

        let buttons = NSStackView(views: buttonViews)
        buttons.orientation = .horizontal
        buttons.spacing = 16

        let hint = NSTextField(labelWithString: "Esc to dismiss")
        hint.font = .systemFont(ofSize: 14, weight: .medium)
        hint.textColor = NSColor.white.withAlphaComponent(0.6)
        hint.alignment = .center
        hintLabel = hint

        let stack = NSStackView(views: [title, body, buttons, hint])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 24
        stack.setCustomSpacing(40, after: body)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    private func texts(for kind: PromptKind)
        -> (title: String, body: String, primary: String, secondary: String) {
        switch kind {
        case .taskDone:
            let posSuffix: String
            if let nextPos = nextExpectedPosition {
                let verb = (nextPos == .standing) ? "Stand up" : "Sit down"
                posSuffix = "\n\(verb) (\(nextPos.label)) for the next pomodoro!"
            } else {
                posSuffix = ""
            }
            if let away = awayDuration {
                let minutes = max(1, Int(away / 60))
                return ("Pomodoro complete! 🍅",
                        "Great work. You were away \(minutes) min during it — maybe you've had your break already?\(posSuffix)",
                        "Start Break",
                        "Extend Task +\(config.extendLabel)")
            }
            let completedNote = completedPosition.map { " (\($0.label))" } ?? ""
            return ("Pomodoro complete! 🍅",
                    "Great work\(completedNote). Time for a break.\(posSuffix)",
                    "Start Break",
                    "Extend Task +\(config.extendLabel)")
        case .breakDone:
            let nextNote = nextExpectedPosition.map { "\nSuggested desk position: \($0.label)" } ?? ""
            return ("Break's over ☕️",
                    "Ready for the next pomodoro?\(nextNote)",
                    "Start Pomodoro",
                    "Extend Break +\(config.extendLabel)")
        case .startNag:
            let nextNote = nextExpectedPosition.map { "\nSuggested desk position: \($0.label)" } ?? ""
            return ("No pomodoro running",
                    "You seem to be working — start a pomodoro to track it.\(nextNote)",
                    "Start Pomodoro",
                    "Snooze \(config.snoozeLabel)")
        case .deskPositionCheck(let expected, let detected):
            let title = (expected == .standing) ? "Time to stand up! 🧍" : "Time to sit down! 🪑"
            let body: String
            if let detected {
                let action = (expected == .standing) ? "Raise your desk to Standing" : "Lower your desk to Sitting"
                body = "Camera detected your desk is in the \(detected.label) position.\n\(action) and check again, or continue in your current position."
            } else {
                body = "Camera couldn't match the current view (lighting or angle may have changed).\nMake sure your desk is in the \(expected.label) position, or save this view as a sample."
            }
            let stayPosition = detected ?? expected.opposite
            return (title,
                    body,
                    "Check Again & Start",
                    "Stay \(stayPosition.shortTitle)")
        }
    }

    @objc private func primaryClicked() {
        guard !isLocked, !isBusy, let kind = currentKind else { return }
        onPrimary?(kind)
    }

    @objc private func skipBreakClicked() {
        guard !isLocked, !isBusy, currentKind == .taskDone else { return }
        onSkipBreak?()
    }

    @objc private func saveSampleClicked() {
        guard !isLocked, !isBusy,
              case .deskPositionCheck(let expected, _) = currentKind else { return }
        onSaveSampleAndStart?(expected)
    }

    @objc private func secondaryClicked() {
        guard !isLocked, !isBusy, let kind = currentKind else { return }
        onSecondary?(kind)
    }
}
