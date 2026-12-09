import Foundation
import Testing
@testable import LecternKit

@Suite("Offline store") struct OfflineStoreTests {
    @Test func oneStudioOneStore() {
        let a = OfflineStore.serverKey(for: URL(string: "https://Studio.example.ts.net/")!)
        #expect(a == OfflineStore.serverKey(for: URL(string: "https://studio.example.ts.net")!))
        #expect(a == OfflineStore.serverKey(for: URL(string: "https://studio.example.ts.net:443")!))
        #expect(a != OfflineStore.serverKey(for: URL(string: "http://127.0.0.1:8000")!) && a.count == 16)
    }

    @Test func makingAStoreTouchesNoDisk() {
        let base = tempDir().appending(path: "never")
        _ = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: base)
        #expect(!FileManager.default.fileExists(atPath: base.path))
    }

    @Test func writesArePrivateAtomicAndInsideTheBook() throws {
        let store = OfflineStore(baseURL: URL(string: "https://studio.example.ts.net")!, base: tempDir())
        try store.write(Data("x".utf8), "chapters/s01.m4a", bookID: "b_off1")
        let file = store.root.appending(path: "b_off1/chapters/s01.m4a")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: store.root.appending(path: "b_off1").path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: store.root.appending(path: "b_off1/chapters").path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: store.root.path)[.posixPermissions] as? Int == 0o700)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".part"))
        try store.write(Data("y".utf8), "chapters/s01.m4a", bookID: "b_off1")          // replaces in place
        #expect(try Data(contentsOf: file) == Data("y".utf8))
        #expect(throws: (any Error).self) { try store.write(Data(), "../escape", bookID: "b_off1") }
        #expect(throws: (any Error).self) { try store.write(Data(), "x", bookID: "../b") }
    }

    @Test func aChapterCountsOnlyWhenItsTimingsMatchItsAudio() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data("a".utf8), "chapters/s01.m4a", bookID: "b_off1")
        try store.write(encoded(offlineReading("s01", jobID: "j_1")), "chapters/s01.reading.json", bookID: "b_off1")
        var m = OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:],
                                chapters: ["s01": OfflineChapter(jobId: "j_1", bytes: 1, durationS: 2, timing: .words, downloadedAt: 1)])
        try store.saveManifest(m)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        m.chapters["s01"]?.jobId = "j_0"; try store.saveManifest(m)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") == nil)
    }

    @Test func staleAndBadges() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let stored = OfflineChapter(jobId: "j_1", bytes: 1, durationS: 2, timing: .words, downloadedAt: 1)
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:],
                                               chapters: ["s01": stored, "s02": stored]))
        let book = offlineBook(rendered: ["s01": "j_2", "s02": "j_1", "s03": "j_1"])
        #expect(store.staleChapters(bookID: "b_off1", book: book) == ["s01"])
        #expect(store.badge(bookID: "b_off1", book: book, updating: false) == .updateAvailable(1))
        #expect(store.badge(bookID: "b_off1", book: offlineBook(rendered: ["s01": "j_1", "s02": "j_1", "s03": "j_1"]), updating: false)
                == .partly(downloaded: 2, rendered: 3))
        #expect(store.badge(bookID: "b_off1", book: offlineBook(rendered: ["s01": "j_1", "s02": "j_1"]), updating: false) == .downloaded)
        #expect(store.badge(bookID: "b_off1", book: book, updating: true) == .updating)
        #expect(store.staleChapters(bookID: "b_off1", book: offlineBook(rendered: [:])).isEmpty)   // gone on the Studio: keep
        #expect(store.badge(bookID: "b_none", book: book, updating: false) == nil)
        #expect(DownloadBadge.partly(downloaded: 1, rendered: 2).title == "Partly downloaded")
        #expect(DownloadBadge.downloaded.title == "Downloaded" && DownloadBadge.updating.title == "Updating…"
                && DownloadBadge.updateAvailable(2).title == "Update available")
    }

    @Test func aRepackagedChapterIsStale() throws {
        // A repackage keeps the render's job_id but lays the file out again: the length changes.
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let stored = OfflineChapter(jobId: "j_1", bytes: 1, durationS: 2, timing: .words, downloadedAt: 1)
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:],
                                               chapters: ["s01": stored, "s02": stored]))
        let book = offlineBook(rendered: ["s01": "j_1", "s02": "j_1"], durationS: ["s01": 2.0, "s02": 2.8])
        #expect(store.staleChapters(bookID: "b_off1", book: book) == ["s02"])
        #expect(store.badge(bookID: "b_off1", book: book, updating: false) == .updateAvailable(1))
        let jitter = offlineBook(rendered: ["s01": "j_1", "s02": "j_1"], durationS: ["s02": 2.004])
        #expect(store.staleChapters(bookID: "b_off1", book: jitter).isEmpty)
    }

    @Test func resourcesStayInsideTheSource() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data("body{}".utf8), "source/OEBPS/css/style.css", bookID: "b_off1")
        try store.write(Data("<html/>".utf8), "source/OEBPS/ch1.xhtml", bookID: "b_off1")
        try store.write(Data("a{}".utf8), "x.css", bookID: "b_off1")             // in the book, but outside source/
        let outside = tempDir().appending(path: "outside.css"); try Data("b{}".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: store.root.appending(path: "b_off1/source/OEBPS/css/evil.css"),
                                                   withDestinationURL: outside)
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/css/style.css")?.1 == "text/css")
        // Every bad path has an allowed extension and names a real file, so only confinement can refuse it.
        for bad in ["OEBPS/css/evil.css", "../x.css", "OEBPS/%2E%2E/%2E%2E/x.css", "OEBPS/../../x.css", outside.path] {
            #expect(store.resource(bookID: "b_off1", epubPath: bad) == nil, "\(bad)")
        }
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/ch1.xhtml") == nil)  // pages come from pages/, not here
    }

    @Test func aFolderCalledPagesDoesNotMakeAResourceHTML() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data("p{}".utf8), "source/OEBPS/pages/style.css", bookID: "b_off1")
        try store.write(Data([1]), "source/OEBPS/pages/img.png", bookID: "b_off1")
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/pages/style.css")?.1 == "text/css")
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/pages/img.png")?.1 == "image/png")
    }

    @Test func anAbsolutePathIsRefusedEvenWhenItNamesARealFile() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let outside = tempDir().appending(path: "abs.css"); try Data("b{}".utf8).write(to: outside)
        try store.write(Data("x".utf8), "cover", bookID: "b_off1")
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(store.resource(bookID: "b_off1", epubPath: outside.path) == nil)
    }

    @Test func differentPortsAreDifferentStores() {
        #expect(OfflineStore.serverKey(for: URL(string: "http://127.0.0.1:8000")!)
                != OfflineStore.serverKey(for: URL(string: "http://127.0.0.1:8001")!))
    }

    @Test func anExistingBaseFolderIsTightenedAndAStalePartIsReplacedPrivately() throws {
        let base = tempDir()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: base)
        let book = store.root.appending(path: "b_off1")
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        let stale = book.appending(path: "cover.part")
        try Data("old".utf8).write(to: stale)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stale.path)
        try store.write(Data("new".utf8), "cover", bookID: "b_off1")
        #expect(try FileManager.default.attributesOfItem(atPath: base.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: book.appending(path: "cover").path)[.posixPermissions] as? Int == 0o600)
        #expect(store.cover(bookID: "b_off1") == Data("new".utf8))
    }

    @Test func pagesTextCoverAndLibraryComeBackFromDisk() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data("<p data-pid=\"p1\">Hi</p>".utf8), "pages/s01.html", bookID: "b_off1")
        try store.write(Data([1, 2, 3]), "cover", bookID: "b_off1")
        try store.write(encoded(SectionText(id: "s01", title: "One", paragraphs: [])), "sections/s01.json", bookID: "b_off1")
        try store.write(encoded(offlineBook(rendered: [:])), "book.json", bookID: "b_off1")
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1,
                                               pages: ["s01": "OEBPS/ch1.xhtml"], chapters: [:]))
        let page = try #require(store.page(bookID: "b_off1", sectionID: "s01"))
        #expect(page.location == "/studio/books/b_off1/epub/OEBPS/ch1.xhtml" && String(data: page.data, encoding: .utf8)!.contains("data-pid"))
        #expect(store.page(bookID: "b_off1", sectionID: "s02") == nil)
        #expect(store.cover(bookID: "b_off1") == Data([1, 2, 3]))
        #expect(store.sectionText(bookID: "b_off1", sectionID: "s01")?.title == "One")
        #expect(store.book(id: "b_off1")?.sections.count == 3)
        #expect(store.library() == nil)
        let info = LibraryInfo(entries: 2, tags: ["a"])
        try store.saveLibrary(info)
        #expect(store.library() == info)
        #expect(try FileManager.default.attributesOfItem(atPath: store.root.appending(path: "library.json").path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func partialsAreDiscarded() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let book = store.root.appending(path: "b_off1")
        for rel in ["chapters/s01.m4a", "chapters/s01.m4a.part", "chapters/s02.next.m4a", "cover.part", "source.part/a/b.css", "source/OEBPS/ch1.xhtml"] {
            try store.write(Data("x".utf8), rel, bookID: "b_off1")
        }
        store.discardPartials(bookID: "b_off1")
        let fm = FileManager.default
        for gone in ["chapters/s01.m4a.part", "chapters/s02.next.m4a", "cover.part", "source.part"] {
            #expect(!fm.fileExists(atPath: book.appending(path: gone).path), "\(gone)")
        }
        for kept in ["chapters/s01.m4a", "source/OEBPS/ch1.xhtml"] {
            #expect(fm.fileExists(atPath: book.appending(path: kept).path), "\(kept)")
        }
    }

    @Test func removeAndSizes() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data(count: 10), "cover", bookID: "b_off1")
        try store.write(Data(count: 20), "chapters/s01.m4a", bookID: "b_off1")
        #expect(store.size(bookID: "b_off1") == 30 && store.totalSize() == 30)
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:], chapters: [:]))
        #expect(store.bookIDs() == ["b_off1"])
        try store.remove(bookID: "b_off1"); #expect(store.bookIDs().isEmpty && store.totalSize() == 0)
        #expect(Format.bytes(18_400_000) == "18.4 MB")
    }

    @Test func theExtractedEPUBServesItsStylesheet() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let zip = tempDir().appending(path: "t.epub"); try tinyEPUB().write(to: zip)
        let dest = store.root.appending(path: "b_off1/source")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let ditto = Process(); ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, dest.path]; try ditto.run(); ditto.waitUntilExit()
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/css/style.css")?.0 == Data("body{}".utf8))
    }
}
