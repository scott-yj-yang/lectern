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
    public var tab: StudioTab = .chapters
    public var importing = false
    public var covers: [String: NSImage] = [:]
    public var sectionTexts: [String: SectionText] = [:]
    public var selectedSectionID: String?

    // Tune
    public var takes: [String: [Take]] = [:]
    public var selectedTakeID: String?
    /// The take A/B swaps to (the one played before the current one).
    public var abPartnerID: String?
    public var passages: [String: Passage] = [:]
    public var draft: StyleSettings = .defaults()
    public var textMode: TextMode = .cues
    public var palette: Palette?
    public var voices: [Voice] = []

    // Render
    public var renderDraft: StyleSettings = .defaults()
    public var renderFromTake: String?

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
            if job.status == .done, let takeID = job.takeId { selectedTakeID = takeID }
            if job.status == .failed { alert = job.message ?? "The take failed." }
        case .render:
            await reloadBook(id: bookID)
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

    public func activeTakeJob(bookID: String?) -> JobSummary? {
        jobs.values.filter { $0.kind == .take && $0.bookId == bookID && $0.status.isActive }
            .max { $0.createdAt < $1.createdAt }
    }

    /// The book's running render, else its most recent one.
    public func renderJob(bookID: String?) -> JobSummary? {
        let renders = jobs.values.filter { $0.kind == .render && $0.bookId == bookID }
        return renders.filter { $0.status.isActive }.max { $0.createdAt < $1.createdAt }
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
            if selectedBookID == nil || book(id: selectedBookID) == nil { selectedBookID = books.first?.id }
            for b in books where b.hasCover && covers[b.id] == nil { Task { await loadCover(bookID: b.id) } }
            if let id = selectedBookID { await selectBook(id) }
            return true
        } catch {
            report(error)
            return false
        }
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
            tab = .chapters
            await selectBook(book.id)
        } catch {
            report(error)
        }
    }

    public func deleteBook(_ id: String) async {
        do {
            try await client.deleteBook(id: id)
            books.removeAll { $0.id == id }
            takes[id] = nil
            if selectedBookID == id { selectedBookID = books.first?.id }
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
            takes[bookID] = try await client.takes(bookID: bookID).sorted { $0.number > $1.number }
            if selectedTakeID == nil { selectedTakeID = takes[bookID]?.first { $0.isPlayable }?.id }
        } catch {
            report(error)
        }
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
        do {
            let updated = try await client.setFavorite(takeID: take.id, favorite)
            if let i = takes[take.bookId]?.firstIndex(where: { $0.id == take.id }) { takes[take.bookId]?[i] = updated }
        } catch {
            report(error)
        }
    }

    /// Loads a take's settings into the inspector (for the next take).
    public func adoptSettings(of take: Take) {
        draft = take.settings
    }

    /// "Use Take N for the whole book →"
    public func useForWholeBook(_ take: Take) {
        renderDraft = take.settings
        renderFromTake = take.id
        tab = .render
    }

    // MARK: - Playback

    public func play(take: Take, at seconds: Double = 0) async {
        guard let path = take.audioUrl else { return }
        do {
            let file: URL
            if let cached = audioFiles[take.id] { file = cached } else {
                file = try await client.downloadAudio(path: path)
                audioFiles[take.id] = file
            }
            if let current = player.takeID, current != take.id { abPartnerID = current }
            selectedTakeID = take.id
            player.load(file: file, item: .take(take.id), title: "Take \(take.number)", startAt: seconds, waveform: true)
        } catch {
            report(error)
        }
    }

    /// A/B: switch to the partner take at the same place in the text.
    public func toggleAB() async {
        guard let current = selectedTake, let partnerID = abPartnerID,
              let partner = takes(for: current.bookId).first(where: { $0.id == partnerID }) else { return }
        let position = player.takeID == current.id ? ABMapping.time(in: partner, from: current, at: player.currentTime) : 0
        await play(take: partner, at: position)
        abPartnerID = current.id
    }

    public func playChapter(bookID: String, chapter: ChapterProgress) async {
        do {
            let file = try await client.downloadAudio(path: "/studio/books/\(bookID)/chapters/\(chapter.sectionId)/audio")
            player.load(file: file, item: .chapter(bookID: bookID, sectionID: chapter.sectionId), title: chapter.title)
        } catch {
            report(error)
        }
    }

    // MARK: - Jobs

    public func startRender() async {
        guard let bookID = selectedBookID else { return }
        do {
            merge(try await client.startRender(bookID: bookID, settings: renderDraft, sections: nil, fromTake: renderFromTake))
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
