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

    /// "Narrator" for "drama3-narrator", also when it isn't in the list.
    public static func voice(_ id: String, in voices: [Voice]) -> String {
        voices.first { $0.id == id }?.shortName ?? id.replacingOccurrences(of: "drama3-", with: "").capitalizedFirst
    }

    /// Said of a voice that isn't in the list, once there is a list.
    public static func missingVoice(_ id: String, in voices: [Voice]) -> String? {
        guard !voices.isEmpty, !voices.contains(where: { $0.id == id }) else { return nil }
        return "The voice “\(voice(id, in: voices))” is no longer there."
    }

    /// The voices to choose from: "Voice 2008", with "female" beside it. Until the list is loaded only the one in use, which
    /// a list without it doesn't offer.
    static func voiceItems(_ voices: [Voice], current: String) -> [MenuFieldItem<String>] {
        guard !voices.isEmpty else { return [MenuFieldItem(value: current, title: voice(current, in: []))] }
        let names = Dictionary(grouping: voices, by: \.shortName)
        return voices.map { voice in
            let whole = voice.name.range(of: " · ").map { String(voice.name[$0.upperBound...]) } ?? voice.name
            // Two of one name need the rest of it to be told apart in the field, too.
            if names[voice.shortName, default: []].count > 1 { return MenuFieldItem(value: voice.id, title: whole) }
            let rest = whole.dropFirst(voice.shortName.count).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
            return MenuFieldItem(value: voice.id, title: voice.shortName, detail: rest.nilIfEmpty)
        }
    }

    /// "Paragraphs 0.75 s, sentences 0.6 s"
    public static func pauses(_ advanced: AdvancedSettings) -> String {
        "Paragraphs \(StepFormat.seconds.text(advanced.paragraphPauseS)), sentences \(StepFormat.seconds.text(advanced.sentencePauseS))"
    }

    /// "Pauses, pace"
    public static func cueTypes(_ advanced: AdvancedSettings, choices: [CueTypeChoice]) -> String {
        let on = choices.filter { advanced.allows($0.kind) }.map { $0.title.lowercased() }
        return on.isEmpty ? "None" : on.joined(separator: ", ").capitalizedFirst
    }
}

/// How the book will sound: the voice, the level, the direction, and where they come from. ▶ plays the take they are from.
struct StyleCard: View {
    @Environment(AppState.self) private var state
    var style: BookStyleState
    var change: () -> Void

    var body: some View {
        let settings = style.style.settings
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
            Text(StyleText.direction(settings))
                .font(.system(size: 12.5))
                .foregroundStyle(settings.direction.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .help(settings.direction)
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

/// ▶ for a take, in the Studio's player: pause while it plays.
struct PlayTakeButton: View {
    @Environment(AppState.self) private var state
    var take: Take
    /// One of many: not the first thing one should see.
    var isQuiet = false

    var body: some View {
        let playing = state.player.takeID == take.id && state.player.isPlaying
        let button = Button { Task { await state.toggleTake(take) } } label: {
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
                        .disabled(state.defaultStyle == nil)
                }
            }
        } else {
            Text("Reading this book's style…").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
    }
}
