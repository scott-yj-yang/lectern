import AVFoundation
import Foundation
import Testing
@testable import LecternKit

@Suite("Range streaming") struct RangeStreamingTests {
    @Test func chunksCoverTheRequestedBytes() {
        let k: Int64 = 512 * 1024
        #expect(RangePlan.chunks(offset: 0, length: nil, total: 1_200_000, size: k).map(\.header)
                == ["bytes=0-524287", "bytes=524288-1048575", "bytes=1048576-1199999"])
        #expect(RangePlan.chunks(offset: 1000, length: 10, total: 5000, size: k).map(\.header) == ["bytes=1000-1009"])
        #expect(RangePlan.chunks(offset: 4990, length: 100, total: 5000, size: k).map(\.header) == ["bytes=4990-4999"])
        #expect(RangePlan.chunks(offset: 5000, length: nil, total: 5000, size: k).isEmpty)
    }

    @Test func contentRangesParse() {
        #expect(ContentRange(header: "bytes 0-99/1000") == ContentRange(start: 0, end: 99, total: 1000))
        #expect(ContentRange(header: "bytes 5-9/*")?.total == nil && ContentRange(header: "items 1-2/3") == nil)
        #expect(ByteRange(start: 100).header == "bytes=100-" && ByteRange(start: 0, end: 99).header == "bytes=0-99")
    }

    @Test func aStreamReadsEveryByteWithTheKeyInTheHeader() async throws {
        let bytes = Data((0..<1_300_000).map { UInt8($0 % 251) })
        let server = StubServer(); await server.on("GET /studio/books/b_1/chapters/s01/audio", ranged: bytes, contentType: "audio/mp4")
        let streamer = RangeStreamer(path: "/studio/books/b_1/chapters/s01/audio", client: remoteClient(server))
        let info = try await streamer.info()
        #expect(info.length == 1_300_000 && info.uti == AVFileType.m4a.rawValue)
        let got = Locked(Data())
        try await streamer.read(offset: 0, length: nil, total: info.length) { data in got.withLock { $0.append(data) }; return true }
        #expect(got.value == bytes)
        #expect(await server.calls("GET /studio/books/b_1/chapters/s01/audio") == 4)
        for req in await server.requests {
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer k-123")
            #expect(req.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=") == true && req.url?.query == nil)
        }
    }

    @Test func aFileReplacedMidStreamIsReported() async throws {
        let server = StubServer(); let path = "/studio/books/b_1/chapters/s01/audio"
        await server.on("GET \(path)", ranged: Data(count: 1_100_000), contentType: "audio/mp4")
        let streamer = RangeStreamer(path: path, client: remoteClient(server))
        let total = try await streamer.info().length
        await #expect(throws: RangeStreamError.changed) {
            try await streamer.read(offset: 0, length: nil, total: total) { _ in
                await server.replaceRanged("GET \(path)", bytes: Data(count: 900_000)); return true
            }
        }
    }

    @Test func aFileShrunkPastTheNextChunkIsReported() async throws {
        let server = StubServer(); let path = "/studio/takes/t_1/audio"
        await server.on("GET \(path)", ranged: Data(count: 1_100_000), contentType: "audio/mp4")
        let streamer = RangeStreamer(path: path, client: remoteClient(server))
        await #expect(throws: RangeStreamError.changed) {
            try await streamer.read(offset: 0, length: nil, total: 1_100_000) { _ in
                await server.replaceRanged("GET \(path)", bytes: Data(count: 100)); return true
            }
        }
    }

    @Test func aProxyThatIgnoresRangesStillWorks() async throws {
        let server = StubServer()
        await server.on("GET /studio/takes/t_1/audio", bytes: Data((0..<100).map(UInt8.init)), contentType: "audio/mp4")
        let r = try await remoteClient(server).fetchRange(path: "/studio/takes/t_1/audio", range: ByteRange(start: 10, end: 19))
        #expect(r.data == Data((10..<20).map(UInt8.init)) && r.range == ContentRange(start: 10, end: 19, total: 100))
    }

    @Test func noLengthAndStoppingEarly() async throws {
        let none = RangeStreamer(path: "/x", fetch: { _ in RangedBytes(data: Data([1]), range: ContentRange(start: 0, end: 0, total: nil), mimeType: nil) })
        await #expect(throws: RangeStreamError.noLength) { _ = try await none.info() }
        let server = StubServer(); await server.on("GET /a", ranged: Data(count: 1_000_000), contentType: "audio/mpeg")
        let s = RangeStreamer(path: "/a", client: remoteClient(server))
        #expect(try await s.info().uti == AVFileType.mp3.rawValue)
        let n = Locked(0)
        try await s.read(offset: 0, length: nil, total: 1_000_000) { _ in n.withLock { $0 += 1 }; return false }
        #expect(n.value == 1)
    }

    @Test func aRefusedKeyIsMappedLikeAnyOtherRequest() async throws {
        let server = StubServer(); await server.on("GET /a", status: 401, json: "{}")
        await #expect(throws: APIClientError.refused(.badRemoteKey)) {
            _ = try await remoteClient(server).fetchRange(path: "/a", range: ByteRange(start: 0, end: 1))
        }
    }

    @Test func aReplyWithoutATotalDuringAReadIsReportedAsChanged() async throws {
        for range in [nil, ContentRange(start: 0, end: 0, total: nil)] {
            let streamer = RangeStreamer(path: "/x", fetch: { _ in RangedBytes(data: Data([1]), range: range, mimeType: nil) })
            await #expect(throws: RangeStreamError.changed) {
                try await streamer.read(offset: 0, length: nil, total: 10) { _ in true }
            }
        }
    }
}
