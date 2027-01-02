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

    /// An old render may not say which voice it had: the book's next one gets the default voice, as a book without a render.
    @Test func aRenderThatDoesNotSayItsVoiceGivesTheDefaultOne() {
        var job = Self.job("j", created: 1, settings: .defaults())
        job.unsaid = [.voice]
        let style = BookStyle.initial(bookID: "b", jobs: [job], takes: [], prefs: Self.prefs)
        #expect(style.source == .lastRender(jobID: "j") && style.settings.voice == "my-voice")
        let state = AppState(preview: true)
        (state.jobs, state.jobsLoaded) = (["j": job], true)
        #expect(!state.styleIsKnown("b") && !state.tuneDraftIsKnown("b"))   // its voice comes with the settings
        state.prefs = Self.prefs
        #expect(state.styleIsKnown("b") && state.tuneDraft("b").voice == "my-voice")
    }

    @Test func aChapterThatDoesNotSayItsVoiceShowsNone() async throws {
        let rendered = try StudioJSON.decoder().decode(RenderedChapter.self, from: Data(#"{"file": "/x.m4a", "duration_s": 60, "settings": {"expressiveness": 50, "direction": "Calm."}}"#.utf8))
        #expect(rendered.unsaid.contains(.voice) && !rendered.unsaid.contains(.expressiveness))
        var section = try #require(PreviewData.walkBook.sections.first)
        section.rendered = rendered
        let info = AccessibilityTree(ChapterInfoView(book: PreviewData.walkBook, section: section).environment(PreviewData.appState()), width: 400, height: 400)
        #expect(await eventually { info.says("50") })
        #expect(!info.says("Narrator"))
    }

    // MARK: Per book

    @Test func twoBooksKeepDifferentDirections() {
        let state = AppState(preview: true)
        state.setBookStyle(.custom(Self.settings("for snow")), bookID: "a")
        #expect(state.bookStyle("b").settings.direction == "")
        state.setBookStyle(.custom(Self.settings("for trees")), bookID: "b")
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

    @Test func adoptingATakesSettingsIsForItsBookAndStays() {
        let state = AppState(preview: true)
        let take = Self.take("t", created: 1, favorite: false, direction: "adopted")
        state.adoptSettings(of: take)
        state.jobs["j"] = Self.job("j", created: 1, settings: Self.settings("rendered"))
        #expect(state.tuneDraft("b") == take.settings && state.tuneDraft("c") == .defaults())
    }

    @Test func anotherServiceForgetsTheStyles() {
        let state = AppState(preview: true)
        state.setBookStyle(.custom(Self.settings("x")), bookID: "b")
        state.setTuneDraft(Self.settings("y"), bookID: "b")
        state.adopt(APIClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        #expect(state.bookStyle("b").source == .standard && state.tuneDraft("b") == .defaults())
        #expect(state.styleState("b").custom.direction == "")   // the typed one was not kept either
    }

    /// The Studio's key changed, not the Studio.
    @Test func aNewKeyForTheSameStudioKeepsWhatWasTyped() {
        let address = URL(string: "https://mac-studio.example.ts.net")!
        let state = AppState(client: APIClient(baseURL: address), preview: true)
        state.setBookStyle(.custom(Self.settings("x")), bookID: "b")
        state.setTuneDraft(Self.settings("y"), bookID: "b")
        state.adopt(APIClient(baseURL: URL(string: "https://Mac-Studio.example.ts.net/")!))
        #expect(state.tuneDraft("b").direction == "y" && state.bookStyle("b").settings.direction == "x")
        #expect(state.styleState("b").custom.direction == "x")
    }

    /// A book's id is its file's hash: importing the same file again must not bring its old direction back.
    @Test func aDeletedBookComesBackBlank() async throws {
        let server = StubServer()
        await server.on("DELETE /studio/books/b", json: #"{"deleted":"b"}"#)
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        state.setBookStyle(.custom(Self.settings("x")), bookID: "b")
        state.setTuneDraft(Self.settings("y"), bookID: "b")
        state.jobs["j"] = Self.job("j", created: 1, settings: Self.settings("rendered"))
        state.jobs["k"] = Self.job("k", book: "c", created: 1, settings: Self.settings("kept"))
        await state.deleteBook("b")
        #expect(state.jobs["j"] == nil && state.jobs["k"] != nil)
        #expect(state.bookStyle("b").source == .standard && state.tuneDraft("b") == .defaults())
        #expect(state.styleState("b").custom.direction == "")
    }

    // MARK: Switching to Custom

    @Test func customSettingsAreTheTypedOnesThenTheRendersThenTheTakes() {
        let typed = Self.settings("typed")
        let render = BookStyle(source: .lastRender(jobID: "j"), settings: Self.settings("rendered"))
        let standard = BookStyle(source: .standard, settings: Self.settings(""))
        let starred = BookStyle(source: .take(id: "s"), settings: Self.settings("starred"))
        let shown = BookStyle(source: .take(id: "t"), settings: Self.settings("shown"))
        #expect(BookStyle.customSettings(kept: typed, initial: render, current: shown) == typed)
        #expect(BookStyle.customSettings(kept: nil, initial: render, current: shown) == render.settings)
        #expect(BookStyle.customSettings(kept: nil, initial: standard, current: shown) == standard.settings)
        #expect(BookStyle.customSettings(kept: nil, initial: starred, current: shown) == shown.settings)
    }

    @Test func lookingAtATakeKeepsTheTypedDirection() {
        let state = AppState(preview: true)
        let chosen = Self.take("t", created: 1, direction: "chosen")
        state.takes["b"] = [chosen]
        state.jobs["j"] = Self.job("j", created: 1, settings: Self.settings("rendered"))
        state.useForWholeBook(chosen)
        #expect(state.styleState("b").custom == Self.settings("rendered"))   // nothing typed: the last render's
        state.setBookStyle(.custom(Self.settings("typed")), bookID: "b")
        state.useForWholeBook(chosen)
        #expect(state.styleState("b").style.source == .take(id: "t"))
        #expect(state.styleState("b").custom == Self.settings("typed"))
        #expect(state.styleState("c").custom.direction == "")                // another book has its own
    }

    /// Typed under Custom, then a take used in the same sitting: Custom comes back to what was typed.
    @Test func whatIsTypedBeforeATakeIsUsedIsKept() {
        let state = AppState(preview: true), chosen = Self.take("t", created: 1, direction: "chosen")
        state.jobsLoaded = true
        state.takes["b"] = [chosen]
        func draft() -> StyleDraft {
            let own = state.styleState("b")
            return StyleDraft(style: own.style, custom: own.custom, kept: own.kept)
        }
        #expect(state.styleState("b").kept == nil)
        var edit = draft()
        edit.kind = .custom
        edit.custom.direction = "typed"
        (edit.kind, edit.takeID) = (.take, "t")
        state.use(edit, bookID: "b")
        #expect(state.bookStyle("b") == BookStyle(source: .take(id: "t"), settings: chosen.settings))
        #expect(state.styleState("b").custom.direction == "typed")
        // The same take again, typed anew.
        edit = draft()
        edit.custom.direction = "typed anew"
        state.use(edit, bookID: "b")
        #expect(state.styleState("b").custom.direction == "typed anew" && state.styleState("b").kept?.direction == "typed anew")
        // The take is deleted: the style is another one, and what was typed is still there to be offered.
        state.takes["b"] = []
        #expect(state.styleState("b").style.source == .standard && draft().earlier?.direction == "typed anew")
    }

    // MARK: Add to Queue rows

    /// A row's own pick is for its render: the book's style stays, also once the picked take is gone.
    @Test func aRowsPickLeavesTheBooksStyleAlone() {
        let own = BookStyle(source: .lastRender(jobID: "j"), settings: Self.settings("rendered"))
        let star = Self.take("star", created: 1, direction: "star")
        let row = BookStyleState(bookID: "b", style: own, takes: [star], isKnown: false, custom: own.settings, failure: .style)
        #expect(row.picking(nil) == row)
        let onTake = BookStyle(source: .take(id: "star"), settings: star.settings)
        #expect(row.picking(onTake).style == onTake && row.picking(onTake).isKnown)
        #expect(row.picking(BookStyle(source: .take(id: "gone"), settings: Self.settings("gone"))) == row)
        let mine = BookStyle.custom(Self.settings("for this render"))
        #expect(row.picking(mine).style == mine && row.picking(mine).isKnown)
        #expect(row.picking(onTake, custom: mine.settings).custom == mine.settings)   // typed for this row before
    }

    /// The editor's style is for the row it was opened on, or for every row: the others can't have the take, only its settings.
    @Test func theEditorsStyleIsForOneRowOrForAll() {
        func row(_ id: String, _ takes: [Take] = []) -> BookStyleState {
            let own = BookStyle(source: .standard, settings: Self.settings("own"))
            return BookStyleState(bookID: id, style: own, takes: takes, isKnown: true, custom: own.settings, failure: nil)
        }
        let star = Self.take("star", created: 1, direction: "star")
        let b = row("b", [star]), c = row("c")
        var picks = QueuePicks()
        #expect(picks.applied(to: b) == b)
        var draft = StyleDraft(style: b.style, custom: b.custom)
        (draft.kind, draft.takeID) = (.take, "star")
        picks.use(draft, takes: [star], for: "b")
        #expect(picks.applied(to: b).style == BookStyle(source: .take(id: "star"), settings: star.settings))
        #expect(picks.applied(to: c) == c)
        picks.use(draft, takes: [star], for: "b", others: ["c"])
        #expect(picks.applied(to: c).style == .custom(star.settings))
        // Your own settings, then a take again: they are offered under Custom.
        (draft.kind, draft.custom) = (.custom, Self.settings("mine"))
        picks.use(draft, takes: [star], for: "b")
        #expect(picks.applied(to: b).style == .custom(Self.settings("mine")))
        draft.kind = .take
        picks.use(draft, takes: [star], for: "b")
        #expect(picks.applied(to: b).custom == Self.settings("mine"))
        // Typed and then a take used, in one sitting.
        picks = QueuePicks()
        (draft.kind, draft.custom) = (.take, Self.settings("in passing"))
        picks.use(draft, takes: [star], for: "b")
        #expect(picks.applied(to: b).style.source == .take(id: "star"))
        #expect(picks.applied(to: b).custom == Self.settings("in passing") && picks.applied(to: b).kept == Self.settings("in passing"))
        // Left as it is, but for every book.
        picks = QueuePicks()
        picks.use(StyleDraft(style: b.style, custom: b.custom), takes: [star], for: "b", others: ["c"])
        #expect(picks.applied(to: b) == b && picks.applied(to: c).style == .custom(b.style.settings))
    }

    // MARK: What is sent

    private func started(_ prepare: (AppState, Book) -> Void) async throws -> [String: Any] {
        let server = StubServer()
        try await server.on("POST /studio/books/b_ab12cd34/renders", fixture: "job")
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        state.status = PreviewData.status
        state.connection = .live
        let book = PreviewData.book
        state.books = [book]
        state.jobsLoaded = true
        state.prefs = PreviewData.prefs
        state.takes[book.id] = []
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
                state.setBookStyle(.custom(Self.settings("mine")), bookID: book.id)
                state.setBookStyle(.custom(Self.settings("another book's")), bookID: "b_other")
            }),
        ] {
            let body = try await started(prepare)
            #expect((body["settings"] as? [String: Any])?["direction"] as? String == direction)
            #expect(body["from_take"] == nil || body["from_take"] is NSNull)
        }
    }

    /// A voice that is gone: the service would refuse the render, and the take.
    @Test func nothingStartsInAVoiceThatIsGone() async throws {
        let server = StubServer()
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        let book = PreviewData.book
        state.books = [book]
        state.selectedBookID = book.id
        state.passages[book.id] = Self.passage
        state.voices = PreviewData.voices
        state.changeRenderSelection(for: book) { $0.selectNone(); $0.click("s05", .plain) }
        state.setBookStyle(.custom(Self.settings("", voice: "drama3-gone")), bookID: book.id)
        state.setTuneDraft(Self.settings("", voice: "drama3-gone"), bookID: book.id)
        await state.startRender(book: book)
        await state.generateTake()
        #expect(await server.requests.filter { $0.httpMethod == "POST" }.isEmpty)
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
        #expect(uses(35, ["point"], palette: nil) && uses(35, ["span"], palette: nil))
        #expect(!uses(35, ["line"], palette: nil))   // no tone lines are offered without a palette saying so
    }
}
