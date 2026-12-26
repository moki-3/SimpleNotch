import SwiftUI

/// Heights of the waveform bars. Kept apart from the model, so that only the bars are
/// redrawn 30 times a second.
@Observable
final class Waveform {
    private(set) var levels = Waveform.flat
    @ObservationIgnored private var timer: Timer?

    private static let flat = [Float](repeating: 0, count: AudioAnalyzer.bandCount)

    /// A timer instead of SwiftUI's TimelineView: that one stays frozen when playback
    /// resumes at the same moment as the window comes back on screen.
    func start(_ source: @escaping @MainActor () -> [Float]) {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.levels = source() }
        }
        // Keep moving while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        levels = Self.flat
    }

    static func simulated() -> [Float] {
        let time = Date.now.timeIntervalSinceReferenceDate
        return (0..<AudioAnalyzer.bandCount).map { index in
            // Three unrelated speeds per bar never visibly repeat.
            let phase = Double(index) * 1.7
            let wave = sin(time * 5.1 + phase) + sin(time * 7.9 + phase * 2.3) + sin(time * 3.3 - phase)
            return Float((wave + 3) / 6)
        }
    }
}

/// What is playing. Shared by the notches of all displays.
@Observable
final class Playback {
    /// Stays set for a moment after the player is gone, so that the notch can disappear with it.
    var track: Track?
    @ObservationIgnored var hasTrack = false
    let waveform = Waveform()
}

/// The state of the notch on one display.
@Observable
final class NotchModel {
    enum Phase {
        /// Exactly the size of the physical notch, just before the window disappears.
        /// On displays without one, the shape is moved out above the top edge instead.
        case hidden
        case collapsed
        case expanded
    }

    var phase = Phase.hidden
    var notchSize = CGSize(width: 180, height: 32)
    var hasPhysicalNotch = true
    let playback: Playback

    init(playback: Playback) {
        self.playback = playback
    }

    func size(for phase: Phase) -> CGSize {
        switch phase {
        case .hidden: notchSize
        case .collapsed: CGSize(width: notchSize.width + 2 * (notchSize.height + 12), height: notchSize.height)
        case .expanded: CGSize(width: max(notchSize.width + 160, 380), height: notchSize.height + 76)
        }
    }
}

struct NotchView: View {
    let model: NotchModel
    let send: (PlayerCommand) -> Void
    let openSource: () -> Void

    private var isExpanded: Bool { model.phase == .expanded }
    private var isHidden: Bool { model.phase == .hidden }
    private var notchHeight: CGFloat { model.notchSize.height }
    private var sideInset: CGFloat { isExpanded ? 24 : 14 }

    var body: some View {
        let size = model.size(for: model.phase)
        ZStack(alignment: .topLeading) {
            Color.black

            details
                .padding(.leading, 24 + 52 + 12)
                .padding(.trailing, 20)
                .frame(width: model.size(for: .expanded).width, height: 52)
                // Stays where it ends up while the growing shape uncovers it.
                .offset(x: (size.width - model.size(for: .expanded).width) / 2, y: notchHeight + 8)
                .opacity(isExpanded ? 1 : 0)
                .allowsHitTesting(isExpanded)
                .accessibilityHidden(!isExpanded)

            Button(action: openSource) { cover }
                .buttonStyle(ControlButtonStyle())
                .accessibilityLabel(Text("Open playing app"))
                .offset(x: sideInset, y: isExpanded ? notchHeight + 8 : 5)
                .opacity(isHidden ? 0 : 1)

            WaveformView(waveform: model.playback.waveform)
                .frame(width: 24, height: notchHeight)
                .offset(x: size.width - sideInset - 24)
                .opacity(isHidden ? 0 : 1)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(NotchShape(
            topRadius: isHidden ? 0 : (isExpanded ? 12 : 6),
            bottomRadius: isExpanded ? 24 : 10
        ))
        .offset(y: isHidden && !model.hasPhysicalNotch ? -notchHeight : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var cover: some View {
        let side = isExpanded ? 52 : notchHeight - 10
        return Group {
            if let artwork = model.playback.track?.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .resizable()
                    .scaledToFit()
                    .padding(side * 0.22)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: side, height: side)
                    .background(.white.opacity(0.15))
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: isExpanded ? 10 : 5, style: .continuous))
        .contentShape(.rect)
    }

    private var details: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.playback.track?.title ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                if let artist = model.playback.track?.artist, !artist.isEmpty {
                    Text(verbatim: artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                button("backward.fill", label: "Back", size: 15, command: .previous)
                button(
                    model.playback.track?.isPlaying == true ? "pause.fill" : "play.fill",
                    label: model.playback.track?.isPlaying == true ? "Pause" : "Play",
                    size: 21, command: .toggle
                )
                button("forward.fill", label: "Forward", size: 15, command: .next)
            }
        }
    }

    private func button(_ symbol: String, label: LocalizedStringKey, size: CGFloat, command: PlayerCommand) -> some View {
        Button { send(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 34, height: 34)
                .contentShape(.rect)
        }
        .buttonStyle(ControlButtonStyle())
        .accessibilityLabel(Text(label))
    }
}

private struct ControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct WaveformView: View {
    let waveform: Waveform

    var body: some View {
        let levels = waveform.levels
        HStack(spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .fill(.white)
                    .frame(width: 2.5, height: 3 + 13 * CGFloat(levels[index]))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Flush with the top edge of the screen: concave corners at the top, convex ones at the bottom.
private struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { (topRadius, bottomRadius) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let left = rect.minX + topRadius
        let right = rect.maxX - topRadius
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + topRadius), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - bottomRadius))
        path.addQuadCurve(to: CGPoint(x: left + bottomRadius, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: right - bottomRadius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - bottomRadius), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: right, y: rect.minY + topRadius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
