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
        VStack(alignment: .leading, spacing: 6) {
            InspectorLabel("Voice")
            MenuField("Voice", selection: $voice, items: Self.items(state, language: language, current: voice), placeholder: "Choose a voice",
                      opensAt: $opensAt) { Self.play($0, state: state, language: language) }
            if let missing = StyleText.missingVoice(voice, in: state.voices) { WarningLine(missing) }
            if let note = Self.voice(voice, state).flatMap({ VoiceText.languageNote(voice: $0.language, book: language) }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 12))
                    see
                }
                .padding(.top, 2)
            }
        }
    }

    /// The way to a voice of the book's language: those there are, else making some.
    @ViewBuilder private var see: some View {
        let first = Self.items(state, language: language, current: voice).first { Self.voice($0.value, state)?.language == language }
        if let first {
            Button("See \(language.title) voices") { opensAt = first.value }.buttonStyle(SecondaryActionStyle())
        } else if let makeVoices, state.controls.voiceChanges {
            Button("Make \(language.title) voices…", action: makeVoices).buttonStyle(SecondaryActionStyle())
        }
    }

    private static func voice(_ id: String, _ state: AppState) -> StudioVoice? { state.voiceLibrary?.voices.first { $0.id == id } }

    /// The list's rows, and what stands at the end of each (the gallery draws the open list with them).
    package static func items(_ state: AppState, language: VoiceLanguage, current: String) -> [MenuFieldItem<String>] {
        StyleText.voiceItems(state.voices, library: state.voiceLibrary?.voices ?? [], first: language, current: current)
    }

    @ViewBuilder
    package static func play(_ item: MenuFieldItem<String>, state: AppState, language: VoiceLanguage) -> some View {
        if let voice = voice(item.value, state) { SampleButton(.voice(voice, language), size: 28) }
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

    init(_ sample: Sample, size: CGFloat = 32) {
        self.sample = sample
        self.size = size
    }

    var body: some View {
        let shown = state.sampleState(item)
        let title = switch shown {
        case .paused: "Play \(name)"
        case .playing: "Pause \(name)"
        case .loading: "Cancel loading \(name)"
        }
        Button { Task { await toggle() } } label: {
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

    private func toggle() async {
        switch sample {
        case .voice(let voice, let language): await state.toggleSample(voice: voice, language: language)
        case .new(let candidate): await state.toggleCandidate(candidate)
        }
    }
}
