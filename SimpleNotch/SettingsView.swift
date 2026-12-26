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
