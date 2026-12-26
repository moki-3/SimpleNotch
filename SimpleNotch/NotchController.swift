import AppKit
import SwiftUI

/// Decides when the notch is visible, how big it is, and owns its window.
/// While there is nothing to show, or no screen with a notch, there is no window on screen at all.
final class NotchController: NSObject {
    /// How long a paused track stays visible, so that it can be resumed.
    private static let pausedGracePeriod: Duration = .seconds(8)
    /// Players briefly report nothing between two tracks.
    private static let emptyGracePeriod: Duration = .seconds(1)

    private let model = NotchModel()
    private let service = NowPlayingService()
    private let openSettings: () -> Void
    private let panel = NotchPanel()

    private var notchScreen: NSScreen?
    private var hasTrack = false
    private var hideTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var hoverTimer: Timer?

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
        super.init()

        let view = NotchHostingView(rootView: NotchView(model: model, send: { [service] in service.send($0) }))
        view.sizingOptions = []
        view.onHover = { [weak self] in self?.expand() }
        panel.contentView = view
        panel.onRightClick = { [weak self] in self?.showMenu(for: $0) }

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged),
            name: UserDefaults.didChangeNotification, object: nil
        )
        screensChanged()

        service.onChange = { [weak self] in self?.trackChanged($0) }
        service.start()
    }

    // MARK: - Events

    private func trackChanged(_ track: Track?) {
        hasTrack = track != nil
        if let track {
            model.track = track
        } else {
            model.track?.isPlaying = false
        }
        updateVisibility()
    }

    @objc private func screensChanged() {
        notchScreen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let notchScreen else {
            hideImmediately()
            return
        }
        let left = notchScreen.auxiliaryTopLeftArea?.width ?? 0
        let right = notchScreen.auxiliaryTopRightArea?.width ?? 0
        model.notchSize = CGSize(width: notchScreen.frame.width - left - right, height: notchScreen.safeAreaInsets.top)
        if model.phase != .hidden { panel.setFrame(frame(for: model.phase), display: true) }
        updateVisibility()
    }

    @objc private func preferencesChanged() {
        // UserDefaults may post this from any thread.
        Task { @MainActor in self.updateAudio() }
    }

    // MARK: - Visibility

    private func updateVisibility() {
        hideTask?.cancel()
        hideTask = nil
        defer { updateAudio() }
        guard notchScreen != nil else { return }

        if model.track?.isPlaying == true {
            if model.phase == .hidden { show() }
        } else if model.phase != .hidden {
            let delay = hasTrack ? Self.pausedGracePeriod : Self.emptyGracePeriod
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                // A paused track stays as long as the pointer is on it; collapse() checks again.
                if self.model.phase == .expanded, self.hasTrack { return }
                self.hide()
            }
        }
    }

    private func show() {
        resizeTask?.cancel()
        panel.setFrame(frame(for: .collapsed), display: true)
        panel.orderFrontRegardless()
        animate(to: .collapsed)
    }

    private func hide() {
        stopHoverTimer()
        animate(to: .hidden)
        afterAnimation { $0.panel.orderOut(nil) }
        updateAudio()
    }

    private func hideImmediately() {
        hideTask?.cancel()
        resizeTask?.cancel()
        stopHoverTimer()
        model.phase = .hidden
        panel.orderOut(nil)
        updateAudio()
    }

    private func expand() {
        guard model.phase == .collapsed else { return }
        resizeTask?.cancel()
        // The window grows at once and shrinks after the animation. Its content is
        // pinned to the top center, so only the black shape seems to move.
        panel.setFrame(frame(for: .expanded), display: true)
        animate(to: .expanded)
        if Preferences.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        startHoverTimer()
    }

    private func collapse() {
        stopHoverTimer()
        animate(to: .collapsed)
        afterAnimation { $0.panel.setFrame($0.frame(for: .collapsed), display: true) }
        updateVisibility()
    }

    private func animate(to phase: NotchModel.Phase) {
        withAnimation(.spring(duration: 0.35, bounce: phase == .expanded ? 0.2 : 0)) {
            model.phase = phase
        }
    }

    private func afterAnimation(_ action: @escaping (NotchController) -> Void) {
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }

    private func frame(for phase: NotchModel.Phase) -> NSRect {
        guard let screen = notchScreen else { return .zero }
        let size = model.size(for: phase)
        // Match the physical notch, which is not always exactly centered.
        let left = screen.auxiliaryTopLeftArea?.width ?? (screen.frame.width - model.notchSize.width) / 2
        let center = screen.frame.minX + left + model.notchSize.width / 2
        // Room for the slight overshoot of the spring.
        let margin: CGFloat = phase == .expanded ? 12 : 0
        return NSRect(
            x: center - size.width / 2 - margin,
            y: screen.frame.maxY - size.height - margin,
            width: size.width + 2 * margin,
            height: size.height + margin
        )
    }

    // MARK: - Hover

    /// Exit events get lost when the window changes size under the pointer, so look
    /// at the pointer itself. The timer only runs while expanded and, being in the
    /// default run loop mode, pauses while the context menu is open.
    private func startHoverTimer() {
        stopHoverTimer()
        hoverTimer = Timer.scheduledTimer(
            timeInterval: 0.1, target: self, selector: #selector(checkHover), userInfo: nil, repeats: true
        )
    }

    private func stopHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    @objc private func checkHover() {
        // One point of tolerance: at the screen's top edge the pointer is on the border.
        let area = frame(for: .expanded).insetBy(dx: 11, dy: 0).insetBy(dx: 0, dy: -1)
        if !area.contains(NSEvent.mouseLocation) { collapse() }
    }

    // MARK: - Audio

    private func updateAudio() {
        let mode = Preferences.waveform
        if model.waveform != mode { model.waveform = mode }
        if mode == .real, model.phase != .hidden, model.track?.isPlaying == true {
            model.analyzer.start()
        } else {
            model.analyzer.stop()
        }
    }

    // MARK: - Menu

    private func showMenu(for event: NSEvent) {
        guard let view = panel.contentView else { return }
        let menu = NSMenu()
        let settings = menu.addItem(withTitle: String(localized: "Settings…"), action: #selector(settingsClicked), keyEquivalent: "")
        settings.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit App"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func settingsClicked() {
        openSettings()
    }
}

// MARK: - Window

private final class NotchPanel: NSPanel {
    var onRightClick: ((NSEvent) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// AppKit would otherwise push the window below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        let isControlClick = event.type == .leftMouseDown && event.modifierFlags.contains(.control)
        if event.type == .rightMouseDown || isControlClick {
            onRightClick?(event)
        } else {
            super.sendEvent(event)
        }
    }
}

private final class NotchHostingView: NSHostingView<NotchView> {
    var onHover: (() -> Void)?
    private var hoverArea: NSTrackingArea?

    /// The window never becomes key, so the first click has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === hoverArea { onHover?() }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onHover?()
    }
}
