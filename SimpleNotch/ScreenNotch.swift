import AppKit
import SwiftUI

/// The notch of one display: decides when it is visible and how big it is, and owns its window.
/// While there is nothing to show, an app in full screen on the display (if the user wants
/// that) or a menu of its menu bar open, there is no window on screen at all.
final class ScreenNotch: NSObject {
    /// Players briefly report nothing between two tracks.
    private static let emptyGracePeriod: Duration = .seconds(1)
    /// Until the window server has settled after switching to another space.
    private static let spaceChangeDelay: Duration = .milliseconds(150)
    /// Size of the drawn notch on displays that have none.
    private static let virtualNotchWidth: CGFloat = 180
    private static let minimumVirtualNotchHeight: CGFloat = 24

    /// Called whenever the notch appears or disappears.
    var onVisibilityChange: (() -> Void)?
    var isVisible: Bool { model.phase != .hidden }

    private let playback: Playback
    private let model: NotchModel
    private let openSettings: () -> Void
    private var panel = NotchPanel()
    private let container = NotchContainerView()

    private var screen: NSScreen
    private var isHiddenByFullscreen = false
    private var isMenuBarOpen = false
    private var isOwnMenuOpen = false
    private var hideTask: Task<Void, Never>?
    private var menuClosedTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var spaceCheckTask: Task<Void, Never>?
    private var hoverTimer: Timer?

    init(
        screen: NSScreen,
        playback: Playback,
        send: @escaping (PlayerCommand) -> Void,
        openSource: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.screen = screen
        self.playback = playback
        self.openSettings = openSettings
        model = NotchModel(playback: playback)
        super.init()

        let view = NotchHostingView(rootView: NotchView(model: model, send: send, openSource: openSource))
        view.sizingOptions = []
        view.onHover = { [weak self] in self?.expand() }
        container.content = view
        setUpPanel()
    }

    private func setUpPanel() {
        panel.contentView = container
        panel.onRightClick = { [weak self] in self?.showMenu(for: $0) }
        panel.setJoinsFullscreen(!Preferences.hideInFullscreen)
    }

    // MARK: - Events

    /// The display, its current space or the display settings changed.
    func update(screen: NSScreen) {
        self.screen = screen
        model.hasPhysicalNotch = screen.hasNotch
        model.notchSize = Self.notchSize(of: screen)
        container.contentSize = model.size(for: .expanded)
        if isVisible { panel.setFrame(frame(for: model.phase), display: true) }

        let hidesInFullscreen = Preferences.hideInFullscreen
        panel.setJoinsFullscreen(!hidesInFullscreen)
        isHiddenByFullscreen = hidesInFullscreen && FullscreenDetector.isFullscreen(on: screen)
        if isHiddenByFullscreen {
            hideImmediately()
        } else {
            updateVisibility()
        }
        checkSpace()
    }

    /// The display is gone or should no longer show a notch.
    func remove() {
        onVisibilityChange = nil
        menuClosedTask?.cancel()
        spaceCheckTask?.cancel()
        hideImmediately()
        panel.close()
    }

    func menuOpened() {
        // Context menus and pop-up buttons elsewhere on the screen are announced as well.
        guard !isOwnMenuOpen,
              Self.isInMenuBar(NSEvent.mouseLocation, screenFrame: screen.frame, height: model.notchSize.height)
        else { return }
        menuClosedTask?.cancel()
        isMenuBarOpen = true
        hideTask?.cancel()
        if isVisible { hide() }
    }

    func menuClosed() {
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

    func updateVisibility() {
        hideTask?.cancel()
        hideTask = nil
        guard !isHiddenByFullscreen, !isMenuBarOpen else { return }

        if playback.track?.isPlaying == true {
            if !isVisible { show() }
        } else if isVisible {
            let delay = playback.hasTrack ? .seconds(Preferences.pausedSeconds) : Self.emptyGracePeriod
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                // A paused track stays as long as the pointer is on it; collapse() checks again.
                if self.model.phase == .expanded, self.playback.hasTrack { return }
                self.hide()
            }
        }
    }

    private func show() {
        resizeTask?.cancel()
        panel.setFrame(frame(for: .collapsed), display: true)
        panel.orderFrontRegardless()
        animate(to: .collapsed)
        onVisibilityChange?()
    }

    private func hide() {
        stopHoverTimer()
        animate(to: .hidden)
        afterAnimation { $0.panel.orderOut(nil) }
        onVisibilityChange?()
    }

    private func hideImmediately() {
        hideTask?.cancel()
        resizeTask?.cancel()
        stopHoverTimer()
        model.phase = .hidden
        panel.orderOut(nil)
        onVisibilityChange?()
    }

    /// Although the window joins all spaces, the window server sometimes ties it to a single
    /// one. AppKit does not notice, so ask the window server and replace a window that is
    /// missing on the current space.
    private func checkSpace() {
        spaceCheckTask?.cancel()
        spaceCheckTask = Task { [weak self] in
            try? await Task.sleep(for: Self.spaceChangeDelay)
            guard let self, !Task.isCancelled, self.isVisible, !self.panel.isOnScreen else { return }
            self.replacePanel()
        }
    }

    private func replacePanel() {
        let old = panel
        panel = NotchPanel()
        old.contentView = nil
        old.close()
        setUpPanel()
        panel.setFrame(frame(for: model.phase), display: true)
        panel.orderFrontRegardless()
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

    private func afterAnimation(_ action: @escaping (ScreenNotch) -> Void) {
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }

    // MARK: - Geometry

    private static func notchSize(of screen: NSScreen) -> CGSize {
        if screen.hasNotch {
            let left = screen.auxiliaryTopLeftArea?.width ?? 0
            let right = screen.auxiliaryTopRightArea?.width ?? 0
            return CGSize(width: screen.frame.width - left - right, height: screen.safeAreaInsets.top)
        }
        // As high as the menu bar, which may be hidden or missing on this display.
        let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        return CGSize(width: virtualNotchWidth, height: max(menuBarHeight, minimumVirtualNotchHeight))
    }

    private func frame(for phase: NotchModel.Phase) -> NSRect {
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
        setJoinsFullscreen(false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// Without this the window server keeps the window out of other apps' full screen spaces.
    func setJoinsFullscreen(_ joins: Bool) {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if joins { behavior.insert(.fullScreenAuxiliary) }
        if collectionBehavior != behavior { collectionBehavior = behavior }
    }

    /// Whether the window server really shows the window; `isVisible` is also true for a
    /// window on another space.
    var isOnScreen: Bool {
        guard windowNumber > 0 else { return false }
        let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowNumber)) as? [[String: Any]]
        return windows?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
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
