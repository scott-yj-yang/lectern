import Foundation
import Testing
@testable import LecternKit

@Suite("Files to disk") struct DownloadFileTests {
    private func perms(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func aFileArrivesWholeAndPrivate() async throws {
        let bytes = Data((0..<300_000).map { UInt8($0 % 253) })
        let server = StubServer(); await server.on("GET /studio/books/b_1/source", ranged: bytes, contentType: "application/epub+zip")
        let dest = tempDir().appending(path: "book/source.epub")
        let n = try await remoteClient(server).downloadFile(path: "/studio/books/b_1/source", to: dest, chunk: 100_000)
        let stored = try Data(contentsOf: dest)
        #expect(n == 300_000 && stored == bytes)
        #expect((try perms(dest)) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: dest.path + ".part"))
    }

    @Test func aFailedDownloadLeavesNoPart() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_1/source", status: 500, json: #"{"error":{"message":"boom"}}"#)
        let dest = tempDir().appending(path: "source.epub")
        await #expect(throws: (any Error).self) { _ = try await remoteClient(server).downloadFile(path: "/studio/books/b_1/source", to: dest) }
        #expect(!FileManager.default.fileExists(atPath: dest.path) && !FileManager.default.fileExists(atPath: dest.path + ".part"))
    }

    @Test func theFolderItCreatesIsPrivateAndAStalePartIsReplaced() async throws {
        let bytes = Data(repeating: 7, count: 1000)
        let server = StubServer(); await server.on("GET /f", ranged: bytes, contentType: "audio/mp4")
        let dest = tempDir().appending(path: "a/b/ch.next.m4a")
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: 5000).write(to: URL(fileURLWithPath: dest.path + ".part"))
        try Data("old".utf8).write(to: dest)
        let n = try await remoteClient(server).downloadFile(path: "/f", to: dest, chunk: 400)
        let stored = try Data(contentsOf: dest)
        #expect(n == 1000 && stored == bytes)
        #expect(!FileManager.default.fileExists(atPath: dest.path + ".part"))
        #expect((try perms(dest)) == 0o600)
        let fresh = tempDir().appending(path: "new/deeper/f.bin")
        _ = try await remoteClient(server).downloadFile(path: "/f", to: fresh)
        #expect((try perms(fresh.deletingLastPathComponent())) == 0o700)
    }

    @Test func aFileReplacedMidDownloadLeavesTheOldCopyAndNoPart() async throws {
        let server = StubServer(); await server.on("GET /f", ranged: Data(repeating: 1, count: 3000), contentType: "audio/mp4")
        await server.onRequest { s, req in
            if req.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { s.replaceRanged("GET /f", bytes: Data(repeating: 2, count: 3500)) }
        }
        let dest = tempDir().appending(path: "f.bin")
        try Data("kept".utf8).write(to: dest)
        await #expect(throws: RangeStreamError.changed) { _ = try await remoteClient(server).downloadFile(path: "/f", to: dest, chunk: 1000) }
        #expect((try Data(contentsOf: dest)) == Data("kept".utf8))
        #expect(!FileManager.default.fileExists(atPath: dest.path + ".part"))
    }

    @Test func cancellationRemovesThePart() async throws {
        let server = StubServer(); await server.on("GET /f", ranged: Data(repeating: 1, count: 3000), contentType: "audio/mp4")
        let dest = tempDir().appending(path: "f.bin")
        let client = remoteClient(server)
        let task = Task { try await client.downloadFile(path: "/f", to: dest, chunk: 100, progress: { _, _ in withUnsafeCurrentTask { $0?.cancel() } }) }
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: dest.path) && !FileManager.default.fileExists(atPath: dest.path + ".part"))
    }

    @Test func progressCountsUpToTheLength() async throws {
        let server = StubServer(); await server.on("GET /f", ranged: Data(repeating: 1, count: 250), contentType: "audio/mp4")
        let seen = Locked<[Int64]>([])
        _ = try await remoteClient(server).downloadFile(path: "/f", to: tempDir().appending(path: "f"), chunk: 100,
                                                        progress: { done, total in seen.withLock { $0.append(done); _ = total } })
        #expect(seen.value == [100, 200, 250])
    }

    @Test func rawJSONReturnsTheBodyAsServed() async throws {
        let body = #"{ "b":1,  "a":[2,1] }"#
        let server = StubServer(); await server.on("GET /studio/books", json: body)
        let data = try await remoteClient(server).rawJSON(path: "/studio/books")
        #expect(String(decoding: data, as: UTF8.self) == body)
    }
}
