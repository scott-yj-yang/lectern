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

/// `<store root>/queue.json`: the downloads not done yet, in order, the running one first. Written and read with plain
/// JSON coders (no snake case), here and in the tests alike: `encoded()` and `decoded(from:)`.
public struct DownloadQueueFile: Codable, Equatable, Sendable {
    public var jobs: [DownloadJob]

    public init(jobs: [DownloadJob]) {
        self.jobs = jobs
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
    /// Called with the book's id after each job that ended (stored or failed; not when cancelled or stopped).
    @ObservationIgnored public var onChange: (@MainActor (String) -> Void)?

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

    /// These chapters, after the book itself when it isn't downloaded yet.
    public func downloadChapters(_ sectionIDs: [String], bookID: String) {
        let book: [DownloadJob] = store.manifest(bookID: bookID) == nil ? [.book(bookID: bookID)] : []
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

    /// Drops the book's jobs, stops its running one at the next chunk, and deletes what they left half written.
    public func cancel(bookID: String) {
        setQueue(queue.filter { $0.bookID != bookID })
        if current?.bookID == bookID {
            runningCancelled = true
            running?.cancel()                 // its partial files are discarded once it has stopped
        } else {
            store.discardPartials(bookID: bookID)
        }
    }

    /// Cancels the book's downloads and deletes everything stored for it.
    public func remove(bookID: String) throws {
        cancel(bookID: bookID)
        if current?.bookID == bookID { removedWhileRunning.insert(bookID) }
        try store.remove(bookID: bookID)
    }

    /// Picks the queue up from `queue.json` (at start and on every reconnect). While a job runs this does nothing: there
    /// is only ever one worker, and the files the running job writes are not touched. Otherwise what interrupted
    /// downloads left half written is deleted first.
    public func resume() {
        guard worker == nil else { return }
        loadQueueFile()
        var seen: Set<String> = []
        for job in queue where seen.insert(job.bookID).inserted { store.discardPartials(bookID: job.bookID) }
        startWorker()
    }

    /// Returns once the queue is empty, or processing stopped (the Studio can't be reached, or refused the key).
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
        if merged != queue { setQueue(merged) }
    }

    private func setQueue(_ jobs: [DownloadJob]) {
        queue = jobs
        persist()
    }

    private func persist() {
        do {
            try store.writeRootFile(DownloadQueueFile(jobs: queue).encoded(), name: Self.queueFileName)
        } catch {
            Self.log.error("the download queue wasn't saved: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func startWorker() {
        guard worker == nil, !queue.isEmpty else { return }
        lastError = nil
        worker = Task { await self.drain() }
    }

    /// Runs the queue's first job until the queue is empty or a job stops on a lost connection or a refused key (that job
    /// and the rest stay queued). Each job runs in its own task, so cancelling one book leaves the others running.
    private func drain() async {
        defer {
            worker = nil
            current = nil
            restartFraction()
        }
        while let job = queue.first {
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
                store.discardPartials(bookID: job.bookID)
                if removedWhileRunning.remove(job.bookID) != nil { try? store.remove(bookID: job.bookID) }
                continue
            }
            switch result {
            case .success:
                if queue.first == job { setQueue(Array(queue.dropFirst())) }
                onChange?(job.bookID)
            case .failure(let error):
                switch error {
                case APIClientError.unreachable, is CancellationError:
                    Self.log.info("downloads stopped: the Studio can't be reached")
                    return
                case APIClientError.unauthorized, APIClientError.refused:
                    Self.log.error("downloads stopped: the Studio refused the key")
                    lastError = error.localizedDescription
                    return
                default:
                    Self.log.error("download failed: \(Self.kind(job), privacy: .public) \(Self.code(error), privacy: .public)")
                    lastError = error.localizedDescription
                    var rest = queue.first == job ? Array(queue.dropFirst()) : queue
                    if case .book = job, store.manifest(bookID: job.bookID) == nil {
                        rest.removeAll { $0.bookID == job.bookID }       // its chapters can't be stored without it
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
            if isStored(bookID, sectionID, audio) { return }
            let listing = try decode(Book.self, try await client.rawJSON(path: base), path: base)
            if let rendered = listing.sections.first(where: { $0.id == sectionID })?.rendered, rendered.jobId == jobID {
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
                        return
                    }
                }
            }
            try? FileManager.default.removeItem(at: staged)
            restartFraction()
        }
        throw DownloadFailure.changed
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
    /// timings counted as belonging to the old audio. A crash anywhere in here leaves the chapter not downloaded.
    private func commit(_ bookID: String, _ sectionID: String, reading raw: Data, chapter: OfflineChapter) throws {
        guard var manifest = store.manifest(bookID: bookID) else { throw DownloadFailure.notDownloaded }
        if manifest.chapters.removeValue(forKey: sectionID) != nil { try store.saveManifest(manifest) }
        try store.write(raw, "chapters/\(sectionID).reading.json", bookID: bookID)
        try store.commitStagedChapterAudio(bookID: bookID, sectionID: sectionID)
        manifest.chapters[sectionID] = chapter
        try store.saveManifest(manifest)
    }

    // MARK: Helpers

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
