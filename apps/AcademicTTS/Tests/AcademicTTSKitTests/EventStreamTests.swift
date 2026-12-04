import Foundation
import Testing
@testable import AcademicTTSKit

@Suite("Server-sent events")
struct EventStreamTests {

    /// Feeds the raw bytes, exactly as `EventStream` does with the HTTP body.
    private func feed(_ text: String) -> [SSEMessage] {
        var parser = SSEParser()
        return text.utf8.compactMap { parser.feed($0) }
    }

    @Test func parsesNamedEvents() {
        let messages = feed("event: status\ndata: {\"a\":1}\n\nevent: job\ndata: {\"b\":2}\n\n")
        #expect(messages == [SSEMessage(event: "status", data: #"{"a":1}"#), SSEMessage(event: "job", data: #"{"b":2}"#)])
    }

    @Test func ignoresPingComments() {
        #expect(feed(": ping\n\n: ping\n\n").isEmpty)
    }

    @Test func joinsMultiLineDataAndToleratesCRLFAndNoSpace() {
        let messages = feed("event:job\r\ndata:{\"x\":\r\ndata: 1}\r\n\r\n")
        #expect(messages == [SSEMessage(event: "job", data: "{\"x\":\n1}")])
    }

    @Test func unnamedEventIsMessage() {
        #expect(feed("data: hi\n\n") == [SSEMessage(event: "message", data: "hi")])
    }

    @Test func decodesStatusAndJobEvents() throws {
        let statusJSON = try #require(String(data: try fixture("status"), encoding: .utf8))
        let jobJSON = try #require(String(data: try fixture("job"), encoding: .utf8))
        let status = StudioEvent(SSEMessage(event: "status", data: statusJSON))
        let job = StudioEvent(SSEMessage(event: "job", data: jobJSON))
        guard case .status(let s)? = status else { Issue.record("not a status event"); return }
        #expect(s.models.loaded.first?.key == "drama3-bf16")
        guard case .job(let j)? = job else { Issue.record("not a job event"); return }
        #expect(j.id == "j_20261204_0941_ab12")
        #expect(StudioEvent(SSEMessage(event: "other", data: "{}")) == nil)
        #expect(StudioEvent(SSEMessage(event: "status", data: "not json")) == nil)
    }

    @Test func onlyConnectionFailuresMeanNotRunning() {
        guard case .connection(.unreachable)? = Optional(EventStream.update(for: APIClientError.unreachable("refused"))) else {
            Issue.record("unreachable should be a connection change"); return
        }
        guard case .problem(let text) = EventStream.update(for: APIClientError.unauthorized) else {
            Issue.record("401 is not 'service not running'"); return
        }
        #expect(text.contains("API key"))
        guard case .problem = EventStream.update(for: APIClientError.decoding("x")) else {
            Issue.record("bad JSON is not 'service not running'"); return
        }
    }

    @Test func reconnectBackoffDoublesUpToThirtySeconds() {
        #expect((0..<7).map { EventStream.backoff(attempt: $0) } == [1, 2, 4, 8, 16, 30, 30])
        #expect(EventStream.pollInterval == 4)
    }
}
