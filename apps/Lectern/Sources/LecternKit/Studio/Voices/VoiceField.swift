import SwiftUI

/// The voice a book is read with: the voices of its language first, each with a ▶ that plays it in that language, and a
/// word when the chosen one was made from speech in another.
package struct VoiceField: View {
    @Environment(AppState.self) private var state
    @Binding var voice: String
    /// Of the book's text.
    var language: VoiceLanguage
    /// Goes to where voices of this language are made; nil in a sheet, which what was set there would be lost with.
    var makeVoices: (() -> Void)?

    /// See … voices: the row the list opens at.
    @State private var opensAt: String?

    package init(voice: Binding<String>, language: VoiceLanguage, makeVoices: (() -> Void)? = nil) {
        _voice = voice
        self.language = language
        self.makeVoices = makeVoices
    }

    package var body: some View {
        let items = Self.items(state, language: language, current: voice)
        VStack(alignment: .leading, spacing: 6) {
            InspectorLabel("Voice")
            MenuField("Voice", selection: $voice, items: items, placeholder: "Choose a voice",
                      opensAt: $opensAt) { Self.play($0, state: state, language: language) }
            if let missing = StyleText.missingVoice(voice, in: state.voices) { WarningLine(missing) }
            VoiceLanguageNote(voice: voice, language: language, items: items, see: { opensAt = $0 }, makeVoices: makeVoices)
                .padding(.top, 2)
        }
    }

    /// What to know of this voice reading text in this language; nil when there is nothing.
    static func note(_ id: String, state: AppState, language: VoiceLanguage) -> String? {
        voice(id, state).flatMap { VoiceText.languageNote(voice: $0.language, book: language) }
    }

    fileprivate static func voice(_ id: String, _ state: AppState) -> StudioVoice? { state.voiceLibrary?.voices.first { $0.id == id } }

    /// The list's rows, and what stands at the end of each (the gallery draws the open list with them).
    package static func items(_ state: AppState, language: VoiceLanguage, current: String) -> [MenuFieldItem<String>] {
        StyleText.voiceItems(state.voices, library: state.voiceLibrary?.voices ?? [], first: language, current: current)
    }

    /// `before`: comes before anything is played.
    @ViewBuilder
    package static func play(_ item: MenuFieldItem<String>, state: AppState, language: VoiceLanguage, before: @escaping () -> Void = {}) -> some View {
        if let voice = voice(item.value, state) { SampleButton(.voice(voice, language), size: 28, before: before) }
    }
}

/// Under a voice menu, when the chosen voice was made from speech in another language than the text's: that, and the way to
/// the voices of its language (those there are, else making some). Otherwise nothing.
struct VoiceLanguageNote: View {
    @Environment(AppState.self) private var state
    var voice: String
    /// Of the text.
    var language: VoiceLanguage
    /// The menu's.
    var items: [MenuFieldItem<String>]
    /// Shows this one, the first of its language, in the menu.
    var see: (String) -> Void
    var makeVoices: (() -> Void)?

    var body: some View {
        if let note = VoiceField.note(voice, state: state, language: language) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                if let first = items.first(where: { VoiceField.voice($0.value, state)?.language == language }) {
                    Button("See \(language.title) voices") { see(first.value) }.buttonStyle(SecondaryActionStyle())
                } else if let makeVoices, state.controls.voiceChanges {
                    Button("Make \(language.title) voices…", action: makeVoices).buttonStyle(SecondaryActionStyle())
                }
            }
        }
    }
}

/// ▶ for a voice's sample, in the Studio's player: pause while it plays; while it loads a click drops it.
struct SampleButton: View {
    enum Sample {
        case voice(StudioVoice, VoiceLanguage)
        case new(VoiceCandidate)
    }

    @Environment(AppState.self) private var state
    var sample: Sample
    var size: CGFloat
    var before: () -> Void

    init(_ sample: Sample, size: CGFloat = 32, before: @escaping () -> Void = {}) {
        self.sample = sample
        self.size = size
        self.before = before
    }

    var body: some View {
        let shown = state.sampleState(item)
        let title = switch shown {
        case .paused: "Play \(name)"
        case .playing: "Pause \(name)"
        case .loading: "Cancel loading \(name)"
        }
        Button {
            before()
            Task { await state.toggle(sample) }
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: shown == .paused ? "play.fill" : "pause.fill")   // one image whatever it shows, as `PlayButton`'s
                    .opacity(shown == .loading ? 0 : 1)
            }
        }
        .buttonStyle(IconActionStyle(size: size))
        .background(Circle().fill(.primary.opacity(0.08)))
        .overlay { if shown == .loading { LoadingArc(color: .primary, size: size * 0.44).allowsHitTesting(false).accessibilityHidden(true) } }
        .help(shown == .paused && !isReady ? "\(title). The Studio makes this sample first, which takes a moment." : title)
    }

    private var item: AudioPlayer.Item {
        switch sample {
        case .voice(let voice, let language): .sample(id: voice.id, language: language)
        case .new(let candidate): AppState.item(candidate)
        }
    }

    private var name: String {
        switch sample {
        case .voice(let voice, _): state.voiceLibrary?.name(of: voice.id) ?? voice.name
        case .new(let candidate): candidate.title
        }
    }

    private var isReady: Bool {
        if case .voice(let voice, let language) = sample { return voice.hasSample(in: language) }
        return true
    }
}

extension AppState {
    /// Plays the sample, or pauses it.
    func toggle(_ sample: SampleButton.Sample) async {
        switch sample {
        case .voice(let voice, let language): await toggleSample(voice: voice, language: language)
        case .new(let candidate): await toggleCandidate(candidate)
        }
    }
}

/// A voice's name and what it is: a click there does what its ▶ does.
struct SampleName<Name: View>: View {
    @Environment(AppState.self) private var state
    var sample: SampleButton.Sample
    @ViewBuilder var name: Name

    init(_ sample: SampleButton.Sample, @ViewBuilder name: () -> Name) {
        self.sample = sample
        self.name = name()
    }

    var body: some View {
        Button { Task { await state.toggle(sample) } } label: {
            VStack(alignment: .leading, spacing: 2) { name }
                .lineLimit(1)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)   // ▶ beside it is the keyboard's stop
    }
}
