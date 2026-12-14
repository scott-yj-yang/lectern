import AVFoundation
import Foundation

/// Inclusive byte range; `end == nil` reads to the end of the file.
public struct ByteRange: Equatable, Sendable {
    public var start: Int64
    public var end: Int64?
    public init(start: Int64, end: Int64? = nil) { self.start = start; self.end = end }
    public var header: String { end.map { "bytes=\(start)-\($0)" } ?? "bytes=\(start)-" }
}

public struct ContentRange: Equatable, Sendable {
    public var start: Int64
    public var end: Int64
    public var total: Int64?
}

extension ContentRange {
    /// `bytes 0-99/1000` or `bytes 0-99/*`.
    public init?(header: String) {
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0] == "bytes" else { return nil }
        let halves = parts[1].split(separator: "/", maxSplits: 1)
        guard halves.count == 2 else { return nil }
        let span = halves[0].split(separator: "-")
        guard span.count == 2, let start = Int64(span[0]), let end = Int64(span[1]) else { return nil }
        self.init(start: start, end: end, total: Int64(halves[1]))
    }
}

public enum RangePlan {
    public static let streamChunk: Int64 = 512 * 1024
    public static let downloadChunk: Int64 = 8 * 1024 * 1024

    /// Consecutive ranges covering `[offset, min(offset + length, total))`; empty when `offset >= total`.
    public static func chunks(offset: Int64, length: Int64?, total: Int64, size: Int64) -> [ByteRange] {
        let stop = min(length.map { offset + $0 } ?? total, total)
        guard offset >= 0, offset < stop, size > 0 else { return [] }
        var out: [ByteRange] = []
        var next = offset
        while next < stop {
            let last = min(next + size, stop) - 1
            out.append(ByteRange(start: next, end: last))
            next = last + 1
        }
        return out
    }
}

public struct RangedBytes: Sendable {
    public var data: Data
    public var range: ContentRange?
    public var mimeType: String?
}

public enum RangeStreamError: Error, Equatable, LocalizedError {
    case noLength, changed

    public var errorDescription: String? {
        switch self {
        case .noLength: return "The Studio sent this audio without its length, so it can't be streamed."
        case .changed: return "This audio changed on the Studio while it played. Play it again to hear the new version."
        }
    }
}

public struct StreamInfo: Equatable, Sendable {
    public var length: Int64
    public var mimeType: String
    public var uti: String
}

extension APIClient {
    /// One ranged GET. A 200 (a proxy that ignored Range) is sliced to the range here.
    public func fetchRange(path: String, query: [URLQueryItem] = [], range: ByteRange) async throws -> RangedBytes {
        var req = request("GET", path, query: query, accept: "*/*")
        req.setValue(range.header, forHTTPHeaderField: "Range")
        let (data, response) = try await performWithResponse(req)
        let mime = response.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }
        if response.statusCode == 206 {
            return RangedBytes(data: data, range: response.value(forHTTPHeaderField: "Content-Range").flatMap(ContentRange.init(header:)),
                               mimeType: mime)
        }
        let total = Int64(data.count)
        let start = min(range.start, total)
        let end = min(range.end.map { $0 + 1 } ?? total, total)
        return RangedBytes(data: Data(data[Int(start)..<Int(max(start, end))]),
                           range: ContentRange(start: start, end: max(start, end) - 1, total: total), mimeType: mime)
    }
}

public struct RangeStreamer: Sendable {
    public let path: String
    public let query: [URLQueryItem]
    private let fetch: @Sendable (ByteRange) async throws -> RangedBytes

    public init(path: String, query: [URLQueryItem] = [], fetch: @escaping @Sendable (ByteRange) async throws -> RangedBytes) {
        self.path = path; self.query = query; self.fetch = fetch
    }

    public init(path: String, query: [URLQueryItem] = [], client: APIClient) {
        self.init(path: path, query: query, fetch: { try await client.fetchRange(path: path, query: query, range: $0) })
    }

    /// Length and type of the file, from one `bytes=0-1` request.
    public func info() async throws -> StreamInfo {
        let reply = try await fetch(ByteRange(start: 0, end: 1))
        guard let total = reply.range?.total else { throw RangeStreamError.noLength }
        let mime = reply.mimeType ?? "application/octet-stream"
        let uti: String
        switch mime {
        case "audio/mp4": uti = AVFileType.m4a.rawValue
        case "audio/mpeg": uti = AVFileType.mp3.rawValue
        default: uti = AVFileType.mp4.rawValue
        }
        return StreamInfo(length: total, mimeType: mime, uti: uti)
    }

    /// Fetches the chunks in order and hands each to `deliver` (false stops quietly). A reply whose total differs
    /// from `total` (or is missing: nothing to compare), or a 416 inside the length we were told, means the file was replaced: `.changed`.
    public func read(offset: Int64, length: Int64?, total: Int64, chunk: Int64 = RangePlan.streamChunk,
                     deliver: @Sendable (Data) async -> Bool) async throws {
        for range in RangePlan.chunks(offset: offset, length: length, total: total, size: chunk) {
            try Task.checkCancellation()
            let reply: RangedBytes
            do {
                reply = try await fetch(range)
            } catch APIClientError.http(status: 416, _) {
                throw RangeStreamError.changed
            }
            if reply.range?.total != total { throw RangeStreamError.changed }
            if !(await deliver(reply.data)) { return }
        }
    }
}

/// Appends to the `.part` file from the streamer's `@Sendable` deliver closure; the reads are sequential.
private final class PartSink: @unchecked Sendable {
    private let handle: FileHandle
    private(set) var written: Int64 = 0
    private(set) var failure: (any Error)?
    init(handle: FileHandle) { self.handle = handle }
    func append(_ data: Data) -> Bool {
        do { try handle.write(contentsOf: data); written += Int64(data.count); return true } catch { failure = error; return false }
    }
    func close() { try? handle.close() }
}

extension APIClient {
    /// The GET body exactly as served (offline copies keep the service's own JSON).
    public func rawJSON(path: String) async throws -> Data {
        try await perform(request("GET", path))
    }

    /// Fetches the file in `chunk`-sized ranges into `<destination>.part` (0600; the parent folder 0700 when this
    /// creates it), then renames it onto `destination` and returns the byte count. Any error, cancellation included,
    /// removes the `.part` and leaves `destination` as it was. A file that changes while it downloads throws
    /// `RangeStreamError.changed`: the caller starts again, so two versions are never mixed.
    @discardableResult
    public func downloadFile(path: String, query: [URLQueryItem] = [], to destination: URL,
                             chunk: Int64 = RangePlan.downloadChunk,
                             progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> Int64 {
        let fm = FileManager.default
        let part = URL(fileURLWithPath: destination.path + ".part")
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let sink = PartSink(handle: try FileHandle(forWritingTo: part))
        do {
            let streamer = RangeStreamer(path: path, query: query, client: self)
            let info = try await streamer.info()
            try await streamer.read(offset: 0, length: nil, total: info.length, chunk: chunk) { data in
                let ok = sink.append(data)
                if ok { progress?(sink.written, info.length) }
                return ok
            }
            if let failure = sink.failure { throw failure }
            guard sink.written == info.length else { throw RangeStreamError.changed }
            sink.close()
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: part)
            } else {
                try fm.moveItem(at: part, to: destination)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)   // replaceItemAt keeps the old file's mode
            return info.length
        } catch {
            sink.close()
            try? fm.removeItem(at: part)
            throw error
        }
    }
}
