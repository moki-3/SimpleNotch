import AppKit

struct Track {
    var title: String
    var artist: String
    var artwork: NSImage?
    var isPlaying: Bool
    /// The app the sound comes from.
    var appURL: URL?
}

enum PlayerCommand: String {
    case toggle, next, previous
}

/// Runs the MediaRemote helper and publishes what the system is currently playing.
final class NowPlayingService {
    /// Called on the main actor for every change. `nil` means nothing is loaded in any player.
    var onChange: ((Track?) -> Void)?

    private var current: Track?
    private var hasRealArtwork = false
    private var process: Process?
    private var commandPipe: FileHandle?

    // The library exports a plain C function. DynaLoader calls it inside perl.
    private static let loader = """
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error(); \
        my $run = DynaLoader::dl_find_symbol($lib, "simplenotch_run") or die DynaLoader::dl_error(); \
        DynaLoader::dl_install_xsub("main::run", $run); run();
        """

    func start() {
        guard let library = Bundle.main.privateFrameworksURL?.appending(path: "libNowPlayingHelper.dylib") else { return }

        let process = Process()
        let output = Pipe()
        let input = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = ["-MDynaLoader", "-e", Self.loader, library.path(percentEncoded: false)]
        process.standardOutput = output
        process.standardInput = input

        let lines = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { @Sendable [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in lines.append(data) {
                guard let state = try? JSONDecoder().decode(HelperState.self, from: line) else { continue }
                Task { @MainActor [weak self] in self?.apply(state) }
            }
        }
        process.terminationHandler = { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                self?.update(nil)
                try? await Task.sleep(for: .seconds(3))
                self?.start()
            }
        }

        do {
            try process.run()
            self.process = process
            commandPipe = input.fileHandleForWriting
        } catch {
            NSLog("Could not start the now playing helper: \(error)")
        }
    }

    func send(_ command: PlayerCommand) {
        try? commandPipe?.write(contentsOf: Data((command.rawValue + "\n").utf8))
    }

    private func apply(_ state: HelperState) {
        guard let title = state.title, !title.isEmpty else {
            update(nil)
            return
        }
        let artist = state.artist ?? ""
        let appURL = state.app.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            ?? NSRunningApplication(processIdentifier: state.pid)?.bundleURL
        let isSameTrack = current?.title == title && current?.artist == artist

        var artwork = state.artwork.flatMap(NSImage.init(data:))
        if artwork != nil {
            hasRealArtwork = true
        } else if isSameTrack, hasRealArtwork {
            artwork = current?.artwork
        } else {
            // No cover (yet): the icon of the playing app is the best preview there is.
            hasRealArtwork = false
            artwork = appURL.map { NSWorkspace.shared.icon(forFile: $0.path(percentEncoded: false)) }
        }
        update(Track(title: title, artist: artist, artwork: artwork, isPlaying: state.playing, appURL: appURL))
    }

    private func update(_ track: Track?) {
        current = track
        onChange?(track)
    }
}

private nonisolated struct HelperState: Decodable, Sendable {
    var playing: Bool
    var pid: Int32
    var app: String?
    var title: String?
    var artist: String?
    var artwork: Data?
}

/// Splits the helper's output into lines. Only touched by the serial readability handler.
private nonisolated final class LineBuffer: @unchecked Sendable {
    private var pending = Data()

    func append(_ data: Data) -> [Data] {
        pending.append(data)
        guard data.contains(UInt8(ascii: "\n")) else { return [] }
        var lines = pending.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Data($0) }
        pending = lines.removeLast()
        return lines
    }
}
