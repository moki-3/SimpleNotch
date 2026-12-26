import ServiceManagement
import SwiftUI

final class SettingsWindowController {
    private var window: NSWindow?

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        window.title = String(localized: "SimpleNotch Settings")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        // Open where the user is instead of switching to another space.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        return window
    }
}

struct SettingsView: View {
    @AppStorage(Preferences.hapticsKey) private var haptics = true
    @AppStorage(Preferences.waveformKey) private var waveform = WaveformMode.simulated
    @AppStorage(Preferences.pausedSecondsKey) private var pausedSeconds = Preferences.defaultPausedSeconds
    @AppStorage(Preferences.allDisplaysKey) private var allDisplays = true
    @AppStorage(Preferences.preferBuiltInKey) private var preferBuiltIn = true
    @AppStorage(Preferences.hideInFullscreenKey) private var hideInFullscreen = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Haptic feedback", isOn: $haptics)
                Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
                if let loginError {
                    Text(verbatim: loginError)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            Section {
                Toggle(isOn: $allDisplays) {
                    Text("Show on all displays")
                    Text("Also on displays without a notch.")
                }
                if allDisplays {
                    Toggle(isOn: $preferBuiltIn) {
                        Text("Only on the MacBook while it is open")
                        Text("Other displays are used only while the MacBook’s own display is off.")
                    }
                    .padding(.leading, 20)
                }
                Toggle("Hide in full screen apps", isOn: $hideInFullscreen)
            }
            Section {
                HStack(spacing: 10) {
                    Text("Visible after pausing")
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Slider(value: pausedSecondsValue, in: 1...10, step: 1) {
                        Text("Visible after pausing")
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    Text(verbatim: "\(pausedSeconds) s")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        // Wide enough for "10 s", so that the slider stays in place.
                        .frame(width: 32, alignment: .trailing)
                }
            }
            Section {
                Picker("Waveform", selection: $waveform) {
                    Text("Simulated").tag(WaveformMode.simulated)
                    Text("Real").tag(WaveformMode.real)
                }
                .pickerStyle(.segmented)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("“Real” follows the sound your Mac is playing. macOS asks for permission to record system audio. The sound is only analyzed, never saved.")
                    if waveform == .real {
                        Button("Open Privacy Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // It can also be changed in System Settings.
            opensAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private var pausedSecondsValue: Binding<Double> {
        Binding {
            Double(pausedSeconds)
        } set: { value in
            let seconds = Int(value.rounded())
            // The slider reports every movement, but only a new second should be felt.
            guard seconds != pausedSeconds else { return }
            pausedSeconds = seconds
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}
