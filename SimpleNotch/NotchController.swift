import AppKit

/// Decides which displays show a notch and feeds all of them with the current track.
final class NotchController: NSObject {
    private let playback = Playback()
    private let service = NowPlayingService()
    private let openSettings: () -> Void
    private let analyzer = AudioAnalyzer()
    private var runningWaveform: WaveformMode?

    private var notches: [CGDirectDisplayID: ScreenNotch] = [:]
    private var displaySettings = Preferences.displaySettings

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
        super.init()

        NotificationCenter.default.addObserver(
            self, selector: #selector(updateNotches),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged),
            name: UserDefaults.didChangeNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateNotches),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        observeMenus()
        updateNotches()

        service.onChange = { [weak self] in self?.trackChanged($0) }
        service.start()
    }

    // MARK: - Events

    private func trackChanged(_ track: Track?) {
        playback.hasTrack = track != nil
        if let track {
            playback.track = track
        } else {
            playback.track?.isPlaying = false
        }
        for notch in notches.values { notch.updateVisibility() }
        updateWaveform()
    }

    @objc private func preferencesChanged() {
        // UserDefaults may post this from any thread.
        Task { @MainActor in
            self.updateWaveform()
            let settings = Preferences.displaySettings
            guard settings != self.displaySettings else { return }
            self.displaySettings = settings
            self.updateNotches()
        }
    }

    // MARK: - Displays

    /// Adds, updates and removes notches after displays, spaces or settings changed.
    @objc private func updateNotches() {
        var screens: [CGDirectDisplayID: NSScreen] = [:]
        for screen in Self.screensToUse(NSScreen.screens, settings: displaySettings) {
            if let id = screen.displayID { screens[id] = screen }
        }
        for (id, notch) in notches where screens[id] == nil {
            notch.remove()
            notches[id] = nil
        }
        for (id, screen) in screens {
            let notch = notches[id] ?? makeNotch(on: screen)
            notches[id] = notch
            notch.update(screen: screen)
        }
        updateWaveform()
    }

    private static func screensToUse(_ screens: [NSScreen], settings: DisplaySettings) -> [NSScreen] {
        guard settings.allDisplays else { return screens.filter(\.hasNotch) }
        if settings.preferBuiltIn {
            // Missing while the MacBook is closed: then the other displays take over.
            let builtIn = screens.filter(\.isBuiltIn)
            if !builtIn.isEmpty { return builtIn }
        }
        return screens
    }

    private func makeNotch(on screen: NSScreen) -> ScreenNotch {
        let notch = ScreenNotch(
            screen: screen,
            playback: playback,
            send: { [service] in service.send($0) },
            openSource: { [weak self] in self?.openSource() },
            openSettings: openSettings
        )
        notch.onVisibilityChange = { [weak self] in self?.updateWaveform() }
        return notch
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
        for notch in notches.values { notch.menuOpened() }
    }

    @objc private func menuClosed() {
        for notch in notches.values { notch.menuClosed() }
    }

    // MARK: - Waveform

    /// Animates the waveform, and listens to the sound, only while both are of use.
    private func updateWaveform() {
        let mode: WaveformMode? = notches.values.contains(where: \.isVisible) && playback.track?.isPlaying == true
            ? Preferences.waveform : nil
        guard mode != runningWaveform else { return }
        runningWaveform = mode

        if mode != .real { analyzer.stop() }
        switch mode {
        case .simulated:
            playback.waveform.start { Waveform.simulated() }
        case .real:
            analyzer.start()
            playback.waveform.start { [analyzer] in analyzer.currentLevels }
        case nil:
            playback.waveform.stop()
        }
    }

    // MARK: - Source

    /// Brings the playing app to the front. Opening it instead of just activating it
    /// also brings back its window if that was closed or minimized.
    private func openSource() {
        guard let url = playback.track?.appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { @Sendable _, error in
            if let error { NSLog("Could not open the playing app: \(error)") }
        }
    }
}

extension NSScreen {
    var hasNotch: Bool { safeAreaInsets.top > 0 }

    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    var isBuiltIn: Bool {
        displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false
    }
}
