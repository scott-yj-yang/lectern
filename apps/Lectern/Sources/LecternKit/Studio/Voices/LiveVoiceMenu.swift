import SwiftUI

/// In the player: the voice a chapter that isn't rendered is read with live (the book's own by default).
struct LiveVoiceMenu: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var scheme
    var bookID: String

    @State private var press = PopoverPress()

    var body: some View {
        let isOpen = state.choosingLiveVoice?.bookID == bookID
        Button { state.choosingLiveVoice = press.opens() ? LiveVoiceChoice(bookID: bookID) : nil } label: {
            Label("Voice", systemImage: "person.wave.2")
        }
        .buttonStyle(MenuStyle { press.begin(isOpen: isOpen, at: ProcessInfo.processInfo.systemUptime) })
        .popover(isPresented: Binding(get: { isOpen }, set: { if !$0 { close() } }), arrowEdge: .top) {
            LiveVoiceList(bookID: bookID, close: close)
                .environment(state)
                .foregroundStyle(Color.primary)   // not the page's ink, which the bar is in
                .preferredColorScheme(scheme)
        }
        .onChange(of: isOpen) { if !isOpen { press.closed(at: ProcessInfo.processInfo.systemUptime) } }
        .onDisappear(perform: close)
        .help("Voice for reading live: the book's (its last render or take), or another Drama 3 voice")
        .accessibilityValue(state.liveVoice(bookID: bookID).map(state.voiceName) ?? "The book's voice")
    }

    private func close() { if state.choosingLiveVoice != nil { state.choosingLiveVoice = nil } }

    private struct MenuStyle: ButtonStyle {
        var pressed: () -> Void

        func makeBody(configuration: Configuration) -> some View {
            IconActionStyle(size: 32).makeBody(configuration: configuration)
                .onChange(of: configuration.isPressed) { if configuration.isPressed { pressed() } }
        }
    }
}

/// The open list: the voices as in the other voice menus, each with a ▶. One of another language than the book's leaves it
/// open, with what to know of it and the way to the others.
package struct LiveVoiceList: View {
    @Environment(AppState.self) private var state
    private let bookID: String
    private let close: () -> Void

    /// See … voices: the row the list opens at, and how often it was opened so.
    @State private var opensAt: String?
    @State private var openings = 0

    package init(bookID: String, close: @escaping () -> Void) {
        self.bookID = bookID
        self.close = close
    }

    package var body: some View {
        let language = state.textLanguage(bookID), chosen = state.liveVoice(bookID: bookID) ?? "", items = Self.items(state, bookID: bookID)
        let width = MenuFieldMetrics.width(items, field: 300, hasAccessory: true)
        VStack(alignment: .leading, spacing: 0) {
            MenuFieldPopover("Voice", list: MenuFieldList(items: items, selection: chosen, at: opensAt), items: items, selection: chosen,
                             width: width, choose: choose, close: close) {
                VoiceField.play($0, state: state, language: language, before: state.leaveLiveReading)
            }
            .id(openings)
            if VoiceField.note(chosen, state: state, language: language) != nil {
                Divider()
                VoiceLanguageNote(voice: chosen, language: language, items: items) {
                    opensAt = $0
                    openings += 1
                } makeVoices: {
                    close()
                    state.goVoices(making: language)
                }
                .padding(12)
            }
        }
        .frame(width: width)
    }

    /// The book's own voice (""), then those Drama 3 reads live with.
    static func items(_ state: AppState, bookID: String) -> [MenuFieldItem<String>] {
        let own = MenuFieldItem(value: "", title: "The book's voice", detail: "As in its last render or take")
        let voices = state.voices.filter { $0.model.hasPrefix("drama3") }
        guard !voices.isEmpty else { return [own] }
        return [own] + StyleText.voiceItems(voices, library: state.voiceLibrary?.voices ?? [], first: state.textLanguage(bookID), current: "")
    }

    private func choose(_ voice: String) {
        let isNew = voice != state.liveVoice(bookID: bookID) ?? "", left = state.choosingLiveVoice?.left
        state.choosingLiveVoice?.left = nil
        Task { await state.readLive(voice: voice.nilIfEmpty, bookID: bookID, from: left) }
        if !isNew || VoiceField.note(voice, state: state, language: state.textLanguage(bookID)) == nil { close() }
    }
}

/// The player's list of voices, while it is open.
struct LiveVoiceChoice: Equatable {
    var bookID: String
    /// Where the reading was when a sample played from the list broke in.
    var left: LivePlace?
}

/// A sentence of a chapter read live, and how the page went along with it.
struct LivePlace: Equatable {
    var document: ReaderDocument
    var sentence: SentenceRef
    var follows: Bool
    var marksReading: Bool
}

extension AppState {
    /// Where this book is being read live; nil when it isn't, or when its next chapter is on its way.
    func livePlace(bookID: String) -> LivePlace? {
        guard pendingPlayback == nil, let session = live, session.bookID == bookID, readerPlayingItem()?.isLive == true else { return nil }
        let cursor = player.livePosition().flatMap { session.cursor(piece: $0.piece, time: $0.time) } ?? session.waitingCursor
        return LivePlace(document: session.document, sentence: cursor?.sentence ?? SentenceRef(segment: 0, sentence: 0),
                         follows: readerFollow.isFollowing, marksReading: playingMarksReading)
    }

    /// A ▶ in the player's list of voices: the sample ends live reading, as anything else that is played does.
    func leaveLiveReading() {
        if let choice = choosingLiveVoice, let place = livePlace(bookID: choice.bookID) { choosingLiveVoice?.left = place }
    }

    /// Reads a book live in this voice (nil: its own) from now on; `left`: it goes on there, in place of the sample.
    func readLive(voice: String?, bookID: String, from left: LivePlace?) async {
        if voice != liveVoice(bookID: bookID) { await setLiveVoice(voice, bookID: bookID) }
        guard let left, live == nil else { return }
        await playLive(left.document, from: left.sentence, follow: left.follows, marksReading: left.marksReading)
    }
}
