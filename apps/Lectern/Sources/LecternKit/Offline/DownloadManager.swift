import Foundation
import Observation
import os

/// One queued download: a book (its stored copy, pages, section texts and cover) or one rendered chapter (its audio and
/// the reading that times it).
public enum DownloadJob: Codable, Equatable, Hashable, Sendable {
    case book(bookID: String)
    case chapter(bookID: String, sectionID: String)

    public var bookID: String {
        switch self {
        case .book(let bookID), .chapter(let bookID, _): bookID
        }
    }
}

/// A downloaded chapter, named for the word-timing follow-up.
public struct ChapterRef: Codable, Hashable, Sendable {
    public var bookID: String
    public var sectionID: String

    public init(bookID: String, sectionID: String) {
        self.bookID = bookID
        self.sectionID = sectionID
    }
}

/// `<store root>/queue.json`: the downloads not done yet, in order, the running one first, then the chapters waiting to
/// have their words timed (`aligns`; missing in a file saved before they existed). Written and read with plain JSON
/// coders (no snake case), here and in the tests alike: `encoded()` and `decoded(from:)`.
public struct DownloadQueueFile: Codable, Equatable, Sendable {
    public var jobs: [DownloadJob]
    public var aligns: [ChapterRef] = []

    public init(jobs: [DownloadJob], aligns: [ChapterRef] = []) {
        self.jobs = jobs
        self.aligns = aligns
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> DownloadQueueFile {
        try JSONDecoder().decode(DownloadQueueFile.self, from: data)
    }
}

extension DownloadQueueFile {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        jobs = try values.decode([DownloadJob].self, forKey: .jobs)
        aligns = try values.decodeIfPresent([ChapterRef].self, forKey: .aligns) ?? []
    }
}

public enum EPUBArchive {
    public struct ExtractFailed: Error, Equatable, LocalizedError {
        public let status: Int32
        public var errorDescription: String? { "The book's EPUB couldn't be unpacked." }
    }

    /// `/usr/bin/ditto -x -k zip folder`; throws when it exits non-zero.
    public static func extract(_ zip: URL, to folder: URL) throws {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw ExtractFailed(status: ditto.terminationStatus) }
    }
}

/// Why a download job failed, in the app's words.
enum DownloadFailure: Error, Equatable, LocalizedError {
    case notRendered, changed, notDownloaded, badName

    var errorDescription: String? {
        switch self {
        case .notRendered: "This chapter isn't rendered on the Studio."
        case .changed: "The chapter changed on the Studio while downloading; try again."
        case .notDownloaded: "This book isn't downloaded on this Mac."
        case .badName: "The Studio named this book or chapter in a way that can't be stored."
        }
    }
}

/// Downloads books and their rendered chapters into an `OfflineStore`, one job at a time, in the order asked. The queue
/// is kept in `queue.json`, so a quit or a lost connection resumes at the chapter it stopped at.
///
/// A chapter is never stored half from one render and half from another: its audio downloads to a staging name between
/// two reads of its reading, and is taken only when both name the same render (job id and length) and the file kept its
/// length; otherwise the chapter starts again, once. Its reading, then its audio, then the manifest are committed, so a
/// crash in between leaves a pair the store does not count as downloaded (`OfflineStore.chapterAudio`).
@MainActor @Observable
public final class DownloadManager {
    /// The jobs not done yet, in order; the running one stays first until it ends. Mirrored to `queue.json`.
    public private(set) var queue: [DownloadJob] = []
    public private(set) var current: DownloadJob?
    /// How far the running job is, 0…1.
    public private(set) var fraction: Double = 0
    /// Why the last job failed; cleared when downloading starts again.
    public private(set) var lastError: String?
    /// The downloaded chapters waiting to have their words timed, in order; the one being timed stays first until it
    /// ends. Mirrored to `queue.json`.
    public private(set) var aligns: [ChapterRef] = []
    /// Seconds between looks at a running align job.
    @ObservationIgnored public var alignPoll: Double = 10
    /// Looks at a running align job at most this many times (an hour at the default) before giving up on it.
    @ObservationIgnored public var alignPollLimit = 360
    @ObservationIgnored public var sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// Called with the book's id after each job that ended (stored or failed; not when cancelled or stopped).
    @ObservationIgnored public var onChange: (@MainActor (String) -> Void)?
    /// Called with what to show when a job failed, or downloads stopped on a refusal (no book or chapter named).
    @ObservationIgnored public var onFailure: (@MainActor (String) -> Void)?
    /// Seconds on a clock that only goes forward (tests set it): when a lost connection stopped the queue.
    @ObservationIgnored public var uptime: () -> Double = { ProcessInfo.processInfo.systemUptime }

    @ObservationIgnored public let store: OfflineStore
    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let chunk: Int64
    @ObservationIgnored private let extract: @Sendable (URL, URL) throws -> Void
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, any Error>?
    /// The running job's book was cancelled (its jobs are already out of the queue).
    @ObservationIgnored private var runningCancelled = false
    /// Books removed while one of their jobs ran: removed again once it stops, as it may have made a folder meanwhile.
    @ObservationIgnored private var removedWhileRunning: Set<String> = []
    /// Bumped whenever `fraction` starts over, so a progress report from before is dropped.
    @ObservationIgnored private var progressGeneration = 0
    @ObservationIgnored private var loadedQueueFile = false
    /// The align being asked for or waited on (it is `aligns.first`).
    @ObservationIgnored private var aligning: ChapterRef?
    @ObservationIgnored private var aligningTask: Task<AlignOutcome, any Error>?
    /// The running align's book was cancelled.
    @ObservationIgnored private var alignCancelled = false
    /// `stop()` was called: nothing more runs.
    @ObservationIgnored private var stopped = false
    /// `pause()` was called, and `resume()` not since: nothing runs, and downloads asked for wait in the queue.
    @ObservationIgnored private var paused = false
    /// The worker was told to stop (`pause()`, `stop()`) and hasn't yet: whatever its job throws, the job stays queued.
    @ObservationIgnored private var interrupted = false
    /// `resume()` came while an interrupted worker was still stopping: processing starts again once it has.
    @ObservationIgnored private var resumeWhenStopped = false
    /// When the worker last stopped because the Studio couldn't be reached (nil: it didn't, or something ran since), and
    /// how many times in a row: `retryStalled()` waits longer after each.
    @ObservationIgnored private var stalledAt: Double?
    @ObservationIgnored private var stalls = 0
    /// The Studio answered that word timing is turned off: a refresh asks for no aligns (until an align is accepted).
    @ObservationIgnored private var wordTimingOff = false
    /// Chapters whose align the Studio refused, failed, or finished without better timings: a refresh doesn't ask again
    /// for them (it would meet the same answer); the chapter downloaded again (a new render) does.
    @ObservationIgnored private var noBetterTimings: Set<ChapterRef> = []
    /// Books whose stored timing labels were checked against their words (`checkedManifest`).
    @ObservationIgnored private var checkedTimings: Set<String> = []

    /// `retryStalled()` waits this long after a first stall, twice as long after each next one, at most `longestRetry`.
    static let firstRetry = 5.0
    static let longestRetry = 300.0

    static let queueFileName = "queue.json"
    static let log = Logger(subsystem: "local.lectern.app", category: "downloads")

    /// No file I/O here: `resume()` reads `queue.json`.
    public init(store: OfflineStore, client: APIClient, chunk: Int64 = RangePlan.downloadChunk,
                extract: @escaping @Sendable (URL, URL) throws -> Void = EPUBArchive.extract) {
        self.store = store
        self.client = client
        self.chunk = chunk
        self.extract = extract
    }

    // MARK: Asking for downloads

    /// The book for reading offline: its stored copy, pages, section texts and cover. Downloaded chapters are kept.
    public func downloadBook(_ bookID: String) {
        enqueue([.book(bookID: bookID)])
    }

    /// These chapters, after the book itself when it isn't downloaded yet (and isn't already downloading or queued).
    public func downloadChapters(_ sectionIDs: [String], bookID: String) {
        let bookJob = DownloadJob.book(bookID: bookID)
        let book = store.manifest(bookID: bookID) == nil && current != bookJob && !queue.contains(bookJob) ? [bookJob] : []
        enqueue(book + sectionIDs.map { .chapter(bookID: bookID, sectionID: $0) })
    }

    /// Every rendered chapter not stored yet from the render the Studio has now (same job id and length).
    public func downloadAllRendered(_ book: Book) {
        let stored = store.manifest(bookID: book.id)?.chapters ?? [:]
        let stale = Set(store.staleChapters(bookID: book.id, book: book))
        let wanted = book.sections.filter { $0.rendered != nil && (stored[$0.id] == nil || stale.contains($0.id)) }
        guard !wanted.isEmpty else { return }
        downloadChapters(wanted.map(\.id), bookID: book.id)
    }

    /// The downloaded chapters the Studio has re-rendered or repackaged since; the old copy plays until the new one
    /// replaces it.
    public func update(_ book: Book) {
        let stale = store.staleChapters(bookID: book.id, book: book)
        guard !stale.isEmpty else { return }
        enqueue(stale.map { .chapter(bookID: book.id, sectionID: $0) })
    }

    /// Better timings for the chapters stored from the render the Studio lists now (`book` is its listing) whose words
    /// aren't timed (a download made while word timing was off, an align given up on, a chapter the Studio aligned later
    /// for its own Read page): each is queued for the word-timing follow-up, one align at a time after the downloads,
    /// which first takes the words the Studio may have already. Not while the Studio says word timing is off, and not for
    /// a chapter whose align gave nothing better (`noBetterTimings`).
    public func improveTimings(_ book: Book) {
        guard !stopped, !wordTimingOff else { return }
        if !loadedQueueFile { loadQueueFile() }
        guard let manifest = checkedManifest(book.id) else { return }
        let stale = Set(store.staleChapters(bookID: book.id, book: book))
        let wanted = book.sections.compactMap { section -> ChapterRef? in
            guard let stored = manifest.chapters[section.id], stored.timing.canImprove,
                  section.rendered?.jobId == stored.jobId, !stale.contains(section.id) else { return nil }
            let chapter = ChapterRef(bookID: book.id, sectionID: section.id)
            return noBetterTimings.contains(chapter) || aligns.contains(chapter) ? nil : chapter
        }
        guard !wanted.isEmpty else { return }
        setQueue(queue, aligns: aligns + wanted)
        startWorker()
    }

    /// Starts the queue again after a lost connection stopped it while the app stayed online (a Wi-Fi hand-off, one
    /// request that timed out): only once `firstRetry` seconds have passed since that stop, twice as long after each stop
    /// in a row (at most `longestRetry`), so a Studio that keeps dropping a request isn't asked in a loop. The app calls it
    /// on every connection and status update while online. Nothing when nothing stalled, while a worker runs, or when
    /// paused or stopped.
    public func retryStalled() {
        guard let stalledAt, !stopped, !paused, worker == nil, !queue.isEmpty || !aligns.isEmpty else { return }
        let wait = min(Self.longestRetry, Self.firstRetry * pow(2, Double(max(0, stalls - 1))))
        guard uptime() - stalledAt >= wait else { return }
        resume()
    }

    private func stalled() {
        stalledAt = uptime()
        stalls += 1
    }

    /// The Studio answered: the next stall waits `firstRetry` again.
    private func answered() {
        stalledAt = nil
        stalls = 0
    }

    /// Drops the book's jobs, stops its running one at the next chunk, and deletes what they left half written (all of
    /// it for a book not downloaded yet).
    public func cancel(bookID: String) {
        setQueue(queue.filter { $0.bookID != bookID }, aligns: aligns.filter { $0.bookID != bookID })
        if aligning?.bookID == bookID {
            alignCancelled = true
            aligningTask?.cancel()
        }
        if current?.bookID == bookID {
            runningCancelled = true
            running?.cancel()                 // cleaned up once it has stopped
        } else {
            cleanUp(bookID)
        }
    }

    /// Cancels the book's downloads and deletes everything stored for it.
    public func remove(bookID: String) throws {
        cancel(bookID: bookID)
        if current?.bookID == bookID { removedWhileRunning.insert(bookID) }
        try store.remove(bookID: bookID)
    }

    /// Picks the queue up from `queue.json` (at start, on every reconnect, and after `pause()`). While a job runs this does
    /// nothing: there is only ever one worker, and the files the running job writes are not touched (a job that `pause()`
    /// is stopping is picked up again once it has). Otherwise what interrupted downloads left half written is deleted
    /// first.
    public func resume() {
        guard !stopped else { return }
        paused = false
        guard worker == nil else {
            if interrupted { resumeWhenStopped = true }
            return
        }
        loadQueueFile()
        var seen: Set<String> = []
        for job in queue where seen.insert(job.bookID).inserted { store.discardPartials(bookID: job.bookID) }
        startWorker()
    }

    /// Stops for good (the app switched connections: this manager is let go). The running job or align is cancelled
    /// before it stores anything more, and nothing else runs; the queue stays in `queue.json`, so a manager on the same
    /// store picks it up when that Studio is connected again (`idle()` returns once this one has let go of its files).
    public func stop() {
        stopped = true
        interrupt()
    }

    /// Work Offline: the running job or align is cancelled before it stores anything more and stays queued, and nothing
    /// runs (downloads asked for meanwhile wait) until `resume()`.
    public func pause() {
        paused = true
        interrupt()
    }

    private func interrupt() {
        guard worker != nil else { return }
        interrupted = true
        running?.cancel()
        aligningTask?.cancel()
    }

    /// Returns once the downloads and the aligns after them are done, or processing stopped (the Studio can't be reached, or refused the key).
    public func idle() async {
        while let worker { await worker.value }
    }

    // MARK: The queue

    /// Appends the jobs not already waiting. The running job counts as not waiting: asked for again, it runs once more
    /// after, as it may be fetching an older render than the one asked for.
    private func enqueue(_ jobs: [DownloadJob]) {
        if !loadedQueueFile { loadQueueFile() }
        var next = queue
        for job in jobs {
            let waiting = current != nil && next.first == current ? next.dropFirst() : next[...]
            if !waiting.contains(job) { next.append(job) }
        }
        if next != queue { setQueue(next) }
        startWorker()
    }

    /// Puts the saved jobs first, then those asked for since that the file doesn't have.
    private func loadQueueFile() {
        loadedQueueFile = true
        guard let data = try? Data(contentsOf: store.root.appending(path: Self.queueFileName)) else { return }
        guard let saved = try? DownloadQueueFile.decoded(from: data) else {
            Self.log.error("the saved download queue wasn't understood; ignored")
            return
        }
        let merged = saved.jobs + queue.filter { !saved.jobs.contains($0) }
        let savedAligns = saved.aligns.filter { OfflineStore.isSafe($0.bookID) && OfflineStore.isSafe($0.sectionID) }
        let mergedAligns = savedAligns + aligns.filter { !savedAligns.contains($0) }
        if merged != queue || mergedAligns != aligns { setQueue(merged, aligns: mergedAligns) }
    }

    private func setQueue(_ jobs: [DownloadJob], aligns newAligns: [ChapterRef]? = nil) {
        queue = jobs
        if let newAligns { aligns = newAligns }
        persist()
    }

    private func persist() {
        do {
            try store.writeRootFile(DownloadQueueFile(jobs: queue, aligns: aligns).encoded(), name: Self.queueFileName)
        } catch {
            Self.log.error("the download queue wasn't saved: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func startWorker() {
        guard !stopped, !paused, worker == nil, !queue.isEmpty || !aligns.isEmpty else { return }
        lastError = nil
        worker = Task { await self.drain() }
    }

    /// Runs the queue's first job until the queue is empty, then the aligns one at a time (a download asked for meanwhile
    /// goes first), or until a job stops on a lost connection or a refused key, or the manager is paused or stopped
    /// (that job and the rest stay queued). Each job runs in its own task, so cancelling one book leaves the others running.
    private func drain() async {
        defer {
            worker = nil
            current = nil
            restartFraction()
            interrupted = false
            if resumeWhenStopped {
                resumeWhenStopped = false
                resume()
            }
        }
        while !stopped, !paused, !queue.isEmpty || !aligns.isEmpty {
            guard let job = queue.first else {
                guard await alignFirst() else { return }
                continue
            }
            current = job
            runningCancelled = false
            restartFraction()
            let task = Task { try await self.perform(job) }
            running = task
            let result = await task.result
            running = nil
            current = nil
            if runningCancelled {
                runningCancelled = false
                cleanUp(job.bookID)
                if removedWhileRunning.remove(job.bookID) != nil { try? store.remove(bookID: job.bookID) }
                continue
            }
            switch result {
            case .success:
                answered()
                if queue.first == job { setQueue(Array(queue.dropFirst())) }
                onChange?(job.bookID)
            case .failure(let error):
                if interrupted { return }                    // whatever it threw: the job stays queued
                switch error {
                case APIClientError.unreachable, APIClientError.http(_, ConnectionCopy.studioStopped), is CancellationError:
                    Self.log.info("downloads stopped: the Studio can't be reached")
                    stalled()
                    return
                case APIClientError.unauthorized, APIClientError.refused, APIClientError.notConfigured:
                    Self.log.error("downloads stopped: the Studio refused the key")
                    answered()
                    lastError = error.localizedDescription
                    onFailure?("Downloads stopped: \(error.localizedDescription)")
                    return
                default:
                    Self.log.error("download failed: \(Self.kind(job), privacy: .public) \(Self.code(error), privacy: .public)")
                    answered()
                    lastError = error.localizedDescription
                    onFailure?("A download didn't finish: \(error.localizedDescription)")
                    var rest = queue.first == job ? Array(queue.dropFirst()) : queue
                    if store.manifest(bookID: job.bookID) == nil {       // the book itself failed: its chapters can't be stored
                        rest.removeAll { $0.bookID == job.bookID }
                        cleanUp(job.bookID)
                    }
                    setQueue(rest)
                    onChange?(job.bookID)
                }
            }
        }
    }

    private func perform(_ job: DownloadJob) async throws {
        switch job {
        case .book(let bookID): try await fetchBook(bookID)
        case .chapter(let bookID, let sectionID): try await fetchChapter(bookID, sectionID)
        }
    }

    // MARK: A book

    /// `book.json`, the cover, every section's text, and for an EPUB every page and the stored copy (extracted into
    /// `source/`); the manifest last, keeping the chapters already stored.
    private func fetchBook(_ id: String) async throws {
        try checkNames(id)
        let base = "/studio/books/\(id)"
        let raw = try await client.rawJSON(path: base)
        let book = try decode(Book.self, raw, path: base)
        try checkNames(book.sections.map(\.id))
        let epub = book.source == "epub"
        let steps = Double(2 + book.sections.count + (epub ? book.sections.count + 1 : 0))
        var done = 1.0
        func step() { done += 1; fraction = min(done / steps, 1) }

        try Task.checkCancellation()
        try store.write(raw, "book.json", bookID: id)
        if book.hasCover {
            do {
                let cover = try await client.coverData(bookID: id)
                try Task.checkCancellation()
                try store.write(cover, "cover", bookID: id)
            } catch APIClientError.http(404, _) {}            // listed with a cover it no longer has: none offline either
        }
        step()
        for section in book.sections {
            let text = try await client.rawJSON(path: "\(base)/sections/\(section.id)")
            try Task.checkCancellation()
            try store.write(text, "sections/\(section.id).json", bookID: id)
            step()
        }
        var pages: [String: String] = [:]
        if epub {
            for section in book.sections {
                defer { step() }
                let page: BookResource
                do {
                    page = try await client.bookResource(path: "\(base)/pages/\(section.id)")
                } catch APIClientError.http(404, _) {
                    continue                                    // a section with no page of its own
                }
                // The page's place in the EPUB, as served: `/studio/books/<id>/epub/<path>`.
                guard let location = page.location, let at = location.range(of: "/epub/"), at.upperBound < location.endIndex
                else { continue }
                try Task.checkCancellation()
                try store.write(page.data, "pages/\(section.id).html", bookID: id)
                pages[section.id] = String(location[at.upperBound...])
            }
            try await fetchSource(id, base)
            step()
        }
        try Task.checkCancellation()
        try store.saveManifest(OfflineManifest(bookId: id, source: book.source, downloadedAt: Date().timeIntervalSince1970,
                                               pages: pages, chapters: store.manifest(bookID: id)?.chapters ?? [:]))
    }

    /// The stored EPUB, downloaded to `source.epub.part`, extracted (off the main thread) into `source.part/`, which
    /// then replaces `source/`.
    private func fetchSource(_ id: String, _ base: String) async throws {
        let (zip, folder) = try store.sourceStaging(bookID: id)
        defer {
            try? FileManager.default.removeItem(at: zip)
            try? FileManager.default.removeItem(at: folder)
        }
        try await client.downloadFile(path: "\(base)/source", to: zip, chunk: chunk)
        try Task.checkCancellation()
        let extract = self.extract
        try await Task.detached { try extract(zip, folder) }.value
        try Task.checkCancellation()
        try store.commitSource(bookID: id)
    }

    // MARK: A chapter

    /// The chapter's audio and the reading that times it, both from one render (Review Focus 1):
    /// 1. `r1`, the reading now; nothing is fetched when the same render is stored already.
    /// 2. The book listing, for the chapter's length as the Studio states it (to 0.1 s, what `staleChapters` compares);
    ///    it must name `r1`'s job.
    /// 3. The audio, into `chapters/<sid>.next.m4a`; the stored copy is untouched. A file whose length changes stops.
    /// 4. `r2`, the reading again: the same render as `r1` (job id and length; a repackage keeps the job id).
    /// Anything else deletes the staged file and starts over, once; a second time the job fails.
    private func fetchChapter(_ bookID: String, _ sectionID: String) async throws {
        try checkNames(bookID, sectionID)
        if store.manifest(bookID: bookID) == nil {        // a queue saved before the book was stored
            try await fetchBook(bookID)
            restartFraction()
        }
        let base = "/studio/books/\(bookID)"
        let readingPath = "\(base)/sections/\(sectionID)/reading"
        try Task.checkCancellation()
        let staged = try store.stagedChapterAudio(bookID: bookID, sectionID: sectionID)
        defer { try? FileManager.default.removeItem(at: staged) }

        for _ in 1...2 {
            let first = try decode(SectionReading.self, try await client.rawJSON(path: readingPath), path: readingPath)
            guard first.isPlayable, let audio = first.audio, let jobID = audio.jobId, let url = audio.url else {
                throw DownloadFailure.notRendered
            }
            let listing = try decode(Book.self, try await client.rawJSON(path: base), path: base)
            let listed = listing.sections.first(where: { $0.id == sectionID })?.rendered
            if isStored(bookID, sectionID, audio) {
                if let listed, listed.jobId == jobID { try await takeListedLength(bookID, sectionID, listed.durationS, r1: audio) }
                let chapter = ChapterRef(bookID: bookID, sectionID: sectionID)
                if checkedManifest(bookID)?.chapters[sectionID]?.timing.canImprove == true, !wordTimingOff,
                   !noBetterTimings.contains(chapter) {
                    askForWords(chapter)                     // stored with paragraph timings: better ones may be had
                }
                return
            }
            if let rendered = listed, rendered.jobId == jobID {
                try Task.checkCancellation()
                var bytes: Int64?
                do {
                    bytes = try await client.downloadFile(path: url, to: staged, chunk: chunk, progress: progressReporter())
                } catch RangeStreamError.changed {}
                if let bytes {
                    let raw = try await client.rawJSON(path: readingPath)
                    let second = try decode(SectionReading.self, raw, path: readingPath)
                    if second.isPlayable, let after = second.audio, after.isSameRender(as: audio) {
                        try Task.checkCancellation()
                        try commit(bookID, sectionID, reading: raw,
                                   chapter: OfflineChapter(jobId: jobID, bytes: bytes, durationS: rendered.durationS,
                                                           timing: second.timing, downloadedAt: Date().timeIntervalSince1970))
                        let chapter = ChapterRef(bookID: bookID, sectionID: sectionID)
                        noBetterTimings.remove(chapter)       // a new render: its words may be timed
                        if second.timing.canImprove { askForWords(chapter) }
                        return
                    }
                }
            }
            try? FileManager.default.removeItem(at: staged)
            restartFraction()
        }
        throw DownloadFailure.changed
    }

    /// A stored chapter whose length the listing now states differently takes the listing's. The Studio moves a
    /// repackaged chapter's reading before its listing, so a download between the two stored the old length and the
    /// chapter would look stale for ever. Taken only when the reading, read again after the listing, is still `r1`'s
    /// render: a listing read in between then belongs to it too.
    private func takeListedLength(_ bookID: String, _ sectionID: String, _ durationS: Double, r1: ReadingAudio) async throws {
        guard let stored = store.manifest(bookID: bookID)?.chapters[sectionID], stored.durationS != durationS else { return }
        let readingPath = "/studio/books/\(bookID)/sections/\(sectionID)/reading"
        let again = try decode(SectionReading.self, try await client.rawJSON(path: readingPath), path: readingPath)
        guard let audio = again.audio, audio.isSameRender(as: r1) else { return }
        try Task.checkCancellation()
        guard var manifest = store.manifest(bookID: bookID), var chapter = manifest.chapters[sectionID],
              chapter.jobId == r1.jobId else { return }
        chapter.durationS = durationS
        manifest.chapters[sectionID] = chapter
        try store.saveManifest(manifest)
    }

    /// The manifest already has this render of the chapter, with its reading and its audio.
    private func isStored(_ bookID: String, _ sectionID: String, _ audio: ReadingAudio) -> Bool {
        guard store.manifest(bookID: bookID)?.chapters[sectionID]?.jobId == audio.jobId,
              let stored = store.reading(bookID: bookID, sectionID: sectionID)?.audio, stored.isSameRender(as: audio)
        else { return false }
        return store.chapterAudio(bookID: bookID, sectionID: sectionID) != nil
    }

    /// Reading, then audio, then manifest (all on the main actor, after the last cancellation check). The old entry is
    /// dropped first: a repackage keeps the job id, so a crash between the two renames would otherwise leave the new
    /// timings counted as belonging to the old audio. A crash anywhere in here leaves the chapter not downloaded; a write
    /// that fails puts the old reading and entry back (the old audio is only replaced by the rename, the last step).
    private func commit(_ bookID: String, _ sectionID: String, reading raw: Data, chapter: OfflineChapter) throws {
        guard var manifest = store.manifest(bookID: bookID) else { throw DownloadFailure.notDownloaded }
        let old = manifest.chapters.removeValue(forKey: sectionID)
        let oldReading = old == nil ? nil : store.rawReading(bookID: bookID, sectionID: sectionID)
        if old != nil { try store.saveManifest(manifest) }
        do {
            try store.write(raw, "chapters/\(sectionID).reading.json", bookID: bookID)
            try store.commitStagedChapterAudio(bookID: bookID, sectionID: sectionID)
        } catch {
            if let old, let oldReading, (try? store.write(oldReading, "chapters/\(sectionID).reading.json", bookID: bookID)) != nil {
                manifest.chapters[sectionID] = old
                try? store.saveManifest(manifest)
            }
            throw error
        }
        manifest.chapters[sectionID] = chapter
        try store.saveManifest(manifest)
    }

    // MARK: Word timings

    /// Queues the chapter to have its words timed, unless it already waits (the one being timed now doesn't count: it
    /// may be timing an older render).
    private func askForWords(_ chapter: ChapterRef) {
        let waiting = aligning != nil && aligns.first == aligning ? aligns.dropFirst() : aligns[...]
        if !waiting.contains(chapter) { setQueue(queue, aligns: aligns + [chapter]) }
    }

    /// `noBetter`: the align failed, or ended with no finer timings than those stored.
    private enum AlignOutcome { case finished(wrote: Bool), noBetter, yielded, gaveUp }

    /// Times the first queued chapter. Returns false when processing must stop (the Studio can't be reached or refused
    /// the key); the chapter stays queued then. The Studio's own answer that it won't, or can't, drops the chapter (a
    /// "turned off" answer, every chapter, and refreshes ask no more); so does an align that gave nothing better, which
    /// a refresh then doesn't ask again. A job still not done after `alignPollLimit` looks is given up on: the chapter's
    /// align is dropped so the ones behind it run (a refresh asks again: the Studio hands back the same job). When a
    /// download is waiting the align yields: it stays queued, the downloads run, and it asks again later.
    private func alignFirst() async -> Bool {
        guard let chapter = aligns.first else { return true }
        aligning = chapter
        alignCancelled = false
        let task = Task { try await self.timeWords(chapter) }
        aligningTask = task
        let result = await task.result
        aligningTask = nil
        aligning = nil
        if alignCancelled {                         // its book was cancelled: the aligns are out of the queue already
            alignCancelled = false
            return true
        }
        switch result {
        case .success(let outcome):
            answered()
            switch outcome {
            case .yielded:
                break
            case .gaveUp:
                Self.log.info("word timing given up on: the job didn't end")
                dropAlign(chapter)
            case .noBetter:
                noBetterTimings.insert(chapter)
                dropAlign(chapter)
            case .finished(let wrote):
                dropAlign(chapter)
                if wrote { onChange?(chapter.bookID) }
            }
        case .failure(let error):
            if interrupted { return false }                 // the chapter stays queued
            switch error {
            case APIClientError.unreachable, APIClientError.http(_, ConnectionCopy.studioStopped), is CancellationError:
                Self.log.info("word timings stopped: the Studio can't be reached")
                stalled()
                return false
            case APIClientError.unauthorized, APIClientError.refused, APIClientError.notConfigured:
                Self.log.error("word timings stopped: the Studio refused the key")
                answered()
                return false
            default:
                Self.log.error("word timing dropped: \(Self.code(error), privacy: .public)")
                answered()
                if case APIClientError.http(409, let message) = error, message.contains("turned off") {
                    wordTimingOff = true
                    setQueue(queue, aligns: [])
                } else {
                    noBetterTimings.insert(chapter)
                    dropAlign(chapter)
                }
            }
        }
        return true
    }

    /// Takes the words the Studio has already for the stored render (its Read page may have asked); else asks for the
    /// align, looks every `alignPoll` seconds until the job ends, then takes the better reading. Nothing is asked for a
    /// chapter stored with its words since it was queued, or stored from another render than the Studio's now.
    private func timeWords(_ chapter: ChapterRef) async throws -> AlignOutcome {
        guard checkedManifest(chapter.bookID)?.chapters[chapter.sectionID]?.timing.canImprove == true else {
            return .finished(wrote: false)
        }
        switch try await takeWords(chapter) {
        case .taken: return .finished(wrote: true)
        case .otherRender: return .finished(wrote: false)
        case .notFiner: break
        }
        var job = try await client.align(bookID: chapter.bookID, sectionID: chapter.sectionID)
        wordTimingOff = false                                   // it took the request: word timing is on
        try Task.checkCancellation()
        var looks = 0
        while job.status.isActive {
            if !queue.isEmpty { return .yielded }
            guard looks < alignPollLimit else { return .gaveUp }
            looks += 1
            try await sleep(alignPoll)
            try Task.checkCancellation()
            if !queue.isEmpty { return .yielded }
            job = try await client.job(id: job.id)
            try Task.checkCancellation()
        }
        guard job.status == .done else { return .noBetter }
        switch try await takeWords(chapter) {
        case .taken: return .finished(wrote: true)
        case .otherRender: return .finished(wrote: false)
        case .notFiner: return .noBetter
        }
    }

    private func dropAlign(_ chapter: ChapterRef) {
        guard let at = aligns.firstIndex(of: chapter) else { return }
        var rest = aligns
        rest.remove(at: at)
        setQueue(queue, aligns: rest)
    }

    private enum TakenWords { case taken, notFiner, otherRender }

    /// The reading as the Studio has it now, over the stored one, when it is the render stored for the chapter (job id
    /// and length) and its timings are finer (`taken`); the manifest follows. Both checks and both writes happen without
    /// a suspension between them. `otherRender`: nothing playable of the stored render (re-rendered, or not stored).
    private func takeWords(_ chapter: ChapterRef) async throws -> TakenWords {
        let path = "/studio/books/\(chapter.bookID)/sections/\(chapter.sectionID)/reading"
        let raw = try await client.rawJSON(path: path)
        let reading = try decode(SectionReading.self, raw, path: path)
        try Task.checkCancellation()
        guard reading.isPlayable, let audio = reading.audio,
              var manifest = checkedManifest(chapter.bookID),
              var stored = manifest.chapters[chapter.sectionID], stored.jobId == audio.jobId,
              let had = store.reading(bookID: chapter.bookID, sectionID: chapter.sectionID)?.audio, had.isSameRender(as: audio),
              store.chapterAudio(bookID: chapter.bookID, sectionID: chapter.sectionID) != nil
        else { return .otherRender }
        guard Self.rank(reading.timing) > Self.rank(stored.timing) else { return .notFiner }
        try store.write(raw, "chapters/\(chapter.sectionID).reading.json", bookID: chapter.bookID)
        stored.timing = reading.timing
        manifest.chapters[chapter.sectionID] = stored
        try store.saveManifest(manifest)
        return .taken
    }

    /// The book's manifest. The first look at it sets a chapter stored as `words` without them back to `paragraphs`:
    /// the Studio before 27 December 2026 answered "words" for Chinese it had timed none of, and a chapter so labelled
    /// would never be asked for again. Once per book and launch, so a Studio that still has no words isn't asked in a loop.
    private func checkedManifest(_ bookID: String) -> OfflineManifest? {
        guard var manifest = store.manifest(bookID: bookID) else { return nil }
        guard checkedTimings.insert(bookID).inserted else { return manifest }
        let untimed = manifest.chapters.filter { sectionID, chapter in
            chapter.timing == .words
                && store.reading(bookID: bookID, sectionID: sectionID).map { Self.lacksWords($0.segments) } == true
        }
        guard !untimed.isEmpty else { return manifest }
        for sectionID in untimed.keys { manifest.chapters[sectionID]?.timing = .paragraphs }
        do {
            try store.saveManifest(manifest)
        } catch {
            Self.log.error("the manifest wasn't saved: \(String(describing: type(of: error)), privacy: .public)")
        }
        return manifest
    }

    /// Whether words are missing where they should be: a paragraph with letters or digits and no word at all. In step
    /// with the service (`needs_timing` and `reading_segments` in `src/lectern/studio`): titles and headings don't count,
    /// and `'` counts as a letter does.
    nonisolated static func lacksWords(_ segments: [TakeSegment]) -> Bool {
        segments.contains { segment in
            (segment.kind ?? .text) == .text && segment.words.isEmpty && segment.text.unicodeScalars.contains { scalar in
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber: true
                default: scalar == "'"
                }
            }
        }
    }

    /// Words over sentences over paragraphs; `.unknown` (a newer value) is never counted finer.
    private static func rank(_ timing: ReadingTiming) -> Int {
        switch timing {
        case .words: 3
        case .sentences: 2
        case .paragraphs: 1
        case .unknown: 0
        }
    }

    // MARK: Helpers

    /// Deletes what an ended job left half written; for a book with no manifest, everything (none of it can be read,
    /// listed or removed, yet it would count in the size).
    private func cleanUp(_ bookID: String) {
        store.discardPartials(bookID: bookID)
        if store.manifest(bookID: bookID) == nil { try? store.remove(bookID: bookID) }
    }

    private func restartFraction() {
        progressGeneration += 1
        fraction = 0
    }

    /// Reports a download's progress into `fraction` until it starts over.
    private func progressReporter() -> @Sendable (Int64, Int64) -> Void {
        let generation = progressGeneration
        return { [weak self] written, total in
            Task { @MainActor in
                guard let self, self.progressGeneration == generation, total > 0 else { return }
                self.fraction = min(Double(written) / Double(total), 1)
            }
        }
    }

    private func checkNames(_ names: String...) throws { try checkNames(names) }

    private func checkNames(_ names: [String]) throws {
        guard names.allSatisfy(OfflineStore.isSafe) else { throw DownloadFailure.badName }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data, path: String) throws -> T {
        do {
            return try StudioJSON.decode(type, from: data)
        } catch {
            Self.log.error("download: an answer wasn't understood: \(String(describing: type), privacy: .public)")
            throw APIClientError.decoding(path)
        }
    }

    private static func kind(_ job: DownloadJob) -> String {
        switch job {
        case .book: "book"
        case .chapter: "chapter"
        }
    }

    /// What went wrong, for the log: never a message (it may name a file).
    private static func code(_ error: any Error) -> String {
        switch error {
        case APIClientError.http(let status, _): "http \(status)"
        case APIClientError.decoding: "decoding"
        case let failure as DownloadFailure: "\(failure)"
        case is RangeStreamError: "range"
        default: String(describing: type(of: error))
        }
    }
}
