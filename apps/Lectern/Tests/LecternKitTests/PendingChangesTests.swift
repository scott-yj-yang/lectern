import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Offline changes") struct PendingChangesTests {
    @Test func anOfflineStatusChangeShowsAtOnceAndWaits() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.setReadingStatus(.finished, keys: ["b_off1"])
        #expect(s.libraryItem(bookID: "b_off1")?.status == .finished)
        let file = store.root.appending(path: "pending.json")
        let pending = PendingChanges(url: file).load()
        #expect(pending.count == 1 && pending[0].setsStatus && pending[0].status == .finished)
        #expect(try perms(file) == 0o600)
        #expect(store.library()?.items.first?.status == .finished)      // the saved library shows it too
    }

    @Test func anOfflineTagChangeQueuesTheWholeTagList() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.changeTags(add: ["Later"], remove: [], keys: ["b_off1"])
        #expect(s.libraryItem(bookID: "b_off1")?.tags == ["Later"])
        let pending = PendingChanges(store: store).load()
        #expect(pending.count == 1 && !pending[0].setsStatus && pending[0].tags == ["Later"])
    }

    @Test func playingOfflineQueuesTheReadingStatus() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.markPlaybackStarted(bookID: "b_off1")
        #expect(s.libraryItem(bookID: "b_off1")?.status == .reading)
        #expect(PendingChanges(store: store).load().map(\.status) == [.reading])
    }

    private func change(_ t: Double, status: ReadingStatus? = .finished, tags: [String]? = nil) -> PendingChange {
        PendingChange(key: "b_off1", setsStatus: status != nil, status: status, tags: tags, changedAt: t)
    }

    @Test func reconnectingSendsChangesInOrderWithTheirTimes() async throws {
        let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
        let client = remoteClient(server)
        let pending = PendingChanges(url: tempDir().appending(path: "pending.json"))
        try pending.append(change(100)); try pending.append(change(200, status: nil, tags: ["Later"]))
        let sent = await pending.flush { c in
            try await client.patchLibrary(c.key, status: c.setsStatus ? .some(c.status) : nil, tags: c.tags, changedAt: c.changedAt)
        }
        #expect(sent == 2 && pending.load().isEmpty)
        let bodies = await server.requests.compactMap { bodyJSON($0) }
        #expect(bodies.map { $0["changed_at"] as? Double } == [100, 200])
        #expect(bodies[0]["status"] as? String == "finished" && bodies[1]["status"] == nil)
        #expect(bodies[1]["tags"] as? [String] == ["Later"])
    }

    @Test func aStaleAnswerKeepsTheStudiosRecord() async throws {
        let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
        let (s, store) = try offlineAppState(server); s.setWorkOffline(true)
        await s.setReadingStatus(.finished, keys: ["b_off1"])                 // offline: shown at once, queued
        await s.flushPending()                                                  // (setWorkOffline(false) would open SSE)
        #expect(s.libraryItem(bookID: "b_off1")?.status == .reading)          // the Studio's later change wins
        #expect(PendingChanges(url: store.root.appending(path: "pending.json")).load().isEmpty)
        #expect(store.library()?.items.first?.status == .reading)
        #expect(store.library()?.items.first?.stale == false)                 // never stored as stale
    }

    @Test func theStudioAnsweringAgainSendsWhatWasQueued() async throws {
        let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
        let (s, store) = try offlineAppState(server); s.setWorkOffline(true)
        await s.setReadingStatus(.finished, keys: ["b_off1"])
        s.leftOffline()
        #expect(await eventually { PendingChanges(store: store).load().isEmpty })
        #expect(await server.requests.count == 1)
    }

    @Test func aDeletedItemDropsItsChangeAndALostConnectionKeepsTheRest() async throws {
        let pending = PendingChanges(url: tempDir().appending(path: "pending.json"))
        for t in [100.0, 200, 300] { try pending.append(change(t)) }
        let tries = Locked<[Double]>([])
        let send: @Sendable (PendingChange) async throws -> LibraryItem? = { c in
            tries.withLock { $0.append(c.changedAt) }
            if c.changedAt == 100 { throw APIClientError.http(status: 404, message: "gone") }   // deleted on the Studio
            throw APIClientError.unreachable("no route")                                       // then the link drops
        }
        #expect(await pending.flush(send: send) == 1)
        #expect(pending.load().map(\.changedAt) == [200, 300] && tries.value == [100, 200])   // in order, no loop
        #expect(await pending.flush(send: send) == 0 && tries.value == [100, 200, 200])      // the next flush tries once
    }
}
