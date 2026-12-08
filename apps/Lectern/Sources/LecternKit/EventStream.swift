import Foundation

/// One server-sent event.
public struct SSEMessage: Equatable, Sendable {
    public var event: String
    public var data: String
    public init(event: String, data: String) {
        self.event = event
        self.data = data
    }
}

/// Line-by-line SSE parser (`event:`, `data:`, `: comment`, blank line ends an event).
public struct SSEParser: Sendable {
    private var event: String?
    private var data: [String] = []
    private var line: [UInt8] = []

    public init() {}

    /// Feeds one byte of the stream (`bytes.lines` drops the empty lines that end SSE events,
    /// so the stream is split here, at LF; a trailing CR is removed by `consume(line:)`).
    public mutating func feed(_ byte: UInt8) -> SSEMessage? {
        guard byte == 0x0A else {
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        return consume(line: String(decoding: line, as: UTF8.self))
    }

    public mutating func consume(line raw: String) -> SSEMessage? {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if line.isEmpty {
            defer { event = nil; data = [] }
            guard !data.isEmpty else { return nil }
            return SSEMessage(event: event ?? "message", data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }  // comment, e.g. ": ping"
        let field: Substring, value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            let rest = line[line.index(after: colon)...]
            value = rest.hasPrefix(" ") ? rest.dropFirst() : rest
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        default: break  // id, retry
        }
        return nil
    }
}

/// A decoded `/studio/events` event.
public enum StudioEvent: Sendable, Equatable {
    case status(StudioStatus)
    case job(JobSummary)

    public init?(_ message: SSEMessage) {
        let data = Data(message.data.utf8)
        switch message.event {
        case "status":
            guard let s = try? StudioJSON.decode(StudioStatus.self, from: data) else { return nil }
            self = .status(s)
        case "job":
            guard let j = try? StudioJSON.decode(JobSummary.self, from: data) else { return nil }
            self = .job(j)
        default:
            return nil
        }
    }
}

public enum ConnectionState: Equatable, Sendable {
    case connecting
    /// SSE stream open.
    case live
    /// SSE unavailable; polling `/studio/status` every 4 s.
    case polling
    /// The service does not answer at all.
    case unreachable(String)

    public var isReachable: Bool {
        switch self {
        case .live, .polling: return true
        case .connecting, .unreachable: return false
        }
    }
}

public enum StreamUpdate: Sendable {
    case event(StudioEvent)
    case connection(ConnectionState)
    /// The service answered, but not usefully (401, unexpected JSON, 5xx): worth showing, but it
    /// does not mean "not running".
    case problem(String)
}

/// Live updates: SSE `GET /studio/events`; when it drops (or the service has no Studio yet), polls
/// `/studio/status` every 4 s and retries the stream with exponential backoff (1 s … 30 s).
public struct EventStream: Sendable {
    public static let pollInterval: Double = 4

    public static func backoff(attempt: Int) -> Double {
        min(30, pow(2, Double(max(0, attempt))))
    }

    let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public func updates() -> AsyncStream<StreamUpdate> {
        AsyncStream { continuation in
            let task = Task { await run(continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ out: AsyncStream<StreamUpdate>.Continuation) async {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45      // no byte (not even the 15 s ping) for 45 s → reconnect
        config.timeoutIntervalForResource = 7 * 24 * 3600
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        out.yield(.connection(.connecting))
        var attempt = 0
        while !Task.isCancelled {
            if await stream(session: session, out: out) { attempt = 0 }
            if Task.isCancelled { break }
            // Fallback while the stream is down: poll status, then retry the stream.
            let until = Date().addingTimeInterval(Self.backoff(attempt: attempt))
            attempt += 1
            repeat {
                await poll(out)
                let wait = min(Self.pollInterval, max(0.5, until.timeIntervalSinceNow))
                try? await Task.sleep(for: .seconds(wait))
            } while Date() < until && !Task.isCancelled
        }
        out.finish()
    }

    /// Polls `/studio/status` once.
    private func poll(_ out: AsyncStream<StreamUpdate>.Continuation) async {
        do {
            let status = try await client.status()
            out.yield(.event(.status(status)))
            out.yield(.connection(.polling))
        } catch is CancellationError {
        } catch {
            out.yield(Self.update(for: error))
        }
    }

    /// Only a failed connection means the service is not running.
    static func update(for error: any Error) -> StreamUpdate {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if case APIClientError.unreachable(let why)? = error as? APIClientError { return .connection(.unreachable(why)) }
        return .problem(text)
    }

    /// Reads the SSE stream until it ends. Returns whether it was connected at all.
    private func stream(session: URLSession, out: AsyncStream<StreamUpdate>.Continuation) async -> Bool {
        var connected = false
        do {
            let (bytes, response) = try await session.bytes(for: client.eventsRequest())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return false }
            connected = true
            out.yield(.connection(.live))
            await poll(out)  // a full status right away; the stream only sends changes
            out.yield(.connection(.live))
            var parser = SSEParser()
            for try await byte in bytes {
                if let message = parser.feed(byte), let event = StudioEvent(message) {
                    out.yield(.event(event))
                }
            }
        } catch {
            // Dropped or refused; the caller falls back to polling.
        }
        return connected
    }
}
