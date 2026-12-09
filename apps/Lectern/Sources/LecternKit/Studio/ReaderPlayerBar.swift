import SwiftUI

/// The Read page's player: back 15 s, play / pause, ahead 15 s, the chapter and where the voice
/// is in it, speed. It shows the chapter the page played while that is loaded (playback goes on
/// from chapter to chapter), else the chapter on the page. A chapter read live (not rendered) has
/// sentence steps instead of 15 s ones, a line saying what the voice is doing, and a voice menu.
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
        let live = loaded ? (playing ?? document?.item)?.isLive == true : document?.isLive == true
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                if live {
                    step("backward.end.alt.fill", by: -1, enabled: loaded)
                } else {
                    skip("gobackward.15", by: -15, enabled: loaded)
                }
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
                .help(canPlay ? (loaded && player.isPlaying ? "Pause" : (live ? "Read aloud from the paragraph you are reading" : "Play from the paragraph you are reading"))
                              : "Nothing to read in this section")
                .accessibilityLabel(loaded && player.isPlaying ? "Pause" : "Play")
                if live {
                    step("forward.end.alt.fill", by: 1, enabled: loaded)
                } else {
                    skip("goforward.15", by: 15, enabled: loaded)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title(playing: playing))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(canPlay ? look.ink : look.secondaryInk)
                        .lineLimit(1)
                    if let next = upNext(playing: playing) {
                        Text("Next: \(next.shortTitle)")
                            .font(.system(size: 11))
                            .foregroundStyle(look.secondaryInk)
                            .lineLimit(1)
                            .help("At the end of this chapter the voice goes on into \(next.displayTitle) (⋯ › Continue to Next Chapter)")
                    }
                }
                if live {
                    liveLine(loaded: loaded)
                } else if canPlay {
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
            if live { voiceMenu }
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
        switch playing {
        case .chapter(let bookID, let sectionID)?, .live(let bookID, let sectionID)?:
            if bookID == book.id, let section = book.sections.first(where: { $0.id == sectionID }) { return section.shortTitle }
        default:
            break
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

    /// The chapter the voice goes on into, shown near the end of the one playing (its last 20 s;
    /// read live, its last piece) while going on is turned on.
    private func upNext(playing: AudioPlayer.Item?) -> BookSection? {
        guard state.readerContinues, let (bookID, sectionID) = playing?.chapter, bookID == book.id else { return nil }
        let nearEnd: Bool
        if playing?.isLive == true {
            nearEnd = state.live.map { $0.sectionID == sectionID && $0.isLast($0.current) } ?? false
        } else {
            nearEnd = player.duration > 0 && player.duration - player.currentTime < 20
        }
        return nearEnd ? ReaderNavigation.nextToContinue(after: sectionID, in: book) : nil
    }

    /// Live: what the voice is doing (loading, reading, why it stopped) over a bar of how far it is
    /// into the chapter.
    private func liveLine(loaded: Bool) -> some View {
        let session = loaded ? state.live : nil
        let failure = loaded ? session?.failure : nil
        let waiting = loaded && failure == nil && (player.isStarved || session?.isWaiting == true) && player.isPlaying
        let renderNote = LiveStatus.renderActive(state.status) ? " · " + LiveStatus.renderPauses : ""
        let text: String
        if let failure {
            text = state.isOffline ? failure : "\(failure) Press ▶ to try again."   // offline a retry can't help
        } else if waiting {
            text = LiveStatus.waiting(drama3Loaded: LiveStatus.drama3Loaded(state.status), llmLoaded: state.status?.llm.loaded ?? false) + renderNote
        } else {
            text = "Read live" + (loaded ? " · \(voiceName(session?.voice))" : " by Drama 3: not rendered yet") + renderNote
        }
        return HStack(spacing: 8) {
            if waiting { ProgressView().controlSize(.mini) }
            if failure != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            Text(text)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(text)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if loaded, let session {
                ReaderScrubber(fraction: session.fraction, look: look) { _ in }
                    .disabled(true)
                    .frame(minWidth: 48, maxWidth: 160)
                    .help("How far into the chapter the voice is. Click a sentence to read from there.")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(look.secondaryInk)
    }

    private func voiceName(_ id: String?) -> String {
        guard let id else { return "Drama 3" }
        return state.voices.first { $0.id == id }?.name ?? id
    }

    /// Live: the voice a chapter that isn't rendered is read with (the book's own by default).
    private var voiceMenu: some View {
        let chosen = state.liveVoice(bookID: book.id)
        let voices = state.voices.filter { $0.model.hasPrefix("drama3") }
        return Menu {
            Button { Task { await state.setLiveVoice(nil, bookID: book.id) } } label: {
                if chosen == nil { Label("The Book's Voice", systemImage: "checkmark") } else { Text("The Book's Voice") }
            }
            if !voices.isEmpty { Divider() }
            ForEach(voices) { voice in
                Button { Task { await state.setLiveVoice(voice.id, bookID: book.id) } } label: {
                    if chosen == voice.id { Label(voice.name, systemImage: "checkmark") } else { Text(voice.name) }
                }
            }
        } label: {
            Image(systemName: "person.wave.2")
                .font(.system(size: 13))
                .foregroundStyle(look.ink.opacity(0.8))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Voice for reading live: the book's (its last render or take), or another Drama 3 voice")
    }

    /// Live: the sentence before or after the one being read.
    private func step(_ symbol: String, by offset: Int, enabled: Bool) -> some View {
        Button {
            Task { await state.skipLiveSentence(offset) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(look.ink.opacity(enabled ? 0.8 : 0.25))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(offset < 0 ? "Previous sentence" : "Next sentence")
        .accessibilityLabel(offset < 0 ? "Previous sentence" : "Next sentence")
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
