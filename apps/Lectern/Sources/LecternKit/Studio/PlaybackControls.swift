import SwiftUI

/// The player's right side: speed, what goes with the audio (the live voice, or A/B), and, once something plays, ✕ apart
/// from them.
struct PlaybackControls: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying?
    /// The book whose chapter is read live, or would be.
    var liveBookID: String?
    var namesTakes: Bool

    var body: some View {
        HStack(spacing: 8) {
            SpeedMenu()
            if let liveBookID {
                VoiceMenu(bookID: liveBookID)
            } else if let now, case .take(let id) = now.kind, let pair = state.comparedPair(for: now) {
                ABControl(playing: id, pair: pair, showsNames: namesTakes)
            }
            if now != nil {
                Button("Stop and close the player", systemImage: "xmark") { state.stopPlayback() }
                    .buttonStyle(IconActionStyle(size: 32))
                    .help("Stop and close the player")
                    .padding(.leading, 14)   // apart, so it isn't hit by mistake
            }
        }
    }
}

struct SpeedMenu: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Menu {
            Picker("Playback speed", selection: Binding(get: { state.player.rate }, set: { state.player.rate = $0 })) {
                ForEach(AudioPlayer.rates, id: \.self) { Text(Format.speed($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(Format.speed(state.player.rate)).monospacedDigit().frame(minWidth: 28)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(SecondaryActionStyle(height: 32))
        .fixedSize()
        .help("Playback speed")
        .accessibilityLabel("Playback speed")
        .accessibilityValue(Format.speed(state.player.rate))
    }
}

/// Live: the voice a chapter that isn't rendered is read with (the book's own by default).
struct VoiceMenu: View {
    @Environment(AppState.self) private var state
    var bookID: String

    var body: some View {
        let chosen = state.liveVoice(bookID: bookID)
        let voices = state.voices.filter { $0.model.hasPrefix("drama3") }
        let items = StyleText.voiceItems(voices, library: state.voiceLibrary?.voices ?? [], first: state.textLanguage(bookID), current: "")
        Menu {
            Picker("Voice", selection: Binding(get: { chosen }, set: { voice in Task { await state.setLiveVoice(voice, bookID: bookID) } })) {
                Text("The Book's Voice").tag(String?.none)
                if !voices.isEmpty {
                    ForEach(MenuFieldModel.rows(items, query: "")) { section in
                        Section(section.title ?? "") { ForEach(section.items) { Text($0.title).tag(String?.some($0.value)) } }
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Voice", systemImage: "person.wave.2")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(IconActionStyle(size: 32))
        .fixedSize()
        .help("Voice for reading live: the book's (its last render or take), or another Drama 3 voice")
        .accessibilityValue(chosen.map(state.voiceName) ?? "The book's voice")
    }
}

/// The two takes compared: a click on the other one plays it at the same place in the text (⌘B, in the Playback menu).
private struct ABControl: View {
    @Environment(AppState.self) private var state
    /// The take that is playing.
    var playing: String
    var pair: (a: Take, b: Take)
    var showsNames: Bool

    var body: some View {
        HStack(spacing: 2) {
            side(.a, pair.a)
            side(.b, pair.b)
        }
        .padding(2)
        .background(Capsule(style: .circular).fill(.primary.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compare takes")
    }

    private func side(_ side: ABSide, _ take: Take) -> some View {
        let active = playing == take.id
        return Button { Task { await state.switchAB(to: side) } } label: {
            HStack(spacing: 6) {
                ABBadge(side: side, size: 18)
                if showsNames {
                    // As wide as the semibold name on both sides, so a switch moves nothing.
                    Text(take.displayName).font(.system(size: 12, weight: .semibold)).hidden()
                        .overlay(alignment: .leading) {
                            Text(take.displayName).font(.system(size: 12, weight: active ? .semibold : .regular))
                        }
                        .lineLimit(1)
                        .frame(maxWidth: 88, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .buttonStyle(SideStyle(active: active, namesTake: showsNames))
        .help(active ? "\(side.rawValue): \(take.displayName) is playing"
                     : "Switch to \(side.rawValue) (\(take.displayName)) at the same place in the text (⌘B)")
        .accessibilityLabel("\(side.rawValue): \(take.displayName)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// The take that plays is raised and semibold, as the choice bar's selected segment.
    private struct SideStyle: ButtonStyle {
        var active: Bool
        var namesTake: Bool

        func makeBody(configuration: Configuration) -> some View { SideBody(style: self, configuration: configuration) }
    }

    private struct SideBody: View {
        var style: SideStyle
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.controlPose) private var pose
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            configuration.label
                .padding(.leading, 7)
                .padding(.trailing, style.namesTake ? 11 : 7)
                .frame(height: 32)
                .background {
                    if style.active {
                        Capsule(style: .circular).fill(scheme == .dark ? Color.white.opacity(0.22) : Color.white)
                            .overlay(Capsule(style: .circular).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.18), radius: 1.5, y: 1)
                    } else {
                        Capsule(style: .circular).fill(.primary.opacity(configuration.isPressed || pose.pressed ? 0.15 : hovering || pose.hovered ? 0.08 : 0))
                    }
                }
                .contentShape([.interaction, .focusEffect], Capsule(style: .circular))
                .overlay { if pose.focused { FocusRing(shape: Capsule(style: .circular)) } }
                .onHover { hovering = $0 }
        }
    }
}
