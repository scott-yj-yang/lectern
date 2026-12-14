import Foundation
import Testing
@testable import LecternKit

/// Records what the importer did, for the tests below.
private actor Log {
    var steps: [ImportStep] = []
    var imports = 0
    var refreshes = 0
    nonisolated let downloadBox = Downloads()
    var downloads: [String] { downloadBox.names }
    func step(_ s: ImportStep) { steps.append(s) }
    func snapshot() -> (steps: [ImportStep], imports: Int, refreshes: Int, downloads: [String]) {
        (steps, imports, refreshes, downloadBox.names)
    }
    func importCalled() -> Int { imports += 1; return imports }
    func refreshCalled() -> Int { refreshes += 1; return refreshes }
}

/// What requestDownload was asked for, behind a lock.
private final class Downloads: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var names: [String] { lock.withLock { list } }
    func add(_ name: String) { lock.withLock { list.append(name) } }
}

private let listed = LibraryItem(key: "d_1", kind: "discovered", name: "Snow.epub", title: "Snow", autoDiscovered: true,
                                 availability: .available)
private let inCloud = LibraryItem(key: "d_2", kind: "discovered", name: "Cloud.epub", title: "Cloud", autoDiscovered: true,
                                  availability: .inIcloud)
private let book = Book(id: "b_1", title: "Snow", author: "A. Writer")

private func importer(_ log: Log, importEntry: @escaping @Sendable (String) async throws -> Book,
                      refresh: @escaping @Sendable () async throws -> [LibraryItem] = { [] },
                      interval: Double = 2, timeout: Double = 300) -> DiscoveredImporter {
    DiscoveredImporter(importEntry: importEntry,
                       requestDownload: { item in log.downloadBox.add(item.name ?? item.title) },
                       refresh: refresh, sleep: { _ in }, interval: interval, timeout: timeout)
}

@Suite("Opening a listed book") struct DiscoveredImporterTests {
    @Test func importsAnAvailableBook() async {
        let log = Log()
        let result = await importer(log, importEntry: { key in #expect(key == "d_1"); _ = await log.importCalled(); return book })
            .run(listed) { await log.step($0) }
        #expect(result == .success(book))
        let seen = await log.snapshot()
        #expect(seen.steps == [.preparing] && seen.imports == 1 && seen.downloads.isEmpty)
    }

    @Test func downloadsFromICloudThenImports() async {
        let log = Log()
        let result = await importer(log, importEntry: { _ in
            if await log.importCalled() == 1 { throw APIClientError.http(status: 409, message: "This book is still in iCloud. Download it first.") }
            return book
        }, refresh: {
            let n = await log.refreshCalled()
            var fresh = inCloud
            fresh.availability = n == 1 ? .inIcloud : .available
            return [listed, fresh]
        }).run(inCloud) { await log.step($0) }
        #expect(result == .success(book))
        let seen = await log.snapshot()
        #expect(seen.steps == [.downloading, .preparing])
        #expect(seen.downloads == ["Cloud.epub"] && seen.refreshes == 2 && seen.imports == 2)
    }

    @Test func givesUpAfterTheTimeout() async {
        let log = Log()
        let result = await importer(log, importEntry: { _ in throw APIClientError.http(status: 409, message: "in iCloud") },
                                    refresh: { _ = await log.refreshCalled(); return [inCloud] }, interval: 1, timeout: 3)
            .run(inCloud) { await log.step($0) }
        #expect(result == .failure(ImportFailure(message: "The book didn't finish downloading from iCloud. Try again in a moment.")))
        let seen = await log.snapshot()
        #expect(seen.refreshes == 3 && seen.downloads.count == 1)
    }

    @Test func showsTheServicesReason() async {
        let log = Log()
        let result = await importer(log, importEntry: { _ in
            throw APIClientError.http(status: 422, message: "Apple Books protects this book, so Lectern can't read it.")
        }).run(listed) { await log.step($0) }
        #expect(result == .failure(ImportFailure(message: "Apple Books protects this book, so Lectern can't read it.")))
        let seen = await log.snapshot()
        #expect(seen.downloads.isEmpty && seen.steps == [.preparing])
    }

    @Test func aDownloadMacOSRefusesSaysWhatToDo() async {
        let failing = DiscoveredImporter(importEntry: { _ in throw APIClientError.http(status: 409, message: "in iCloud") },
                                         requestDownload: { _ in throw CocoaError(.fileReadNoPermission) },
                                         refresh: { [] }, sleep: { _ in })
        let result = await failing.run(inCloud) { _ in }
        #expect(result == .failure(ImportFailure(message: DiscoveredImporter.downloadRefused)))
    }

    @Test func aLocalFailureKeepsThisMacsWording() {
        #expect(DiscoveredImporter.downloadFailure(APIClientError.unreachable("x"), remote: false) == "The Lectern service is not running.")
        #expect(DiscoveredImporter.downloadFailure(APIClientError.unreachable("x"), remote: true) == ConnectionCopy.unreachable(remote: true))
        #expect(DiscoveredImporter.downloadFailure(CocoaError(.fileReadNoPermission)) == DiscoveredImporter.downloadRefused)
        #expect(DiscoveredImporter.downloadFailure(APIClientError.refused(.localOnly)) == Refusal.localOnly.message)
    }

    @Test func aDownloadTheStudioRefusesKeepsTheStudiosMessage() async {
        let studio = "macOS on the Studio didn't start downloading this book; open it once in Books on the Studio, then try again."
        let failing = DiscoveredImporter(importEntry: { _ in throw APIClientError.http(status: 409, message: "in iCloud") },
                                         requestDownload: { _ in throw APIClientError.http(status: 502, message: studio) },
                                         refresh: { [] }, sleep: { _ in })
        let result = await failing.run(inCloud) { _ in }
        #expect(result == .failure(ImportFailure(message: studio)))
    }
}

private func stubClient(_ server: StubServer) -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
              transport: { try await server.handle($0) })
}

@MainActor @Suite("Library state") struct LibraryStateTests {
    private func state(_ server: StubServer, items: [LibraryItem]) -> AppState {
        let state = AppState(client: stubClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.libraryInfo = LibraryInfo(discoverEnabled: true, items: items)
        return state
    }

    @Test func playbackMarksAnUnstartedBookReading() async throws {
        let server = StubServer()
        await server.on("PATCH /studio/library/b_1", json: #"{"key":"b_1","kind":"book","title":"T","status":"reading"}"#)
        let state = state(server, items: [LibraryItem(key: "b_1", title: "T", status: .toRead)])
        await state.markPlaybackStarted(bookID: "b_1")
        let body = try #require(await server.last?.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"status":"reading"}"#)
        #expect(state.libraryInfo?.items.first?.status == .reading)
    }

    @Test func playbackLeavesAFinishedBookAlone() async {
        let server = StubServer()
        let state = state(server, items: [LibraryItem(key: "b_1", title: "T", status: .finished)])
        await state.markPlaybackStarted(bookID: "b_1")
        #expect(await server.requests.isEmpty)
    }

    @Test func playbackDoesNothingOnAServiceWithoutTheLibrary() async {
        let server = StubServer()
        let state = state(server, items: [])
        state.libraryInfo = nil
        await state.markPlaybackStarted(bookID: "b_1")
        #expect(await server.requests.isEmpty)
    }

    @Test func ensureImportedAnswersAtOnceForABook() async {
        let server = StubServer()
        let state = state(server, items: [])
        #expect(await state.ensureImported(LibraryItem(key: "b_1", title: "T")) == "b_1")
        #expect(await server.requests.isEmpty)
    }

    @Test func ensureImportedImportsAListedBookOnce() async throws {
        let server = StubServer()
        try await server.on("POST /studio/discovered/d_1/import", fixture: "book")
        try await server.on("GET /studio/library", fixture: "library")
        let state = state(server, items: [listed])
        #expect(await state.ensureImported(listed) == "b_ab12cd34")
        #expect(state.book(id: "b_ab12cd34") != nil && state.importSteps["d_1"] == nil)
        #expect(state.libraryInfo?.items.count == 3)   // refreshed from the service
    }

    @Test func oneItemsStatusIsPatchedSeveralGoInOneBatch() async throws {
        let server = StubServer()
        await server.on("PATCH /studio/library/b_1", json: #"{"key":"b_1","kind":"book","title":"T","status":"finished"}"#)
        await server.on("POST /studio/library/batch", json: #"{"items":[{"key":"b_1","kind":"book","title":"T"},{"key":"d_1","kind":"discovered","title":"Snow"}]}"#)
        let state = state(server, items: [LibraryItem(key: "b_1", title: "T"), listed])
        await state.setReadingStatus(.finished, keys: ["b_1"])
        #expect(state.libraryInfo?.items.first?.status == .finished)
        await state.setReadingStatus(nil, keys: ["b_1", "d_1"])
        let body = try #require(bodyJSON(await server.last))
        #expect(body["status"] is NSNull && body["keys"] as? [String] == ["b_1", "d_1"])
        #expect(state.libraryInfo?.items.first?.status == nil)
    }

    @Test func aTagEveryItemHasIsRemovedElseAdded() async throws {
        let server = StubServer()
        await server.on("POST /studio/library/batch", json: #"{"items":[]}"#)
        let state = state(server, items: [LibraryItem(key: "b_1", title: "T", tags: ["Gift"]), LibraryItem(key: "b_2", title: "U")])
        await state.toggleTag("gift", keys: ["b_1", "b_2"])
        #expect(bodyJSON(await server.last)?["add_tags"] as? [String] == ["gift"])
        await state.toggleTag("gift", keys: ["b_1"])
        let body = try #require(bodyJSON(await server.last))
        #expect(body["remove_tags"] as? [String] == ["gift"] && body["status"] == nil)
    }

    @Test func theListIsFetchedAgainOnceItIsStale() async throws {
        let server = StubServer()
        try await server.on("GET /studio/library", fixture: "library")
        let state = state(server, items: [])
        await state.refreshLibraryIfStale(maxAge: 60)            // never fetched: fetch
        #expect(state.libraryInfo?.items.count == 3)
        await state.refreshLibraryIfStale(maxAge: 60)            // just fetched: nothing to do
        #expect(await server.requests.count == 1)
        state.libraryFetchedAt = Date().timeIntervalSince1970 - 120
        await state.refreshLibraryIfStale(maxAge: 60)            // older than a minute: fetch again
        #expect(await server.requests.count == 2)
    }

    @Test func aFailedImportIsShown() async {
        let server = StubServer()
        await server.on("POST /studio/discovered/d_1/import", status: 422,
                        json: #"{"error":{"message":"Lectern couldn't read this book's files.","code":"unreadable"}}"#)
        let state = state(server, items: [listed])
        #expect(await state.ensureImported(listed) == nil)
        #expect(state.importSteps["d_1"] == .failed("Lectern couldn't read this book's files."))
        #expect(state.alert == "Lectern couldn't read this book's files.")
    }
}
