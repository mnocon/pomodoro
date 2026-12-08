import AppKit
import QuartzCore
import PomodoroCore

/// Non-activating floating HUD rendered at the top-center of the active display,
/// with 3-stage escalation (compact pill → frosted card with gentle pulse →
/// card + thin click-through screen-edge glow). Never steals keyboard focus.
final class FloatingHUDController: NSObject {
    // MARK: - Non-activating Panel & Edge Glow Window

    private final class HUDPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class EdgeGlowWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class EdgeGlowView: NSView {
        var tone: HUDTone = .accent {
            didSet { needsDisplay = true }
        }

        override var isOpaque: Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill()

            let color: NSColor
            switch tone {
            case .accent:
                color = NSColor(srgbRed: 1.0, green: 0.42, blue: 0.30, alpha: 0.85)
            case .warmAmber:
                color = NSColor(srgbRed: 1.0, green: 0.65, blue: 0.16, alpha: 0.88)
            }

            // Soft layered inner glow around the display perimeter.
            let layers: [(inset: CGFloat, lineWidth: CGFloat, alpha: CGFloat)] = [
                (2.0, 4.0, 0.78),
                (5.5, 4.0, 0.38),
                (9.5, 5.0, 0.16),
            ]
            for layer in layers {
                let rect = bounds.insetBy(dx: layer.inset, dy: layer.inset)
                guard rect.width > 0, rect.height > 0 else { continue }
                let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
                path.lineWidth = layer.lineWidth
                color.withAlphaComponent(layer.alpha).setStroke()
                path.stroke()
            }
        }
    }

    // MARK: - Non-activating HUD Action Button

    private final class HUDButton: NSButton {
        let role: HUDActionButton.Role
        let tone: HUDTone
        let coordinatorAction: CoordinatorAction
        private var isHovered = false
        private var trackingArea: NSTrackingArea?

        init(
            button: HUDActionButton,
            tone: HUDTone,
            compact: Bool,
            target: AnyObject?,
            action: Selector
        ) {
            self.role = button.role
            self.tone = tone
            self.coordinatorAction = button.action
            super.init(frame: .zero)
            self.title = button.title
            self.target = target
            self.action = action
            self.isBordered = false
            self.bezelStyle = .regularSquare
            self.font = .systemFont(ofSize: compact ? 12.5 : 13.5, weight: .semibold)
            self.wantsLayer = true
            self.setContentHuggingPriority(.required, for: .horizontal)
            self.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override var intrinsicContentSize: NSSize {
            let font = self.font ?? .systemFont(ofSize: 13, weight: .semibold)
            let size = (title as NSString).size(withAttributes: [.font: font])
            return NSSize(width: ceil(size.width) + 22, height: 28)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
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
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)

            let fill: NSColor
            let stroke: NSColor
            let textColor: NSColor

            switch role {
            case .primary:
                switch tone {
                case .accent:
                    if isHighlighted {
                        fill = NSColor(srgbRed: 0.98, green: 0.36, blue: 0.25, alpha: 1.0)
                    } else if isHovered {
                        fill = NSColor(srgbRed: 0.96, green: 0.44, blue: 0.32, alpha: 1.0)
                    } else {
                        fill = NSColor(srgbRed: 0.90, green: 0.35, blue: 0.24, alpha: 0.96)
                    }
                case .warmAmber:
                    if isHighlighted {
                        fill = NSColor(srgbRed: 0.96, green: 0.58, blue: 0.14, alpha: 1.0)
                    } else if isHovered {
                        fill = NSColor(srgbRed: 0.94, green: 0.64, blue: 0.20, alpha: 1.0)
                    } else {
                        fill = NSColor(srgbRed: 0.86, green: 0.54, blue: 0.14, alpha: 0.96)
                    }
                }
                stroke = NSColor.white.withAlphaComponent(0.28)
                textColor = .white

            case .secondary:
                if isHighlighted {
                    fill = NSColor.white.withAlphaComponent(0.26)
                } else if isHovered {
                    fill = NSColor.white.withAlphaComponent(0.20)
                } else {
                    fill = NSColor.white.withAlphaComponent(0.13)
                }
                stroke = NSColor.white.withAlphaComponent(0.24)
                textColor = .white

            case .subtle:
                if isHighlighted {
                    fill = NSColor.white.withAlphaComponent(0.18)
                } else if isHovered {
                    fill = NSColor.white.withAlphaComponent(0.12)
                } else {
                    fill = NSColor.clear
                }
                stroke = NSColor.white.withAlphaComponent(isHovered ? 0.20 : 0.10)
                textColor = NSColor.white.withAlphaComponent(0.86)
            }

            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 1.0
            path.stroke()

            let font = self.font ?? .systemFont(ofSize: 13, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isEnabled ? textColor : textColor.withAlphaComponent(0.5),
            ]
            let textSize = (title as NSString).size(withAttributes: attrs)
            let textRect = NSRect(
                x: bounds.midX - textSize.width / 2,
                y: bounds.midY - textSize.height / 2,
                width: textSize.width,
                height: textSize.height
            )
            (title as NSString).draw(in: textRect, withAttributes: attrs)
        }
    }

    private final class DismissButton: NSButton {
        let coordinatorAction: CoordinatorAction
        private var isHovered = false
        private var trackingArea: NSTrackingArea?

        init(action coordinatorAction: CoordinatorAction, target: AnyObject?, selector: Selector) {
            self.coordinatorAction = coordinatorAction
            super.init(frame: .zero)
            self.title = "×"
            self.target = target
            self.action = selector
            self.isBordered = false
            self.font = .systemFont(ofSize: 15, weight: .medium)
            self.setContentHuggingPriority(.required, for: .horizontal)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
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
            if isHovered || isHighlighted {
                let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
                NSColor.white.withAlphaComponent(isHighlighted ? 0.24 : 0.14).setFill()
                circle.fill()
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? .systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(isHovered ? 0.95 : 0.65),
            ]
            let size = (title as NSString).size(withAttributes: attrs)
            let rect = NSRect(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2 + 0.5,
                width: size.width,
                height: size.height
            )
            (title as NSString).draw(in: rect, withAttributes: attrs)
        }
    }

    // MARK: - State

    private let config: Config
    private var panel: HUDPanel?
    private var visualEffectView: NSVisualEffectView?
    private var titleLabel: NSTextField?
    private var subtitleLabel: NSTextField?
    private var badgeLabel: NSTextField?
    private var edgeGlowWindows: [EdgeGlowWindow] = []
    private var renderedState: HUDState?
    private var currentScreen: NSScreen?

    var onAction: ((CoordinatorAction) -> Void)?

    init(config: Config) {
        self.config = config
    }

    deinit {
        hide()
    }

    // MARK: - Rendering

    func render(_ state: HUDState?) {
        if state == renderedState { return }
        let previous = renderedState
        renderedState = state

        guard let state else {
            hide()
            return
        }

        let needsLayoutRebuild = previous == nil
            || previous?.kind != state.kind
            || previous?.stage != state.stage
            || previous?.tone != state.tone
            || previous?.actions != state.actions
            || previous?.dismissAction != state.dismissAction
            || previous?.busyMessage != state.busyMessage

        if needsLayoutRebuild {
            rebuildPanelContent(for: state, isNewPresentation: previous == nil)
        } else {
            updateLabelsInPlace(for: state)
        }

        updateEdgeGlow(for: state)

        if let prevPulse = previous?.nudgePulseCount, state.nudgePulseCount > prevPulse {
            triggerGentleNudgePulse(tone: state.tone)
        }
    }

    func hide() {
        renderedState = nil
        currentScreen = nil
        panel?.orderOut(nil)
        panel = nil
        visualEffectView = nil
        titleLabel = nil
        subtitleLabel = nil
        badgeLabel = nil
        hideEdgeGlow()
    }

    // MARK: - Panel Construction & In-Place Updates

    private func rebuildPanelContent(for state: HUDState, isNewPresentation: Bool) {
        if isNewPresentation || currentScreen == nil {
            currentScreen = activeScreen()
        }

        let panel = ensurePanel()
        let contentView = buildContentView(for: state)
        panel.contentView = contentView
        contentView.layoutSubtreeIfNeeded()

        let fitting = contentView.fittingSize
        let width = max(state.stage == .stage1 ? 260 : 380, ceil(fitting.width))
        let height = ceil(fitting.height)
        positionPanel(panel, size: NSSize(width: width, height: height), on: currentScreen)

        // Never call NSApp.activate — keep keyboard focus in the user's active app.
        panel.orderFrontRegardless()
    }

    private func updateLabelsInPlace(for state: HUDState) {
        titleLabel?.stringValue = displayTitle(for: state)
        if let subtitle = displaySubtitle(for: state) {
            subtitleLabel?.stringValue = subtitle
            subtitleLabel?.isHidden = false
        } else {
            subtitleLabel?.stringValue = ""
            subtitleLabel?.isHidden = true
        }
        if let badge = displayTimeBadge(for: state) {
            badgeLabel?.stringValue = badge
            badgeLabel?.isHidden = false
        } else {
            badgeLabel?.stringValue = ""
            badgeLabel?.isHidden = true
        }

        if let panel, let contentView = panel.contentView {
            contentView.layoutSubtreeIfNeeded()
            let fitting = contentView.fittingSize
            let targetWidth = max(state.stage == .stage1 ? 260 : 380, ceil(fitting.width))
            let targetHeight = ceil(fitting.height)
            if abs(panel.frame.width - targetWidth) > 12 || abs(panel.frame.height - targetHeight) > 4 {
                positionPanel(panel, size: NSSize(width: targetWidth, height: targetHeight), on: currentScreen)
            }
        }
    }

    private func ensurePanel() -> HUDPanel {
        if let panel { return panel }
        let created = HUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.becomesKeyOnlyIfNeeded = true
        created.hidesOnDeactivate = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        created.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        self.panel = created
        return created
    }

    private func buildContentView(for state: HUDState) -> NSView {
        let isCompactPill = state.stage == .stage1 && !shouldRenderAsCardInStage1(state)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = isCompactPill ? 18 : 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = state.stage == .stage1 ? 1.0 : 1.5
        effect.layer?.borderColor = borderColor(for: state).cgColor
        self.visualEffectView = effect

        let badge = makeBadgeLabel(for: state)
        self.badgeLabel = badge

        let title = NSTextField(labelWithString: displayTitle(for: state))
        title.font = .systemFont(ofSize: isCompactPill ? 13.5 : 15, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        self.titleLabel = title

        let subtitleText = displaySubtitle(for: state)
        let subtitle = NSTextField(labelWithString: subtitleText ?? "")
        subtitle.font = .systemFont(ofSize: 12.5, weight: .regular)
        subtitle.textColor = NSColor.white.withAlphaComponent(0.75)
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.isHidden = (subtitleText == nil)
        self.subtitleLabel = subtitle

        let actionButtons: [NSView] = state.actions.map { buttonSpec in
            let btn = HUDButton(
                button: buttonSpec,
                tone: state.tone,
                compact: isCompactPill,
                target: self,
                action: #selector(hudButtonPressed(_:))
            )
            btn.isEnabled = (state.busyMessage == nil)
            return btn
        }

        let dismissBtn: DismissButton? = state.dismissAction.map {
            DismissButton(action: $0, target: self, selector: #selector(dismissPressed(_:)))
        }

        if isCompactPill {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false

            row.addArrangedSubview(title)
            row.addArrangedSubview(badge)
            for btn in actionButtons {
                row.addArrangedSubview(btn)
            }
            if let dismissBtn {
                row.addArrangedSubview(dismissBtn)
            }

            effect.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
                row.topAnchor.constraint(equalTo: effect.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -8),
            ])
        } else {
            let headerRow = NSStackView()
            headerRow.orientation = .horizontal
            headerRow.alignment = .centerY
            headerRow.spacing = 10
            headerRow.addArrangedSubview(title)
            headerRow.addArrangedSubview(badge)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            headerRow.addArrangedSubview(spacer)
            if let dismissBtn {
                headerRow.addArrangedSubview(dismissBtn)
            }

            let buttonsRow = NSStackView(views: actionButtons)
            buttonsRow.orientation = .horizontal
            buttonsRow.alignment = .centerY
            buttonsRow.spacing = 8

            let container = NSStackView()
            container.orientation = .vertical
            container.alignment = .leading
            container.spacing = 8
            container.translatesAutoresizingMaskIntoConstraints = false

            container.addArrangedSubview(headerRow)
            container.addArrangedSubview(subtitle)
            container.addArrangedSubview(buttonsRow)

            effect.addSubview(container)
            NSLayoutConstraint.activate([
                container.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 18),
                container.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
                container.topAnchor.constraint(equalTo: effect.topAnchor, constant: 13),
                container.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -13),
                headerRow.widthAnchor.constraint(equalTo: container.widthAnchor),
            ])
        }

        return effect
    }

    private func shouldRenderAsCardInStage1(_ state: HUDState) -> Bool {
        if case .deskPositionCheck = state.kind {
            return true
        }
        return false
    }

    private func makeBadgeLabel(for state: HUDState) -> NSTextField {
        let text = displayTimeBadge(for: state) ?? ""
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: state.stage == .stage1 ? 12.5 : 14, weight: .bold)
        label.textColor = badgeColor(for: state)
        label.isHidden = text.isEmpty
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    private func displayTitle(for state: HUDState) -> String {
        if let busy = state.busyMessage {
            return busy
        }
        return state.title
    }

    private func displaySubtitle(for state: HUDState) -> String? {
        if state.busyMessage != nil { return nil }
        return state.subtitle
    }

    private func displayTimeBadge(for state: HUDState) -> String? {
        if let overtime = state.overtimeSeconds, state.kind == .taskDone || state.kind == .breakDone {
            return PomodoroCoordinator.formatOvertime(overtime)
        }
        if let overtime = state.overtimeSeconds, state.kind == .startNag, overtime >= 60 {
            return PomodoroCoordinator.formatOvertime(overtime)
        }
        if state.kind == .bedtime, state.stage == .stage1 {
            return state.subtitle
        }
        return nil
    }

    private func borderColor(for state: HUDState) -> NSColor {
        switch (state.tone, state.stage) {
        case (.accent, .stage1):
            return NSColor.white.withAlphaComponent(0.18)
        case (.accent, .stage2):
            return NSColor(srgbRed: 1.0, green: 0.45, blue: 0.32, alpha: 0.55)
        case (.accent, .stage3):
            return NSColor(srgbRed: 1.0, green: 0.42, blue: 0.30, alpha: 0.85)
        case (.warmAmber, .stage1):
            return NSColor(srgbRed: 1.0, green: 0.68, blue: 0.24, alpha: 0.38)
        case (.warmAmber, .stage2):
            return NSColor(srgbRed: 1.0, green: 0.65, blue: 0.18, alpha: 0.68)
        case (.warmAmber, .stage3):
            return NSColor(srgbRed: 1.0, green: 0.65, blue: 0.16, alpha: 0.92)
        }
    }

    private func badgeColor(for state: HUDState) -> NSColor {
        switch state.tone {
        case .accent:
            return NSColor(srgbRed: 1.0, green: 0.55, blue: 0.42, alpha: 1.0)
        case .warmAmber:
            return NSColor(srgbRed: 1.0, green: 0.72, blue: 0.28, alpha: 1.0)
        }
    }

    // MARK: - Gentle Stage 2+ Nudge Pulse Animation

    private func triggerGentleNudgePulse(tone: HUDTone) {
        guard let layer = visualEffectView?.layer else { return }

        let borderPulse = CABasicAnimation(keyPath: "borderWidth")
        borderPulse.fromValue = layer.borderWidth
        borderPulse.toValue = 3.0
        borderPulse.duration = 0.38
        borderPulse.autoreverses = true
        borderPulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(borderPulse, forKey: "nudgeBorderPulse")

        let opacityPulse = CABasicAnimation(keyPath: "opacity")
        opacityPulse.fromValue = 1.0
        opacityPulse.toValue = 0.84
        opacityPulse.duration = 0.32
        opacityPulse.autoreverses = true
        opacityPulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(opacityPulse, forKey: "nudgeOpacityPulse")

        let _ = tone // tone is already reflected in layer.borderColor
    }

    // MARK: - Stage 3 Click-Through Screen-Edge Glow

    private func updateEdgeGlow(for state: HUDState) {
        guard state.showsEdgeGlow else {
            hideEdgeGlow()
            return
        }

        if edgeGlowWindows.isEmpty {
            for screen in NSScreen.screens {
                let window = EdgeGlowWindow(
                    contentRect: screen.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.ignoresMouseEvents = true
                window.isOpaque = false
                window.backgroundColor = .clear
                window.hasShadow = false
                window.level = .statusBar
                window.collectionBehavior = [
                    .canJoinAllSpaces,
                    .fullScreenAuxiliary,
                    .stationary,
                    .ignoresCycle,
                ]
                let glowView = EdgeGlowView(frame: NSRect(origin: .zero, size: screen.frame.size))
                glowView.tone = state.tone
                window.contentView = glowView
                window.orderFrontRegardless()
                edgeGlowWindows.append(window)
            }
            // Keep the HUD panel ordered cleanly above the edge glow.
            panel?.orderFrontRegardless()
        } else {
            for window in edgeGlowWindows {
                if let glowView = window.contentView as? EdgeGlowView, glowView.tone != state.tone {
                    glowView.tone = state.tone
                }
            }
        }
    }

    private func hideEdgeGlow() {
        for window in edgeGlowWindows {
            window.orderOut(nil)
        }
        edgeGlowWindows.removeAll()
    }

    // MARK: - Active Display Positioning

    private func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let screenWithMouse = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return screenWithMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func positionPanel(_ panel: HUDPanel, size: NSSize, on screen: NSScreen?) {
        guard let screen = screen ?? activeScreen() else { return }
        let visible = screen.visibleFrame
        let topMargin: CGFloat = 14
        let origin = NSPoint(
            x: round(visible.midX - size.width / 2),
            y: round(visible.maxY - size.height - topMargin)
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    // MARK: - Actions

    @objc private func hudButtonPressed(_ sender: NSButton) {
        guard let button = sender as? HUDButton else { return }
        onAction?(button.coordinatorAction)
    }

    @objc private func dismissPressed(_ sender: NSButton) {
        guard let button = sender as? DismissButton else { return }
        onAction?(button.coordinatorAction)
    }
}
