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
