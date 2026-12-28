import SwiftUI

/// The scrubber's arithmetic and words.
enum PlaybackScrub {
    /// A stream is asked for a place once, when the thumb is let go; a file plays along with it.
    static func seeksWhileDragging(_ source: AudioSource?) -> Bool {
        if case .stream? = source { return false }
        return true
    }

    /// The time at a point on the track (nil until the length is known: nowhere to go).
    static func time(x: CGFloat, width: CGFloat, duration: Double) -> Double? {
        guard width > 0, duration > 0 else { return nil }
        return min(1, max(0, x / width)) * duration
    }

    static func fraction(time: Double, duration: Double) -> Double {
        duration > 0 ? min(1, max(0, time / duration)) : 0
    }

    /// "1:02 of 22:10": what VoiceOver says.
    static func value(time: Double, duration: Double) -> String { "\(Format.clock(time)) of \(Format.clock(duration))" }

    /// The time on the right: what is left, or the whole length.
    static func trailing(time: Double, duration: Double, showsTotal: Bool) -> String {
        guard duration > 0 else { return "–:––" }
        return showsTotal ? Format.clock(duration) : "−" + Format.clock(max(0, duration - time))
    }

    /// The same as VoiceOver says it, beside "Time left" or "Length": without the minus.
    static func spokenTrailing(time: Double, duration: Double, showsTotal: Bool) -> String {
        guard duration > 0 else { return "Not known yet" }
        return Format.clock(showsTotal ? duration : max(0, duration - time))
    }

    /// How far an arrow key or VoiceOver moves: a fiftieth of the audio, 5 to 30 s.
    static func step(duration: Double) -> Double { min(30, max(5, (duration / 50).rounded())) }

    /// Where the bubble with the time starts: over the thumb, and never past the track's ends.
    static func bubbleOffset(fraction: Double, width: CGFloat, bubble: CGFloat) -> CGFloat {
        min(max(0, width - bubble), max(0, width * fraction - bubble / 2))
    }
}

/// The player's clock as the scrubber shows it. Only the smallest views ask it for the time (it changes 10 times a second).
@MainActor
private struct ScrubClock {
    var player: AudioPlayer
    /// The player holds this audio (not while it loads, nor before it plays).
    var isLoaded: Bool
    /// The length until the player knows its own.
    var length: Double
    /// The time under the pointer while the thumb is dragged.
    var dragged: Double?

    var duration: Double { isLoaded && player.duration > 0 ? player.duration : length }
    var time: Double { dragged ?? (isLoaded ? player.currentTime : 0) }
    var fraction: Double { PlaybackScrub.fraction(time: time, duration: duration) }
}

/// Elapsed · the track with its thumb · time left (a click shows the whole length). Drag or click the track; the arrow
/// keys and VoiceOver move by a step.
struct PlaybackScrubber: View {
    /// The row's; the track's own target is 24.
    static let height: CGFloat = 32

    @Environment(AppState.self) private var state
    var look: PlaybackLook
    var isLoaded: Bool
    var canSeek: Bool
    var length: Double
    @Binding var showsTotal: Bool

    @GestureState private var dragged: Double?
    @State private var width: CGFloat = 0

    var body: some View {
        let clock = ScrubClock(player: state.player, isLoaded: isLoaded, length: length, dragged: dragged)
        HStack(spacing: 14) {   // the thumb reaches 7 past the track's ends
            ScrubTime(clock: clock, showsTotal: nil)
                .frame(minWidth: 34, alignment: .trailing)
                .accessibilityHidden(true)   // the track says it
            ScrubTrack(clock: clock, look: look, move: { seek(by: $0) })
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .gesture(drag)
                .disabled(!canSeek)
            TrailingTimeButton(clock: clock, showsTotal: $showsTotal)
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(look.secondary)
        // A drag that was cancelled has no end of its own.
        .onChange(of: dragged == nil) { _, isOver in if isOver { state.player.release(at: nil) } }
        .onDisappear { state.player.release(at: nil) }
    }

    private var duration: Double { ScrubClock(player: state.player, isLoaded: isLoaded, length: length).duration }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragged) { value, time, _ in time = self.time(at: value) }
            .onChanged { value in
                guard let time = time(at: value) else { return }
                if PlaybackScrub.seeksWhileDragging(state.player.source) { state.player.drag(to: time) } else { state.player.hold() }
            }
            .onEnded { state.player.release(at: time(at: $0)) }
    }

    private func time(at value: DragGesture.Value) -> Double? {
        PlaybackScrub.time(x: value.location.x, width: width, duration: duration)
    }

    private func seek(by steps: Double) {
        guard canSeek else { return }
        state.player.seek(to: state.player.currentTime + steps * PlaybackScrub.step(duration: duration))
    }
}

/// The time so far (`showsTotal` nil), or what is left or the whole length.
private struct ScrubTime: View {
    var clock: ScrubClock
    var showsTotal: Bool?

    var body: some View {
        // As wide as the longest it gets, so the track keeps its length all the way.
        Text(showsTotal == nil ? Format.clock(clock.duration) : PlaybackScrub.trailing(time: 0, duration: clock.duration, showsTotal: false))
            .hidden()
            .overlay(alignment: showsTotal == nil ? .trailing : .leading) {
                Text(showsTotal.map { PlaybackScrub.trailing(time: clock.time, duration: clock.duration, showsTotal: $0) }
                     ?? Format.clock(clock.time))
                    .fixedSize()
            }
    }
}

/// The time on the right: a click changes what it tells. It reads the player's clock, so it is a view of its own.
private struct TrailingTimeButton: View {
    var clock: ScrubClock
    @Binding var showsTotal: Bool

    var body: some View {
        Button { showsTotal.toggle() } label: { ScrubTime(clock: clock, showsTotal: showsTotal) }
            .buttonStyle(TimeStyle())
            .help(showsTotal ? "The whole length: click for the time left" : "Time left: click for the whole length")
            .accessibilityLabel(showsTotal ? "Length" : "Time left")
            .accessibilityValue(PlaybackScrub.spokenTrailing(time: clock.time, duration: clock.duration, showsTotal: showsTotal))
    }

    /// Bare text at rest, in line with the time on the left; a tint reaches round it under the pointer.
    private struct TimeStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { TimeBody(configuration: configuration) }
    }

    private struct TimeBody: View {
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.controlPose) private var pose

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            let tint = configuration.isPressed || pose.pressed ? 0.18 : hovering || pose.hovered ? 0.09 : 0
            configuration.label
                .frame(minWidth: 40, minHeight: PlaybackScrubber.height, alignment: .leading)
                .padding(.horizontal, 6)
                .background { shape.fill(.primary.opacity(tint)) }
                .contentShape([.interaction, .focusEffect], shape)
                .overlay { if pose.focused { FocusRing(shape: shape) } }
                .onHover { hovering = $0 }
                .padding(.horizontal, -6)
        }
    }
}

/// The track, the part played, the thumb, and a take's waveform behind them.
private struct ScrubTrack: View {
    private static let hitHeight: CGFloat = 24
    private static let bubble = CGSize(width: 58, height: 22)

    var clock: ScrubClock
    var look: PlaybackLook
    /// By this many steps.
    var move: (Double) -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlPose) private var pose

    var body: some View {
        let fraction = clock.fraction
        let held = clock.dragged != nil || pose.pressed
        GeometryReader { geo in
            let x = geo.size.width * fraction
            ZStack(alignment: .leading) {
                if clock.isLoaded, !clock.player.waveform.isEmpty {
                    WaveformBars(peaks: clock.player.waveform, fraction: fraction, look: look)
                }
                TrackLine(fraction: fraction, look: look)
                Circle()
                    .fill(look.cutout)   // the ink lets the track through
                    .overlay { Circle().fill(look.ink) }
                    .frame(width: 14, height: 14)
                    .background { Circle().fill(look.ink.opacity(held ? 0.24 : isEnabled && (hovering || pose.hovered) ? 0.14 : 0)).frame(width: 26, height: 26) }
                    .offset(x: x - 7)
            }
            .frame(height: geo.size.height)
            .opacity(isEnabled ? 1 : 0.45)
            .overlay(alignment: .topLeading) {
                if held { bubble.offset(x: PlaybackScrub.bubbleOffset(fraction: fraction, width: geo.size.width, bubble: Self.bubble.width), y: -Self.bubble.height - 1) }
            }
        }
        .frame(height: Self.hitHeight)
        .contentShape(Rectangle())
        .contentShape(.focusEffect, FocusShape())
        .overlay { if pose.focused { FocusRing(shape: FocusShape()) } }
        .onHover { hovering = $0 }
        .focusable(isEnabled, interactions: .activate)
        .onKeyPress(.leftArrow) { key(-1) }
        .onKeyPress(.rightArrow) { key(1) }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(PlaybackScrub.value(time: clock.time, duration: clock.duration))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(1)
            case .decrement: move(-1)
            @unknown default: break
            }
        }
    }

    private func key(_ steps: Double) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        move(steps)
        return .handled
    }

    /// The time under the thumb, while it is held.
    private var bubble: some View {
        Text(Format.clock(clock.time))
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(look.cutout)
            .frame(width: Self.bubble.width, height: Self.bubble.height)
            .background(Capsule().fill(look.ink))
            .background(Capsule().fill(look.cutout))   // nor the buttons it covers
            .allowsHitTesting(false)
    }
}

/// Round the track and the thumb at either end.
private struct FocusShape: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path { Capsule().path(in: rect.insetBy(dx: inset - 6, dy: inset + 4)) }
    func inset(by amount: CGFloat) -> FocusShape { FocusShape(inset: inset + amount) }
}

/// The 6 pt line, played part in the accent.
private struct TrackLine: View {
    var fraction: Double
    var look: PlaybackLook

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(look.background)   // no waveform through it
                Capsule().fill(look.ink.opacity(0.17))
                Capsule().fill(look.accent).frame(width: fraction > 0 ? max(6, geo.size.width * fraction) : 0)
            }
        }
        .frame(height: 6)
    }
}

/// A take's loudness as bars, the part played in the accent. Quiet: the track in front of it is what one drags.
private struct WaveformBars: View {
    var peaks: [Float]
    var fraction: Double
    var look: PlaybackLook

    var body: some View {
        GeometryReader { geo in
            let bars = displayPeaks(count: max(24, Int(geo.size.width / 4)))
            let step = geo.size.width / CGFloat(bars.count)
            Canvas { ctx, size in
                for (i, peak) in bars.enumerated() {
                    let h = max(2, CGFloat(peak) * size.height)
                    let rect = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: max(1, step - 2), height: h)
                    let played = (Double(i) + 0.5) / Double(bars.count) <= fraction
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(played ? look.accent.opacity(0.5) : look.ink.opacity(0.22)))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func displayPeaks(count: Int) -> [Float] {
        (0..<count).map { i in
            let lo = i * peaks.count / count, hi = max(lo + 1, (i + 1) * peaks.count / count)
            return max(0.08, peaks[lo..<min(hi, peaks.count)].max() ?? 0)
        }
    }
}

// MARK: - Read live

/// What the voice is doing (loading, reading, why it stopped), and how far it is into the chapter.
struct LiveProgress: View {
    @Environment(AppState.self) private var state
    var look: PlaybackLook

    var body: some View {
        let session = state.pendingPlayback == nil ? state.live : nil
        let line = PlaybackBarModel.liveLine(session: session, isPlaying: state.player.isPlaying, isStarved: state.player.isStarved,
                                             isOffline: state.isOffline, voiceName: voiceName(session?.voice), status: state.status)
        HStack(spacing: 12) {
            PlaybackNote(line: line, look: look).layoutPriority(1)
            if let session, line.state != .failed {   // why it stopped gets the room
                TrackLine(fraction: session.fraction, look: look)
                    .frame(minWidth: 56, idealWidth: 120, maxWidth: 160)
                    .help("How far into the chapter the voice is. Click a sentence to read from there.")
                    .accessibilityElement()
                    .accessibilityLabel("Progress in the chapter")
                    .accessibilityValue(Format.percent(session.fraction))
            }
        }
    }

    private func voiceName(_ id: String?) -> String {
        guard let id else { return "Drama 3" }
        return state.voices.first { $0.id == id }?.name ?? id
    }
}

/// A line where the scrubber would be.
struct PlaybackNote: View {
    var line: PlaybackBarModel.LiveLine
    var look: PlaybackLook

    var body: some View {
        HStack(spacing: 7) {
            if line.state == .waiting { LoadingArc(color: look.secondary, size: 11) }
            if line.state == .failed {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.orange)
                ViewThatFits(in: .horizontal) {
                    Text(line.text).fixedSize()
                    Text(line.text).font(.system(size: 11)).lineLimit(2).offset(y: 2)   // clear of the play button
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(line.text).fixedSize()
                    Text(line.brief).truncationMode(.tail)
                }
                .lineLimit(1)
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(look.secondary)
        .help(line.text)
        .accessibilityElement()
        .accessibilityLabel(line.text)
    }
}
