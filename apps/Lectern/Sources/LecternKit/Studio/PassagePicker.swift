import AppKit
import SwiftUI

/// Choose… on Tune: pick exactly the sentences to tune. The book's chapters and a search over all
/// of them on the left; the chapter as running text in the reader's layout on the right (the Read
/// page's text view and look). Click a sentence to select it; drag across the text, or ⇧-click,
/// to select a run of whole sentences, across paragraphs. A search result opens its chapter,
/// scrolls to it and selects its sentence (↑↓ move through results, ⏎ shows one, ⏎ again uses
/// it). Use Passage (⏎) makes the selection the passage the next take reads.
struct PassagePicker: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var appScheme
    var book: Book
    var choose: (Passage) -> Void
    var cancel: () -> Void

    @State private var sectionID: String?
    @State private var selection = SentenceSelection()
    @State private var recorders = TextHitRecorders()
    @State private var scroll: ScrollRequest?
    @State private var index: BookSearchIndex?
    @State private var indexedSections = 0
    @State private var found = Found()
    @State private var navigation = SearchNavigation(count: 0)
    /// The result whose sentence is the selection (⏎ then uses it).
    @State private var shownResult: Int?
    @State private var searchField = SearchFieldHandle()
    /// The other chapters' text is still coming (search covers what has come).
    @State private var loadingChapters = false

    /// The search's answer for the query it was run for.
    struct Found: Equatable {
        var query = ""
        var results: [BookSearchResult] = []
        var total = 0
        var chapters = 0
    }

    /// Where the text should scroll (a new value each time, so the same place can be asked twice).
    struct ScrollRequest: Equatable {
        var segment: Int
        var anchor: UnitPoint
        var id = UUID()

        /// To a sentence: the point that far down its paragraph lands that far down the window
        /// (like following the voice), so it shows even in a paragraph taller than the window.
        init(_ ref: SentenceRef, in text: SectionText?) {
            segment = ref.segment
            var fraction = 0.3
            if let paragraphs = text?.paragraphs, paragraphs.indices.contains(ref.segment),
               case let p = paragraphs[ref.segment], p.sentences.indices.contains(ref.sentence) {
                fraction = Double(p.sentences[ref.sentence].start) / Double(max(1, p.text.unicodeScalars.count))
            }
            anchor = UnitPoint(x: 0, y: min(0.85, max(0.12, fraction)))
        }
    }

    var body: some View {
        let look = self.look
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar(look)
                    .frame(width: 290)
                    .background(look.chrome)
                    .overlay(alignment: .trailing) { Rectangle().fill(look.hairline).frame(width: 1) }
                chapter(look)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(look.background)
            }
            footer(look)
        }
        .environment(\.colorScheme, look.colorScheme)
        .frame(minWidth: Self.minimum.width, idealWidth: Self.standard.width, maxWidth: .infinity,
               minHeight: Self.minimum.height, idealHeight: Self.standard.height, maxHeight: .infinity)
        .presentationSizing(.fitted)
        .background(ResizableSheet(minimum: Self.minimum, initial: Self.standard))
        .task { await open() }
        .task {
            loadingChapters = true
            await state.loadIncludedSections(bookID: book.id)
            loadingChapters = false
        }
        .task(id: SearchKey(query: state.pickerSearch, loaded: loadedSections)) { await runSearch() }
    }

    static let minimum = CGSize(width: 900, height: 600)
    static let standard = CGSize(width: 1080, height: 720)

    /// The reader's look for this book (its theme; text no larger than 18 pt in a sheet).
    private var look: ReaderLook {
        ReaderLook(state.readerPlace(bookID: book.id), appScheme: appScheme, largest: 18)
    }

    private var text: SectionText? { sectionID.flatMap { state.sectionText(bookID: book.id, sectionID: $0) } }
    private var section: BookSection? { book.sections.first { $0.id == sectionID } }
    private var loadedSections: Int { book.includedSections.filter { state.sectionText(bookID: book.id, sectionID: $0.id) != nil }.count }

    private var passage: Passage? {
        guard let range = selection.range, let text, let section else { return nil }
        return PassageBuilder.passage(range, in: text, section: section)
    }

    // MARK: Opening

    /// Opens at the passage chosen now (its chapter, its sentences selected), else the first chapter.
    private func open() async {
        let current = state.passages[book.id]
        let start = current.flatMap { p in book.includedSections.first { $0.id == p.sectionId } } ?? book.includedSections.first
        guard let start else { return }
        sectionID = start.id
        await state.loadSection(bookID: book.id, sectionID: start.id)
        if let current, current.sectionId == start.id, let text,
           let range = PassageBuilder.range(of: current, sentenceCounts: text.paragraphs.map(\.sentences.count)) {
            selection = SentenceSelection(range)
            scroll = ScrollRequest(range.lower, in: text)
        }
        searchField.selectAll()   // type to search the book
    }

    private func show(section id: String) {
        guard id != sectionID else { return }
        sectionID = id
        selection.clear()
        shownResult = nil
        Task { await state.loadSection(bookID: book.id, sectionID: id) }
    }

    // MARK: Search

    struct SearchKey: Equatable {
        var query: String
        var loaded: Int
    }

    private func runSearch() async {
        let query = state.pickerSearch
        guard query.trimmingCharacters(in: .whitespaces).count >= BookSearchIndex.minimumQuery else {
            if found != Found(query: query) {
                found = Found(query: query)
                navigation = SearchNavigation(count: 0)
                shownResult = nil
            }
            return
        }
        try? await Task.sleep(for: .milliseconds(120))   // typing, or chapters still arriving: wait for a pause
        guard !Task.isCancelled else { return }
        if index == nil || indexedSections != loadedSections {
            var texts: [String: SectionText] = [:]
            for s in book.includedSections { texts[s.id] = state.sectionText(bookID: book.id, sectionID: s.id) }
            index = BookSearchIndex(book: book, texts: texts)
            indexedSections = loadedSections
        }
        guard let answer = index?.search(query, limit: 300) else { return }
        let next = Found(query: query, results: answer.results, total: answer.total, chapters: answer.chapters)
        if next != found {
            found = next
            // A result inside the selection (reopening the picker on a passage found before) is the
            // highlighted one: ↑↓ go on from there.
            let inSelection = next.results.firstIndex { $0.sectionID == sectionID && selection.range?.contains($0.ref) == true }
            navigation = SearchNavigation(count: next.results.count, highlighted: inSelection)
            shownResult = inSelection.flatMap { selection.range == SentenceRange(next.results[$0].ref) ? $0 : nil }
        }
    }

    /// Opens a result's chapter, selects its sentence and scrolls to it.
    private func showResult(_ i: Int) {
        guard found.results.indices.contains(i) else { return }
        let result = found.results[i]
        navigation.highlighted = i
        if result.sectionID != sectionID {
            sectionID = result.sectionID
            Task { await state.loadSection(bookID: book.id, sectionID: result.sectionID) }
        }
        selection = SentenceSelection(SentenceRange(result.ref))
        shownResult = i
        scroll = ScrollRequest(result.ref, in: state.sectionText(bookID: book.id, sectionID: result.sectionID))
    }

    /// ⏎ (in the search field or Use Passage): the highlighted result first, then the passage.
    private func returnPressed() {
        if searchField.isFocused, !found.results.isEmpty, case .show(let i) = navigation.returnAction(showing: shownResult) {
            showResult(i)
            return
        }
        if let passage { choose(passage) }
    }

    // MARK: Sidebar

    private func sidebar(_ look: ReaderLook) -> some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 0) {
            SearchField(text: $state.pickerSearch, prompt: "Search the book", handle: searchField,
                        move: { step in
                            navigation.move(step)
                            if let i = navigation.highlighted { showResult(i) }
                        },
                        submit: returnPressed)
                .frame(height: 28)
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 10)
            if state.pickerSearch.trimmingCharacters(in: .whitespaces).count >= BookSearchIndex.minimumQuery {
                results(look)
            } else {
                chapters(look)
            }
        }
    }

    private func chapters(_ look: ReaderLook) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(book.includedSections) { section in
                        ReaderContentsRow(row: row(section), isCurrent: section.id == sectionID, look: look) { show(section: section.id) }
                            .id(section.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .onAppear { if let sectionID { proxy.scrollTo(sectionID, anchor: .center) } }
        }
    }

    /// A chapter in the list: its title and length in words.
    private func row(_ section: BookSection) -> ReaderChapterRow {
        var row = ReaderChapterRow(section)
        row.isRendered = false
        row.help = row.title   // a click here selects
        row.detail = "\(Format.count(section.words)) words"
        return row
    }

    private func results(_ look: ReaderLook) -> some View {
        let groups = Dictionary(grouping: found.results.indices, by: { found.results[$0].sectionID })
        let order = found.results.map(\.sectionID).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        return VStack(alignment: .leading, spacing: 0) {
            Text(resultsSummary)
                .font(.system(size: 11.5))
                .foregroundStyle(look.secondaryInk)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {   // 200 at most; a lazy one guesses at heights and could go blank
                        ForEach(order, id: \.self) { id in
                            Text(found.results[groups[id]![0]].chapterTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(look.secondaryInk)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.top, 10)
                                .padding(.bottom, 3)
                            ForEach(groups[id]!, id: \.self) { i in
                                ResultRow(result: found.results[i], highlighted: navigation.highlighted == i, look: look) {
                                    showResult(i)
                                }
                                .id(i)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
                .onChange(of: navigation.highlighted) { _, i in
                    if let i { withAnimation(.easeInOut(duration: 0.15)) { proxy.scrollTo(i) } }
                }
            }
        }
    }

    private var resultsSummary: String {
        let loaded = loadedSections, all = book.includedSections.count
        if found.query != state.pickerSearch { return "Searching…" }
        let partial = loadingChapters && loaded < all ? " so far (\(loaded) of \(all) chapters)" : ""
        if found.total == 0 { return "No matches\(partial)" }
        let shown = found.results.count < found.total ? "First \(found.results.count) of " : ""
        let matches = "\(shown)\(Format.count(found.total)) match\(found.total == 1 ? "" : "es")"
        return "\(matches) in \(found.chapters) chapter\(found.chapters == 1 ? "" : "s")\(partial)"
    }

    // MARK: The chapter

    @ViewBuilder private func chapter(_ look: ReaderLook) -> some View {
        if let text, let section {
            let segments = text.segments
            ScrollViewReader { proxy in
                ItsLayout(key: look.layoutKey) { layout in
                    ScrollView {
                        ChapterTextColumn(sourceID: "picker/\(book.id)/\(section.id)", section: section, segments: segments,
                                          look: look, click: .select, selection: selection.range, recorders: recorders,
                                          layout: layout,
                                          tap: { i, target in
                                              guard case .sentence(let s)? = target else { return }
                                              selection.click(SentenceRef(segment: i, sentence: s),
                                                              extend: NSEvent.modifierFlags.contains(.shift))
                                              shownResult = nil
                                          },
                                          drag: { from, to in
                                              selection.drag(from: from, to: to)
                                              shownResult = nil
                                          }) {
                            EmptyView()
                        } footer: {
                            Color.clear.frame(height: 1)
                        }
                        .padding(.trailing, ReaderLook.gutter)
                        .frame(maxWidth: look.measure + 2 * ReaderLook.gutter)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 60)
                        .frame(maxWidth: .infinity)
                    }
                    .neverBlank(layout, paragraphs: segments.indices, proxy: proxy)
                }
                .id(section.id)
                .onChange(of: scroll) { _, request in
                    guard let request else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(40))   // the lazy stack lays out first
                        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(request.segment, anchor: request.anchor) }
                    }
                }
                .task(id: section.id) {
                    // Opened at a passage or a result: go there once the chapter is laid out.
                    if let request = scroll {
                        try? await Task.sleep(for: .milliseconds(60))
                        proxy.scrollTo(request.segment, anchor: request.anchor)
                    }
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    /// A chapter's layout is its own: rows of the one before go when this one's have come. Nothing brings the text to a place
    /// here, so it is at its place whenever it is laid out.
    private struct ItsLayout<Content: View>: View {
        var key: ReaderLook.LayoutKey
        @ViewBuilder var content: (ChapterTextLayout) -> Content
        @State private var layout = ChapterTextLayout()
        @State private var wraps = 0

        var body: some View {
            content(layout)
                .onAppear { layout.wrapped = { wraps = $0 } }
                .onChange(of: wraps, initial: true) { layout.settled = key }
                .onChange(of: key) { layout.settled = key }
        }
    }

    // MARK: Footer

    private func footer(_ look: ReaderLook) -> some View {
        HStack(spacing: 10) {
            Text(summary)
                .font(.system(size: 12))
                .foregroundStyle(passage == nil ? look.secondaryInk : look.ink)
                .lineLimit(1)
            Spacer(minLength: 12)
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
            Button("Use Passage", action: returnPressed)
                .keyboardShortcut(.defaultAction)
                .disabled(passage == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(look.chrome)
        .overlay(alignment: .top) { Rectangle().fill(look.hairline).frame(height: 1) }
    }

    /// "2 sentences · 42 words · ≈ 16 s of audio", or how to select.
    private var summary: String {
        guard let passage, let range = selection.range, let text else {
            return "Click a sentence to select it · drag across the text or ⇧-click to select more"
        }
        let sentences = range.count(in: text.paragraphs.map(\.sentences.count))
        let audio = RenderEstimate(words: passage.words, language: book.textLanguage).audioS
        return "\(sentences) sentence\(sentences == 1 ? "" : "s") · \(Format.count(passage.words)) words · ≈ \(Format.duration(audio)) of audio"
    }
}

/// A search result: the snippet with the match in the ink's weight.
private struct ResultRow: View {
    var result: BookSearchResult
    var highlighted: Bool
    var look: ReaderLook
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("\(Text(result.snippet.before))\(Text(result.snippet.match).fontWeight(.semibold).foregroundStyle(look.ink))\(Text(result.snippet.after))")
                .font(.system(size: 12))
                .foregroundStyle(look.secondaryInk)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(look.ink.opacity(highlighted ? 0.09 : (hovered ? 0.045 : 0))))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(result.chapterTitle): \(result.snippet.before)\(result.snippet.match)\(result.snippet.after)")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

/// Lets the picker ask the search field whether it has the keyboard, and select its text.
@MainActor
final class SearchFieldHandle {
    weak var field: NSSearchField?

    var isFocused: Bool { field?.currentEditor() != nil }

    func selectAll() {
        guard let field, let window = field.window else { return }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }
}

/// The system search field, with ↑↓ and ⏎ handed to the picker while you type (moving through
/// results, showing one).
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    var handle: SearchFieldHandle
    var move: (Int) -> Void
    var submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.stringValue = text
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Search the book")
        handle.field = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        handle.field = field
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField

        init(_ parent: SearchField) { self.parent = parent }

        @objc func changed(_ sender: NSSearchField) {
            if parent.text != sender.stringValue { parent.text = sender.stringValue }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            changed(field)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                parent.move(-1)
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.move(1)
                return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.submit()
                return true
            default:
                return false
            }
        }
    }
}

#Preview("Passage picker") {
    PassagePicker(book: PreviewData.book, choose: { _ in }, cancel: {})
        .environment(PreviewData.appState())
        .frame(width: 1080, height: 720)
}

/// Makes the sheet it is in resizable (SwiftUI sheets aren't), no smaller than `minimum`, and opens
/// it at `initial`.
private struct ResizableSheet: NSViewRepresentable {
    var minimum: CGSize
    var initial: CGSize

    func makeNSView(context: Context) -> NSView { Configurator(minimum: minimum, initial: initial) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Configurator: NSView {
        let minimum: CGSize
        let initial: CGSize
        private var done = false

        init(minimum: CGSize, initial: CGSize) {
            self.minimum = minimum
            self.initial = initial
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !done else { return }
            done = true
            // After SwiftUI has sized the sheet (it sets its own limits first).
            DispatchQueue.main.async { [minimum, initial] in
                window.styleMask.insert(.resizable)
                window.contentMinSize = minimum
                let size = window.contentLayoutRect.size
                if size.width < initial.width || size.height < initial.height {
                    window.setContentSize(CGSize(width: max(size.width, initial.width), height: max(size.height, initial.height)))
                }
            }
        }
    }
}
