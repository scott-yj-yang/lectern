import AppKit
import SwiftUI

/// Library: every book in the Studio and every book listed from Apple Books, in the sidebar collection chosen (All
/// Books unless one is), as covers on two shelves (`LibraryGrid`) or in a table (cover, title and author, reading
/// status, tags, render status or availability, chapters rendered, audio, last activity). The toolbar holds the search
/// (title or author), Grid/List, Sort, the cover size (grid) and Group by Status (list); Import is the window's. While
/// something is selected, a bar at the bottom acts on it (Add to Render Queue, Open, Set Status, Tags, Show in Finder,
/// Open in Books, Remove/Delete). Opening a listed book imports it first ("Preparing…"). The state is `AppState`'s
/// (`libraryQuery`, `libraryCollection`, `libraryView`, `librarySelection`).
public struct LibraryView: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void
    /// The table is on screen: it is grouped by status only from then on (`table`).
    @State private var tableShown = false

    public init(importAction: @escaping () -> Void) {
        self.importAction = importAction
    }

    public var body: some View {
        @Bindable var state = state
        // Offline only the stored books show (`libraryRows`).
        let all = state.libraryRows(query: LibraryQuery(sort: state.libraryQuery.sort))
        let rows = state.libraryRows
        // The actions reach only what shows (not the cards of a collapsed shelf).
        let chosen = state.libraryView.shown(rows).filter { state.librarySelection.contains($0.id) }
        VStack(spacing: 0) {
            header(shown: rows.count)
            Divider()
            if all.isEmpty, state.isOffline {
                ContentUnavailableView("No downloaded books", systemImage: "arrow.down.circle",
                                       description: Text("Download books while the Studio is reachable to read and listen to them offline."))
            } else if all.isEmpty {
                ContentUnavailableView {
                    Label("No books yet", systemImage: "books.vertical")
                } description: {
                    Text(state.libraryInfo?.discoverEnabled == true
                         ? "Import an EPUB or PDF, or add books to Apple Books: they show up here."
                         : "Import an EPUB or PDF; the Studio finds the chapters.")
                } actions: {
                    Button("Import…", action: importAction)
                }
            } else if rows.isEmpty {
                noMatch
            } else if state.libraryView.mode == .grid {
                LibraryGrid(shelves: LibraryShelves.split(rows), settings: $state.libraryView)
            } else {
                table(rows)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Below the books, so selecting doesn't move a card under the pointer (a double-click's second click).
            if !chosen.isEmpty { actionBar(chosen) }
        }
        .searchable(text: $state.libraryQuery.search, placement: .toolbar, prompt: "Title or author")
        .toolbar {
            ToolbarItemGroup {
                if state.libraryView.mode == .grid {
                    coverSize
                } else {
                    Toggle(isOn: $state.libraryQuery.grouped) {
                        Label("Group by Status", systemImage: "rectangle.3.group")
                    }
                    .help("Group the list by reading status")
                }
                Menu {
                    Picker("Sort By", selection: $state.libraryQuery.sort) {
                        ForEach(LibrarySort.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .help("Sort by \(state.libraryQuery.sort.name.lowercased())")
                Picker("View", selection: $state.libraryView.mode) {
                    Label("Grid", systemImage: "square.grid.2x2").tag(LibraryViewMode.grid)
                    Label("List", systemImage: "list.bullet").tag(LibraryViewMode.list)
                }
                .pickerStyle(.segmented)
                .help("Show the books as covers or as a list")
            }
        }
        .task(id: state.books.map(\.id)) { await state.loadAllTakes() }
        .task {
            // Keep the list current while the page shows: books added to Apple Books appear at the service's next
            // rescan, and a listed book coming down from iCloud within seconds (`LibraryInfo.refreshPace`).
            while !Task.isCancelled {
                let pace = LibraryInfo.refreshPace(state.libraryInfo)
                await state.refreshLibraryIfStale(maxAge: pace.maxAge)
                try? await Task.sleep(for: .seconds(LibraryInfo.refreshPace(state.libraryInfo).every))
            }
        }
    }

    // MARK: Header, toolbar and actions

    /// What shows: the collection's name and how many ("All Books · 12"; "3 of 12" while a search narrows it).
    private func header(shown: Int) -> some View {
        let count = LibraryCollection.countText(shown: shown, total: state.libraryCollectionTotal)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(state.libraryCollection.title).font(.system(size: 22, weight: .semibold))
            Text("· \(count)").font(.system(size: 15)).foregroundStyle(.secondary).monospacedDigit()
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(state.libraryCollection.title), \(count)")
        .accessibilityAddTraits(.isHeader)
    }

    /// The covers' width (grid only), small to large: the covers follow the drag, saved when it ends.
    private var coverSize: some View {
        @Bindable var state = state
        return Slider(value: $state.libraryView.coverWidth, in: LibraryViewSettings.coverWidthRange) {
            Text("Cover size")
        } minimumValueLabel: {
            Image(systemName: "book.closed").font(.system(size: 9))
        } maximumValueLabel: {
            Image(systemName: "book.closed").font(.system(size: 14))
        } onEditingChanged: { editing in
            state.libraryCoverSizeEditing(editing)
        }
        .labelsHidden()
        .frame(width: 130)
        .help("Cover size")
        .onDisappear { state.libraryCoverSizeEditing(false) }   // gone mid-drag: the drag is over
    }

    /// Nothing in the collection, or nothing it holds matches the search.
    private var noMatch: some View {
        let collection = state.libraryCollection
        let text = collection.emptyText(search: state.libraryQuery.search)
        return ContentUnavailableView {
            Label(text.title, systemImage: text.detail == nil ? collection.systemImage : "magnifyingglass")
        } description: {
            if let detail = text.detail { Text(detail) }
        } actions: {
            Button("Show All Books") { state.showAllLibraryBooks() }
        }
    }

    private func actionBar(_ chosen: [LibraryRow]) -> some View {
        let selected = chosen.compactMap(\.book)
        let listed = chosen.map(\.item).filter(\.isListed)
        let keys = chosen.map(\.id)
        let one = chosen.count == 1 ? chosen.first : nil
        let oneBook = one?.book
        return HStack(spacing: 8) {
            Button { state.requestQueue(bookIDs: selected.map(\.id)) } label: {
                Label("Add to Render Queue…", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .disabled(selected.isEmpty || !state.studioActionsEnabled)
            .help("Queue a render of each selected book (one after another)")
            Menu {
                ForEach(StudioTab.allCases) { tab in
                    Button("Open on \(tab.rawValue)") { if let one { Task { await state.openItem(one.item, tab: tab) } } }
                }
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            .fixedSize()
            .disabled(one == nil)
            if state.libraryInfo != nil {
                ReadingStatusMenu(keys: keys).fixedSize()
                TagsMenu(keys: keys).fixedSize()
            }
            if state.controls.finderActions {
                Button { if let oneBook { BookFiles.reveal(oneBook) } } label: { Label("Show in Finder", systemImage: "folder") }
                    .disabled(oneBook.flatMap(BookFiles.folder) == nil)
                Button { if let oneBook { BookFiles.openInBooks(oneBook) } } label: { Label("Open in Books", systemImage: "book") }
                    .disabled(oneBook.flatMap(BookFiles.m4b) == nil)
                    .help("Available once the whole book has been rendered")
            }
            Spacer()
            Text("\(chosen.count) selected").font(.system(size: 11.5)).foregroundStyle(.secondary)
            Button(role: .destructive) {
                if !listed.isEmpty { Task { await state.removeListed(keys: listed.map(\.key)) } }
                if !selected.isEmpty { state.requestDelete(bookIDs: selected.map(\.id)) }
            } label: {
                Label(selected.isEmpty && !listed.isEmpty ? "Remove" : "Delete…", systemImage: "trash")
            }
            .disabled(!state.studioActionsEnabled)
            .help("Books in the Studio: delete (asks first). Books listed from Apple Books: remove from the Library; Apple Books keeps them.")
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Color(nsColor: .windowBackgroundColor))   // opaque: the covers scroll under it
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: Table

    private func table(_ rows: [LibraryRow]) -> some View {
        @Bindable var state = state
        return Table(of: LibraryRow.self, selection: $state.librarySelection) {
            TableColumn("") { row in
                BookCover(title: row.title, image: state.covers[row.id], width: 24).padding(.vertical, 3)
                    .task(id: row.id) { await state.loadLibraryCover(row.item) }
            }
            .width(30)
            TableColumn("Title") { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(row.author).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(min: 170, ideal: 220)
            TableColumn("Reading") { row in ReadingStatusChip(status: row.item.status) }
                .width(min: 80, ideal: 92)
            TableColumn("Tags") { row in TagChips(item: row.item) }
                .width(min: 110, ideal: 170)
            if !state.isOffline {
                TableColumn("Status") { row in StatusCell(row: row, step: state.importSteps[row.id]) }
                    .width(min: 150, ideal: 190)
            }
            if state.isRemote {
                TableColumn("Offline") { row in
                    if let badge = state.downloadBadges[row.id] { DownloadBadgeChip(badge: badge) }
                }
                .width(min: 100, ideal: 130)
            }
            TableColumn("Chapters") { row in
                if row.book != nil { ChaptersCell(row: row) } else { Text("—").foregroundStyle(.tertiary) }
            }
            .width(min: 90, ideal: 104)
            TableColumn("Audio") { row in
                if row.book == nil {
                    Text("—").foregroundStyle(.tertiary)
                } else if row.renderedAudioS > 0 {
                    Text(Format.duration(row.renderedAudioS)).monospacedDigit()
                        .help("Rendered so far (≈ \(Format.duration(row.estimatedAudioS)) when every included chapter is)")
                } else {
                    Text("≈ \(Format.duration(row.estimatedAudioS))").monospacedDigit().foregroundStyle(.secondary)
                        .help("Estimated length of the included chapters")
                }
            }
            .width(min: 70, ideal: 76)
            TableColumn("Last activity") { row in
                Text(row.lastActivity > 0 ? Format.when(row.lastActivity, now: state.now) : "—")
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 100, ideal: 116)
        } rows: {
            // Measured in `--demo --snapshot` runs: AppKit's "reentrant operation in its NSTableView delegate"
            // warning came 2 times a run (once per grouped list shot) with the sections in the table from the start,
            // and 0 times in each of 3 runs with them added once the table shows (`tableShown`). Hypothesis, not
            // tested on its own: the warning comes from a table made with sections in it, not from sections added to
            // a table that exists.
            if state.libraryQuery.grouped && tableShown {
                ForEach(LibraryModel.groups(rows), id: \.status) { group in
                    Section("\(LibraryModel.groupTitle(group.status)) (\(group.rows.count))") {
                        ForEach(group.rows) { TableRow($0) }
                    }
                }
            } else {
                ForEach(rows) { TableRow($0) }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .task { tableShown = true }
        .onDisappear { tableShown = false }
        .contextMenu(forSelectionType: String.self) { ids in
            BookActionsMenu(bookIDs: rows.map(\.id).filter(ids.contains))
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first, let row = rows.first(where: { $0.id == id }) else { return }
            Task { await state.openItem(row.item) }
        }
        .accessibilityLabel("Books")
    }
}

/// The render status of a book in the Studio; for a book listed from Apple Books, where it stands
/// ("Preparing…", "Downloading from iCloud…", "In iCloud", "Protected", …).
private struct StatusCell: View {
    var row: LibraryRow
    var step: ImportStep?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let step {
                HStack(spacing: 5) {
                    if case .failed = step {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.orange)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    Text(step.title).lineLimit(1)
                }
                .font(.system(size: 11))
                .help(step.title)
            } else if let status = row.status {
                LibraryStatusChip(status: status)
            } else if let note = row.item.availability?.note {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text("In Apple Books").font(.system(size: 11)).foregroundStyle(.secondary)
                    .help("Not imported yet: opening it imports it (a second or two)")
            }
            if row.book != nil, row.item.availability == .missing {
                Text(Availability.missing.note ?? "").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

/// "5 / 12" with a small bar (orange when chapters need attention).
private struct ChaptersCell: View {
    var row: LibraryRow

    var body: some View {
        let included = row.includedCount
        HStack(spacing: 7) {
            Text(included > 0 ? "\(row.renderedCount) / \(included)" : "—")
                .monospacedDigit()
                .frame(width: 44, alignment: .leading)
            if included > 0 {
                ProgressBar(fraction: Double(row.renderedCount) / Double(included), color: barColor, height: 4)
                    .frame(width: 54)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(included > 0 ? "\(row.renderedCount) of \(included) chapters rendered" : "No chapters")
    }

    private var barColor: Color {
        if case .attention = row.status { return Tint.orange }
        return Tint.green
    }
}

// MARK: - Add to Render Queue

/// The sheet behind "Add to Render Queue…": which chapters (not yet rendered, or all included), each book's style,
/// and where the renders land in the queue. A row starts from its book's own style (`AppState.bookStyle`) and also
/// offers its starred takes and the sheet's shared custom style; picking changes no book's style. Sends one render
/// per book with its sections spelled out.
public struct AddToQueueSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var bookIDs: [String]

    public init(bookIDs: [String]) {
        self.bookIDs = bookIDs
    }

    @State private var scope: QueueScope = .notRendered
    /// Per book: the style picked for its row (unpicked rows keep the book's own).
    @State private var picks: [String: QueuePick] = [:]
    /// The shared custom style, once edited. It starts from no book's.
    @State private var custom: StyleSettings?
    @State private var advancedExpanded = false
    @State private var adding = false

    public var body: some View {
        let entries = bookIDs.compactMap { state.book(id: $0) }.map {
            Entry(book: $0, plan: plan(for: $0), row: state.queuePickRow($0.id))
        }
        let books = entries.map(\.book)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(books.count == 1 ? "Add “\(books[0].title)” to the Render Queue" : "Add \(books.count) Books to the Render Queue")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                Text("Each book becomes one render. They run one after another, after what is already queued.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(20)
            VStack(alignment: .leading, spacing: 6) {
                Text("Chapters").font(.system(size: 12, weight: .semibold))
                Picker("Chapters", selection: $scope) {
                    ForEach(QueueScope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(scope == .notRendered ? "Included chapters without a chapter file. Chapters already in a render are left out."
                                           : "Every chapter the Chapters tab includes; rendered ones are replaced. Chapters already in a render are left out.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { bookRow($0) }
                    if entries.contains(where: { !$0.plan.sections.isEmpty && pick($0) == .custom }) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Custom style").font(.system(size: 12, weight: .semibold))
                            StyleControls(settings: customBinding, voices: state.voices, palette: state.palette,
                                          advancedExpanded: $advancedExpanded)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.04)))
                    }
                }
                .padding(20)
            }
            .frame(minHeight: 160, maxHeight: 420)
            Divider()
            footer(entries)
                .padding(20)
        }
        .frame(width: 640)
    }

    private struct Plan {
        var sections: [BookSection]
        var words: Int { sections.reduce(0) { $0 + $1.words } }
        var audioS: Double { sections.reduce(0) { $0 + $1.estimatedAudioS } }
    }

    private struct Entry: Identifiable {
        var book: Book
        var plan: Plan
        var row: QueuePickRow
        var id: String { book.id }
    }

    private func plan(for book: Book) -> Plan {
        let ids = Set(LibraryQueuePlan.sections(for: book, scope: scope))
        return Plan(sections: book.sections.filter { ids.contains($0.id) })
    }

    private func pick(_ entry: Entry) -> QueuePick { entry.row.pick(picks[entry.id]) }

    private var customSettings: StyleSettings {
        custom ?? .defaults(voice: state.prefs?.defaultVoice ?? StyleSettings.defaultVoice)
    }

    private var customBinding: Binding<StyleSettings> {
        Binding(get: { customSettings }, set: { custom = $0 })
    }

    private func bookRow(_ entry: Entry) -> some View {
        let (book, plan, row) = (entry.book, entry.plan, entry.row)
        return HStack(alignment: .center, spacing: 12) {
            BookCover(title: book.title, image: state.covers[book.id], width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if plan.sections.isEmpty {
                    Text("Nothing to render: all rendered or already queued")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("\(plan.sections.count) chapter\(plan.sections.count == 1 ? "" : "s") · \(Format.count(plan.words)) words · ≈ \(Format.duration(plan.audioS))")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !plan.sections.isEmpty && !row.isKnown && state.styleReadFailed(book.id) {
                UnknownStyleLine(bookID: book.id)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(width: 240, alignment: .trailing)
            } else {
                Picker("Style", selection: Binding(get: { pick(entry) }, set: { picks[book.id] = $0 })) {
                    if row.offersOwn {
                        Text(row.ownTitle).tag(QueuePick.book)
                    }
                    ForEach(row.takeChoices) { take in
                        Text("\(take.favorite ? "★ " : "")\(take.displayName) · \(take.styleLine)").tag(QueuePick.take(take.id))
                    }
                    Divider()
                    Text("Custom style").tag(QueuePick.custom)
                }
                .labelsHidden()
                .fixedSize()
                .frame(width: 240, alignment: .trailing)
                .disabled(plan.sections.isEmpty || !row.isKnown)
                .help("The book's own style, a take you starred, or the custom style below")
            }
        }
        .opacity(plan.sections.isEmpty ? 0.6 : 1)
    }

    private func footer(_ entries: [Entry]) -> some View {
        let chosen = entries.filter { !$0.plan.sections.isEmpty }
        let renders = chosen.map(\.plan)
        let waiting = chosen.contains { !$0.row.isKnown }
        let words = renders.reduce(0) { $0 + $1.words }
        let audio = renders.reduce(0) { $0 + $1.audioS }
        // LLM time only for the books whose style has cues.
        let cueWords = chosen.filter { $0.row.settings(pick($0), custom: customSettings).usesLLM(palette: state.palette) }
            .reduce(0) { $0 + $1.plan.words }
        let placement = QueuePlacement.estimate(queue: state.liveQueue, words: words,
                                                extraS: Double(cueWords) / RenderEstimate.enrichWordsPerMinute * 60,
                                                now: state.now.timeIntervalSince1970)
        return VStack(alignment: .leading, spacing: 10) {
            if renders.isEmpty {
                Text("Nothing to add with these chapters.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(renders.count) render\(renders.count == 1 ? "" : "s") · \(renders.reduce(0) { $0 + $1.sections.count }) chapters · \(Format.count(words)) words · ≈ \(Format.duration(audio)) of audio")
                        .font(.system(size: 12, weight: .medium))
                    Text(!waiting ? placement.text(now: state.now)
                         : chosen.contains { !$0.row.isKnown && state.styleReadFailed($0.row.bookID) }
                         ? "Couldn't read every book's last style." : "Reading the books' styles…")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(adding ? "Adding…" : "Add to Queue") { add(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(renders.isEmpty || waiting || adding || !state.serviceUp)
            }
        }
    }

    private func add(_ chosen: [Entry]) {
        let requests = chosen.map {
            pick($0).request(bookID: $0.id, sections: $0.plan.sections.map(\.id), style: $0.row.style, custom: customSettings)
        }
        adding = true
        Task {
            await state.queueRenders(requests)
            adding = false
            dismiss()
        }
    }
}

#Preview("Library") {
    let state = PreviewData.appState()
    state.page = .library
    return LibraryView(importAction: {}).environment(state).frame(width: 1028, height: 640)
}
