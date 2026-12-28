import SwiftUI

// How a style will sound: its words, and the card that shows them on Render.

/// A style in words: the same ones on Render, in Add to Queue, in the editor and in Tune.
public enum StyleText {
    /// "Natural, 35"
    public static func level(_ settings: StyleSettings) -> String {
        settings.expressiveness > 0 ? "\(settings.level.title), \(settings.expressiveness)" : "Plain read"
    }

    /// "“Calm and unhurried.”"
    public static func direction(_ settings: StyleSettings) -> String {
        let text = settings.direction.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "No direction" : "“\(text)”"
    }

    /// "“Calm and unhurried, like a ranger…”", on one line: cut after `limit` characters, between words where it has any
    /// near there. nil when there is no direction.
    static func direction(_ settings: StyleSettings, cutAt limit: Int) -> String? {
        let text = settings.direction.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        guard text.count > limit else { return "“\(text)”" }
        let start = text.prefix(limit)
        let next = text[start.endIndex]
        // A space far from the end (one early in a Chinese text) would leave too little.
        let words = next == " " ? start : start.lastIndex(of: " ").map { start[..<$0] }.flatMap { $0.count >= limit * 2 / 3 ? $0 : nil }
        return "“\(words ?? start)…”"
    }

    /// "From take 4, Warm, slower"
    public static func source(_ style: BookStyle, takes: [Take]) -> String {
        switch style.source {
        case .lastRender: return "From your last render"
        case .take(let id):
            guard let take = takes.first(where: { $0.id == id }) else { return "From a take" }
            return "From take \(take.number)" + (take.hasCustomName ? ", \(take.displayName)" : "")
        case .custom: return "Custom"
        case .standard: return "The default style"
        }
    }

    /// "Narrator · Natural, 35 · From your last render"
    public static func line(_ style: BookStyle, takes: [Take], voices: [Voice]) -> String {
        [voice(style.settings.voice, in: voices), level(style.settings), source(style, takes: takes)].joined(separator: " · ")
    }

    /// "Scott" for "my-voice"; two of one name need the rest of it to be told apart: "Narrator (BF16)". "Narrator" for
    /// "drama3-narrator" when it isn't in the list.
    public static func voice(_ id: String, in voices: [Voice]) -> String {
        guard let voice = voices.first(where: { $0.id == id }) else {
            return id.replacingOccurrences(of: "drama3-", with: "").capitalizedFirst
        }
        return voices.count { $0.shortName == voice.shortName } > 1 ? voice.wholeName : voice.shortName
    }

    /// Said of a voice that isn't in the list, once there is a list.
    public static func missingVoice(_ id: String, in voices: [Voice]) -> String? {
        guard !voices.isEmpty, !voices.contains(where: { $0.id == id }) else { return nil }
        return "The voice “\(voice(id, in: voices))” is no longer there."
    }

    /// The voices to choose from: by language, `first` before the others, then from lower to higher, with that beside the
    /// name. `library` knows it; without it (an older service) they are listed as they come. Until the voices are loaded only
    /// the one in use, which a list without it doesn't offer.
    static func voiceItems(_ voices: [Voice], library: [StudioVoice], first: VoiceLanguage, current: String) -> [MenuFieldItem<String>] {
        guard !voices.isEmpty else { return [MenuFieldItem(value: current, title: voice(current, in: []))] }
        let known = VoiceGroups.make(library, first: first).flatMap(\.voices).filter { voice in voices.contains { $0.id == voice.id } }
        let others = voices.filter { voice in !known.contains { $0.id == voice.id } }
        return known.map {
            MenuFieldItem(value: $0.id, title: voice($0.id, in: voices), detail: VoiceText.sound($0.language, $0.band), section: $0.language.title)
        } + others.map {
            MenuFieldItem(value: $0.id, title: voice($0.id, in: voices), section: known.isEmpty ? nil : "Other voices")
        }
    }

    /// "Paragraphs 0.75 s, sentences 0.6 s", or one of the two
    public static func pauses(_ advanced: AdvancedSettings, paragraphs: Bool = true, sentences: Bool = true) -> String {
        [paragraphs ? "paragraphs \(StepFormat.seconds.text(advanced.paragraphPauseS))" : nil,
         sentences ? "sentences \(StepFormat.seconds.text(advanced.sentencePauseS))" : nil]
            .compactMap { $0 }.joined(separator: ", ").capitalizedFirst
    }

    /// Of the chapters' titles: "Read aloud"
    public static func titles(_ advanced: AdvancedSettings) -> String { advanced.readTitles ? "Read aloud" : "Not read" }

    /// Of the types of cue to choose from, the ones that are used: "Pauses, pace", "All" or "None". A plain read has none.
    public static func cueTypes(_ advanced: AdvancedSettings, isPlain: Bool, choices: [CueTypeChoice]) -> String {
        let on = isPlain ? [] : choices.filter { advanced.allows($0.kind) }
        if on.isEmpty { return "None" }
        return on.count == choices.count ? "All" : on.map { $0.title.lowercased() }.joined(separator: ", ").capitalizedFirst
    }
}

/// How the book will sound: the voice, the level, the direction, and where they come from. ▶ plays the take they are from.
struct StyleCard: View {
    @Environment(AppState.self) private var state
    var style: BookStyleState
    var change: () -> Void

    var body: some View {
        let settings = style.style.settings
        let isPlain = settings.expressiveness <= 0
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                if let take { PlayTakeButton(take: take) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.voiceName(settings.voice)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 7) {
                        Text(StyleText.level(settings))
                        SpeechGlyph(level: settings.level, height: 11)
                    }
                    .font(.system(size: 13))
                }
            }
            if let missing = StyleText.missingVoice(settings.voice, in: state.voices) { WarningLine(missing) }
            VStack(alignment: .leading, spacing: 2) {
                Text(StyleText.direction(settings))
                    .font(.system(size: 12.5))
                    .foregroundStyle(settings.direction.isEmpty || isPlain ? .secondary : .primary)
                    .lineLimit(2)
                    .help(settings.direction)
                if isPlain, !settings.direction.isEmpty {
                    Text("Not used in a plain read").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Text(StyleText.source(style.style, takes: style.takes))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("Change…", action: change)
                    .buttonStyle(SecondaryActionStyle())
                    .fixedSize()
                    .accessibilityLabel("Change how it will sound")
            }
        }
        .styleCardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("How it will sound")
    }

    private var take: Take? {
        guard case .take(let id) = style.style.source else { return nil }
        return style.takes.first { $0.id == id && $0.isPlayable }
    }
}

extension View {
    /// The quiet box a style stands in.
    func styleCardSurface() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))
    }
}

/// ▶ for a take, in the Studio's player: pause while it plays. Listening leaves what Tune shows as it is.
struct PlayTakeButton: View {
    @Environment(AppState.self) private var state
    var take: Take
    /// One of many: not the first thing one should see.
    var isQuiet = false

    var body: some View {
        let playing = state.player.takeID == take.id && state.player.isPlaying
        let button = Button { Task { await state.toggleTake(take, selects: false) } } label: {
            Label(playing ? "Pause \(take.displayName)" : "Play \(take.displayName)", systemImage: playing ? "pause.fill" : "play.fill")
        }
        .help(playing ? "Pause" : "Play \(take.displayName)")
        if isQuiet {
            button.buttonStyle(IconActionStyle(size: 30)).background(Circle().fill(.primary.opacity(0.08)))
        } else {
            button.buttonStyle(PlayActionStyle(size: 36))
        }
    }
}

/// What stands where a style isn't known yet: that it is being read, or that it couldn't be and the way past it.
struct UnknownStyleLine: View {
    @Environment(AppState.self) private var state
    var failure: StyleFailure?
    var useDefault: () -> Void

    var body: some View {
        if let failure {
            VStack(alignment: .leading, spacing: 8) {
                WarningLine(failure.text)
                if failure == .style {
                    Button("Use the default style", action: useDefault)
                        .buttonStyle(SecondaryActionStyle())
                        .disabled(state.prefs == nil)
                }
            }
        } else {
            Text("Reading this book's style…").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
    }
}
