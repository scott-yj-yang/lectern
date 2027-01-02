import AppKit
import Foundation
import Observation
import os

/// One chapter's download, as the Chapters tab shows it (`AppState.chapterDownloads`, key "book/section").
public enum ChapterDownload: Equatable, Sendable {
    case queued
    case downloading(Double)
    case downloaded(bytes: Int64)
    case updateAvailable(bytes: Int64)
}

/// Offline mode (spec 2026-12-09-remote-client §4, §5): a remote app whose Studio can't be reached, or that works
/// offline, shows the books it downloaded. The Library, the Read page's text, original pages and their resources, the
/// timings and the chapter audio then come from `offline`; nothing streams. Downloads (`downloads`) run while the Studio
/// answers and go on when it is back.
extension AppState {
    /// Where something needs the Studio while offline.
    public static let needsStudio = "Needs the Studio"
    /// Offline, a chapter whose audio and timings aren't stored.
    public nonisolated static let notDownloaded = "This chapter isn't downloaded."
    /// Offline, for a chapter that isn't rendered: it is read live, so there is nothing to download.
    public nonisolated static let needsStudioToRead = "Not rendered: reading it needs the Studio."
    static let offlineLog = Logger(subsystem: "local.lectern.app", category: "offline")

    /// The one rule for everything that offers an import: the Studio does the importing.
    var canImport: Bool { !isOffline }
    /// Why not, as a tooltip and as the words in a drop box's place.
    static let importNeedsStudio = "Importing needs the Studio"

    /// The Library and the Read page work from the store: a remote app with a store (or the demo, which sets this state
    /// itself) whose Studio can't be reached or has its service stopped, or that works offline.
    public var isOffline: Bool {
        guard isRemote, offline != nil || isPreview else { return false }
        if workOffline { return true }
        if case .unreachable = connection { return true }
        return connectionProblem == ConnectionCopy.studioStopped
    }

    /// "Work Offline": on, nothing talks to the Studio: the live updates and the downloads stop (the running one stays
    /// queued) and the stored books are shown; off, both start again (the Studio's library comes back with its first
    /// status).
    public func setWorkOffline(_ on: Bool) {
        workOffline = on
        if on {
            downloads?.pause()
            stop()
            enterOffline()
        } else {
            start()
            if offlineShown, !isOffline, connection.isReachable { leftOffline() }
        }
    }

    /// The stored books become the library (only those, with their covers), the chapters the Read page has read are read
    /// again from the store (a stale copy plays its own render), and the Studio's library, jobs and settings are read
    /// again once it answers. A drop may be brief (one request that timed out says so): a stream plays on with its own
    /// reading, and fails by itself if the Studio is really gone (`playbackFailed`). Work Offline stops it.
    func enterOffline() {
        guard let offline else { return }            // the demo sets its offline state itself
        offlineShown = true
        studioDataTask?.cancel()
        studioDataTask = nil
        loadedStudioData = false
        showStoredLibrary(offline)
        // Offline the sidebar lists fewer collections (none made of render states, the stored tags): the Library shows
        // All Books instead of one that left.
        if !libraryCollections.contains(libraryCollection) { showCollection(.all) }
        if workOffline {
            supersedePlayback()   // whatever was still coming from the Studio
            if case .stream? = player.source { player.stop() }
            if player.item?.isLive == true { stopPlayback() }   // Drama 3 is on the Studio: it couldn't go on
        }
        let streamed = streamingReadingKey
        for key in readings.keys where key != streamed {
            guard let (bookID, sectionID) = Self.readingParts(key) else { continue }
            showStoredReading(bookID: bookID, sectionID: sectionID)
        }
        refreshDownloadState()
    }

    /// Back from offline (the Studio answers again, or Work Offline is off): downloads go on, and every reading the store
    /// stood in for is read from the Studio again, so online the Studio's render plays, never a stale copy (spec Part 3).
    /// Not that of a chapter still streaming from it, unless its page has shown something else meanwhile, or the Studio has
    /// rendered it again.
    func leftOffline() {
        offlineShown = false
        Task { await flushPending() }   // what was changed offline goes first
        downloads?.resume()
        let streamed = streamingReadingKey
        for (key, reading) in readings where key != streamed || staleRender != nil || !isWhatPlays(reading) {
            guard let (bookID, sectionID) = Self.readingParts(key) else { continue }
            Task { await readAgainFromStudio(bookID: bookID, sectionID: sectionID) }
        }
    }

    /// The chapter the player streams from the Studio now ("book/section"), if any: its reading is the Studio's own.
    private var streamingReadingKey: String? {
        guard case .stream? = player.source, let (bookID, sectionID) = player.item?.chapter else { return nil }
        return Self.readingKey(bookID, sectionID)
    }

    /// The reading of the render in the player.
    private func isWhatPlays(_ reading: SectionReading) -> Bool {
        guard let loaded = readerRender?.audio else { return false }
        return reading.audio?.isSameRender(as: loaded) == true
    }

    /// Online again: the chapter's reading from the Studio. A chapter playing from its stored copy that the Studio has
    /// rendered again since goes on in the Studio's render from the same sentence, playing or paused as it was (its
    /// stored timings belong to the stored copy only). So does one whose reload got no answer, but paused it waits for Play;
    /// any other stream finds out for itself.
    private func readAgainFromStudio(bookID: String, sectionID: String) async {
        let item = AudioPlayer.Item.chapter(bookID: bookID, sectionID: sectionID)
        await loadReading(bookID: bookID, sectionID: sectionID)
        guard !isOffline, player.item == item, let loaded = readerRender, loaded.item == item else { return }
        if staleRender != nil { return reloadToPlay() }
        if case .stream? = player.source { return }
        guard let now = reading(bookID: bookID, sectionID: sectionID)?.audio, !now.isSameRender(as: loaded.audio) else { return }
        await reloadChangedChapter(bookID: bookID, sectionID: sectionID, at: player.currentTime, from: loaded.document)
    }

    /// The render queue, importing, deleting and downloading talk to the Studio: not offline.
    public var studioActionsEnabled: Bool { !isOffline }

    // MARK: Download actions (the book menu, Settings)

    /// Deletes a book's stored copy (and cancels its downloads); offline, it leaves the Library with it.
    public func removeDownload(bookID: String) {
        guard let downloads else { return }
        do { try downloads.remove(bookID: bookID) } catch { report(error) }
        afterRemoving()
    }

    /// Settings › Downloads: every stored book, and what is queued. Returns why some of it stayed, for its row.
    public func removeAllDownloads() -> String? {
        guard let downloads, let offline else { return nil }
        // Stored books, and books only queued (nothing stored for them yet).
        var ids = offline.bookIDs()
        for id in (downloads.queue + [downloads.current].compactMap { $0 }).map(\.bookID) where !ids.contains(id) { ids.append(id) }
        var failure: String?
        for id in ids {
            do { try downloads.remove(bookID: id) } catch { failure = rowMessage(error) }
        }
        afterRemoving()
        return failure
    }

    private func afterRemoving() {
        guard let offline else { return }
        if isOffline { showStoredLibrary(offline) }   // the removed books leave the offline Library
        refreshDownloadState()
    }

    // MARK: Changes made offline

    /// An offline change of the items with these keys: `change` edits each (as the list shows it) and answers the
    /// `PendingChange` to send later (its time is set here). Each is queued, then shown and saved with the store's library;
    /// one that can't be queued is reported and left as it was. Items the library doesn't hold are skipped.
    func recordOffline(_ keys: [String], _ change: (inout LibraryItem) -> PendingChange) {
        guard let offline, let info = libraryInfo else { return }
        let queue = PendingChanges(store: offline)
        let now = Date().timeIntervalSince1970
        var changed: [LibraryItem] = []
        for key in keys {
            guard var item = info.items.first(where: { $0.key == key && !$0.isListed }) else { continue }
            var pending = change(&item)
            pending.changedAt = now
            do { try queue.append(pending) } catch {
                Self.offlineLog.error("an offline change wasn't queued: \(String(describing: type(of: error)), privacy: .public)")
                report(error)
                continue
            }
            changed.append(item)
        }
        applyLibraryItems(changed)
        saveLibraryItems(changed, to: offline)
    }

    /// Puts `items` (the Studio's records, or changes made offline) into the store's saved library, never as `stale`.
    private func saveLibraryItems(_ items: [LibraryItem], to store: OfflineStore) {
        guard !items.isEmpty, var saved = store.library() else { return }
        for var item in items {
            item.stale = false
            if let i = saved.items.firstIndex(where: { $0.key == item.key }) { saved.items[i] = item }
        }
        saved.tags = Self.tags(of: saved.items)
        librarySavedForOffline = nil   // the stored copy is no longer the last answer: the next one is written whole
        do { try store.saveLibrary(saved) } catch {
            Self.offlineLog.error("the library wasn't saved for offline: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Sends what was changed offline, in order, one PATCH each with the time it was made (`PendingChanges.flush`). The
    /// Studio's answers go into the list and the store's library: where its record was changed later (`stale`) that
    /// record wins, shown as it is. One flush at a time; an unreachable Studio keeps the rest queued.
    public func flushPending() async {
        guard let offline, !isPreview, !flushingPending else { return }
        let queue = PendingChanges(store: offline)
        guard !queue.load().isEmpty else { return }
        flushingPending = true
        defer { flushingPending = false }
        let client = self.client
        let generation = connectionGeneration
        let answers = Answers()
        _ = await queue.flush { change in
            let changedAt = Self.sentChangeTime(change.changedAt, now: Date().timeIntervalSince1970)
            let item = try await client.patchLibrary(change.key, status: change.setsStatus ? .some(change.status) : nil,
                                                     tags: change.tags, changedAt: changedAt)
            answers.add(item)
            return item
        }
        let items = answers.items.map { item -> LibraryItem in var i = item; i.stale = false; return i }
        saveLibraryItems(items, to: offline)
        if generation == connectionGeneration { applyLibraryItems(items) }   // another Studio since: not its list
    }

    /// When a change made offline is said to have been made: never later than now (this Mac's clock may run ahead of the
    /// Studio's after days offline, and a time ahead would make the Studio call every later change stale); a stamp that
    /// isn't a time (not finite, ≤ 0) is now. The Studio clamps too.
    nonisolated static func sentChangeTime(_ stamped: Double, now: Double) -> Double {
        stamped.isFinite && stamped > 0 ? min(stamped, now) : now
    }

    // MARK: The store's library

    /// `books`, `libraryInfo` and the covers from the store. A selected book that isn't stored gives way to the first
    /// stored one, and is selected again once the Studio lists it (`selectionBeforeOffline`).
    func showStoredLibrary(_ store: OfflineStore) {
        let ids = store.bookIDs()
        books = ids.compactMap { store.book(id: $0) }
        libraryLoaded = true
        libraryInfo = storedLibraryInfo(store, ids: ids)
        for book in books where book.hasCover && covers[book.id] == nil {
            if let image = store.cover(bookID: book.id).flatMap(NSImage.init(data:)) { covers[book.id] = image }
        }
        if selectedBookID == nil || book(id: selectedBookID) == nil {
            if let selected = selectedBookID, selectionBeforeOffline == nil {
                selectionBeforeOffline = (selected, books.first?.id)
            }
            selectedBookID = books.first?.id
        }
    }

    /// The library saved while online, with only the stored books (and their tags) in it; nil when none was saved.
    func storedLibraryInfo(_ store: OfflineStore, ids: [String]? = nil) -> LibraryInfo? {
        guard var info = store.library() else { return nil }
        let stored = Set(ids ?? store.bookIDs())
        info.items = info.items.filter { !$0.isListed && stored.contains($0.bookId ?? $0.key) }
        info.tags = Self.tags(of: info.items)
        return info
    }

    // MARK: Chapters

    /// Offline: the chapter's stored reading when its audio is stored with it, else a reading with nothing to play and
    /// why.
    func showStoredReading(bookID: String, sectionID: String) {
        let key = Self.readingKey(bookID, sectionID)
        if let offline, offline.chapterAudio(bookID: bookID, sectionID: sectionID) != nil,
           let stored = offline.reading(bookID: bookID, sectionID: sectionID), stored.isPlayable {
            if readings[key] != stored { readings[key] = stored }
            if readingProblems[key] != nil { readingProblems[key] = nil }
        } else {
            readings[key] = SectionReading(sectionId: sectionID, rendered: false, audio: nil, timing: .paragraphs, segments: [])
            readingProblems[key] = offlineProblem(bookID: bookID, sectionID: sectionID)
            // Its text instead (every section's is stored with the book): the page shows it at once.
            if sectionTexts[key] == nil, let text = offline?.sectionText(bookID: bookID, sectionID: sectionID) {
                sectionTexts[key] = text
            }
        }
    }

    /// Why a chapter doesn't play offline: its file isn't here, or there is none.
    func offlineProblem(bookID: String, sectionID: String) -> String {
        guard let section = book(id: bookID)?.sections.first(where: { $0.id == sectionID }) else { return Self.notDownloaded }
        return ChapterPlayback(section, stored: []) == .needsStudio ? Self.needsStudioToRead : Self.notDownloaded
    }

    /// The stored copy of a chapter when it is the render `audio` belongs to: the stored reading's audio has the same job
    /// and length (both as readings state them; a repackage keeps the job). Otherwise nil, and a stale copy is left for
    /// offline: online the Studio's current render plays, with its own timings.
    func storedChapterAudio(bookID: String, sectionID: String, for audio: ReadingAudio) -> URL? {
        guard let offline, let stored = offline.reading(bookID: bookID, sectionID: sectionID)?.audio,
              stored.isSameRender(as: audio) else { return nil }
        return offline.chapterAudio(bookID: bookID, sectionID: sectionID)
    }

    static func readingParts(_ key: String) -> (String, String)? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
    }

    // MARK: Store and downloads

    /// The store and download manager of a client: only a remote one, and only when the app was given a base. Paths
    /// only: creating them reads and writes nothing (`start()` resumes the downloads, the first read).
    func offlineParts(for client: APIClient) -> (store: OfflineStore, downloads: DownloadManager)? {
        guard client.isRemote, let offlineBase else { return nil }
        let store = OfflineStore(baseURL: client.baseURL, base: offlineBase)
        return (store, DownloadManager(store: store, client: client))
    }

    /// Reads what the store holds (every book's, or one book's) into `downloadBadges`, `chapterDownloads` and
    /// `downloadsTotalBytes`, with the downloads under way laid over it. A chapter is stale only against the Studio's own
    /// listing (online, a book it lists): the stored listing is as old as the book's download, older than the chapters
    /// updated since.
    public func refreshDownloadState(bookID: String? = nil) {
        guard let offline else { return }            // the demo sets these itself
        let ids: [String]
        if let bookID {
            ids = [bookID]
            storedDownloadBadges[bookID] = nil
            storedChapterDownloads = storedChapterDownloads.filter { !$0.key.hasPrefix(bookID + "/") }
        } else {
            ids = offline.bookIDs()
            storedDownloadBadges = [:]
            storedChapterDownloads = [:]
        }
        for id in ids {
            let listed = isOffline ? nil : book(id: id)   // the Studio's listing (offline `books` are the stored ones)
            guard let manifest = offline.manifest(bookID: id), let book = listed ?? offline.book(id: id) else { continue }
            if let listed { downloads?.improveTimings(listed) }   // stored chapters whose words the Studio can time
            let checkingUpdates = listed != nil
            let stale = checkingUpdates ? Set(offline.staleChapters(bookID: id, book: book)) : []
            for (sectionID, chapter) in manifest.chapters {
                storedChapterDownloads[Self.readingKey(id, sectionID)] =
                    stale.contains(sectionID) ? .updateAvailable(bytes: chapter.bytes) : .downloaded(bytes: chapter.bytes)
            }
            storedDownloadBadges[id] = offline.badge(bookID: id, book: book, updating: false, checkingUpdates: checkingUpdates)
        }
        downloadsTotalBytes = offline.totalSize()
        showDownloadProgress()
    }

    /// `chapterDownloads` and `downloadBadges`: what the store holds, with the chapters waiting and the one downloading
    /// (and how far) laid over it, and a stored book with downloads under way "updating". No file is read.
    func showDownloadProgress() {
        var chapters = storedChapterDownloads
        var badges = storedDownloadBadges
        if let downloads {
            for job in downloads.queue + [downloads.current].compactMap({ $0 }) {
                if case .chapter(let bookID, let sectionID) = job {
                    chapters[Self.readingKey(bookID, sectionID)] = job == downloads.current ? .downloading(downloads.fraction) : .queued
                }
                if badges[job.bookID] != nil { badges[job.bookID] = .updating }
            }
        }
        if chapters != chapterDownloads { chapterDownloads = chapters }
        if badges != downloadBadges { downloadBadges = badges }
    }

    /// Keeps the download state in step with `downloads` (until another manager replaces it): a job that ended reads its
    /// book's state again (the first book stored also saves the library for offline); what is queued and what runs, and
    /// how far, is laid over at once; a job that failed, or downloads stopped by a refusal, says so in the banner (the
    /// window's, and the Browse on Studio sheet's).
    func follow(_ downloads: DownloadManager) {
        downloads.onChange = { [weak self, weak downloads] bookID in
            guard let self, let downloads, self.downloads === downloads else { return }
            self.saveLibraryForOffline()
            self.refreshDownloadState(bookID: bookID)
        }
        downloads.onFailure = { [weak self, weak downloads] message in
            guard let self, let downloads, self.downloads === downloads else { return }
            self.alert = message
        }
        watchProgress(of: downloads)
    }

    /// The Studio's library, saved for offline once a book is stored and none is saved yet (`refreshLibrary` keeps it
    /// current from then on): without it, a change made offline would have no list to go into and be lost.
    func saveLibraryForOffline() {
        guard let offline, !isOffline, let info = libraryInfo, offline.library() == nil, !offline.bookIDs().isEmpty
        else { return }
        do { try offline.saveLibrary(info) } catch {
            Self.offlineLog.error("the library wasn't saved for offline: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func watchProgress(of downloads: DownloadManager) {
        withObservationTracking {
            _ = downloads.queue
            _ = downloads.current
            _ = downloads.fraction
        } onChange: { [weak self, weak downloads] in
            // Called before the change: the new values are read once it is made.
            Task { @MainActor [weak self, weak downloads] in
                guard let self, let downloads, self.downloads === downloads else { return }
                self.showDownloadProgress()
                self.watchProgress(of: downloads)
            }
        }
    }
}

/// The Studio's answers to a flush, collected by its `@Sendable` send closure.
private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [LibraryItem] = []
    func add(_ item: LibraryItem) { lock.lock(); stored.append(item); lock.unlock() }
    var items: [LibraryItem] { lock.lock(); defer { lock.unlock() }; return stored }
}
