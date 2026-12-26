import AppKit
import SwiftUI

/// Decides when the notch is visible, how big it is, and owns its window.
/// While there is nothing to show, no screen with a notch, an app in full screen on it or a
/// menu of its menu bar open, there is no window on screen at all.
final class NotchController: NSObject {
    /// Players briefly report nothing between two tracks.
    private static let emptyGracePeriod: Duration = .seconds(1)

    private let model = NotchModel()
    private let service = NowPlayingService()
    private let openSettings: () -> Void
    private let panel = NotchPanel()
    private let container = NotchContainerView()
    private let analyzer = AudioAnalyzer()
    private var runningWaveform: WaveformMode?

    private var notchScreen: NSScreen?
    private var isFullscreen = false
    private var isMenuBarOpen = false
    private var isOwnMenuOpen = false
    private var hasTrack = false
    private var hideTask: Task<Void, Never>?
    private var menuClosedTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var hoverTimer: Timer?

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
        super.init()

        let view = NotchHostingView(rootView: NotchView(
            model: model,
            send: { [service] in service.send($0) },
            openSource: { [weak self] in self?.openSource() }
        ))
        view.sizingOptions = []
        view.onHover = { [weak self] in self?.expand() }
        container.content = view
        panel.contentView = container
        panel.onRightClick = { [weak self] in self?.showMenu(for: $0) }

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged),
            name: UserDefaults.didChangeNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        observeMenus()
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
        container.contentSize = model.size(for: .expanded)
        if model.phase != .hidden { panel.setFrame(frame(for: model.phase), display: true) }
        spaceChanged()
    }

    @objc private func spaceChanged() {
        guard let notchScreen else { return }
        isFullscreen = FullscreenDetector.isFullscreen(on: notchScreen)
        if isFullscreen {
            hideImmediately()
        } else {
            updateVisibility()
        }
    }

    @objc private func preferencesChanged() {
        // UserDefaults may post this from any thread.
        Task { @MainActor in self.updateWaveform() }
    }

    // MARK: - Menu bar

    /// Every app announces system-wide when one of its menus opens or closes.
    private func observeMenus() {
        let center = DistributedNotificationCenter.default()
        // This app is never active, and inactive apps would only get these much later.
        center.addObserver(
            self, selector: #selector(menuOpened),
            name: Notification.Name("com.apple.HIToolbox.beginMenuTrackingNotification"),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        center.addObserver(
            self, selector: #selector(menuClosed),
            name: Notification.Name("com.apple.HIToolbox.endMenuTrackingNotification"),
            object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func menuOpened() {
        // Context menus and pop-up buttons elsewhere on the screen are announced as well.
        guard !isOwnMenuOpen, let screen = notchScreen,
              Self.isInMenuBar(NSEvent.mouseLocation, screenFrame: screen.frame, height: screen.safeAreaInsets.top)
        else { return }
        menuClosedTask?.cancel()
        isMenuBarOpen = true
        hideTask?.cancel()
        if model.phase != .hidden { hide() }
    }

    @objc private func menuClosed() {
        guard isMenuBarOpen else { return }
        // Moving on to the menu of another app closes one menu and opens the next.
        menuClosedTask?.cancel()
        menuClosedTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.isMenuBarOpen = false
            self.updateVisibility()
        }
    }

    static func isInMenuBar(_ point: NSPoint, screenFrame: NSRect, height: CGFloat) -> Bool {
        // The menu bar is slightly taller than the notch, and at the top edge of the
        // screen the pointer is exactly on the border.
        let bar = NSRect(x: screenFrame.minX, y: screenFrame.maxY - height, width: screenFrame.width, height: height)
        return bar.insetBy(dx: -1, dy: -6).contains(point)
    }

    // MARK: - Visibility

    private func updateVisibility() {
        hideTask?.cancel()
        hideTask = nil
        defer { updateWaveform() }
        guard notchScreen != nil, !isFullscreen, !isMenuBarOpen else { return }

        if model.track?.isPlaying == true {
            if model.phase == .hidden { show() }
        } else if model.phase != .hidden {
            let delay = hasTrack ? .seconds(Preferences.pausedSeconds) : Self.emptyGracePeriod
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
        updateWaveform()
    }

    private func hideImmediately() {
        hideTask?.cancel()
        resizeTask?.cancel()
        stopHoverTimer()
        model.phase = .hidden
        panel.orderOut(nil)
        updateWaveform()
    }

    private func expand() {
        guard model.phase == .collapsed else { return }
        resizeTask?.cancel()
        // The window grows at once and shrinks after the animation. The container keeps
        // the content in place meanwhile, so only the black shape seems to move.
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
        withAnimation(.smooth(duration: 0.35)) {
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
        return NSRect(
            x: center - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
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
        let area = frame(for: .expanded).insetBy(dx: -1, dy: -1)
        if !area.contains(NSEvent.mouseLocation) { collapse() }
    }

    // MARK: - Waveform

    /// Animates the waveform, and listens to the sound, only while both are of use.
    private func updateWaveform() {
        let mode: WaveformMode? = model.phase != .hidden && model.track?.isPlaying == true ? Preferences.waveform : nil
        guard mode != runningWaveform else { return }
        runningWaveform = mode

        if mode != .real { analyzer.stop() }
        switch mode {
        case .simulated:
            model.waveform.start { Waveform.simulated() }
        case .real:
            analyzer.start()
            model.waveform.start { [analyzer] in analyzer.currentLevels }
        case nil:
            model.waveform.stop()
        }
    }

    // MARK: - Source

    /// Brings the playing app to the front. Opening it instead of just activating it
    /// also brings back its window if that was closed or minimized.
    private func openSource() {
        guard let url = model.track?.appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { @Sendable _, error in
            if let error { NSLog("Could not open the playing app: \(error)") }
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
        isOwnMenuOpen = true
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        // The announcement of this menu may still be on its way.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.isOwnMenuOpen = false
        }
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
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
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

/// Keeps the SwiftUI view at its largest size, pinned to the top center, whatever size the
/// window has. If the view were resized along with the window, SwiftUI would animate its
/// content to the new center and the notch would jump sideways.
final class NotchContainerView: NSView {
    var contentSize = CGSize.zero { didSet { placeContent() } }
    var content: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let content { addSubview(content) }
            placeContent()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeContent()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        placeContent()
    }

    private func placeContent() {
        content?.frame = NSRect(
            x: (bounds.width - contentSize.width) / 2,
            y: bounds.height - contentSize.height,
            width: contentSize.width,
            height: contentSize.height
        )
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
