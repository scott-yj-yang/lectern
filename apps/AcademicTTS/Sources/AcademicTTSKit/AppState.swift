import AppKit
import Foundation
import Observation

public enum StudioTab: String, CaseIterable, Identifiable, Sendable {
    case chapters = "Chapters", tune = "Tune", render = "Render"
    public var id: String { rawValue }
}

/// How the Tune screen shows a take's text.
public enum TextMode: String, CaseIterable, Identifiable, Sendable {
    case cues = "With cues", plain = "Plain text", changes = "Changes"
    public var id: String { rawValue }
}

/// The Tune inspector's two tabs.
public enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case style = "Style", takes = "Takes"
    public var id: String { rawValue }
}

/// Render's style source: a take's settings, or your own.
public enum RenderStyleChoice: String, CaseIterable, Identifiable, Sendable {
    case fromTake = "From a take", custom = "Custom"
    public var id: String { rawValue }
}

/// What a book's Render tab shows.
public enum RenderPage: Equatable, Sendable {
    /// The running render's progress while one runs, the setup page otherwise.
    case automatic
    case setup
    /// One render's progress or report (finished ones too).
    case progress(jobID: String)
}

/// Which passages the takes library lists.
public enum TakesFilter: String, CaseIterable, Identifiable, Sendable {
    case thisPassage = "This passage", all = "All passages"
    public var id: String { rawValue }
}

/// Everything the panel and the Studio window show; owned by the App. Live updates come from
/// `EventStream`; actions call `APIClient` and fold the answers back in.
@MainActor @Observable
public final class AppState {
    public private(set) var client: APIClient

    // Service
    public var status: StudioStatus?
    public var connection: ConnectionState = .connecting
    /// Shown while one of our own actions runs ("Starting service…").
    public var actionNote: String?
    /// Last error worth showing (cleared by the banner's close button or the next success).
    public var alert: String?

    // Library
    public var books: [Book] = []
    public var selectedBookID: String?
    /// Home is showing (the Studio opens on it); otherwise the selected book's tab.
    public var showsHome = true
    public var tab: StudioTab = .chapters
    public var importing = false
    /// The book list has been read from the service at least once since it was reachable (Home
    /// shows "loading" rather than the first-launch page until then).
    public internal(set) var libraryLoaded = false
    public var covers: [String: NSImage] = [:]
    public var sectionTexts: [String: SectionText] = [:]
    public var selectedSectionID: String?

    // Tune
    public var takes: [String: [Take]] = [:]
    public var selectedTakeID: String?
    /// The two takes you chose to compare (A and B, same passage).
    public var comparison = TakeComparison()
    public var inspectorTab: InspectorTab = .style
    public var takesFilter: TakesFilter = .thisPassage
    public var favoritesOnly = false
    public var passages: [String: Passage] = [:]
    public var draft: StyleSettings = .defaults()
    public var tuneAdvancedExpanded = false
    public var textMode: TextMode = .cues
    public var palette: Palette?
    public var voices: [Voice] = []

    // Render
    public var renderDraft: StyleSettings = .defaults()
    public var renderFromTake: String?
    public var renderStyle: RenderStyleChoice = .custom
    public var renderAdvancedExpanded = false
    /// Per book: the sections chosen on Render (defaults until you change them, and again after
    /// you start a render).
    public var renderSelections: [String: SectionSelection] = [:]
    /// Per book: what its Render tab shows (`.automatic` when not set).
    public var renderPages: [String: RenderPage] = [:]

    // Jobs and settings
    public var jobs: [String: JobSummary] = [:]
    public var prefs: StudioPrefs?

    public let player = AudioPlayer()

    /// Demo and snapshots: the time relative dates are shown against ("Today 9:37 PM").
    public var fixedNow: Date?
    public var now: Date { fixedNow ?? Date() }

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var loadedStudioData = false
    @ObservationIgnored private var studioDataTask: Task<Void, Never>?
    @ObservationIgnored private var audioFiles: [String: URL] = [:]
    @ObservationIgnored private let isPreview: Bool

    public init(client: APIClient = APIClient(), preview: Bool = false) {
        self.client = client
        self.isPreview = preview
    }

    // MARK: - Live updates

    public func start() {
        guard !isPreview, streamTask == nil else { return }
        let stream = EventStream(client: client).updates()
        streamTask = Task { [weak self] in
            for await update in stream {
                guard let self else { return }
                self.handle(update)
            }
        }
    }

    public func stop() {
        streamTask?.cancel()
        streamTask = nil
    }

    /// Points the app at another service URL (Settings) and reconnects.
    public func reconnect(baseURL: URL) {
        stop()
        client = APIClient(baseURL: baseURL)
        status = nil
        connection = .connecting
        loadedStudioData = false
        start()
    }

    func handle(_ update: StreamUpdate) {
        switch update {
        case .connection(let state):
            connection = state
            if case .unreachable = state {
                status = nil
                loadedStudioData = false  // reload books and jobs once it is back
            }
        case .problem(let message):
            if !connection.isReachable { connection = .polling }  // it answered
            if alert != message { alert = message }
        case .event(.status(let s)):
            if let old = status, s.service.uptimeS + 1 < old.service.uptimeS { loadedStudioData = false }  // restarted
            status = s
            if let job = s.job { merge(job) }
            if !s.isLegacy && !loadedStudioData && studioDataTask == nil {
                // Retried on every status until it succeeds (the service may still be starting).
                studioDataTask = Task {
                    loadedStudioData = await loadStudioData()
                    studioDataTask = nil
                }
            }
        case .event(.job(let job)):
            merge(job)
        }
    }

    public func merge(_ job: JobSummary) {
        let previous = jobs[job.id]
        jobs[job.id] = job
        if status?.job?.id == job.id { status?.job = job }
        if let previous, previous.status != job.status, !job.status.isActive, job.status != .unknown {
            Task { await jobFinished(job) }
        }
    }

    private func jobFinished(_ job: JobSummary) async {
        guard let bookID = job.bookId else { return }
        switch job.kind {
        case .take:
            await loadTakes(bookID: bookID)
            // Shown when it reads the passage still chosen (you may have picked another meanwhile).
            if job.status == .done, let take = takes(for: bookID).first(where: { $0.id == job.takeId }),
               passages[bookID].map({ $0.key == take.passage.key }) ?? true {
                selectTake(take)
            }
            if job.status == .failed { alert = job.message ?? "The take failed." }
        case .render:
            await reloadBook(id: bookID)  // its rendered chapters (the selection you may be editing stays)
            if job.status == .failed { alert = job.message ?? "The render failed." }
        default:
            break
        }
    }

    /// Books, palette, voices, Studio settings and jobs (once the Studio API answers). Returns
    /// whether the library loaded.
    @discardableResult
    public func loadStudioData() async -> Bool {
        async let booksTask: Bool = refreshBooks()
        async let paletteTask = try? client.palette()
        async let voicesTask = try? client.voices()
        async let prefsTask = try? client.prefs()
        async let jobsTask = try? client.jobs()
        let loaded = await booksTask
        if let p = await paletteTask { palette = p }
        if let v = await voicesTask { voices = v }
        if let p = await prefsTask {
            prefs = p
            if draft.voice != p.defaultVoice && draft == .defaults() {
                draft.voice = p.defaultVoice
                renderDraft.voice = p.defaultVoice
            }
        }
        for job in await jobsTask ?? [] where jobs[job.id] == nil { jobs[job.id] = job }
        return loaded
    }

    public func refreshStatus() async {
        do {
            let s = try await client.status()
            handle(.event(.status(s)))
            if !connection.isReachable { connection = .polling }
        } catch {
            report(error)
        }
    }

    // MARK: - Derived

    public var selectedBook: Book? { books.first { $0.id == selectedBookID } }

    public var serviceUp: Bool { connection.isReachable && status?.service.up == true }

    /// The job the panel shows: the service's active job, else the newest unfinished one.
    public var currentJob: JobSummary? {
        if let job = status?.job { return jobs[job.id] ?? job }
        return jobs.values.filter { $0.status.isActive }.max { $0.createdAt < $1.createdAt }
    }

    public func takes(for bookID: String?) -> [Take] {
        guard let bookID else { return [] }
        return takes[bookID] ?? []
    }

    public var selectedTake: Take? {
        takes(for: selectedBookID).first { $0.id == selectedTakeID }
    }

    /// The take the Tune text shows: the selected one when it reads the current passage, else
    /// the newest take of the current passage; nil when that passage has no takes yet.
    public func shownTake(bookID: String) -> Take? {
        let all = takes(for: bookID)
        guard let key = passages[bookID]?.key else {
            return all.first { $0.id == selectedTakeID } ?? all.first(where: \.isPlayable)
        }
        if let selected = all.first(where: { $0.id == selectedTakeID }), selected.passage.key == key { return selected }
        let ofPassage = all.filter { $0.passage.key == key }
        return ofPassage.first(where: \.isPlayable) ?? ofPassage.first
    }

    /// The takes on the A and B sides, when both are listed and playable.
    public func comparedTakes(bookID: String?) -> (a: Take, b: Take)? {
        let all = takes(for: bookID)
        guard let a = all.first(where: { $0.id == comparison.a && $0.isPlayable }),
              let b = all.first(where: { $0.id == comparison.b && $0.isPlayable }) else { return nil }
        return (a, b)
    }

    public func activeTakeJob(bookID: String?) -> JobSummary? {
        jobs.values.filter { $0.kind == .take && $0.bookId == bookID && $0.status.isActive }
            .max { $0.createdAt < $1.createdAt }
    }

    /// The book's running render (one under way before one queued behind it), else its most
    /// recent one.
    public func renderJob(bookID: String?) -> JobSummary? {
        let renders = jobs.values.filter { $0.kind == .render && $0.bookId == bookID }
        func underWay(_ j: JobSummary) -> Int { j.status == .queued ? 0 : 1 }
        return renders.filter { $0.status.isActive }.max { (underWay($0), $0.createdAt) < (underWay($1), $1.createdAt) }
            ?? renders.max { $0.createdAt < $1.createdAt }
    }

    public func book(id: String?) -> Book? { books.first { $0.id == id } }

    public var nextTakeNumber: Int { (takes(for: selectedBookID).map(\.number).max() ?? 0) + 1 }

    /// The number of the take a job is generating (the service lists it while it runs).
    public func takeNumber(for job: JobSummary) -> Int {
        takes(for: job.bookId).first { $0.id == job.takeId }?.number ?? nextTakeNumber
    }

    /// The take a job is generating, if the service already lists it.
    public func take(for job: JobSummary) -> Take? {
        takes(for: job.bookId).first { $0.id == job.takeId }
    }

    // MARK: - Library

    @discardableResult
    public func refreshBooks() async -> Bool {
        do {
            books = try await client.books()
            libraryLoaded = true
            if selectedBookID == nil || book(id: selectedBookID) == nil { selectedBookID = books.first?.id }
            for b in books where b.hasCover && covers[b.id] == nil { Task { await loadCover(bookID: b.id) } }
            if let id = selectedBookID { await selectBook(id) }
            return true
        } catch {
            report(error)
            return false
        }
    }

    public func goHome() { showsHome = true }

    /// Opens a book on a tab (Home, the sidebar, the Go menu); nil keeps the current tab.
    public func open(bookID: String, tab: StudioTab? = nil) async {
        showsHome = false
        if let tab { self.tab = tab }
        await selectBook(bookID)
    }

    /// The Go menu's ⌘1–3: that tab of the book open now (from Home: the one used last).
    public func open(tab: StudioTab) {
        guard let id = showsHome ? (HomeModel.recentBook(books: books, takes: takes, jobs: Array(jobs.values))?.id ?? selectedBookID)
                                 : selectedBookID else { return }
        Task { await open(bookID: id, tab: tab) }
    }

    /// Home's take rows: the take's book on Tune, the take shown.
    public func open(take: Take) async {
        await open(bookID: take.bookId, tab: .tune)
        if let fresh = takes(for: take.bookId).first(where: { $0.id == take.id }) { selectTake(fresh) } else { selectTake(take) }
    }

    public func selectBook(_ id: String?) async {
        selectedBookID = id
        guard let id else { return }
        if selectedTakeID.map({ tid in takes(for: id).contains { $0.id == tid } }) != true { selectedTakeID = nil }
        async let detail: Void = reloadBook(id: id)
        async let takesLoad: Void = loadTakes(bookID: id)
        _ = await (detail, takesLoad)
        if passages[id] == nil {
            if let take = selectedTake ?? takes(for: id).first {
                passages[id] = take.passage
            } else if let suggestion = try? await client.passages(bookID: id, mode: .suggest).first {
                passages[id] = suggestion
            }
        }
    }

    public func reloadBook(id: String) async {
        do {
            let fresh = try await client.book(id: id)
            replace(fresh)
        } catch {
            report(error)
        }
    }

    private func replace(_ book: Book) {
        if let i = books.firstIndex(where: { $0.id == book.id }) { books[i] = book } else { books.append(book) }
    }

    public func loadCover(bookID: String) async {
        guard let data = try? await client.coverData(bookID: bookID), let image = NSImage(data: data) else { return }
        covers[bookID] = image
    }

    public func importBook(at url: URL) async {
        let ext = url.pathExtension.lowercased()
        guard ext == "epub" || ext == "pdf" else {
            alert = "Only EPUB and PDF files can be imported."
            return
        }
        importing = true
        defer { importing = false }
        do {
            let book = try await client.importBook(path: url.path)
            replace(book)
            if book.hasCover { await loadCover(bookID: book.id) }
            await open(bookID: book.id, tab: .chapters)
        } catch {
            report(error)
        }
    }

    public func deleteBook(_ id: String) async {
        do {
            try await client.deleteBook(id: id)
            books.removeAll { $0.id == id }
            takes[id] = nil
            renderSelections[id] = nil
            if selectedBookID == id {
                selectedBookID = books.first?.id
                showsHome = true
            }
        } catch {
            report(error)
        }
    }

    public func setIncluded(_ section: BookSection, _ include: Bool) async {
        guard let bookID = selectedBookID, let bi = books.firstIndex(where: { $0.id == bookID }),
              let si = books[bi].sections.firstIndex(where: { $0.id == section.id }) else { return }
        books[bi].sections[si].include = include  // optimistic
        do {
            replace(try await client.setIncluded(bookID: bookID, [section.id: include]))
        } catch {
            books[bi].sections[si].include = !include
            report(error)
        }
    }

    public func sectionText(bookID: String, sectionID: String) -> SectionText? {
        sectionTexts["\(bookID)/\(sectionID)"]
    }

    public func loadSection(bookID: String, sectionID: String) async {
        guard !isPreview, sectionText(bookID: bookID, sectionID: sectionID) == nil else { return }
        do {
            sectionTexts["\(bookID)/\(sectionID)"] = try await client.section(bookID: bookID, sectionID: sectionID)
        } catch {
            report(error)
        }
    }

    // MARK: - Tune

    public func loadTakes(bookID: String) async {
        do {
            let list = try await client.takes(bookID: bookID).sorted { $0.number > $1.number }
            takes[bookID] = list
            if bookID == selectedBookID {
                if selectedTakeID == nil { selectedTakeID = list.first { $0.isPlayable }?.id }
                for id in [comparison.a, comparison.b].compactMap({ $0 }) where !list.contains(where: { $0.id == id }) {
                    comparison.remove(id)
                }
            }
        } catch {
            report(error)
        }
    }

    /// Takes of every book (Home's recent takes); books already loaded are skipped.
    public func loadAllTakes() async {
        guard !isPreview else { return }
        for book in books where takes[book.id] == nil { await loadTakes(bookID: book.id) }
    }

    /// Shows a take's text and makes its passage the one the next take reads.
    public func selectTake(_ take: Take) {
        selectedTakeID = take.id
        passages[take.bookId] = take.passage
    }

    public func surpriseMe() async {
        guard let id = selectedBookID else { return }
        do {
            if let p = try await client.passages(bookID: id, mode: .random).first { passages[id] = p }
        } catch {
            report(error)
        }
    }

    public func generateTake() async {
        guard let bookID = selectedBookID, let passage = passages[bookID] else { return }
        do {
            merge(try await client.createTake(bookID: bookID, passage: passage, settings: draft))
        } catch {
            report(error)
        }
    }

    public func setFavorite(_ take: Take, _ favorite: Bool) async {
        update(take) { $0.favorite = favorite }  // optimistic
        do {
            replace(try await client.setFavorite(takeID: take.id, favorite))
        } catch {
            update(take) { $0.favorite = take.favorite }
            report(error)
        }
    }

    /// Names a take; empty gives it back its "Take N" label.
    public func renameTake(_ take: Take, to name: String?) async {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = trimmed?.isEmpty == false ? trimmed : nil
        update(take) { $0.name = newName }  // optimistic
        do {
            replace(try await client.renameTake(takeID: take.id, name: newName))
        } catch {
            update(take) { $0.name = take.name }
            report(error)
        }
    }

    /// Removes a take and its audio (after you confirmed).
    public func deleteTake(_ take: Take) async {
        do {
            try await client.deleteTake(takeID: take.id)
        } catch {
            report(error)
            return
        }
        takes[take.bookId]?.removeAll { $0.id == take.id }
        comparison.remove(take.id)
        if renderFromTake == take.id { renderFromTake = nil }
        if player.takeID == take.id { player.stop() }
        if selectedTakeID == take.id { selectedTakeID = nil }
        if let file = audioFiles.removeValue(forKey: take.id) { try? FileManager.default.removeItem(at: file) }
    }

    private func update(_ take: Take, _ change: (inout Take) -> Void) {
        guard let i = takes[take.bookId]?.firstIndex(where: { $0.id == take.id }) else { return }
        change(&takes[take.bookId]![i])
    }

    private func replace(_ take: Take) {
        guard let i = takes[take.bookId]?.firstIndex(where: { $0.id == take.id }) else { return }
        takes[take.bookId]?[i] = take
    }

    // MARK: - A/B

    /// Adds a take to the comparison or takes it out (`TakeComparison.toggle`).
    public func toggleCompare(_ take: Take) {
        comparison.toggle(take)
        prefetchComparison()
    }

    public func setCompare(_ take: Take, as side: ABSide) {
        comparison.set(take, as: side)
        prefetchComparison()
    }

    /// Plays side A or B at the same place in the text as the take playing now (same word when
    /// both have word timings); keeps playing or paused as it was.
    public func switchAB(to side: ABSide) async {
        guard let id = comparison.id(for: side),
              let target = takes(for: selectedBookID).first(where: { $0.id == id }), target.isPlayable,
              player.takeID != target.id else { return }
        let source = player.takeID.flatMap { current in takes(for: target.bookId).first { $0.id == current } }
        let sameText = source?.passage.key == target.passage.key
        let position = sameText ? source.map { ABMapping.time(in: target, from: $0, at: player.playbackTime()) } ?? 0 : 0
        await play(take: target, at: position, autoplay: player.isPlaying || source == nil || !sameText)
    }

    /// ⌘B: to the other side of the one playing (A when neither is).
    public func toggleABSide() async {
        let playing = player.takeID.flatMap { comparison.side(of: $0) }
        await switchAB(to: playing?.other ?? .a)
    }

    /// Downloads both compared takes so switching is instant.
    private func prefetchComparison() {
        guard !isPreview else { return }
        for id in [comparison.a, comparison.b].compactMap({ $0 }) where audioFiles[id] == nil {
            guard let take = takes(for: selectedBookID).first(where: { $0.id == id }), let path = take.audioUrl else { continue }
            Task {
                if let file = try? await client.downloadAudio(path: path) { audioFiles[id] = file }
            }
        }
    }

    /// Loads a take's settings into the inspector (for the next take).
    public func adoptSettings(of take: Take) {
        draft = take.settings
    }

    /// "Render the book with …": Render's style from this take (its settings also prefill Custom).
    public func useForWholeBook(_ take: Take) {
        renderDraft = take.settings
        renderFromTake = take.id
        renderStyle = .fromTake
        setRenderPage(.setup, bookID: take.bookId)
        tab = .render
    }

    // MARK: - Playback

    public func play(take: Take, at seconds: Double = 0, autoplay: Bool = true) async {
        guard let path = take.audioUrl else { return }
        selectTake(take)
        if isPreview {
            player.showPreview(take: take, at: seconds, playing: autoplay)
            return
        }
        do {
            let file: URL
            if let cached = audioFiles[take.id] { file = cached } else {
                file = try await client.downloadAudio(path: path)
                audioFiles[take.id] = file
            }
            player.load(file: file, item: .take(take.id), title: take.displayName, startAt: seconds, autoplay: autoplay, waveform: true)
        } catch {
            report(error)
        }
    }

    public func playChapter(bookID: String, chapter: ChapterProgress) async {
        await playChapter(bookID: bookID, sectionID: chapter.sectionId, title: chapter.title)
    }

    public func playChapter(bookID: String, sectionID: String, title: String) async {
        do {
            let file = try await client.downloadAudio(path: "/studio/books/\(bookID)/chapters/\(sectionID)/audio")
            player.load(file: file, item: .chapter(bookID: bookID, sectionID: sectionID), title: title)
        } catch {
            report(error)
        }
    }

    // MARK: - Jobs

    // MARK: - Render

    /// The sections chosen on Render for a book.
    public func renderSelection(for book: Book) -> SectionSelection {
        let order = book.sections.map(\.id)
        guard let chosen = renderSelections[book.id] else { return .defaults(for: book) }
        return chosen.order == order ? chosen : chosen.adapted(to: order)
    }

    public func changeRenderSelection(for book: Book, _ change: (inout SectionSelection) -> Void) {
        var selection = renderSelection(for: book)
        change(&selection)
        renderSelections[book.id] = selection
    }

    public func renderPage(bookID: String) -> RenderPage { renderPages[bookID] ?? .automatic }

    public func setRenderPage(_ page: RenderPage, bookID: String) { renderPages[bookID] = page }

    /// The render whose progress the Render tab shows (nil: the setup page).
    public func renderProgressJob(bookID: String) -> JobSummary? {
        switch renderPage(bookID: bookID) {
        case .automatic:
            guard let job = renderJob(bookID: bookID), job.status.isActive else { return nil }
            return job
        case .setup:
            return nil
        case .progress(let id):
            if let job = jobs[id], job.kind == .render, job.bookId == bookID { return job }
            return renderJob(bookID: bookID)
        }
    }

    /// The take Render's "From a take" uses: the one you chose, else the first choice (favorites
    /// first, then newest).
    public func renderTake(bookID: String) -> Take? {
        let choices = RenderPlan.takeChoices(takes(for: bookID))
        return choices.first { $0.id == renderFromTake } ?? choices.first
    }

    /// The style a render would use (nil: "From a take" without a take).
    public func renderSettings(bookID: String) -> StyleSettings? {
        renderStyle == .fromTake ? renderTake(bookID: bookID)?.settings : renderDraft
    }

    /// Starts (or queues) a render of the chosen sections, sending them explicitly.
    public func startRender(book: Book) async {
        let sections = renderSelection(for: book).ordered
        guard !sections.isEmpty else { return }
        do {
            let job: JobSummary
            switch renderStyle {
            case .fromTake:
                guard let take = renderTake(bookID: book.id) else { return }
                job = try await client.startRender(bookID: book.id, settings: nil, sections: sections, fromTake: take.id)
            case .custom:
                job = try await client.startRender(bookID: book.id, settings: renderDraft, sections: sections, fromTake: nil)
            }
            merge(job)
            renderSelections[book.id] = nil  // the next setup offers what is still not rendered
            setRenderPage(.automatic, bookID: book.id)
        } catch {
            report(error)
        }
    }

    public func pause(_ job: JobSummary) async { await control(job) { try await $0.pause(jobID: job.id) } }
    public func resume(_ job: JobSummary) async { await control(job) { try await $0.resume(jobID: job.id) } }
    public func cancel(_ job: JobSummary) async { await control(job) { try await $0.cancel(jobID: job.id) } }

    private func control(_ job: JobSummary, _ action: (APIClient) async throws -> JobSummary) async {
        do {
            merge(try await action(client))
        } catch {
            report(error)
        }
    }

    // MARK: - Models and service

    public func warmup() async {
        await withNote("Loading Drama 3… (about 15 s)") { try await $0.warmup() }
    }

    public func unloadModels() async {
        await withNote("Releasing memory…") { try await $0.unloadModels() }
    }

    public func setIdlePolicy(seconds: Int) async {
        status?.policy.idleUnloadS = seconds  // optimistic
        await withNote("Saving idle setting…") { try await $0.setIdlePolicy(seconds: seconds) }
    }

    public func updatePrefs(_ new: StudioPrefs) async {
        do {
            prefs = try await client.updatePrefs(new)
        } catch {
            report(error)
        }
    }

    public func runService(_ command: ServiceCommand) async {
        actionNote = command.progressNote
        defer { actionNote = nil }
        do {
            _ = try await ServiceControl.run(command)
            alert = nil
        } catch {
            report(error)
        }
        try? await Task.sleep(for: .seconds(command == .stop ? 0.5 : 2))
        await refreshStatus()
    }

    private func withNote(_ note: String, _ action: (APIClient) async throws -> Void) async {
        actionNote = note
        defer { actionNote = nil }
        do {
            try await action(client)
        } catch {
            report(error)
        }
        await refreshStatus()
    }

    // MARK: - Errors

    func report(_ error: any Error) {
        if error is CancellationError || isPreview { return }  // previews have no service
        if case APIClientError.unreachable(let why)? = error as? APIClientError {
            handle(.connection(.unreachable(why)))
            return
        }
        alert = message(error)
    }

    func message(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
