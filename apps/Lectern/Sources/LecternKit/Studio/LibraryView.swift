import AppKit
import SwiftUI

/// Library: every book in a table (cover, title and author, status, chapters rendered, audio,
/// last activity) with search, a status filter, sorting and multi-select; actions on the
/// selection (Add to Render Queue, Open, Show in Finder, Open in Books, Delete) and Import.
struct LibraryView: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void

    var body: some View {
        @Bindable var state = state
        let items = state.libraryInfo?.items ?? []
        let all = LibraryModel.rows(items: items, books: state.books, jobs: Array(state.jobs.values), queue: state.liveQueue,
                                    takes: state.takes, query: LibraryQuery(sort: state.libraryQuery.sort))
        let rows = LibraryModel.rows(items: items, books: state.books, jobs: Array(state.jobs.values), queue: state.liveQueue,
                                     takes: state.takes, query: state.libraryQuery)
        VStack(spacing: 0) {
            header(all: all, shown: rows)
            actionBar(rows)
            Divider()
            if all.isEmpty {
                ContentUnavailableView {
                    Label("No books yet", systemImage: "books.vertical")
                } description: {
                    Text("Import an EPUB or PDF; the Studio finds the chapters.")
                } actions: {
                    Button("Import…", action: importAction)
                }
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label("No books match", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Nothing in “\(state.libraryQuery.render.rawValue)”\(state.libraryQuery.search.isEmpty ? "" : " matches “\(state.libraryQuery.search)”").")
                } actions: {
                    Button("Show All Books") {
                        state.libraryQuery = LibraryQuery(sort: state.libraryQuery.sort)
                    }
                }
            } else {
                table(rows)
            }
        }
        .task(id: state.books.map(\.id)) { await state.loadAllTakes() }
    }

    // MARK: Header and actions

    private func header(all: [LibraryRow], shown: [LibraryRow]) -> some View {
        @Bindable var state = state
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Library").font(.system(size: 22, weight: .semibold))
                Text(countLine(all: all, shown: shown)).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Title or author", text: $state.libraryQuery.search)
                    .textFieldStyle(.plain)
                    .frame(width: 170)
                if !state.libraryQuery.search.isEmpty {
                    Button { state.libraryQuery.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
            Picker("Show", selection: $state.libraryQuery.render) {
                ForEach(LibraryFilter.allCases) { f in
                    Text("\(f.rawValue) (\(all.filter { f == .all || $0.status.map(f.includes) == true }.count))").tag(f)
                }
            }
            .fixedSize()
            .help("Show only books in this state")
            Picker("Sort", selection: $state.libraryQuery.sort) {
                ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private func countLine(all: [LibraryRow], shown: [LibraryRow]) -> String {
        var parts = ["\(all.count) book\(all.count == 1 ? "" : "s")"]
        let active = all.filter { $0.status.map(LibraryFilter.active.includes) == true }.count
        if active > 0 { parts.append("\(active) rendering or queued") }
        let attention = all.filter { $0.status.map(LibraryFilter.attention.includes) == true }.count
        if attention > 0 { parts.append("\(attention) need\(attention == 1 ? "s" : "") attention") }
        if shown.count != all.count { parts.append("\(shown.count) shown") }
        return parts.joined(separator: " · ")
    }

    private func actionBar(_ rows: [LibraryRow]) -> some View {
        let selected = rows.filter { state.librarySelection.contains($0.id) }.compactMap(\.book)
        let one = selected.count == 1 ? selected.first : nil
        return HStack(spacing: 8) {
            Button { state.requestQueue(bookIDs: selected.map(\.id)) } label: {
                Label("Add to Render Queue…", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .disabled(selected.isEmpty)
            .help("Queue a render of each selected book (one after another)")
            Menu {
                ForEach(StudioTab.allCases) { tab in
                    Button("Open on \(tab.rawValue)") { if let one { Task { await state.open(bookID: one.id, tab: tab) } } }
                }
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            .fixedSize()
            .disabled(one == nil)
            Button { if let one { BookFiles.reveal(one) } } label: { Label("Show in Finder", systemImage: "folder") }
                .disabled(one.flatMap(BookFiles.folder) == nil)
            Button { if let one { BookFiles.openInBooks(one) } } label: { Label("Open in Books", systemImage: "book") }
                .disabled(one.flatMap(BookFiles.m4b) == nil)
                .help("Available once the whole book has been rendered")
            Spacer()
            if !selected.isEmpty {
                Text("\(selected.count) selected").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Button(action: importAction) { Label("Import…", systemImage: "plus") }
            Button(role: .destructive) { state.requestDelete(bookIDs: selected.map(\.id)) } label: {
                Label("Delete…", systemImage: "trash")
            }
            .disabled(selected.isEmpty)
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    // MARK: Table

    private func table(_ rows: [LibraryRow]) -> some View {
        @Bindable var state = state
        return Table(rows, selection: $state.librarySelection) {
            TableColumn("") { row in
                BookCover(title: row.title, image: state.covers[row.id], width: 24).padding(.vertical, 3)
            }
            .width(30)
            TableColumn("Title") { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(row.author).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(min: 200, ideal: 300)
            TableColumn("Status") { row in if let status = row.status { LibraryStatusChip(status: status) } }
                .width(min: 150, ideal: 196)
            TableColumn("Chapters") { row in ChaptersCell(row: row) }
                .width(min: 100, ideal: 120)
            TableColumn("Audio") { row in
                if row.renderedAudioS > 0 {
                    Text(Format.duration(row.renderedAudioS)).monospacedDigit()
                        .help("Rendered so far (≈ \(Format.duration(row.estimatedAudioS)) when every included chapter is)")
                } else {
                    Text("≈ \(Format.duration(row.estimatedAudioS))").monospacedDigit().foregroundStyle(.secondary)
                        .help("Estimated length of the included chapters")
                }
            }
            .width(min: 80, ideal: 96)
            TableColumn("Last activity") { row in
                Text(Format.when(row.lastActivity, now: state.now)).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 110, ideal: 140)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { ids in
            BookActionsMenu(bookIDs: rows.map(\.id).filter(ids.contains))
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first, let book = state.book(id: id) else { return }
            Task { await state.open(bookID: id, tab: book.suggestedTab) }
        }
        .accessibilityLabel("Books")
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

/// The sheet behind "Add to Render Queue…": which chapters (not yet rendered, or all included),
/// each book's style (a starred take, newest by default, or one custom style), and where the
/// renders land in the queue. Sends one render per book with its sections spelled out.
public struct AddToQueueSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var bookIDs: [String]

    public init(bookIDs: [String]) {
        self.bookIDs = bookIDs
    }

    @State private var scope: QueueScope = .notRendered
    /// Per book: a take id, or `custom`.
    @State private var styles: [String: String] = [:]
    @State private var custom: StyleSettings?
    @State private var advancedExpanded = false
    @State private var adding = false

    static let custom = "custom"

    public var body: some View {
        let books = bookIDs.compactMap { state.book(id: $0) }
        let plans = books.map { plan(for: $0) }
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
                    ForEach(Array(zip(books, plans)), id: \.0.id) { book, plan in bookRow(book, plan: plan) }
                    if zip(books, plans).contains(where: { !$1.sections.isEmpty && style(for: $0) == Self.custom }) {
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
            footer(books: books, plans: plans)
                .padding(20)
        }
        .frame(width: 640)
        .onAppear { if custom == nil { custom = state.renderDraft } }
    }

    private struct Plan {
        var sections: [BookSection]
        var words: Int { sections.reduce(0) { $0 + $1.words } }
        var audioS: Double { sections.reduce(0) { $0 + $1.estimatedAudioS } }
    }

    private func plan(for book: Book) -> Plan {
        let ids = Set(LibraryQueuePlan.sections(for: book, scope: scope))
        return Plan(sections: book.sections.filter { ids.contains($0.id) })
    }

    private func style(for book: Book) -> String {
        if let chosen = styles[book.id] { return chosen }
        return LibraryQueuePlan.defaultTake(state.takes(for: book.id))?.id ?? Self.custom
    }

    private var customBinding: Binding<StyleSettings> {
        Binding(get: { custom ?? state.renderDraft }, set: { custom = $0 })
    }

    private func bookRow(_ book: Book, plan: Plan) -> some View {
        let starred = LibraryQueuePlan.starredTakes(state.takes(for: book.id))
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
            Picker("Style", selection: Binding(get: { style(for: book) }, set: { styles[book.id] = $0 })) {
                ForEach(starred) { take in
                    Text("★ \(take.displayName) · \(take.styleLine)").tag(take.id)
                }
                if !starred.isEmpty { Divider() }
                Text("Custom style").tag(Self.custom)
            }
            .labelsHidden()
            .fixedSize()
            .frame(width: 240, alignment: .trailing)
            .disabled(plan.sections.isEmpty)
            .help(starred.isEmpty ? "No starred takes for this book: star one in Tune, or use the custom style below"
                                  : "The style of a take you starred (newest first)")
        }
        .opacity(plan.sections.isEmpty ? 0.6 : 1)
    }

    private func footer(books: [Book], plans: [Plan]) -> some View {
        let renders = plans.filter { !$0.sections.isEmpty }
        let words = renders.reduce(0) { $0 + $1.words }
        let audio = renders.reduce(0) { $0 + $1.audioS }
        let placement = QueuePlacement.estimate(queue: state.liveQueue, words: words,
                                                extraS: Double(words) / RenderEstimate.enrichWordsPerMinute * 60,
                                                now: state.now.timeIntervalSince1970)
        return VStack(alignment: .leading, spacing: 10) {
            if renders.isEmpty {
                Text("Nothing to add with these chapters.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(renders.count) render\(renders.count == 1 ? "" : "s") · \(renders.reduce(0) { $0 + $1.sections.count }) chapters · \(Format.count(words)) words · ≈ \(Format.duration(audio)) of audio")
                        .font(.system(size: 12, weight: .medium))
                    Text(placement.text(now: state.now))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(adding ? "Adding…" : "Add to Queue") { add(books: books, plans: plans) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(renders.isEmpty || adding || !state.serviceUp)
            }
        }
    }

    private func add(books: [Book], plans: [Plan]) {
        let requests: [RenderRequest] = zip(books, plans).compactMap { book, plan in
            guard !plan.sections.isEmpty else { return nil }
            let chosen = style(for: book)
            let ids = plan.sections.map(\.id)
            if chosen == Self.custom { return RenderRequest(bookID: book.id, sections: ids, settings: custom ?? state.renderDraft, fromTake: nil) }
            return RenderRequest(bookID: book.id, sections: ids, settings: nil, fromTake: chosen)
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
