import SwiftUI

/// One voice: a tick to compare it, ▶, its name and what it is, and ⋯.
struct VoiceRow: View {
    static let height: CGFloat = 52

    @Environment(AppState.self) private var state
    var voice: StudioVoice
    var name: String
    /// Its sample's.
    var language: VoiceLanguage
    /// The open book, when it is read with this voice.
    var book: Book?
    /// Just kept: marked, so that you see where it went.
    var isNew = false
    var remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            tick
            SampleButton(.voice(voice, language))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 13, weight: .semibold)).layoutPriority(1).help(name)
                    if isNew { VoiceBadge("Just kept", symbol: "checkmark") }
                    if let defaults { VoiceBadge(defaults) }
                    if let book {
                        VoiceBadge(book.title, symbol: "book").frame(maxWidth: 200, alignment: .leading)
                            .help("“\(book.title)” is read with this voice")
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("“\(book.title)” is read with this voice")
                    }
                }
                Text(VoiceText.line(voice)).font(.system(size: 12)).foregroundStyle(.secondary).help(VoiceText.line(voice))
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            if state.sampleLoadsAnotherModel(voice, in: language) { InfoButton(text: VoiceText.anotherModel, about: "\(name)'s sample") }
            Spacer(minLength: 8)
            if isPlaying { VoiceLevel() }
            Menu { VoiceActions(voice: voice, remove: remove) } label: { Label("More for \(name)", systemImage: "ellipsis") }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(IconActionStyle(size: 32))
                .fixedSize()
                .help(state.controls.voiceChanges ? "Use it, rename it or remove it" : "Use it for a book or as a default")
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background { if isNew { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tint.blue.opacity(0.14)).padding(3) } }
        .contentShape(Rectangle())
        .contextMenu { VoiceActions(voice: voice, remove: remove) }
    }

    private var tick: some View {
        let isTicked = state.voicesPage.ticks.contains(voice.id)
        return Button { state.voicesPage.ticks.toggle(voice.id, among: state.voiceLibrary?.voices) } label: {
            Label {
                Text("Compare \(name)")
            } icon: {
                Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(isTicked ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.secondary))
            }
        }
        .buttonStyle(IconActionStyle(size: 28))
        .help("Tick two voices to compare them")
        .accessibilityValue(isTicked ? "Ticked" : "Not ticked")
        .accessibilityAddTraits(.isToggle)
    }

    private var defaults: String? {
        voice.defaultFor.isEmpty ? nil : "Default for " + voice.defaultFor.map(\.title).joined(separator: " and ")
    }

    private var isPlaying: Bool { state.sampleState(.sample(id: voice.id, language: language)) == .playing }
}

/// A word or two about a voice, beside its name.
private struct VoiceBadge: View {
    var text: String
    var symbol: String?

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9.5)).accessibilityHidden(true) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.primary.opacity(0.07)))
    }
}

/// How loud the sample is at this moment, as a few bars; still under Reduce Motion. It alone follows the player's clock.
struct VoiceLevel: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlPose) private var pose

    static let still: [Double] = [0.45, 0.8, 1, 0.65, 0.4]

    /// The bars' heights, 0.2 to 1: the envelope around where the player is. Until there is one, the still ones.
    static func bars(_ envelope: [Float], at fraction: Double) -> [Double] {
        guard !envelope.isEmpty, fraction.isFinite else { return still }
        let here = Int(fraction * Double(envelope.count))
        return (-2...2).map { envelope.indices.contains(here + $0) ? max(0.2, Double(envelope[here + $0])) : 0.2 }
    }

    var body: some View {
        let player = state.player
        let isStill = reduceMotion || pose.still
        let bars = isStill ? Self.still : Self.bars(player.waveform, at: player.duration > 0 ? player.currentTime / player.duration : 0)
        HStack(spacing: 3) {
            ForEach(bars.indices, id: \.self) { Capsule().frame(width: 3, height: 20 * bars[$0]) }
        }
        .frame(height: 20)
        .foregroundStyle(Tint.blue)
        .animation(isStill ? nil : .linear(duration: 0.1), value: bars)
        .accessibilityHidden(true)
    }
}

/// What ⋯ and a right-click offer. Another Mac can choose voices, not change them.
private struct VoiceActions: View {
    @Environment(AppState.self) private var state
    var voice: StudioVoice
    var remove: () -> Void

    var body: some View {
        if let book = state.selectedBook {
            choice("Use for “\(book.title)”", isOn: state.voice(ofBook: book.id) == voice.id) {
                Task { await state.useVoice(voice, forBook: book.id) }
            }
            .disabled(!state.styleIsKnown(book.id))
            if let note = VoiceText.languageNote(voice: voice.language, book: state.textLanguage(book.id)) { Text(note) }
            Divider()
        }
        ForEach([VoiceLanguage.english, .chinese], id: \.self) { language in
            choice("Use as the default for \(language.title)", isOn: voice.defaultFor.contains(language)) {
                Task { await state.setDefaultVoice(voice, language: language) }
            }
        }
        if state.controls.voiceChanges {
            Divider()
            Button("Rename…") { state.voicesPage.sheet = .rename(voice) }
            let reasons = VoiceText.reasonsToStay(voice)
            Button("Remove…", role: .destructive, action: remove).disabled(!reasons.isEmpty)
            ForEach(reasons, id: \.self) { Text($0) }
        }
    }

    /// Ticked when it is so already; choosing it again changes nothing.
    private func choice(_ title: String, isOn: Bool, _ choose: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { _ in if !isOn { choose() } }))
    }
}
