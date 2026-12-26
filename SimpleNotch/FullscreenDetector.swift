import AppKit

/// macOS has no public API that tells whether another app is in full screen on a given
/// display, so this asks the window server for the display's current space.
enum FullscreenDetector {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let fullscreenSpaceType = 4

    private static let functions: (MainConnection, CopySpaces)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(library, "CGSMainConnectionID"),
              let spaces = dlsym(library, "CGSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: MainConnection.self), unsafeBitCast(spaces, to: CopySpaces.self))
    }()

    static func isFullscreen(on screen: NSScreen) -> Bool {
        guard let (mainConnection, copySpaces) = functions,
              let displays = copySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]] else { return false }
        return isFullscreen(displays: displays, displayUUID: uuid(of: screen))
    }

    static func isFullscreen(displays: [[String: Any]], displayUUID: String?) -> Bool {
        // Without "Displays have separate Spaces" there is a single entry for all displays.
        let display = displays.first { $0["Display Identifier"] as? String == displayUUID }
            ?? displays.first { $0["Display Identifier"] as? String == "Main" }
        let space = display?["Current Space"] as? [String: Any]
        return space?["type"] as? Int == fullscreenSpaceType
    }

    private static func uuid(of screen: NSScreen) -> String? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let id = screen.deviceDescription[key] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
