import Foundation
import Testing
@testable import LecternKit

/// Each book's own style: worked out until you change it, kept per book, and what a render of it sends.
@Suite("A style per book")
@MainActor
struct BookStyleTests {

    static let passage = Passage(sectionId: "s05", start: 0, end: 2, title: "Ch. 3", words: 100)

    static func settings(_ direction: String, voice: String = "drama3-narrator", expressiveness: Int = 35) -> StyleSettings {
        StyleSettings(voice: voice, expressiveness: expressiveness, direction: direction, advanced: AdvancedSettings())
    }

    static func job(_ id: String, _ kind: JobKind = .render, book: String = "b", created: Double,
                    status: JobStatus = .done, settings: StyleSettings?) -> JobSummary {
        JobSummary(id: id, kind: kind, bookId: book, bookTitle: "B", author: nil, status: status, phase: .narrate,
                   phases: [:], progress: 1, createdAt: created, settings: settings)
    }

    static func take(_ id: String, number: Int = 1, book: String = "b", created: Double, favorite: Bool = true,
                     status: String = "done", direction: String) -> Take {
        Take(id: id, bookId: book, number: number, createdAt: created, status: status, favorite: favorite,
             settings: settings(direction), passage: passage, durationS: 10,
             audioUrl: status == "done" ? "/studio/takes/\(id)/audio" : nil, segments: [], checks: nil)
    }

    static var prefs: StudioPrefs {
        var p = PreviewData.prefs
        p.defaultVoice = "my-voice"
        return p
    }

    // MARK: The initial style

    @Test func theNewestRenderComesFirstWhateverItsState() {
        let jobs = [Self.job("old", created: 1, settings: Self.settings("old")),
                    Self.job("new", created: 5, status: .failed, settings: Self.settings("new")),
                    Self.job("none", created: 9, settings: nil),
                    Self.job("cal", .calibrate, created: 8, settings: Self.settings("cal")),
                    Self.job("take", .take, created: 7, settings: Self.settings("take")),
                    Self.job("other", book: "c", created: 10, settings: Self.settings("other"))]
        let style = BookStyle.initial(bookID: "b", jobs: jobs, takes: [Self.take("t", created: 100, direction: "starred")],
                                      prefs: Self.prefs)
        #expect(style == BookStyle(source: .lastRender(jobID: "new"), settings: Self.settings("new")))
        // The same creation time: one answer, whatever order the jobs come in.
        let tied = [Self.job("j_a", created: 5, settings: Self.settings("a")), Self.job("j_b", created: 5, settings: Self.settings("b"))]
        for list in [tied, tied.reversed()] {
            #expect(BookStyle.initial(bookID: "b", jobs: list, takes: [], prefs: nil).source == .lastRender(jobID: "j_b"))
        }
    }

    @Test func thenTheNewestStarredPlayableTake() {
        let takes = [Self.take("older", number: 1, created: 1, direction: "older"),
                     Self.take("newer", number: 2, created: 5, direction: "newer"),
                     Self.take("plain", number: 3, created: 9, favorite: false, direction: "plain"),
                     Self.take("unfinished", number: 4, created: 9, status: "running", direction: "unfinished"),
                     Self.take("elsewhere", number: 5, book: "c", created: 9, direction: "elsewhere")]
        let style = BookStyle.initial(bookID: "b", jobs: [], takes: takes, prefs: Self.prefs)
        #expect(style == BookStyle(source: .take(id: "newer"), settings: Self.settings("newer")))
        // The same creation time: the higher take number.
        let tied = [Self.take("two", number: 2, created: 5, direction: "2"), Self.take("one", number: 1, created: 5, direction: "1")]
        for list in [tied, tied.reversed()] {
            #expect(BookStyle.initial(bookID: "b", jobs: [], takes: list, prefs: nil).source == .take(id: "two"))
        }
    }

    @Test func elseTheDefaultVoiceAtThirtyFive() {
        let style = BookStyle.initial(bookID: "b", jobs: [], takes: [], prefs: Self.prefs)
        #expect(style == BookStyle(source: .standard, settings: Self.settings("", voice: "my-voice")))
        #expect(BookStyle.initial(bookID: "b", jobs: [], takes: [], prefs: nil).settings == .defaults())
    }

    // MARK: Per book

    @Test func twoBooksKeepDifferentDirections() {
        let state = AppState(preview: true)
        state.editBookSettings(Self.settings("for snow"), bookID: "a")
        #expect(state.bookStyle("b").settings.direction == "")
        state.editBookSettings(Self.settings("for trees"), bookID: "b")
        #expect(state.bookStyle("a") == BookStyle(source: .custom, settings: Self.settings("for snow")))
        #expect(state.bookStyle("b") == BookStyle(source: .custom, settings: Self.settings("for trees")))
        state.setTuneDraft(Self.settings("tune a"), bookID: "a")
        #expect(state.tuneDraft("a").direction == "tune a" && state.tuneDraft("b").direction == "")
        #expect(state.bookStyle("a").settings.direction == "for snow")   // Tune's draft is not Render's style
    }

    /// An untouched book follows what loads later; writing the same value back (a control appearing) stores nothing.
    @Test func anUntouchedStyleIsWorkedOutWhenRead() {
        let state = AppState(preview: true)
        #expect(state.bookStyle("b").source == .standard)
        state.editBookSettings(state.bookStyle("b").settings, bookID: "b")
        state.setTuneDraft(state.tuneDraft("b"), bookID: "b")
        state.takes["b"] = [Self.take("t", created: 1, direction: "starred")]
        #expect(state.bookStyle("b").source == .take(id: "t"))
        #expect(state.tuneDraft("b").direction == "starred")
        state.jobs["j"] = Self.job("j", created: 1, settings: Self.settings("rendered"))
        #expect(state.bookStyle("b").source == .lastRender(jobID: "j"))
        #expect(state.tuneDraft("b").direction == "rendered")
        state.prefs = Self.prefs
        #expect(state.bookStyle("c").settings.voice == "my-voice" && state.tuneDraft("c").voice == "my-voice")
    }

    @Test func aChosenTakeThatIsGoneFallsBack() {
        let state = AppState(preview: true)
        let chosen = Self.take("t", created: 1, favorite: false, direction: "chosen")
        state.takes["b"] = [chosen]
        state.useForWholeBook(chosen)
        #expect(state.bookStyle("b") == BookStyle(source: .take(id: "t"), settings: chosen.settings))
        #expect(state.tab == .render && state.renderPage(bookID: "b") == .setup)
        state.takes["b"] = []
        #expect(state.bookStyle("b").source == .standard)
        state.setBookStyle(BookStyle(source: .take(id: "never"), settings: Self.settings("never")), bookID: "c")
        #expect(state.bookStyle("c").source == .standard)
    }

    @Test func editingATakesSettingsMakesThemCustom() {
        let state = AppState(preview: true)
        let chosen = Self.take("t", created: 1, direction: "chosen")
        state.takes["b"] = [chosen]
        var edited = state.bookStyle("b").settings
        edited.expressiveness = 60
        state.editBookSettings(edited, bookID: "b")
        #expect(state.bookStyle("b") == BookStyle(source: .custom, settings: edited))
    }

    @Test func adoptingATakesSettingsIsForItsBookAndStays() {
        let state = AppState(preview: true)
        let take = Self.take("t", created: 1, favorite: false, direction: "adopted")
        state.adoptSettings(of: take)
        state.jobs["j"] = Self.job("j", created: 1, settings: Self.settings("rendered"))
        #expect(state.tuneDraft("b") == take.settings && state.tuneDraft("c") == .defaults())
    }

    @Test func aDeletedBookAndAnotherServiceForgetTheStyles() {
        let state = AppState(preview: true)
        state.editBookSettings(Self.settings("x"), bookID: "b")
        state.setTuneDraft(Self.settings("y"), bookID: "b")
        state.adopt(APIClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        #expect(state.bookStyle("b").source == .standard && state.tuneDraft("b") == .defaults())
    }

    // MARK: What is sent

    private func started(_ prepare: (AppState, Book) -> Void) async throws -> [String: Any] {
        let server = StubServer()
        try await server.on("POST /studio/books/b_ab12cd34/renders", fixture: "job")
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client)
        state.status = PreviewData.status
        state.connection = .live
        let book = PreviewData.book
        state.books = [book]
        state.changeRenderSelection(for: book) { $0.selectNone(); $0.click("s05", .plain) }
        prepare(state, book)
        await state.startRender(book: book)
        let body = try #require(await server.requests.first { $0.httpMethod == "POST" }?.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func startRenderSendsTheTakeAloneForATake() async throws {
        let body = try await started { state, book in
            state.takes[book.id] = [Self.take("t_9", book: book.id, created: 1, direction: "starred")]
        }
        #expect(body["from_take"] as? String == "t_9")
        #expect(body["settings"] == nil || body["settings"] is NSNull)
    }

    @Test func startRenderSendsTheBooksSettingsOtherwise() async throws {
        for (direction, prepare) in [
            ("", { (_: AppState, _: Book) in }),
            ("rendered", { (state: AppState, book: Book) in
                state.jobs["j"] = Self.job("j", book: book.id, created: 1, settings: Self.settings("rendered"))
            }),
            ("mine", { (state: AppState, book: Book) in
                state.editBookSettings(Self.settings("mine"), bookID: book.id)
                state.editBookSettings(Self.settings("another book's"), bookID: "b_other")
            }),
        ] {
            let body = try await started(prepare)
            #expect((body["settings"] as? [String: Any])?["direction"] as? String == direction)
            #expect(body["from_take"] == nil || body["from_take"] is NSNull)
        }
    }

    // MARK: Add to Queue

    @Test func aQueueRowStartsFromItsOwnBooksStyle() {
        let custom = Self.settings("picked for some books")
        let own = BookStyle(source: .lastRender(jobID: "j"), settings: Self.settings("own"))
        let take = BookStyle(source: .take(id: "t"), settings: Self.settings("take"))
        #expect(QueuePick.default(for: own) == .book && QueuePick.default(for: take) == .take("t"))
        #expect(QueuePick.book.request(bookID: "b", sections: ["s1"], style: own, custom: custom)
                == RenderRequest(bookID: "b", sections: ["s1"], settings: own.settings, fromTake: nil))
        #expect(QueuePick.take("t2").request(bookID: "b", sections: ["s1"], style: own, custom: custom)
                == RenderRequest(bookID: "b", sections: ["s1"], settings: nil, fromTake: "t2"))
        #expect(QueuePick.custom.request(bookID: "b", sections: ["s1"], style: own, custom: custom)
                == RenderRequest(bookID: "b", sections: ["s1"], settings: custom, fromTake: nil))
        #expect(QueuePick.book.request(bookID: "b", sections: ["s1"], style: take, custom: custom).fromTake == "t")
    }

    // MARK: Does the LLM run?

    static let palette = Palette(version: 1, calibrated: true,
                                 point: [PaletteEntry(name: "pause", minLevel: .monotone)],
                                 span: [PaletteEntry(name: "slow", minLevel: .natural)],
                                 line: PaletteLine(freeForm: false))

    private func uses(_ expressiveness: Int, _ kinds: [String]?, palette: Palette? = BookStyleTests.palette) -> Bool {
        var s = Self.settings("", expressiveness: expressiveness)
        s.advanced.allowedKinds = kinds
        return s.usesLLM(palette: palette)
    }

    @Test func theLLMRunsOnlyWhenSomeCueIsPossible() {
        #expect(!uses(0, nil) && !uses(-1, nil))
        #expect(uses(10, nil))
        #expect(!uses(35, []))
        #expect(uses(10, ["point"]))            // only pauses, at Monotone
        #expect(!uses(10, ["span"]))            // pace starts at Natural
        #expect(uses(35, ["span"]))
        #expect(!uses(100, ["line"]))           // this palette has no tone lines
    }

    @Test func withoutAPaletteTheLevelDecides() {
        #expect(!uses(10, nil, palette: nil))   // Monotone
        #expect(uses(35, nil, palette: nil))
        #expect(!uses(35, [], palette: nil))
        #expect(!uses(0, nil, palette: nil))
    }
}
