import SwiftUI

/// Voices: hear every voice in either language, compare two, make new ones and keep those you like.
package struct VoicesPage: View {
    @Environment(AppState.self) private var state
    @FocusState private var isFiltering: Bool
    @State private var filterBox = DirectionBox()
    @State private var removing: StudioVoice?
    /// The page's width, and the list's: narrower where the Mac always shows scroll bars.
    @State private var width: CGFloat = 0
    @State private var listWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How long Undo is offered after Discard, and how long a voice just kept is marked.
    private let undoFor: Duration
    private let marksFor: Duration

    package init(undoFor: Duration = .seconds(20), marksFor: Duration = .seconds(6)) {
        self.undoFor = undoFor
        self.marksFor = marksFor
    }

    package var body: some View {
        @Bindable var state = state
        Group {
            if let library = state.voiceLibrary {
                let new = NewVoiceList(library.candidates, jobs: state.jobs.values.filter { $0.kind == .voices },
                                      keeping: state.voicesPage.discardedInPlace)
                let hasFilter = max(library.voices.count, new.earlier.count) > VoiceSearch.above
                VStack(spacing: 0) {
                    header(library, hasFilter: hasFilter)
                        .padding(.trailing, listWidth > 0 ? max(0, width - listWidth) : 0)   // ends where the rows do
                    Divider()
                    list(library, new, query: hasFilter ? state.voicesPage.query : "")   // no field to clear it with
                }
            } else if case .unreachable = state.connection {
                ServiceDownPage()
            } else if let problem = state.voiceLibraryProblem {
                unavailable(problem)
            } else {
                ProgressView("Reading the voices…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: state.connectionGeneration) { await read() }
        .onDisappear {
            state.voicesPage.sheet = nil
            state.voicesPage.query = ""
            state.voicesPage.discarded = []
            state.voicesPage.kept = nil
        }
        .sheet(item: $state.voicesPage.sheet) { VoicesPageSheet(sheet: $0).environment(state) }
        .confirmationDialog("Remove \(removing.map(name) ?? "this voice")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { voice in
            Button("Remove", role: .destructive) { Task { await state.removeVoice(voice) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(VoiceText.removal)
        }
    }

    /// Pitches are measured after the first answer, which doesn't wait for them: read again while some are missing.
    private func read() async {
        for _ in 0..<10 {
            await state.loadVoiceLibrary()
            guard state.voiceLibrary?.voices.contains(where: { $0.band == .unknown }) == true else { return }
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
        }
    }

    private func name(_ voice: StudioVoice) -> String { state.voiceLibrary?.name(of: voice.id) ?? voice.name }

    // MARK: Header

    /// It stays while the list scrolls: the language, and comparing, are for every row.
    private func header(_ library: VoiceLibrary, hasFilter: Bool) -> some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Voices").font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if !library.voices.isEmpty {
                        Text(library.voices.count == 1 ? "1 voice" : "\(library.voices.count) voices")
                            .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text("Samples in").font(.system(size: 12.5)).foregroundStyle(.secondary).accessibilityHidden(true)
                    ChoiceBar("Samples in", selection: Binding(get: { state.voicesPage.language }, set: { state.chooseSamples(in: $0) }),
                              items: VoiceLanguage.choices)
                }
                if state.controls.voiceChanges { newVoices }
            }
            if let problem = state.voiceLibraryProblem { WarningLine(problem) }
            if !library.voices.isEmpty {
                HStack(spacing: 16) {
                    if hasFilter { filter }
                    CompareLine(voices: state.voicesPage.ticks.voices(in: library.voices))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, Self.margin)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .onPage()
    }

    private var newVoices: some View {
        Button { state.voicesPage.sheet = .new(state.voicesPage.language) } label: { Label("New voices…", systemImage: "plus") }
            .buttonStyle(PrimaryActionStyle())
    }

    private var filter: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        @Bindable var state = state
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12)).accessibilityHidden(true)
                .allowsHitTesting(false)   // the box's click
            TextField("Find a voice", text: $state.voicesPage.query).textFieldStyle(.plain).font(.system(size: 13)).focused($isFiltering)
            if !state.voicesPage.query.isEmpty {
                Button { state.voicesPage.query = "" } label: { Label("Clear the search", systemImage: "xmark.circle.fill") }
                    .buttonStyle(IconActionStyle(size: 28))
            }
        }
        .padding(.leading, 9)
        .frame(width: 240, height: 30)
        .background(DirectionBoxView(box: filterBox) { isFiltering = true })   // beside the text, all that the field itself takes
        .background(shape.fill(.primary.opacity(0.06)))
        .overlay { if isFiltering { FocusRing(shape: shape) } }
    }

    // MARK: List

    private static let margin: CGFloat = 24

    /// The last batch, the voices, and new ones from before. A search shows what it finds and nothing else, your voices first:
    /// over them, a batch would keep it out of sight.
    private func list(_ library: VoiceLibrary, _ new: NewVoiceList, query: String) -> some View {
        // The open book's language first: a voice for it is what one comes for.
        let first = state.textLanguage(state.selectedBookID)
        let groups = VoiceGroups.make(library.voices(matching: query), first: first)
        let isSearching = !query.allSatisfy(\.isWhitespace)
        let found = isSearching ? new.matching(query) : []
        let booksVoice = state.selectedBookID.flatMap { state.voice(ofBook: $0) }
        return ScrollViewReader { proxy in ScrollView {
            VStack(alignment: .leading, spacing: 0) {   // not a lazy one: it guesses at heights, and the page went blank
                if !isSearching { CandidateList(list: new) }
                if library.voices.isEmpty, !isSearching {
                    noVoices
                } else if groups.isEmpty, found.isEmpty {
                    Text("No voice matches “\(query)”.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        VoicesHeading("\(group.language.title), \(group.title.lowercased())")
                        VoicesCard(group.voices) { voice in
                            VoiceRow(voice: voice, name: name(voice), language: state.voicesPage.language,
                                     book: voice.id == booksVoice ? state.selectedBook : nil,
                                     isNew: voice.id == state.voicesPage.kept) { removing = voice }
                        }
                    }
                    .padding(.bottom, 20)
                }
                if !found.isEmpty {
                    VoicesHeading("New voices").padding(.bottom, 8)
                    CandidateGroups(candidates: found, first: first)
                } else if !isSearching, !new.earlier.isEmpty {
                    EarlierVoices(candidates: new.earlier, opens: new.opensEarlier, first: first)
                }
                ForEach(state.voicesPage.discarded.filter(\.isAll)) { DiscardedLine($0).padding(.bottom, 20) }
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, 16)
            .onPage()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
        }
        .modifier(DiscardedLinesGo(after: undoFor))
        .task(id: state.voicesPage.kept) { await showKept(in: library, proxy) }
        }
    }

    /// After Keep: to the voice among yours, which is marked for a moment. A search it isn't in would hide it.
    private func showKept(in library: VoiceLibrary, _ proxy: ScrollViewProxy) async {
        guard let id = state.voicesPage.kept else { return }
        if !library.voices(matching: state.voicesPage.query).contains(where: { $0.id == id }) { state.voicesPage.query = "" }
        try? await Task.sleep(for: .milliseconds(50))   // its row is there
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
        guard (try? await Task.sleep(for: marksFor)) != nil else { return }
        state.voicesPage.kept = nil
    }

    // MARK: Nothing to list

    private var noVoices: some View {
        ContentUnavailableView {
            Label("No voices yet", systemImage: "person.wave.2")
        } description: {
            Text(state.controls.voiceChanges ? "Make a few, listen, and keep the ones you like." : "New voices are made on the Studio.")
        } actions: {
            if state.controls.voiceChanges {
                Button("New voices…") { state.voicesPage.sheet = .new(state.voicesPage.language) }.buttonStyle(SecondaryActionStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    private func unavailable(_ problem: String) -> some View {
        let isOld = problem == AppState.voicesNeedUpdate
        return ContentUnavailableView {
            Label(isOld ? "Voices need a newer service" : "Couldn't read the voices", systemImage: isOld ? "arrow.triangle.2.circlepath" : "person.wave.2")
        } description: {
            Text(problem)
        } actions: {
            Button("Try again") { Task { await state.loadVoiceLibrary() } }.buttonStyle(SecondaryActionStyle())
        }
    }
}

/// What the page's sheet holds. Drawn again as the voices change under it, also by what the sheet itself did.
struct VoicesPageSheet: View {
    @Environment(AppState.self) private var state
    var sheet: VoiceSheet

    var body: some View {
        switch sheet {
        case .new(let language): NewVoicesSheet(language: language)
        case .keep(let candidate): VoiceNameSheet(keep: candidate, in: state)
        case .rename(let voice): VoiceNameSheet(rename: voice, in: state)
        }
    }
}

private extension View {
    /// No wider than a row can be read across; the header's buttons end where the rows do.
    func onPage() -> some View {
        frame(maxWidth: 1000, alignment: .topLeading).frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// What the ticks are for: with two voices ticked, one button plays one and then the other.
private struct CompareLine: View {
    @Environment(AppState.self) private var state
    var voices: [StudioVoice]

    var body: some View {
        let name = { (voice: StudioVoice) in state.voiceLibrary?.name(of: voice.id) ?? voice.name }
        let names = voices.map(name)
        HStack(spacing: 10) {
            if voices.count == 2 {
                let language = state.voicesPage.language, isPlaying = state.isComparing(voices, language: language)
                Button {
                    if isPlaying { state.stopPlayback() } else { Task { await state.compareVoices(voices[0], voices[1], language: language) } }
                } label: {
                    ZStack {   // as wide as the wider one: nothing beside it moves
                        Label("Play both", systemImage: "play.fill").opacity(isPlaying ? 0 : 1)
                        Label("Stop", systemImage: "stop.fill").opacity(isPlaying ? 1 : 0)
                    }
                }
                .buttonStyle(SecondaryActionStyle())
                .accessibilityLabel(isPlaying ? "Stop comparing \(names[0]) and \(names[1])" : "Play \(names[0]), then \(names[1])")
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(names[0]), then \(names[1])").truncationMode(.middle)
                    if let note = VoiceCompare.note(voices, in: state.voicesPage.language, name: name) {
                        Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary).help(note)
                    }
                }
                .lineLimit(1)
            } else {
                Text(voices.isEmpty ? "Tick two voices to hear one after the other." : "Tick one more to compare it with \(names[0]).")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 12.5))
        .frame(height: 30)   // the button's coming moves nothing
    }
}

/// A quiet heading over some voices.
struct VoicesHeading: View {
    var title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

/// Voices one under the other, a line between them.
struct VoicesCard<Item: Identifiable, Row: View>: View {
    var items: [Item]
    var row: (Item) -> Row

    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.row = row
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Divider().padding(.horizontal, 10) }
            }
        }
        .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
    }
}

extension VoiceLanguage {
    /// Each in its own script.
    static var choices: [ChoiceItem<VoiceLanguage>] { [ChoiceItem(value: .english, title: "English"), ChoiceItem(value: .chinese, title: "中文")] }
}

extension AppState {
    /// The Voices page with New voices… open for this language.
    func goVoices(making language: VoiceLanguage) {
        goVoices()
        voicesPage.language = language
        voicesPage.sheet = .new(language)
    }

    /// The jobs making voices that aren't finished, the oldest first.
    var voicesJobs: [JobSummary] {
        jobs.values.filter { $0.kind == .voices && $0.status.isActive }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// The last job making voices, when it broke off: the Studio goes on with it if you like.
    var failedVoicesJob: JobSummary? {
        let last = jobs.values.filter { $0.kind == .voices }.max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        return last.flatMap { $0.status == .failed && !voicesPage.dismissedJobs.contains($0.id) ? $0 : nil }
    }

    /// The voice a book is rendered with; nil while its style isn't known.
    func voice(ofBook bookID: String) -> String? { styleIsKnown(bookID) ? bookStyle(bookID).settings.voice : nil }

    /// Use for "<book>": its next render, its next take in Tune, and reading it live (a chapter that is being read goes on in
    /// this voice, a paused one once you press Play). Everything else about how it sounds stays.
    func useVoice(_ voice: StudioVoice, forBook bookID: String) async {
        guard styleIsKnown(bookID) else { return }
        var take = tuneDraft(bookID)   // first: without changes of its own it follows from what the style does
        var style = bookStyle(bookID).settings
        (take.voice, style.voice) = (voice.id, voice.id)
        if tuneDraftIsKnown(bookID) { setTuneDraft(take, bookID: bookID) }
        setBookStyle(.custom(style), bookID: bookID)
        if voices.first(where: { $0.id == voice.id })?.readsLive == true, liveVoice(bookID: bookID) != voice.id {
            await setLiveVoice(voice.id, bookID: bookID)
        }
    }
}
