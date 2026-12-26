import AppKit

@main
enum MyApp {
    static func main() {
        // Writing to a helper that just died must not kill the app.
        signal(SIGPIPE, SIG_IGN)

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settingsWindow = SettingsWindowController()
    private var notch: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.registerDefaults()
        NSApp.mainMenu = makeMainMenu()
        notch = NotchController(openSettings: { [settingsWindow] in settingsWindow.show() })

        // There is no icon anywhere, so show once that the app is running.
        if !Preferences.hasLaunchedBefore {
            Preferences.hasLaunchedBefore = true
            settingsWindow.show()
        }
    }

    /// Opening the running app again is the way to the settings while nothing is playing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    /// Never visible for an agent app, but it provides ⌘W and ⌘Q in the settings window.
    private func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(withTitle: String(localized: "Quit App"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = menu
        let mainMenu = NSMenu()
        mainMenu.addItem(item)
        return mainMenu
    }
}
