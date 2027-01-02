import SwiftUI

/// The styles picked in Add to Queue, for these renders only.
struct QueuePicks: Equatable {
    /// Per book: the style picked (the others keep their own), and the custom one among them, kept while a take's is picked.
    private var styles: [String: BookStyle] = [:]
    private var customs: [String: StyleSettings] = [:]

    func applied(to own: BookStyleState) -> BookStyleState { own.picking(styles[own.bookID], custom: customs[own.bookID]) }

    mutating func pick(_ style: BookStyle, for id: String) {
        styles[id] = style
        if style.source == .custom { customs[id] = style.settings }
    }

    /// What the editor hands back for a book: its style, and the `others'` when it is for every book in the list. A take
    /// is its own book's, so the others get its settings.
    mutating func use(_ draft: StyleDraft, takes: [Take], for id: String, others: [String] = []) {
        if let typed = draft.typed { customs[id] = typed }   // kept also when a take is used after it
        if let new = draft.result(takes: takes) { pick(new, for: id) }
        guard let settings = draft.settings(takes: takes) else { return }
        for other in others { pick(.custom(settings), for: other) }
    }
}

/// Add to Render Queue: which chapters, and how each of the books will sound. What is changed here is for these renders. A
/// style chosen for a book stays; a book without one starts from its newest render's next time, which is then this one.
public struct AddToQueueSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var bookIDs: [String]

    public init(bookIDs: [String]) {
        self.bookIDs = bookIDs
    }

    @State private var scope: QueueScope = .notRendered
    @State private var picks = QueuePicks()
    @State private var editing: Entry?
    @State private var adding = false
    /// The Studio was lost while the books were being added: the ones that were, which have left the list, and what is said.
    @State private var added: Set<String> = []
    @State private var cutShort: String?
    /// The books as they were at first: with the Studio out of reach the library may be without them.
    @State private var opened: [String: Book] = [:]

    public var body: some View {
        let books = bookIDs.filter { !added.contains($0) }.compactMap { state.book(id: $0) ?? opened[$0] }
        let entries = books.map(entry)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(books.count == 1 ? "Add “\(books[0].title)” to the Render Queue" : "Add \(books.count) Books to the Render Queue")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                HStack(spacing: 10) {
                    ForEach(QueueScope.allCases) { option in
                        ChoiceCard(title: option.title, detail: Self.detail(books.flatMap { Self.sections(of: $0, option) }),
                                   isSelected: option == scope) { scope = option }
                            .help(option.help)
                    }
                }
                .choiceCards("Chapters")
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        if entry.id != entries.first?.id { Divider() }
                        QueueBookRow(entry: entry, change: { editing = entry },
                                     useDefault: { if let style = state.defaultStyle(entry.id) { picks.pick(style, for: entry.id) } })
                    }
                }
                .padding(.horizontal, 20)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer(entries).padding(20)
        }
        .frame(width: 640)
        .interactiveDismissDisabled(adding)
        .onAppear { opened = Dictionary(books.map { ($0.id, $0) }) { first, _ in first } }
        .sheet(item: $editing) { entry in
            StyleEditor(book: entry.book, draft: StyleDraft(entry.style, choosingVoice: entry.voiceIsGone(state.voices)),
                        hasOthers: books.count > 1) { draft, forEveryBook in
                picks.use(draft, takes: state.takes(for: entry.id), for: entry.id, others: forEveryBook ? bookIDs.filter { $0 != entry.id } : [])
            }
        }
    }

    struct Entry: Identifiable {
        var book: Book
        var sections: [BookSection]
        var style: BookStyleState
        var id: String { book.id }
        var words: Int { sections.reduce(0) { $0 + $1.words } }
        var audioS: Double { sections.reduce(0) { $0 + $1.estimatedAudioS } }

        func voiceIsGone(_ voices: [Voice]) -> Bool {
            style.isKnown && StyleText.missingVoice(style.style.settings.voice, in: voices) != nil
        }
    }

    /// A book's style takes a while to work out with many renders: once per redraw.
    private func entry(_ book: Book) -> Entry {
        Entry(book: book, sections: Self.sections(of: book, scope), style: picks.applied(to: state.styleState(book.id)))
    }

    private static func sections(of book: Book, _ scope: QueueScope) -> [BookSection] {
        let ids = Set(LibraryQueuePlan.sections(for: book, scope: scope))
        return book.sections.filter { ids.contains($0.id) }
    }

    private static func detail(_ sections: [BookSection]) -> String {
        sections.isEmpty ? "None left" : RenderScopeModel.detail(sections)
    }

    private func footer(_ entries: [Entry]) -> some View {
        let chosen = entries.filter { !$0.sections.isEmpty }
        let unknown = chosen.filter { !$0.style.isKnown }
        // The rows that hold the button back may be out of sight.
        let held = RenderSentence.held(noVoice: chosen.filter { $0.voiceIsGone(state.voices) }.map(\.book.title),
                                       reading: unknown.filter { $0.style.failure == nil }.map(\.book.title),
                                       failed: unknown.filter { $0.style.failure != nil }.map(\.book.title))
        // The LLM's time only for the books whose style has cues.
        let cueWords = chosen.filter { $0.style.style.settings.usesLLM(palette: state.palette) }.reduce(0) { $0 + $1.words }
        let placement = QueuePlacement.estimate(queue: state.liveQueue,
                                                narrateS: QueuePlacement.narrateS(chosen.map { ($0.book.textLanguage, $0.words) }, in: state.liveQueue),
                                                extraS: Double(cueWords) / RenderEstimate.enrichWordsPerMinute * 60,
                                                now: state.now.timeIntervalSince1970)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                RenderSentenceView(lines: chosen.isEmpty ? ["Nothing to add with these chapters."]
                    : RenderSentence.lines(chapters: chosen.reduce(0) { $0 + $1.sections.count }, audioS: chosen.reduce(0) { $0 + $1.audioS },
                                           books: chosen.count, placement: held.isEmpty && state.serviceUp ? placement : nil, now: state.now))
                if let replaces = RenderSentence.replaces(count: chosen.flatMap(\.sections).count { $0.rendered != nil }) { WarningLine(replaces) }
                ForEach(held, id: \.self) { WarningLine($0) }
                if !state.serviceUp { WarningLine("\(state.serviceDownTitle).") }
                if let cutShort { WarningLine(cutShort) }
            }
            Spacer(minLength: 8)
            Button("Cancel") { dismiss() }
                .buttonStyle(SecondaryActionStyle(height: PrimaryActionStyle.height, padding: 16))
                .keyboardShortcut(.cancelAction)
                .disabled(adding)       // it would only close the sheet: the books are added all the same
            Button(adding ? RenderAction.addToQueue.busyTitle : RenderAction.addToQueue.title) { add(chosen) }
                .buttonStyle(PrimaryActionStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || !held.isEmpty || adding || !state.serviceUp)
        }
    }

    private func add(_ chosen: [Entry]) {
        let requests = chosen.map { $0.style.style.request(bookID: $0.id, sections: $0.sections.map(\.id)) }
        adding = true
        cutShort = nil
        Task {
            let done = await state.queueRenders(requests)
            adding = false
            guard done.isCutShort else { return dismiss() }
            let left = requests.count - done.queued.count
            added.formUnion(done.queued)
            cutShort = RenderSentence.cutShort(added: added.count, of: added.count + left, remote: state.isRemote)
        }
    }
}

/// One book: what of it is rendered, how it will sound, and Change…
private struct QueueBookRow: View {
    @Environment(AppState.self) private var state
    var entry: AddToQueueSheet.Entry
    var change: () -> Void
    var useDefault: () -> Void

    var body: some View {
        let (book, style) = (entry.book, entry.style)
        HStack(alignment: .center, spacing: 12) {
            BookCover(title: book.title, image: state.covers[book.id], width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if entry.sections.isEmpty {
                    Text("Nothing to render").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text(RenderScopeModel.detail(entry.sections)).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    if style.isKnown {
                        Text(StyleText.line(style.style, takes: style.takes, voices: state.voices)).font(.system(size: 12)).lineLimit(1)
                            .help(StyleText.direction(style.style.settings))
                        if let missing = StyleText.missingVoice(style.style.settings.voice, in: state.voices) { WarningLine(missing) }
                    } else {
                        UnknownStyleLine(failure: style.failure, useDefault: useDefault)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !entry.sections.isEmpty, style.isKnown {
                Button(entry.voiceIsGone(state.voices) ? RenderAction.chooseVoice.title : "Change…", action: change)
                    .buttonStyle(SecondaryActionStyle())
                    .accessibilityLabel(entry.voiceIsGone(state.voices) ? "Choose a voice for \(book.title)" : "Change how \(book.title) will sound")
            }
        }
        .padding(.vertical, 12)
        .opacity(entry.sections.isEmpty ? 0.6 : 1)
    }
}
