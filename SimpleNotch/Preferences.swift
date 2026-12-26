import Foundation

enum WaveformMode: String {
    case simulated
    case real
}

enum Preferences {
    static let hapticsKey = "hapticFeedback"
    static let waveformKey = "waveformMode"
    static let pausedSecondsKey = "pausedSeconds"
    static let pausedSecondsRange = 1...10
    static let defaultPausedSeconds = 8
    private static let launchedKey = "hasLaunchedBefore"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            hapticsKey: true,
            waveformKey: WaveformMode.simulated.rawValue,
            pausedSecondsKey: defaultPausedSeconds,
        ])
    }

    static var haptics: Bool {
        UserDefaults.standard.bool(forKey: hapticsKey)
    }

    static var waveform: WaveformMode {
        UserDefaults.standard.string(forKey: waveformKey).flatMap(WaveformMode.init) ?? .simulated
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
