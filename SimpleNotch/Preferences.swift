import Foundation

enum WaveformMode: String {
    case simulated
    case real
}

enum Preferences {
    static let hapticsKey = "hapticFeedback"
    static let waveformKey = "waveformMode"
    private static let launchedKey = "hasLaunchedBefore"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            hapticsKey: true,
            waveformKey: WaveformMode.simulated.rawValue,
        ])
    }

    static var haptics: Bool {
        UserDefaults.standard.bool(forKey: hapticsKey)
    }

    static var waveform: WaveformMode {
        UserDefaults.standard.string(forKey: waveformKey).flatMap(WaveformMode.init) ?? .simulated
    }

    static var hasLaunchedBefore: Bool {
        get { UserDefaults.standard.bool(forKey: launchedKey) }
        set { UserDefaults.standard.set(newValue, forKey: launchedKey) }
    }
}
