import Foundation
import Testing
@testable import LecternKit

/// The Library's "Downloaded" filter (Task 23): only the stored books, and it counts as a filter.
@Suite("Library downloads")
struct LibraryDownloadsTests {
    private func rows(_ query: LibraryQuery, downloaded: Set<String>? = nil) -> [LibraryRow] {
        LibraryModel.rows(items: PreviewData.libraryInfo.items, books: PreviewData.books, jobs: [], queue: nil,
                          takes: [:], query: query, downloaded: downloaded)
    }

    @Test func theDownloadedFilterKeepsStoredBooks() {
        var q = LibraryQuery(); q.downloaded = true
        let kept = rows(q, downloaded: [PreviewData.bookID])
        #expect(kept.map(\.id) == [PreviewData.bookID] && q.isFiltered)
    }

    @Test func theFilterWithNothingStoredShowsNothing() {
        var q = LibraryQuery(); q.downloaded = true
        #expect(rows(q, downloaded: []).isEmpty)
        #expect(rows(q).isEmpty)          // on, and no set given: nothing is known to be stored
    }

    @Test func aSetAloneFiltersForTheOfflineLibrary() {
        let kept = rows(LibraryQuery(), downloaded: [PreviewData.bookID, PreviewData.steepBook.id])
        #expect(Set(kept.map(\.id)) == [PreviewData.bookID, PreviewData.steepBook.id])
    }

    @Test func withoutTheFilterOrASetEveryRowStays() {
        let all = rows(LibraryQuery())
        #expect(all.count == PreviewData.libraryInfo.items.count)
        #expect(!LibraryQuery().isFiltered)
    }
}

/// Removing downloads, and what the Studio-only actions do offline.
@MainActor @Suite("Removing downloads") struct RemovingDownloadsTests {
    /// b_off1 (from `offlineAppState`) plus a second stored book b_off2.
    private func twoBooks() throws -> (AppState, OfflineStore) {
        let (s, store) = try offlineAppState()
        try store.write(encoded(offlineBook(id: "b_off2", rendered: [:])), "book.json", bookID: "b_off2")
        try store.saveManifest(OfflineManifest(bookId: "b_off2", source: "epub", downloadedAt: 1, pages: [:], chapters: [:]))
        try store.saveLibrary(LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "Offline"),
                                                  LibraryItem(key: "b_off2", kind: "book", title: "Two")]))
        return (s, store)
    }

    @Test func removingABookWhileOfflineTakesItOutOfTheLibrary() throws {
        let (s, store) = try twoBooks()
        s.setWorkOffline(true)
        #expect(Set(s.books.map(\.id)) == ["b_off1", "b_off2"])
        s.removeDownload(bookID: "b_off1")
        #expect(store.bookIDs() == ["b_off2"] && s.books.map(\.id) == ["b_off2"])
        #expect(s.libraryInfo?.items.map(\.key) == ["b_off2"] && s.downloadBadges["b_off1"] == nil)
        #expect(s.chapterDownloads.keys.allSatisfy { !$0.hasPrefix("b_off1/") })
    }

    @Test func removingABookOnlineKeepsTheOthers() throws {
        let (s, store) = try twoBooks()
        s.refreshDownloadState()
        #expect(s.downloadBadges["b_off1"] != nil)
        s.removeDownload(bookID: "b_off1")
        #expect(store.bookIDs() == ["b_off2"] && s.downloadBadges["b_off1"] == nil && s.downloadBadges["b_off2"] != nil)
    }

    @Test func removeAllDeletesEveryStoredBookAndCancelsWhatIsQueued() throws {
        let (s, store) = try twoBooks()
        s.setWorkOffline(true)                       // paused: a download asked for waits in the queue
        s.downloads?.downloadBook("b_queued")        // nothing stored for it yet
        #expect(s.downloads?.queue.contains(.book(bookID: "b_queued")) == true)
        #expect(s.removeAllDownloads() == nil)
        #expect(store.bookIDs().isEmpty && s.books.isEmpty && s.downloadBadges.isEmpty)
        #expect(s.downloads?.queue.isEmpty == true)
        #expect(s.downloadsTotalBytes == 0)
    }

    @Test func theStudioOnlyActionsNeedTheStudio() throws {
        let (s, _) = try offlineAppState()
        #expect(s.studioActionsEnabled)
        s.setWorkOffline(true)
        #expect(!s.studioActionsEnabled)
        s.setWorkOffline(false)
        #expect(s.studioActionsEnabled)
    }
}
