import Foundation
import Testing
@testable import AcademicTTSKit

/// The Read page's contract (reader round): `GET …/sections/{sid}/reading` for each timing kind and
/// a chapter that isn't rendered, `POST …/align`, and the Original view's pages and resources.
@Suite("Reader contract")
struct ReaderContractTests {

    @Test func wordTimedChapter() throws {
        let r = try decodeFixture(SectionReading.self, "reading_words")
        #expect(r.sectionId == "s05")
        #expect(r.rendered)
        #expect(r.timing == .words)
        #expect(!r.aligning)
        #expect(r.isPlayable)
        #expect(!r.needsAlignment)
        let audio = try #require(r.audio)
        #expect(audio.file == "/Users/scottyang/Audiobooks/John Muir – The Yosemite/03 – Snow-Storms.m4a")
        #expect(audio.url == "/studio/books/b_ab12cd34/chapters/s05/audio")
        #expect(audio.durationS == 54.943)
        #expect(audio.jobId == "j_20261204_0341_ab12")
        #expect(r.segments.map(\.paragraphId) == ["s05.title", "s05.p001", "s05.p002", "s05.p003"])
        // The spoken title comes first, as a heading with its own id.
        #expect(r.segments.map(\.kind) == [.heading, .text, .subheading, .text])
        #expect(ReaderDocument(bookID: "b_ab12cd34", reading: r).titleIndex == 0)
        // The same shape as a take's segments; the unreadable word entry is skipped.
        let p = r.segments[1]
        #expect(p.words.count == 86)
        #expect(p.words[24].text(in: p.text) == "Then,")
        #expect(p.sentences.count == 2)
        #expect(p.sentences[1].t0 == p.words[24].t0)
        #expect(p.sentencesAreTimed)
    }

    @Test func sentenceTimedChapter() throws {
        let r = try decodeFixture(SectionReading.self, "reading_sentences")
        #expect(r.timing == .sentences)
        #expect(r.segments.allSatisfy { $0.words.isEmpty })
        #expect(r.segments[1].sentencesAreTimed)
        #expect(r.needsAlignment)
    }

    @Test func paragraphTimedChapterWhileAligning() throws {
        let r = try decodeFixture(SectionReading.self, "reading_paragraphs")
        #expect(r.timing == .paragraphs)
        #expect(r.aligning)
        #expect(!r.needsAlignment)   // already asked
        let p = r.segments[1]
        #expect(p.sentences.count == 2)
        #expect(p.sentences.allSatisfy { $0.t0 == p.startS && $0.t1 == p.endS })
        #expect(!p.sentencesAreTimed)   // each sentence carries its paragraph's start
        var stale = r
        stale.aligning = false
        #expect(stale.needsAlignment)
    }

    @Test func notRendered() throws {
        let r = try decodeFixture(SectionReading.self, "reading_not_rendered")
        #expect(r.sectionId == "s09")
        #expect(!r.rendered)
        #expect(r.audio == nil)
        #expect(r.segments.isEmpty)
        #expect(!r.isPlayable)
        #expect(!r.needsAlignment)
    }

    @Test func missingFieldsAreLenient() throws {
        let bare = try StudioJSON.decode(SectionReading.self, from: Data(#"{"section_id": "s03"}"#.utf8))
        #expect(!bare.rendered && bare.audio == nil && bare.segments.isEmpty && !bare.aligning)
        #expect(bare.timing == .paragraphs)
        let future = try StudioJSON.decode(SectionReading.self, from: Data(#"""
            {"section_id": "s03", "audio": {"file": "/a.m4a"}, "timing": "phonemes",
             "segments": [{"paragraph_id": "s03.p001", "start_s": 0, "end_s": 2, "text": "Hi.",
                           "words": [{"start": 0, "end": 3, "t0": 0.1, "t1": 0.5}]}, {"bad": true}]}
            """#.utf8))
        #expect(future.rendered)   // implied by the audio
        #expect(future.audio?.durationS == 0)
        #expect(future.timing == .unknown)
        #expect(!future.timing.canImprove)
        #expect(future.segments.count == 1)
        let inferred = try StudioJSON.decode(SectionReading.self, from: Data(#"""
            {"section_id": "s03", "rendered": true, "audio": {"file": "/a.m4a", "duration_s": 2},
             "segments": [{"paragraph_id": "s03.p001", "start_s": 0, "end_s": 2, "text": "Hi.",
                           "words": [{"start": 0, "end": 3, "t0": 0.1, "t1": 0.5}]}]}
            """#.utf8))
        #expect(inferred.timing == .words)
    }

    @Test func aChapterWhoseFilesAreGoneSaysSo() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_ab12cd34/sections/s05/reading", status: 409,
                        json: #"{"detail": "The narrated units of this chapter are gone; render it again."}"#)
        let state = await AppState(client: client(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        await state.loadReading(bookID: "b_ab12cd34", sectionID: "s05")
        let problem = await state.readingProblems["b_ab12cd34/s05"]
        #expect(problem == "The narrated units of this chapter are gone; render it again.")
        #expect(await state.reading(bookID: "b_ab12cd34", sectionID: "s05")?.isPlayable == false)
        #expect(await state.alert == nil)
    }

    // MARK: Client

    private func client(_ server: StubServer) -> APIClient {
        APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!,
                  tokenURL: FileManager.default.temporaryDirectory.appendingPathComponent("atts-no-token-\(UUID().uuidString)"),
                  transport: { request in try await server.handle(request) })
    }

    @Test func clientReadsAChapterAndAsksToAlignIt() async throws {
        let server = StubServer()
        try await server.on("GET /studio/books/b_ab12cd34/sections/s05/reading", fixture: "reading_paragraphs")
        try await server.on("POST /studio/books/b_ab12cd34/sections/s05/align", fixture: "job")
        let api = client(server)
        let reading = try await api.reading(bookID: "b_ab12cd34", sectionID: "s05")
        #expect(reading.timing == .paragraphs)
        let job = try await api.align(bookID: "b_ab12cd34", sectionID: "s05")
        #expect(!job.id.isEmpty)
        let req = try #require(await server.last)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.path == "/studio/books/b_ab12cd34/sections/s05/align")
    }

    @Test func clientFetchesBookPagesWithTheirTypeAndPlace() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_ab12cd34/pages/s05", bytes: Data("<html/>".utf8),
                        contentType: "text/html; charset=utf-8",
                        headers: ["X-Epub-Path": "OEBPS/text/ch%203.xhtml",
                                  "Content-Location": "/studio/books/b_ab12cd34/epub/OEBPS/text/ch%203.xhtml"])
        let page = try await client(server).bookResource(path: "/studio/books/b_ab12cd34/pages/s05")
        #expect(page.mimeType == "text/html")
        #expect(page.location == "/studio/books/b_ab12cd34/epub/OEBPS/text/ch%203.xhtml")
        #expect(String(decoding: page.data, as: UTF8.self) == "<html/>")
        // Only the EPUB path: the same place.
        await server.on("GET /studio/books/b_ab12cd34/pages/s06", bytes: Data("<html/>".utf8), contentType: "text/html",
                        headers: ["X-Epub-Path": "OEBPS/text/ch4.xhtml"])
        let other = try await client(server).bookResource(path: "/studio/books/b_ab12cd34/pages/s06")
        #expect(other.location == "/studio/books/b_ab12cd34/epub/OEBPS/text/ch4.xhtml")
        await #expect(throws: APIClientError.self) {
            _ = try await client(server).bookResource(path: "/studio/books/b_9f31e0c2/pages/s02")   // a PDF: 404
        }
    }
}
