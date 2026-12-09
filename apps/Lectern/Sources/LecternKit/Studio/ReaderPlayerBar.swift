import SwiftUI

/// The Read page's player: back 15 s, play / pause, ahead 15 s, the chapter and where the voice
/// is in it, speed. It shows the chapter the page played while that is loaded (playback goes on
/// from chapter to chapter), else the chapter on the page.
struct ReaderPlayerBar: View {
    @Environment(AppState.self) private var state
    var book: Book
    var document: ReaderDocument?
    var look: ReaderLook

    static let rates: [Float] = [0.8, 1, 1.15, 1.25, 1.5, 1.75, 2]

    private var player: AudioPlayer { state.player }

    var body: some View {
        let playing = state.readerPlayingItem()
        let loaded = playing != nil || (document?.item != nil && player.item == document?.item)
        let canPlay = loaded || document?.isPlayable == true
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                skip("gobackward.15", by: -15, enabled: loaded)
                Button {
                    if let document { Task { await state.toggleReader(document) } }
                } label: {
                    Image(systemName: loaded && player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(look.background)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(look.ink.opacity(canPlay ? 0.88 : 0.25)))
                }
                .buttonStyle(.plain)
                .disabled(!canPlay)
                .help(canPlay ? (loaded && player.isPlaying ? "Pause" : "Play from the paragraph you are reading") : "This chapter isn't rendered yet")
                .accessibilityLabel(loaded && player.isPlaying ? "Pause" : "Play")
                skip("goforward.15", by: 15, enabled: loaded)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title(playing: playing))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(canPlay ? look.ink : look.secondaryInk)
                    .lineLimit(1)
                if canPlay {
                    position(loaded: loaded)
                } else if let document, let problem = state.readingProblems[AppState.readingKey(book.id, document.sectionID)] {
                    Text(problem)
                        .font(.system(size: 11))
                        .foregroundStyle(look.secondaryInk)
                        .lineLimit(1)
                        .help(problem)
                } else {
                    Text("Not rendered yet: render it on the Render tab to listen here")
                        .font(.system(size: 11))
                        .foregroundStyle(look.secondaryInk)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(Self.rates, id: \.self) { r in
                    Button { player.rate = r } label: {
                        if r == player.rate { Label(Self.rateText(r), systemImage: "checkmark") } else { Text(Self.rateText(r)) }
                    }
                }
            } label: {
                Text(Self.rateText(player.rate))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(look.ink.opacity(0.8))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Playback speed")
        }
        .padding(.horizontal, 20)
        .frame(height: 62)
        .background(look.chrome)
        .overlay(alignment: .top) { Rectangle().fill(look.hairline).frame(height: 1) }
    }

    private func title(playing: AudioPlayer.Item?) -> String {
        if case .chapter(let bookID, let sectionID)? = playing, bookID == book.id,
           let section = book.sections.first(where: { $0.id == sectionID }) {
            return section.shortTitle
        }
        if let document, let section = book.sections.first(where: { $0.id == document.sectionID }) { return section.shortTitle }
        return book.title
    }

    /// Elapsed · a thin scrubber · time left.
    private func position(loaded: Bool) -> some View {
        let duration = loaded && player.duration > 0 ? player.duration : (document?.audio?.durationS ?? 0)
        let time = loaded ? player.currentTime : 0
        let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
        return HStack(spacing: 10) {
            Text(Format.clock(time)).frame(minWidth: 38, alignment: .leading)
            ReaderScrubber(fraction: fraction, look: look) { f in
                if loaded, duration > 0 { player.seek(to: f * duration) }
            }
            .disabled(!loaded)
            Text("−" + Format.clock(max(0, duration - time))).frame(minWidth: 44, alignment: .trailing)
        }
        .font(.system(size: 10.5).monospacedDigit())
        .foregroundStyle(look.secondaryInk)
    }

    private func skip(_ symbol: String, by seconds: Double, enabled: Bool) -> some View {
        Button {
            player.seek(to: max(0, player.currentTime + seconds))
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(look.ink.opacity(enabled ? 0.8 : 0.25))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(seconds < 0 ? "Back 15 seconds" : "Ahead 15 seconds")
        .accessibilityLabel(seconds < 0 ? "Back 15 seconds" : "Ahead 15 seconds")
    }

    static func rateText(_ r: Float) -> String {
        let s = String(format: "%.2f", r).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        return s + "×"
    }
}

/// A thin track with the played part; click or drag to seek.
private struct ReaderScrubber: View {
    var fraction: Double
    var look: ReaderLook
    var seek: (Double) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(look.ink.opacity(0.13)).frame(height: hovered ? 5 : 3)
                Capsule().fill(isEnabled ? look.accent : look.ink.opacity(0.25)).frame(width: max(0, w * fraction), height: hovered ? 5 : 3)
                if isEnabled && hovered {
                    Circle().fill(look.ink).frame(width: 9, height: 9).offset(x: max(0, w * fraction - 4.5))
                }
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                seek(min(1, max(0, value.location.x / max(1, w))))
            })
            .onHover { hovered = $0 }
        }
        .frame(height: 12)
        .accessibilityElement()
        .accessibilityLabel("Position in the chapter")
        .accessibilityValue(Format.percent(fraction))
        .accessibilityAdjustableAction { direction in
            seek(min(1, max(0, fraction + (direction == .increment ? 0.02 : -0.02))))
        }
    }
}
