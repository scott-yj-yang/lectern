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
    public static let notDownloaded = "This chapter isn't downloaded."
    static let offlineLog = Logger(subsystem: "local.lectern.app", category: "offline")

    /// The Library and the Read page work from the store: a remote app with a store (or the demo, which sets this state
    /// itself) whose Studio can't be reached, or that works offline.
    public var isOffline: Bool {
        guard isRemote, offline != nil || isPreview else { return false }
        if workOffline { return true }
        if case .unreachable = connection { return true }
        return false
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
        if workOffline, case .stream? = player.source { player.stop() }
        let streamed: String? = {
            guard case .stream? = player.source, let (bookID, sectionID) = player.item?.chapter else { return nil }
            return Self.readingKey(bookID, sectionID)
        }()
        for key in readings.keys where key != streamed {
            guard let (bookID, sectionID) = Self.readingParts(key) else { continue }
            showStoredReading(bookID: bookID, sectionID: sectionID)
        }
        refreshDownloadState()
    }

    /// Back from offline (the Studio answers again, or Work Offline is off): downloads go on, and the chapters found not
    /// downloaded are read from the Studio again.
    func leftOffline() {
        offlineShown = false
        downloads?.resume()
        for (key, reading) in readings where !reading.isPlayable && readingProblems[key] == Self.notDownloaded {
            guard let (bookID, sectionID) = Self.readingParts(key) else { continue }
            Task { await loadReading(bookID: bookID, sectionID: sectionID) }
        }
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
            readingProblems[key] = Self.notDownloaded
            // Its text instead (every section's is stored with the book): the page shows it at once.
            if sectionTexts[key] == nil, let text = offline?.sectionText(bookID: bookID, sectionID: sectionID) {
                sectionTexts[key] = text
            }
        }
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
    /// book's state again; what is queued and what runs, and how far, is laid over at once.
    func follow(_ downloads: DownloadManager) {
        downloads.onChange = { [weak self, weak downloads] bookID in
            guard let self, let downloads, self.downloads === downloads else { return }
            self.refreshDownloadState(bookID: bookID)
        }
        watchProgress(of: downloads)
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
