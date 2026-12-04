import Foundation
import Testing
@testable import AcademicTTSKit

/// `live_*.json` are verbatim answers of the Studio backend (0.2.0, built in parallel) captured on
/// 2026-12-04. They differ from the plan's examples in ways the app must tolerate.
@Suite("Live backend answers")
struct LiveContractTests {

    @Test func liveBooksDecode() throws {
        let list = try decodeFixture(BooksResponse.self, "live_books")
        let book = try #require(list.books.first)
        #expect(book.title == "The Yosemite")
        #expect(book.status == .tuning)
        #expect(book.sections.first?.reason == "front matter")
        #expect(book.sections.contains { $0.label == "Chapter 1" && $0.title == "The Approach to the Valley" })
    }

    /// A take job reports `"voice": null` and `"advanced": null`; a calibration job only `{"voice": …}`.
    @Test func partialSettingsDecodeWithDefaults() throws {
        let list = try decodeFixture(JobsResponse.self, "live_jobs")
        let take = try #require(list.jobs.first { $0.kind == .take })
        #expect(take.settings?.voice == StyleSettings.defaultVoice)
        #expect(take.settings?.advanced == AdvancedSettings())
        #expect(take.settings?.direction.hasPrefix("Calm and unhurried") == true)
        let calibrate = try #require(list.jobs.first { $0.kind == .calibrate })
        #expect(calibrate.settings?.voice == "drama3-narrator")
        #expect(calibrate.settings?.expressiveness == 0)
        #expect(calibrate.bookTitle == "")
        #expect(calibrate.displayTitle == "Cue calibration")
    }

    /// The palette lists bare names and gives levels in `point_levels` / `span_levels`.
    @Test func paletteLevelsFromSeparateMaps() throws {
        let p = try decodeFixture(Palette.self, "live_palette")
        #expect(p.calibrated)
        #expect(p.point.first { $0.name == "long pause" }?.minLevel == .natural)
        #expect(p.point.first { $0.name == "sighs" }?.minLevel == .theatrical)
        #expect(p.span.first { $0.name == "soft" }?.minLevel == .lively)
        #expect(p.allowed(at: .natural).point == ["pause", "long pause"])
        #expect(p.allowed(at: .natural).span == ["emphasis"])
        #expect(p.allowed(at: .monotone).line == false)
    }

    /// Running and cancelled takes report `"checks": {}`; segments carry an extra `kind`.
    @Test func takesWithEmptyChecksDecode() throws {
        let list = try decodeFixture(TakesResponse.self, "live_takes")
        #expect(list.takes.map(\.status) == ["running", "done", "cancelled"])
        #expect(list.takes[0].checks == nil)
        #expect(list.takes[0].isPlayable == false)
        let done = list.takes[1]
        #expect(done.isPlayable)
        #expect(done.checks?.cuesPer1000 == 4.3)
        #expect(done.segments.map(\.paragraphId) == ["s05.p005", "s05.p006"])
        #expect(done.settings.voice == StyleSettings.defaultVoice)
    }

    @Test func decodingErrorsStayShort() async throws {
        let server = StubServer()
        await server.on("GET /studio/books", json: #"{"books":[{"id":"b","sections":"oops"}]}"#)
        let c = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                          transport: { try await server.handle($0) })
        do {
            _ = try await c.books()
            Issue.record("expected a decoding error")
        } catch let error as APIClientError {
            let text = error.errorDescription ?? ""
            #expect(text.count < 120, "\(text)")
            #expect(text.contains("/studio/books"))
        }
    }

    /// A status whose job can't be fully understood must still show everything else.
    @Test func statusSurvivesAnUndecodableJob() throws {
        let json = #"{"service":{"up":true,"uptime_s":5,"version":"0.2.0"},"models":{"loaded":[],"busy":null},"memory":{"total_gb":137.4,"available_gb":100,"pressure":"normal","drama3_gb":0,"llm_gb":0},"llm":{"model":"m","identifier":"atts-enricher","loaded":false,"reachable":true},"zotero":{"active":false,"last_request_s_ago":null,"queued":0},"policy":{"idle_unload_s":1800,"pinned":false},"job":{"oops":true}}"#
        let s = try StudioJSON.decode(StudioStatus.self, from: Data(json.utf8))
        #expect(s.service.up)
        #expect(s.job == nil)
    }

    @Test func memoryBarAddsUpWhenAvailableOverlapsDrama3() {
        // psutil's "available" can include part of what MLX holds: the bar must not exceed 100%.
        let m = MemoryInfo(totalGb: 137.4, availableGb: 69.1, pressure: "normal", drama3Gb: 72.7, llmGb: 0)
        #expect(m.otherGb == 0)
        #expect(abs(m.freeGb - 64.7) < 0.001)
        #expect(m.drama3Gb + m.llmGb + m.otherGb + m.freeGb <= m.totalGb + 0.001)
    }
}
