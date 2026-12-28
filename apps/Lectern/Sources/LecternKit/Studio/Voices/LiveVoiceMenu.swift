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
        .accessibilityValue(state.liveVoice(bookID: bookID).map(state.voiceName) ?? LiveVoiceList.ownTitle(state, bookID: bookID))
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
        let heard = chosen.nilIfEmpty ?? state.ownLiveVoice(bookID)?.voice ?? ""
        let width = MenuFieldMetrics.width(items, field: 300, hasAccessory: true)
        VStack(alignment: .leading, spacing: 0) {
            MenuFieldPopover("Voice", list: MenuFieldList(items: items, selection: chosen, at: opensAt), items: items, selection: chosen,
                             width: width, choose: choose, close: close) {
                VoiceField.play($0, state: state, language: language, before: state.leaveLiveReading)
            }
            .id(openings)
            if VoiceField.note(heard, state: state, language: language) != nil {
                Divider()
                VoiceLanguageNote(voice: heard, language: language, items: items) {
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
        let why = switch state.ownLiveVoice(bookID)?.isDefault {
        case true?: "The default for \(state.textLanguage(bookID).title)"
        case false?: "As in its last render or take"
        case nil: "Its last render's or take's, else the default"
        }
        let own = MenuFieldItem(value: "", title: ownTitle(state, bookID: bookID), detail: why)
        let voices = state.voices.filter(\.readsLive)
        guard !voices.isEmpty else { return [own] }
        return [own] + StyleText.voiceItems(voices, library: state.voiceLibrary?.voices ?? [], first: state.textLanguage(bookID), current: "")
    }

    /// "The book's voice: Narrator"
    static func ownTitle(_ state: AppState, bookID: String) -> String {
        "The book's voice" + (state.ownLiveVoice(bookID).map { ": \(state.voiceName($0.voice))" } ?? "")
    }

    private func choose(_ voice: String) {
        let isNew = voice != state.liveVoice(bookID: bookID) ?? "", left = state.choosingLiveVoice?.left
        state.choosingLiveVoice?.left = nil
        Task { await state.readLive(voice: voice.nilIfEmpty, bookID: bookID, from: left) }
        let heard = voice.nilIfEmpty ?? state.ownLiveVoice(bookID)?.voice ?? ""
        if !isNew || VoiceField.note(heard, state: state, language: state.textLanguage(bookID)) == nil { close() }
    }
}

extension Voice {
    /// Live reading is Drama 3's.
    var readsLive: Bool { model.hasPrefix("drama3") }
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
    /// The player showed it as playing: not paused, stopped or failed.
    var plays: Bool
    var follows: Bool
    var marksReading: Bool
}

extension AppState {
    /// The voice this book is read live with while none was chosen for that, as the service works it out
    /// (`LiveReader.book_voice`): that of its newest render or take, else the default for its language. nil until what it
    /// depends on has been read.
    func ownLiveVoice(_ bookID: String) -> (voice: String, isDefault: Bool)? {
        guard jobsLoaded, takes[bookID] != nil, !voices.isEmpty else { return nil }
        let isThere = { (id: String) in self.voices.contains { $0.id == id } }
        let renders = jobs.values.filter { $0.kind == .render && $0.bookId == bookID }.map { ($0.createdAt, $0.settings?.voice ?? "") }
        let read = (renders + takes(for: bookID).map { ($0.createdAt, $0.settings.voice) }).filter { isThere($0.1) }
        if let newest = read.max(by: { $0 < $1 }) { return (newest.1, false) }
        let language = textLanguage(bookID), defaults = voiceLibrary?.defaults
        let voice = (language == .chinese ? defaults?.chinese : defaults?.english)?.nilIfEmpty ?? prefs?.defaultVoice(for: language)
        return voice.flatMap { isThere($0) ? ($0, true) : nil }
    }

    /// Where this book is being read live; nil when it isn't, or when its next chapter is on its way.
    func livePlace(bookID: String) -> LivePlace? {
        guard pendingPlayback == nil, let session = live, session.bookID == bookID, readerPlayingItem()?.isLive == true else { return nil }
        let cursor = player.livePosition().flatMap { session.cursor(piece: $0.piece, time: $0.time) } ?? session.waitingCursor
        return LivePlace(document: session.document, sentence: cursor?.sentence ?? SentenceRef(segment: 0, sentence: 0),
                         plays: playButton == .playing, follows: readerFollow.isFollowing, marksReading: playingMarksReading)
    }

    /// Reads on there, or stands there paused, as it was.
    func goOn(from place: LivePlace) async {
        await playLive(place.document, from: place.sentence, follow: place.follows, marksReading: place.marksReading, plays: place.plays)
    }

    /// A ▶ in the player's list of voices: the sample ends live reading, as anything else that is played does.
    func leaveLiveReading() {
        if let choice = choosingLiveVoice, let place = livePlace(bookID: choice.bookID) { choosingLiveVoice?.left = place }
    }

    /// Reads a book live in this voice (nil: its own) from now on; `left`: it goes on there, in place of the sample.
    func readLive(voice: String?, bookID: String, from left: LivePlace?) async {
        if voice != liveVoice(bookID: bookID) { await setLiveVoice(voice, bookID: bookID) }
        guard let left, live == nil else { return }
        await goOn(from: left)
    }
}
