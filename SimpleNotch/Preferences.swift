import Foundation

enum WaveformMode: String {
    case simulated
    case real
}

/// The settings that decide where a notch is shown.
struct DisplaySettings: Equatable {
    var allDisplays: Bool
    var preferBuiltIn: Bool
    var hideInFullscreen: Bool
}

enum Preferences {
    static let hapticsKey = "hapticFeedback"
    static let waveformKey = "waveformMode"
    static let pausedSecondsKey = "pausedSeconds"
    static let allDisplaysKey = "showOnAllDisplays"
    static let preferBuiltInKey = "preferBuiltInDisplay"
    static let hideInFullscreenKey = "hideInFullscreen"
    static let pausedSecondsRange = 1...10
    static let defaultPausedSeconds = 8
    private static let launchedKey = "hasLaunchedBefore"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            hapticsKey: true,
            waveformKey: WaveformMode.simulated.rawValue,
            pausedSecondsKey: defaultPausedSeconds,
            allDisplaysKey: true,
            preferBuiltInKey: true,
            hideInFullscreenKey: true,
        ])
    }

    static var haptics: Bool {
        UserDefaults.standard.bool(forKey: hapticsKey)
    }

    static var waveform: WaveformMode {
        UserDefaults.standard.string(forKey: waveformKey).flatMap(WaveformMode.init) ?? .simulated
    }

    static var hideInFullscreen: Bool {
        UserDefaults.standard.bool(forKey: hideInFullscreenKey)
    }

    static var displaySettings: DisplaySettings {
        DisplaySettings(
            allDisplays: UserDefaults.standard.bool(forKey: allDisplaysKey),
            preferBuiltIn: UserDefaults.standard.bool(forKey: preferBuiltInKey),
            hideInFullscreen: hideInFullscreen
        )
    }

    /// How long a paused track stays visible, so that it can be resumed.
    static var pausedSeconds: Int {
        let seconds = UserDefaults.standard.integer(forKey: pausedSecondsKey)
        return min(max(seconds, pausedSecondsRange.lowerBound), pausedSecondsRange.upperBound)
    }

    static var hasLaunchedBefore: Bool {
        get { UserDefaults.standard.bool(forKey: launchedKey) }
        set { UserDefaults.standard.set(newValue, forKey: launchedKey) }
    }
}
