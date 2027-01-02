import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Home: where the Studio opens. The service at a glance, the book to continue with its next
/// steps, every book, an import drop zone while there is none, and what happened lately (the running job, recent
/// takes and renders). Every card is a button (keyboard and VoiceOver).
package struct HomeView: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void

    package init(importAction: @escaping () -> Void) { self.importAction = importAction }

    package var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ServiceStrip()
                if state.books.isEmpty {
                    emptyLibrary
                } else {
                    if let book = recentBook { ContinueCard(book: book) }
                    HStack(alignment: .top, spacing: 22) {
                        HomeLibraryGrid()
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        ActivityPanel()
                            .frame(width: 290)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
            .frame(maxWidth: 1180, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .task(id: state.books.map(\.id)) { await state.loadAllTakes() }  // again once the library arrives
    }

    /// No books listed: why, and what to do (the first-launch page only once the library is known
    /// to be empty).
    @ViewBuilder private var emptyLibrary: some View {
        if state.connection == .connecting || (state.serviceUp && !state.libraryLoaded && state.status?.isLegacy != true) {
            HomeNotice(icon: nil, title: state.connection == .connecting ? "Connecting to the service…" : "Loading your library…",
                       text: state.isRemote ? "The Lectern service on the Studio keeps your books, takes and renders."
                                            : "The Lectern service on this Mac keeps your books, takes and renders.")
        } else if state.connectionProblem != nil {
            ServiceDownPage()   // it runs, and refuses: why, and what helps
        } else if !state.serviceUp {
            HomeNotice(icon: state.isRemote ? "network.slash" : "power.circle", title: state.serviceDownTitle,
                       text: state.serviceDownDetail(here: "The Studio talks to the Lectern service on this Mac; your books, takes and renders are kept there.")) {
                VStack(spacing: 10) {
                    ServiceDownButton().buttonStyle(PrimaryActionStyle())
                    ServiceFailureLine().frame(maxWidth: 420)
                }
            }
        } else if state.status?.isLegacy == true {
            HomeNotice(icon: "arrow.triangle.2.circlepath", title: "The Studio needs Lectern 0.2",
                       text: state.outdatedServiceText)
        } else {
            FirstImport(importAction: importAction)
        }
    }

    private var recentBook: Book? {
        HomeModel.recentBook(books: state.books, takes: state.takes, jobs: Array(state.jobs.values))
    }
}

/// "HEADING" over a Home section.
private struct HomeHeading: View {
    var title: String
    var detail: String = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Service

/// "● Drama 3 loaded · 72.7 GB   ○ LLM not loaded   Zotero has priority · idle"
private struct ServiceStrip: View {
    @Environment(AppState.self) private var state

    var body: some View {
        // Without books the page under it has the same button, and says there why it didn't work.
        let saysWhy = !state.connection.isReachable && !state.books.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            pills(offersLog: saysWhy)
            if saysWhy { ServiceFailureLine() }
        }
    }

    private func pills(offersLog: Bool) -> some View {
        FlowLayout(spacing: 8, lineSpacing: 6) {   // a small window has no room for them in one line
            if let s = state.status, state.serviceUp {
                pill(dot: s.models.loaded.isEmpty ? .gray : Tint.green, icon: "waveform",
                     s.models.loaded.isEmpty ? "Drama 3 not loaded" : "Drama 3 loaded · \(Format.gb(s.residentGb))",
                     help: s.models.loaded.isEmpty ? "Loads when a take, a render or Zotero needs it" : "In memory now")
                pill(dot: s.llm.loaded ? Tint.purple : .gray, icon: "sparkles",
                     s.llm.loaded ? "LLM loaded" : (s.llm.reachable ? "LLM not loaded" : "LM Studio not running"),
                     help: "The LLM adds cues; it loads only while adding them, never together with Drama 3")
                pill(dot: s.zotero.active ? Tint.orange : Tint.green, icon: "book.pages",
                     "Zotero has priority · \(s.zotero.active ? "reading now" : zoteroIdle(s.zotero))",
                     help: "Book work pauses while you read in Zotero and resumes after a quiet minute")
                if let job = state.currentJob, let stands = JobText.stands(job, held: state.liveQueue.held) {
                    pill(dot: Tint.orange, icon: "pause.circle", "\(job.kind.shortTitle) \(Format.percent(job.progress)) · \(stands)",
                         help: job.displayTitle)
                } else if let job = state.currentJob, job.status.isActive {
                    pill(dot: Tint.blue, icon: job.kind == .take ? "text.badge.plus" : (job.kind == .align ? "text.word.spacing" : (job.kind == .voices ? "person.wave.2" : "books.vertical")),
                         "\(job.kind.shortTitle) \(Format.percent(job.progress))",
                         help: job.current ?? job.displayTitle)
                }
            } else {
                pill(dot: Tint.red, icon: "power",
                     state.connection.isReachable ? "Service starting…" : state.serviceDownTitle,
                     help: state.isRemote ? "The Studio talks to the Lectern service on the Studio over Tailscale"
                                          : "The Studio talks to the Lectern service on this Mac")
                if !state.connection.isReachable { ServiceDownButton(offersLog: offersLog).buttonStyle(SecondaryActionStyle()) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Service")
    }

    private func zoteroIdle(_ z: ZoteroInfo) -> String {
        z.lastRequestSAgo.map { "idle, last \(Format.ago($0))" } ?? "idle"
    }

    private func pill(dot: Color, icon: String, _ text: String, help: String) -> some View {
        HStack(spacing: 6) {
            StatusDot(color: dot, size: 7)
            Image(systemName: icon).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(.primary.opacity(0.06)))
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

// MARK: - Continue

/// The book you used last: cover, title, status, progress, and the next steps.
private struct ContinueCard: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            BookCover(title: book.title, image: state.covers[book.id], width: 76)
            VStack(alignment: .leading, spacing: 7) {
                Text("CONTINUE").font(.system(size: 10.5, weight: .bold)).tracking(0.6).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).font(.system(size: 20, weight: .semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        Text(book.author).foregroundStyle(.secondary)
                        LibraryStatusChip(status: state.libraryStatus(of: book), compact: true)
                    }
                    .font(.system(size: 12.5))
                }
                progress
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Button { Task { await state.open(bookID: book.id, tab: .tune) } } label: {
                        Label("Tune", systemImage: "slider.horizontal.3")
                    }
                    .help("Try the voice and expressiveness on a short passage")
                    Button { Task { await state.open(bookID: book.id, tab: .render) } } label: {
                        Label("Render", systemImage: "waveform.badge.plus")
                    }
                    .help("Choose chapters and render them")
                    Button { Task { await state.open(bookID: book.id, tab: .chapters) } } label: {
                        Label("Chapters", systemImage: "list.bullet")
                    }
                    .help("What gets read")
                    if state.controls.finderActions, let url = outputURL {
                        Button { Finder.reveal(url) } label: { Label("Show in Finder", systemImage: "folder") }
                            .help(abbreviateHome(url.path))
                    }
                }
                .buttonStyle(SecondaryActionStyle(padding: 10))
                .padding(.top, 4)
            }
            Spacer(minLength: 12)
            facts
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Continue: \(book.title) by \(book.author)")
    }

    /// Chapters, words, audio, takes: the book at a glance.
    private var facts: some View {
        let takes = state.takes(for: book.id)
        let favorites = takes.filter(\.favorite).count
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
            if !book.sections.isEmpty {
                fact("Chapters", "\(book.includedSections.count) of \(book.sections.count) included")
            }
            fact("Words", Format.count(book.wordsIncluded))
            fact("Audio", "≈ \(Format.duration(book.estAudioS))")
            if !takes.isEmpty {
                fact("Takes", favorites > 0 ? "\(takes.count) · \(favorites) ★" : "\(takes.count)")
            }
        }
        .font(.system(size: 12))
        .padding(.top, 22)
        .frame(width: 200, alignment: .leading)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).monospacedDigit()
        }
    }

    @ViewBuilder private var progress: some View {
        if let job = state.renderJob(bookID: book.id), job.status.isActive {
            VStack(alignment: .leading, spacing: 4) {
                let queue = state.liveQueue
                ProgressBar(fraction: job.progress, color: job.status == .running ? Tint.blue : .gray, height: 6)
                    .frame(maxWidth: 420)
                let line = Text(HomeModel.renderLine(job, entry: queue.jobs.first { $0.id == job.id }, held: queue.held, rendered: book.renderedCount,
                                                     of: book.includedSections.count, now: state.now))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                if let resume = JobControl.resume(job, held: queue.held) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            line
                            ResumeButton(control: resume)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            line.fixedSize(horizontal: false, vertical: true)
                            ResumeButton(control: resume)
                        }
                    }
                } else {
                    line.lineLimit(2)
                }
            }
        } else if !book.includedSections.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ProgressBar(fraction: book.renderedFraction, color: Tint.green, height: 6).frame(maxWidth: 420)
                Text(chaptersLine).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        } else {
            Text(wordsLine(book)).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private var chaptersLine: String {
        var parts = ["\(book.renderedCount) of \(book.includedSections.count) chapters rendered"]
        if let take = state.takes(for: book.id).max(by: { $0.createdAt < $1.createdAt }) {
            parts.append("last take \(Format.when(take.createdAt, now: state.now))")
        }
        return parts.joined(separator: " · ")
    }

    private var outputURL: URL? {
        guard let path = book.output.m4b ?? book.output.folder else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
}

/// A centered notice on Home (loading, service down, service too old).
private struct HomeNotice<Actions: View>: View {
    var icon: String?
    var title: String
    var text: String
    @ViewBuilder var actions: Actions

    init(icon: String?, title: String, text: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.icon = icon
        self.title = title
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 10) {
            if let icon {
                Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.regular)
            }
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            actions.padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
        .accessibilityElement(children: .contain)
    }
}

/// No books yet: import is the one thing to do, and how the Studio works.
private struct FirstImport: View {
    var importAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Turn a book into an audiobook").font(.system(size: 22, weight: .semibold))
                Text("Everything stays on this Mac. Zotero keeps priority the whole time.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            ImportDropZone(importAction: importAction)
            HStack(alignment: .top, spacing: 14) {
                step(1, "Import", "doc.badge.plus",
                     "The Studio finds the chapters and leaves out front matter, tables and the license. You can change any of it on Chapters.")
                step(2, "Tune", "slider.horizontal.3",
                     "Try a voice and an expressiveness on a short passage. Name takes, star the good ones, compare two with A/B while the words light up.")
                step(3, "Render", "waveform",
                     "Choose the chapters and the style. Each chapter becomes an .m4a and the book an .m4b with chapter marks.")
            }
        }
    }

    private func step(_ n: Int, _ title: String, _ icon: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Text("\(n)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Tint.blue))
                Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
            }
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

func wordsLine(_ book: Book) -> String {
    var parts: [String] = []
    if !book.sections.isEmpty { parts.append("\(book.includedSections.count) chapters") }
    if book.wordsIncluded > 0 { parts.append("\(Format.count(book.wordsIncluded)) words") }
    if book.estAudioS > 0 { parts.append("≈ \(Format.duration(book.estAudioS))") }
    return parts.joined(separator: " · ")
}

// MARK: - Library

private struct HomeLibraryGrid: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeHeading(title: "Library", detail: state.books.isEmpty ? "" : "\(state.books.count) book\(state.books.count == 1 ? "" : "s")")
            if state.books.isEmpty {
                Text("Your books appear here.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(state.books.sorted { $0.addedAt > $1.addedAt }) { book in
                        BookCard(book: book)
                    }
                }
            }
        }
    }
}

private struct BookCard: View {
    @Environment(AppState.self) private var state
    var book: Book
    @State private var hovering = false

    var body: some View {
        Button { Task { await state.open(bookID: book.id, tab: book.suggestedTab) } } label: {
            HStack(alignment: .top, spacing: 12) {
                BookCover(title: book.title, image: state.covers[book.id], width: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(book.author).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 5) {
                        LibraryStatusChip(status: state.libraryStatus(of: book), compact: true)
                        Text(book.source.uppercased()).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.top, 1)
                    if !book.includedSections.isEmpty {
                        ProgressBar(fraction: book.renderedFraction, color: Tint.green, height: 4).padding(.top, 4)
                        Text("\(book.renderedCount) of \(book.includedSections.count) chapters rendered")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Text(wordsLine(book)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(hovering ? 1 : 0.8)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(hovering ? Tint.blue.opacity(0.5) : .primary.opacity(0.08), lineWidth: hovering ? 1 : 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open on \(book.suggestedTab.rawValue)")
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the book on \(book.suggestedTab.rawValue)")
        .contextMenu { BookActionsMenu(bookIDs: [book.id]) }
    }

    private var accessibilityText: String {
        var parts = ["\(book.title) by \(book.author)"]
        parts.append(state.libraryStatus(of: book).title)
        if !book.includedSections.isEmpty {
            parts.append("\(book.renderedCount) of \(book.includedSections.count) chapters rendered")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Import

/// The first launch's main action. The window takes the drop (`BookDrop`); this says that it can.
private struct ImportDropZone: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if state.importing {
                ProgressView().controlSize(.regular)
                Text("Importing… finding the chapters").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Image(systemName: "arrow.down.doc").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text(state.canImport ? "Drop an EPUB or PDF here" : AppState.importNeedsStudio)
                    .font(.system(size: 15, weight: .medium))
                Button("Choose a Book…", action: importAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .offersImport(state, help: "Choose an EPUB or PDF (⌘O)")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.canImport ? "Import a book: drop an EPUB or PDF, or choose a file" : AppState.importNeedsStudio)
    }
}

// MARK: - Activity

private struct ActivityPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeHeading(title: "Activity")
            if let job = state.currentJob, job.status.isActive { RunningJob(job: job) }
            let takes = HomeModel.recentTakes(state.takes, limit: 4)
            if !takes.isEmpty {
                Text("Recent takes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2)
                ForEach(takes) { take in RecentTakeRow(take: take) }
            }
            let renders = HomeModel.recentRenders(Array(state.jobs.values), limit: 3)
            if !renders.isEmpty {
                Text("Renders").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2)
                ForEach(renders) { job in RenderRow(job: job) }
            }
            if takes.isEmpty && renders.isEmpty && state.currentJob == nil {
                Text("Takes and renders show up here.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

/// The running job: phases, progress, what it is doing.
private struct RunningJob: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            show
            if let resume = JobControl.resume(job, held: state.liveQueue.held) { ResumeButton(control: resume) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.05)))
    }

    private var show: some View {
        Button {
            if job.kind == .voices {
                state.goVoices()
            } else if let id = job.bookId { Task { await state.open(bookID: id, tab: job.kind == .take ? .tune : (job.kind == .align ? .read : .render)) } }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(job.kind == .take || job.kind == .align ? job.kind.title : job.displayTitle).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(Format.percent(job.progress)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                }
                PhaseSteps(job: job)
                ProgressBar(fraction: job.progress, color: job.status == .running ? Tint.blue : .gray, height: 5)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show it")
        .accessibilityLabel("\(job.kind == .take || job.kind == .align || job.kind == .voices ? job.kind.title : "Render of \(job.displayTitle)"), \(Format.percent(job.progress)), \(detail)")
    }

    private var detail: String {
        if let stands = JobText.stands(job, held: state.liveQueue.held) { return stands }
        if job.status != .running { return PauseText.describe(job) }
        return [job.current, job.etaS.map(Format.eta)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct RecentTakeRow: View {
    @Environment(AppState.self) private var state
    var take: Take

    var body: some View {
        Button { Task { await state.open(take: take) } } label: {
            HStack(spacing: 8) {
                Image(systemName: take.favorite ? "star.fill" : "waveform")
                    .font(.system(size: 10))
                    .foregroundStyle(take.favorite ? Tint.orange : .secondary)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(take.displayName) · \(take.passage.title)").font(.system(size: 12)).lineLimit(1)
                    Text("\(StyleText.level(take.settings)) · \(Format.when(take.createdAt, now: state.now))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show it in Tune")
        .accessibilityLabel("\(take.displayName), \(take.passage.title), \(StyleText.level(take.settings)), \(Format.when(take.createdAt, now: state.now))")
    }
}

private struct RenderRow: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        Button {
            guard let id = job.bookId else { return }
            Task {
                await state.open(bookID: id, tab: .render)
                state.setRenderPage(job.status.isActive ? .automatic : .progress(jobID: job.id), bookID: id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 10.5)).foregroundStyle(color).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.displayTitle).font(.system(size: 12)).lineLimit(1)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show it in Render")
        .accessibilityLabel("Render of \(job.displayTitle), \(detail)")
    }

    private var icon: String {
        switch job.status {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        default: return "waveform"
        }
    }

    private var color: Color {
        switch job.status {
        case .done: return Tint.green
        case .failed: return Tint.red
        case .cancelled: return .secondary
        default: return Tint.blue
        }
    }

    private var detail: String {
        let chapters = job.chapters.count
        let count = chapters > 0 ? "\(chapters) chapter\(chapters == 1 ? "" : "s")" : ""
        switch job.status {
        case .done: return ["finished \(job.finishedAt.map { Format.when($0, now: state.now) } ?? "")", count].filter { !$0.isEmpty }.joined(separator: " · ")
        case .failed: return "failed · \(job.message ?? "see Render")"
        case .cancelled: return "cancelled at \(Format.percent(job.progress))"
        default: return [JobText.stands(job, held: state.liveQueue.held) ?? "", Format.percent(job.progress), count, Format.when(job.createdAt, now: state.now)].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
}

/// Reveals a file in Finder, or opens the nearest folder that exists.
enum Finder {
    @MainActor
    static func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        NSWorkspace.shared.open(folder)
    }
}

#Preview("Home") {
    HomeView(importAction: {})
        .environment(PreviewData.appState())
        .frame(width: 1020, height: 720)
}
