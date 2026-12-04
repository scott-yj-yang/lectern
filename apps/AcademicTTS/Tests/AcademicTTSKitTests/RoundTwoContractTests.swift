import Foundation
import Testing
@testable import AcademicTTSKit

private func bodyJSON(_ request: URLRequest?) -> [String: Any]? {
    guard let data = request?.httpBody else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func stubClient(_ server: StubServer) -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
              transport: { try await server.handle($0) })
}

/// Studio UI round 2 (spec 2026-12-04, "Contract changes"): word and sentence timings, take names,
/// the sentence pause, rendered chapters, rename and delete. Old answers must keep decoding.
@Suite("Round 2 contract")
struct RoundTwoContractTests {

    // MARK: Takes

    @Test func takeWithWordAndSentenceTimings() throws {
        let t = try decodeFixture(Take.self, "take_timed")
        #expect(t.name == "Warm, slower")
        #expect(t.displayName == "Warm, slower")
        #expect(t.favorite)
        #expect(t.settings.advanced.sentencePauseS == 0.4)
        let p = t.segments[0]
        #expect(p.words.count == 24)
        #expect(p.words[0] == TextTiming(start: 0, end: 3, t0: 0.5, t1: 0.73))
        #expect(p.words[23] == TextTiming(start: 128, end: 133, t0: 9.57, t1: 9.96))
        #expect(p.sentences == [TextTiming(start: 0, end: 79, t0: 0.5, t1: 6.14),
                                TextTiming(start: 80, end: 133, t0: 6.2, t1: 9.96)])
        // The aligner failed for the second paragraph: sentences only.
        let q = t.segments[1]
        #expect(q.words.isEmpty)
        #expect(q.sentences == [TextTiming(start: 0, end: 65, t0: 11.55, t1: 20.83)])
    }

    /// Takes made before word timings (not yet backfilled) have neither array.
    @Test func takeWithoutTimingsStillDecodes() throws {
        let t = try decodeFixture(Take.self, "take")
        #expect(t.segments.count == 3)
        #expect(t.segments.allSatisfy { $0.words.isEmpty && $0.sentences.isEmpty })
        #expect(t.name == nil)
        #expect(t.displayName == "Take 4")
        #expect(t.settings.advanced.sentencePauseS == 0.6)
        let live = try decodeFixture(TakesResponse.self, "live_takes")
        #expect(live.takes.allSatisfy { $0.segments.allSatisfy { $0.words.isEmpty } })
    }

    @Test func timingsDecodeLeniently() throws {
        let json = #"""
        {"paragraph_id": "p", "start_s": 2.0, "end_s": 5.0, "text": "Few visitors ever see it.", "cues": [],
         "words": null,
         "sentences": [{"start": 0, "end": 4}, {"start": 0, "end": 25, "t0": 2.1, "t1": 4.9}, "junk"]}
        """#
        let s = try StudioJSON.decode(TakeSegment.self, from: Data(json.utf8))
        #expect(s.words.isEmpty)
        #expect(s.sentences == [TextTiming(start: 0, end: 25, t0: 2.1, t1: 4.9)])
    }

    /// Binary search needs start times that never go backwards; a stray aligner time is clamped.
    @Test func timingsAreMadeMonotonic() throws {
        let json = #"""
        {"paragraph_id": "p", "start_s": 0, "end_s": 3, "text": "one two three", "cues": [],
         "words": [{"start": 0, "end": 3, "t0": 0.2, "t1": 0.5}, {"start": 4, "end": 7, "t0": 0.1, "t1": 0.05},
                   {"start": 8, "end": 13, "t0": 0.9, "t1": 1.4}]}
        """#
        let s = try StudioJSON.decode(TakeSegment.self, from: Data(json.utf8))
        #expect(s.words.map(\.t0) == [0.2, 0.2, 0.9])
        #expect(s.words[1].t1 == 0.2)
        #expect(s.words.map(\.start) == [0, 4, 8])
    }

    @Test func takeNameNullOrBlankFallsBackToTheNumber() throws {
        func take(_ name: String) throws -> Take {
            let json = #"{"id": "t", "number": 3, "settings": {}, "passage": {"section_id": "s05", "start": 0, "end": 1, "title": "Ch. 3", "words": 9}, "name": \#(name)}"#
            return try StudioJSON.decode(Take.self, from: Data(json.utf8))
        }
        #expect(try take("null").name == nil)
        #expect(try take("null").displayName == "Take 3")
        #expect(try take(#""   ""#).displayName == "Take 3")
        #expect(try take(#"" Warm ""#).displayName == "Warm")
        #expect(try take("42").name == nil)  // wrong type: ignored, not fatal
    }

    // MARK: Style

    @Test func sentencePauseDecodesWithDefaultAndEncodes() throws {
        let given = try StudioJSON.decode(AdvancedSettings.self, from: Data(#"{"sentence_pause_s": 1.2}"#.utf8))
        #expect(given.sentencePauseS == 1.2)
        #expect(given.paragraphPauseS == 0.75)
        let missing = try StudioJSON.decode(AdvancedSettings.self, from: Data("{}".utf8))
        #expect(missing.sentencePauseS == 0.6)
        #expect(AdvancedSettings().sentencePauseS == 0.6)
        let json = try #require(String(data: StudioJSON.encode(AdvancedSettings(sentencePauseS: 0.9)), encoding: .utf8))
        #expect(json.contains(#""sentence_pause_s":0.9"#))
    }

    // MARK: Books

    @Test func sectionsReportRenderedChapters() throws {
        let b = try decodeFixture(Book.self, "book_rendered")
        let ch1 = try #require(b.sections.first { $0.id == "s03" })
        let rendered = try #require(ch1.rendered)
        #expect(rendered.file.hasSuffix("01 – The Approach to the Valley.m4a"))
        #expect(rendered.durationS == 4262.4)
        #expect(rendered.finishedAt == 1796399000)
        #expect(b.sections.first { $0.id == "s05" }?.rendered?.durationS == 522)
        #expect(b.sections.first { $0.id == "s02" }?.rendered == nil)  // null
        #expect(b.sections.first { $0.id == "s19" }?.rendered == nil)  // missing
        let old = try decodeFixture(Book.self, "book")
        #expect(old.sections.allSatisfy { $0.rendered == nil })
    }

    @Test func unreadableRenderedIsIgnored() throws {
        let json = #"{"id": "s1", "index": 1, "label": "Chapter 1", "title": "One", "kind": "chapter", "include": true, "words": 10, "est_audio_s": 4, "rendered": "yes"}"#
        let s = try StudioJSON.decode(BookSection.self, from: Data(json.utf8))
        #expect(s.rendered == nil)
        #expect(s.title == "One")
    }

    // MARK: API

    @Test func renameSendsTheNameAndClearsWithNull() async throws {
        let server = StubServer()
        try await server.on("PATCH /studio/takes/t_0007", fixture: "take_timed")
        let c = stubClient(server)
        let renamed = try await c.renameTake(takeID: "t_0007", name: "Warm, slower")
        #expect(renamed.name == "Warm, slower")
        let body = try #require(bodyJSON(await server.last))
        #expect(body["name"] as? String == "Warm, slower")
        #expect(body["favorite"] == nil)
        _ = try await c.renameTake(takeID: "t_0007", name: nil)
        let cleared = try #require(bodyJSON(await server.last))
        #expect(cleared["name"] is NSNull)
        #expect(await server.last?.httpMethod == "PATCH")
    }

    @Test func deleteTakeSendsDelete() async throws {
        let server = StubServer()
        await server.on("DELETE /studio/takes/t_0007", json: #"{"deleted": "t_0007"}"#)
        let deleted = try await stubClient(server).deleteTake(takeID: "t_0007")
        #expect(deleted == "t_0007")
        #expect(await server.last?.httpMethod == "DELETE")
        #expect(await server.last?.url?.path == "/studio/takes/t_0007")
    }

    @Test func renderFromATakeSendsSectionsAndNoSettings() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b_ab12cd34/renders", fixture: "job")
        let c = stubClient(server)
        _ = try await c.startRender(bookID: "b_ab12cd34", settings: nil, sections: ["s03", "s05"], fromTake: "t_0007")
        let body = try #require(bodyJSON(await server.last))
        #expect(body["sections"] as? [String] == ["s03", "s05"])
        #expect(body["settings"] is NSNull)
        #expect(body["from_take"] as? String == "t_0007")

        var custom = StyleSettings.defaults()
        custom.advanced.sentencePauseS = 0.8
        _ = try await c.startRender(bookID: "b_ab12cd34", settings: custom, sections: ["s19"], fromTake: nil)
        let second = try #require(bodyJSON(await server.last))
        #expect(second["from_take"] is NSNull)
        let advanced = (second["settings"] as? [String: Any])?["advanced"] as? [String: Any]
        #expect(advanced?["sentence_pause_s"] as? Double == 0.8)
    }
}
