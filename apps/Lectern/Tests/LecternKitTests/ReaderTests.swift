import Foundation
import Testing
@testable import LecternKit

/// The Read page (reader round): what plays at a time and from a click, your place per book,
/// following the voice, the chapter list and going on to the next rendered chapter.
@Suite("Read page")
@MainActor
struct ReaderTests {

    static let words = try! decodeFixture(SectionReading.self, "reading_words")
    static let paragraphs = try! decodeFixture(SectionReading.self, "reading_paragraphs")
    static var wordDoc: ReaderDocument { ReaderDocument(bookID: "b_ab12cd34", reading: words) }

    // MARK: What plays

    @Test func aRenderedChapterPlaysWithItsTitleFirst() throws {
        let doc = Self.wordDoc
        #expect(doc.isPlayable)
        #expect(doc.item == .chapter(bookID: "b_ab12cd34", sectionID: "s05"))
        #expect(doc.titleIndex == 0)
        #expect(doc.index(ofParagraph: "s05.p003") == 3)
        #expect(doc.index(ofParagraph: "s05.p999") == nil)
        #expect(doc.id == "b_ab12cd34/s05/j_20261204_0341_ab12")
    }

    @Test func sentenceAndWordAtATime() throws {
        let doc = Self.wordDoc
        let p = doc.segments[1]
        // In the second sentence of ¶ 1, on its third word.
        let c = try #require(doc.cursor(at: p.words[26].t0 + 0.01))
        #expect(c.segment == 1)
        #expect(c.highlight == .word(26, sentence: 1))
        #expect(c.sentence == SentenceRef(segment: 1, sentence: 1))
        // The spoken title.
        #expect(doc.cursor(at: 0.5)?.segment == 0)
        // In the pause after ¶ 1: still ¶ 1, its last word.
        let gap = try #require(doc.cursor(at: p.endS + 0.3))
        #expect(gap.segment == 1)
        #expect(gap.highlight.word == p.words.count - 1)
        #expect(doc.paragraphID(at: p.startS + 1) == "s05.p001")
    }

    @Test func aClickOnASentencePlaysFromItsStart() throws {
        let doc = Self.wordDoc
        let p = doc.segments[1]
        #expect(doc.startTime(segment: 1, target: .sentence(1)) == p.sentences[1].t0)
        #expect(doc.startTime(segment: 1, target: .sentence(1)) == p.words[24].t0)   // "Then," starts it
        #expect(doc.startTime(segment: 1, target: nil) == p.startS)                  // the paragraph
        #expect(doc.startTime(segment: 0, target: nil) == 0)                         // the title
        #expect(doc.startTime(segment: 9, target: .sentence(0)) == nil)
        #expect(doc.sentence(segment: 1, target: .sentence(1)) == SentenceRef(segment: 1, sentence: 1))
        #expect(doc.sentence(segment: 1, target: .sentence(5)) == nil)
    }

    @Test func paragraphTimingHighlightsAndPlaysParagraphs() throws {
        let doc = ReaderDocument(bookID: "b_ab12cd34", reading: Self.paragraphs)
        #expect(doc.timing == .paragraphs)
        #expect(doc.aligning)
        let p = doc.segments[3]
        let c = try #require(doc.cursor(at: p.startS + 10))
        #expect(c.segment == 3)
        #expect(c.highlight == .paragraph)
        // Until the words are timed, a click on any sentence plays from its paragraph.
        #expect(doc.startTime(segment: 3, target: .sentence(1)) == p.startS)
    }

    @Test func playStartsAtTheParagraphYouAreReading() {
        let doc = Self.wordDoc
        #expect(doc.startTime(fromParagraph: "s05.p003") == doc.segments[3].startS)
        #expect(doc.startTime(fromParagraph: "s05.title") == 0)
        #expect(doc.startTime(fromParagraph: "s09.p001") == 0)   // another chapter's: from the start
        #expect(doc.startTime(fromParagraph: nil) == 0)
    }

    @Test func aChapterNotRenderedIsReadLive() {
        let doc = ReaderDocument(bookID: PreviewData.bookID, text: PreviewData.bigTreesText, title: "Chapter 7. The Big Trees.")
        #expect(doc.isPlayable && doc.isLive)
        #expect(doc.item == .live(bookID: PreviewData.bookID, sectionID: "s09"))
        #expect(doc.titleIndex == 0)
        #expect(doc.segments.map(\.paragraphId) == ["s09.title", "s09.p001", "s09.p002"])
        #expect(doc.segments[0].kind == .heading && doc.segments[0].sentences.count == 1)
        #expect(doc.cursor(at: 3) == nil)                                   // no file to be timed on
        #expect(doc.startTime(segment: 1, target: nil) == nil)
        #expect(doc.liveStart(segment: 1, target: .sentence(2)) == SentenceRef(segment: 1, sentence: 2))
        #expect(doc.liveStart(segment: 0, target: nil) == SentenceRef(segment: 0, sentence: 0))
        #expect(doc.liveStart(fromParagraph: "s09.p002") == SentenceRef(segment: 2, sentence: 0))
        #expect(doc.liveStart(fromParagraph: nil) == SentenceRef(segment: 0, sentence: 0))   // from its title
        #expect(doc.id == "\(PreviewData.bookID)/s09/live")
    }

    @Test func aSectionWithoutATitleIsReadFromItsFirstParagraph() {
        let doc = ReaderDocument(bookID: PreviewData.bookID, text: PreviewData.bigTreesText, title: "")
        #expect(doc.titleIndex == nil)
        #expect(doc.segments.map(\.paragraphId) == ["s09.p001", "s09.p002"])
        #expect(doc.liveStart(fromParagraph: nil) == SentenceRef(segment: 0, sentence: 0))
    }

    @Test func theReadPageReadsAChapterLiveWhenItIsNotRendered() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s09")
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s05")
        let doc = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        #expect(doc.isLive && doc.segments.first?.text == "Chapter 7. The Big Trees.")
        let rendered = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s05"))
        #expect(!rendered.isLive && rendered.item == .chapter(bookID: PreviewData.bookID, sectionID: "s05"))
    }

    // MARK: Your place

    @Test func placeIsRememberedPerBookAndTheLastLookCarriesOver() throws {
        let memory = ReaderMemory(defaults: nil)
        #expect(memory.place(bookID: "a") == ReaderPlace())
        memory.save(ReaderPlace(sectionID: "s05", view: .original, theme: .sepia, textSize: 20), bookID: "a")
        #expect(memory.place(bookID: "a") == ReaderPlace(sectionID: "s05", view: .original, theme: .sepia, textSize: 20))
        // A book opened for the first time: your last look, no chapter.
        #expect(memory.place(bookID: "b") == ReaderPlace(sectionID: nil, view: .original, theme: .sepia, textSize: 20))
        memory.saveParagraph("s05.p004", bookID: "a")
        #expect(memory.paragraph(bookID: "a") == "s05.p004")
        #expect(memory.paragraph(bookID: "b") == nil)
        memory.forget(bookID: "a")
        #expect(memory.paragraph(bookID: "a") == nil)
        #expect(memory.place(bookID: "a").sectionID == nil)
    }

    @Test func placeSurvivesInUserDefaults() {
        withTestDefaults { defaults in
            ReaderMemory(defaults: defaults).save(ReaderPlace(sectionID: "s07", theme: .night, textSize: 24), bookID: "a")
            ReaderMemory(defaults: defaults).saveParagraph("s07.p002", bookID: "a")
            let again = ReaderMemory(defaults: defaults)
            #expect(again.place(bookID: "a").sectionID == "s07")
            #expect(again.place(bookID: "a").theme == .night)
            #expect(again.paragraph(bookID: "a") == "s07.p002")
            // An older or odd value: defaults, a size kept in range.
            defaults.set(Data(#"{"sectionID": "s02", "textSize": 400, "view": "pages"}"#.utf8), forKey: ReaderMemory.placePrefix + "c")
            let odd = again.place(bookID: "c")
            #expect(odd.view == .text)
            #expect(odd.textSize == 30)
        }
    }

    @Test func textSizeStepsAndLimits() {
        #expect(ReaderTextSize.larger(than: 17) == 18)
        #expect(ReaderTextSize.larger(than: 18) == 20)
        #expect(ReaderTextSize.smaller(than: 17) == 16)
        #expect(ReaderTextSize.smaller(than: 17.5) == 17)
        #expect(ReaderTextSize.larger(than: 30) == 30)
        #expect(!ReaderTextSize.canGrow(30) && ReaderTextSize.canGrow(27))
        #expect(!ReaderTextSize.canShrink(13) && ReaderTextSize.canShrink(14))
        #expect(ReaderTextSize.clamped(.nan) == 17)
    }

    @Test func openingTheChapterAndParagraphYouWereReading() {
        let book = PreviewData.book
        #expect(ReaderNavigation.openingSection(in: book, remembered: "s09")?.id == "s09")
        #expect(ReaderNavigation.openingSection(in: book, remembered: "s99")?.id == "s03")   // gone: the first chapter
        #expect(ReaderNavigation.openingSection(in: book, remembered: nil)?.id == "s03")
        #expect(ReaderNavigation.openingParagraph(remembered: "s05.p004", sectionID: "s05") == "s05.p004")
        #expect(ReaderNavigation.openingParagraph(remembered: "s05.p004", sectionID: "s50") == nil)
        #expect(ReaderNavigation.neighbor(of: "s05", in: book, offset: -1)?.id == "s04")
        #expect(ReaderNavigation.neighbor(of: "s02", in: book, offset: -1) == nil)
    }

    // MARK: Following the voice

    /// Whether "Back to playing" shows over a chapter's page.
    private static func offersBack(_ state: AppState, over sectionID: String, bookID: String = PreviewData.bookID) throws -> Bool {
        let book = try #require(state.book(id: bookID))
        return state.offersBackToPlaying(over: try #require(book.sections.first { $0.id == sectionID }), in: book)
    }

    @Test func scrollingStopsFollowingUntilBackToPlaying() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: PreviewData.bookID)
        await state.playReader(try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s05")), at: 10)
        #expect(state.readerFollow.isFollowing)
        #expect(try !Self.offersBack(state, over: "s05"))
        state.readerFollow.userScrolled()
        #expect(!state.readerFollow.isFollowing)
        #expect(try Self.offersBack(state, over: "s05"))
        await state.returnToPlaying()
        #expect(state.readerFollow.isFollowing)
        #expect(try !Self.offersBack(state, over: "s05"))
        state.readerFollow.userScrolled()
        state.player.pause()
        #expect(try !Self.offersBack(state, over: "s05"))
    }

    /// A chapter started from a list leaves the Read page where it was: opened there, it offers the way to the voice.
    @Test func aPageThatShowsAnotherChapterThanTheVoiceOffersTheWayBack() async throws {
        let state = PreviewData.appState(tab: .chapters)
        let bookID = PreviewData.bookID
        state.changeReaderPlace(bookID: bookID) { $0.sectionID = "s03" }
        await state.playChapter(bookID: bookID, sectionID: "s05", title: "3")
        await state.open(bookID: bookID, tab: .read)
        #expect(state.readerPlace(bookID: bookID).sectionID == "s03")
        #expect(try Self.offersBack(state, over: "s03"))
        #expect(try !Self.offersBack(state, over: "s05"))   // the voice's own page

        let tree = AccessibilityTree(ReaderView(book: try #require(state.book(id: bookID))).environment(state), height: 600)
        #expect(await tree.find("Back to playing") != nil)
        state.player.pause()
        #expect(try !Self.offersBack(state, over: "s03"))
        state.player.play()
        await state.returnToPlaying()
        #expect(state.readerPlace(bookID: bookID).sectionID == "s05")
        #expect(await eventually { tree.element("Back to playing") == nil })
    }

    /// Its book is no longer listed: there is nowhere to go, and nothing offers it.
    @Test func aVoiceWithoutAPageDoesNotOfferTheWayBack() async throws {
        let state = PreviewData.appState(tab: .read)
        let other = try #require(state.books.first { $0.id != PreviewData.bookID && !$0.sections.isEmpty })
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "3")
        state.readerFollow.userScrolled()
        #expect(try Self.offersBack(state, over: other.sections[0].id, bookID: other.id))
        state.books.removeAll { $0.id == PreviewData.bookID }
        #expect(state.player.isPlaying && !state.canReturnToPlaying)
        #expect(try !Self.offersBack(state, over: other.sections[0].id, bookID: other.id))
    }

    /// Another book's page offers it only once you scrolled away from the voice: the player's title leads there.
    @Test func anotherBooksPageDoesNotOfferTheWayBack() async throws {
        let state = PreviewData.appState(tab: .chapters)
        let other = try #require(state.books.first { $0.id != PreviewData.bookID && !$0.sections.isEmpty })
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "3")
        #expect(try !Self.offersBack(state, over: other.sections[0].id, bookID: other.id))
        state.readerFollow.userScrolled()
        #expect(try Self.offersBack(state, over: other.sections[0].id, bookID: other.id))
    }

    @Test func playingFromASentenceFollowsAgain() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: PreviewData.bookID)
        let doc = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s05"))
        state.readerFollow.userScrolled()
        await state.playReader(doc, at: try #require(doc.startTime(segment: 3, target: .sentence(0))))
        #expect(state.readerFollow.isFollowing)
        #expect(state.player.item == doc.item)
        #expect(state.player.isPlaying)
        #expect(state.player.currentTime == doc.segments[3].sentences[0].t0)
        #expect(state.readerPlayingItem() == doc.item)
        // The play button pauses the chapter playing.
        await state.togglePlayback()
        #expect(!state.player.isPlaying)
    }

    @Test func openingAnotherChapterWhileOneIsReadStopsFollowing() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s05", bookID: bookID)
        let ch3 = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
        await state.playReader(ch3, at: 10)
        await state.openReaderSection("s05", bookID: bookID)   // the same one: still following
        #expect(state.readerFollow.isFollowing)
        await state.openReaderSection("s09", bookID: bookID)
        #expect(!state.readerFollow.isFollowing)
        #expect(try Self.offersBack(state, over: "s09"))
    }

    // MARK: Chapters

    @Test func chapterRowsMarkRenderedChapters() throws {
        let rows = ReaderChapterRow.rows(for: PreviewData.book)
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let ch3 = try #require(byID["s05"])
        #expect(ch3.isRendered)
        #expect(ch3.title == "3 · Snow-Storms")
        #expect(ch3.detail == Format.clock(729))
        let ch6 = try #require(byID["s08"])   // being rendered now
        #expect(!ch6.isRendered)
        #expect(ch6.detail == "Rendering 22%")
        #expect(byID["s09"]?.detail == "Queued")   // ch. 7, next in the render
        let header = try #require(byID["s02"])
        #expect(header.isExcluded && header.detail == nil)
        #expect(rows.count == PreviewData.book.sections.count)
    }

    /// Offline only the stored chapters play: the contents and the "Next" button promise nothing of the others, rendered or
    /// not (chapter 3 is stored; 2 is rendered, 7 isn't).
    @Test func offlineAChapterThatIsntStoredSaysSo() throws {
        let book = PreviewData.book, stored: Set = ["s05"]
        func help(_ id: String, stored: Set<String>?) -> String? {
            ReaderChapterRow.rows(for: book, stored: stored).first { $0.id == id }?.help
        }
        func next(_ id: String, stored: Set<String>?) throws -> String {
            ReaderNextChapter.detail(try #require(book.sections.first { $0.id == id }), continues: true, stored: stored)
        }
        #expect(help("s09", stored: nil) == "7 · The Big Trees · not rendered: click a sentence to hear it read live")
        #expect(help("s05", stored: nil) == "3 · Snow-Storms · rendered: click a sentence to listen")
        #expect(help("s05", stored: stored) == help("s05", stored: nil))
        // Nothing in the row says otherwise: no waveform, no length.
        for id in ["s04", "s05"] {
            let row = ReaderChapterRow.rows(for: book, stored: stored).first { $0.id == id }
            #expect(row?.isRendered == (id == "s05") && (row?.detail != nil) == (id == "s05"), "\(id)")
        }
        #expect(help("s09", stored: stored) == "7 · The Big Trees · not rendered: needs the Studio")   // nothing to download
        #expect(help("s04", stored: stored)?.hasSuffix(" · isn't downloaded") == true)
        #expect(try next("s09", stored: nil) == "Not rendered · read live · plays next")
        #expect(try next("s05", stored: nil) == "Rendered · \(Format.clock(729)) · plays next")
        #expect(try next("s02", stored: nil) == "Left out of the audiobook · read live")
        #expect(try next("s05", stored: stored) == next("s05", stored: nil))
        #expect(try next("s04", stored: stored) == "Isn't downloaded")
        for id in ["s09", "s02"] { #expect(try next(id, stored: stored) == "Not rendered · needs the Studio") }
        // Stored once, and no longer rendered on the Studio: it plays.
        #expect(try next("s09", stored: ["s09"]) == "Rendered · plays next")
    }

    /// The stored book says what was rendered on the day of the download: offline that is over, and the chapter is here.
    @Test(arguments: [SectionRenderKind.rendering, .queued, .paused])
    func offlineAStoredChapterSaysNothingOfAnOldRender(_ state: SectionRenderKind) throws {
        var section = try #require(PreviewData.book.sections.first { $0.id == "s05" })
        section.renderState = SectionRenderState(state: state, jobId: "j_2", progress: 0.22)
        #expect(ReaderChapterRow(section).detail != Format.clock(729))
        #expect(ReaderChapterRow(section, stored: ["s05"]).detail == Format.clock(729))
        section.rendered = nil
        #expect(ReaderChapterRow(section, stored: ["s05"]).detail == nil)
    }

    /// The page itself says it, not only its model.
    @Test func offlineTheReadPageSaysWhatIsntDownloaded() async throws {
        let state = PreviewData.appState(tab: .read), book = PreviewData.book
        PreviewData.setOffline(true, on: state)
        await state.openReaderSection("s05", bookID: book.id)
        state.toggleReaderContents()
        let page = AccessibilityTree(ReaderView(book: book).environment(state), width: 1100, height: 700)
        let row = try #require(await page.first { $0.hasPrefix("7 · The Big Trees") })
        #expect(AccessibilityTree.help(row) == "7 · The Big Trees · not rendered: needs the Studio")
        #expect(AccessibilityTree.label(row).hasSuffix(", not rendered: needs the Studio"))
        let section = try #require(book.sections.first { $0.id == "s08" })
        let next = AccessibilityTree(ReaderNextChapter(book: book, section: section, look: ReaderLook(theme: .white, size: 17)).environment(state))
        #expect(await next.first { $0.contains("Not rendered · needs the Studio") } != nil)
        #expect(!next.says("read live"))
    }

    @Test func theNextChapterToGoOnToInBookOrder() {
        let book = PreviewData.book
        #expect(ReaderNavigation.nextToPlay(after: "s03", in: book)?.id == "s04")
        #expect(ReaderNavigation.nextToPlay(after: "s07", in: book)?.id == "s08")   // not rendered: read live
        #expect(ReaderNavigation.nextToPlay(after: "s19", in: book) == nil)        // only switched-off sections follow
        #expect(ReaderNavigation.nextToPlay(after: "s99", in: book) == nil)
        var skipping = book
        skipping.sections[2].include = false                                            // ch. 2 switched off
        skipping.sections[3].words = 0                                                  // ch. 3 has no text
        #expect(ReaderNavigation.nextToPlay(after: "s03", in: skipping)?.id == "s06")
    }

    @Test func thePreviousAndNextChaptersToPlay() {
        var book = PreviewData.book
        #expect(ReaderNavigation.previousToPlay(before: "s09", in: book)?.id == "s08")   // not rendered: read live
        #expect(ReaderNavigation.nextToPlay(after: "s07", in: book)?.id == "s08")
        #expect(ReaderNavigation.nextToPlay(after: "s99", in: book) == nil)
        #expect(ReaderNavigation.previousToPlay(before: "s99", in: book) == nil)
        book.sections[2].include = false                                                // ch. 2 switched off
        book.sections[3].words = 0                                                      // ch. 3 has no text
        #expect(ReaderNavigation.previousToPlay(before: "s06", in: book)?.id == "s03")
        #expect(ReaderNavigation.nextToPlay(after: "s03", in: book)?.id == "s06")
        // Offline: only the stored chapters.
        #expect(ReaderNavigation.nextToPlay(after: "s03", in: book, rendered: ["s07"])?.id == "s07")
        #expect(ReaderNavigation.previousToPlay(before: "s09", in: book, rendered: ["s03"])?.id == "s03")
        #expect(ReaderNavigation.nextToPlay(after: "s07", in: book, rendered: ["s03"]) == nil)
    }

    @Test func whatHappensAtAChaptersEnd() {
        let next = PreviewData.book.sections[2]
        #expect(ReaderAdvance.decide(continues: true, next: next, pageShowsEnded: true) == .next(sectionID: next.id, movePage: true))
        #expect(ReaderAdvance.decide(continues: true, next: next, pageShowsEnded: false) == .next(sectionID: next.id, movePage: false))
        #expect(ReaderAdvance.decide(continues: false, next: next, pageShowsEnded: true) == .stop)
        #expect(ReaderAdvance.decide(continues: true, next: nil, pageShowsEnded: true) == .stop)
    }

    @Test func goingOnToTheNextChapterIsAPreferenceOnByDefault() {
        withTestDefaults { defaults in
            let memory = ReaderMemory(defaults: defaults)
            #expect(memory.continuesToNextChapter)
            memory.continuesToNextChapter = false
            #expect(!ReaderMemory(defaults: defaults).continuesToNextChapter)
            let state = AppState(preview: true, readerMemory: ReaderMemory(defaults: defaults))
            #expect(!state.readerContinues)
            state.setReaderContinues(true)
            #expect(ReaderMemory(defaults: defaults).continuesToNextChapter)
        }
    }

    /// Ch. 2 is rendered too in the demo book, but the demo has no text for it: give it a reading.
    private func renderedChapterTwo(in state: AppState) {
        let segments = PreviewData.readerSegments(title: "Chapter 2. Winter Storms and Spring Floods.", sectionID: "s04",
                                                  paragraphs: [SectionParagraph(id: "s04.p001", kind: .text, text: "Short.")], words: true)
        state.readings[AppState.readingKey(PreviewData.bookID, "s04")] = SectionReading(
            sectionId: "s04", rendered: true, audio: ReadingAudio(file: "/tmp/02.m4a", durationS: 5), timing: .words, segments: segments)
    }

    @Test func atAChaptersEndPlaybackGoesOnAndThePageFollows() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s03", bookID: bookID)
        let ch1 = try #require(state.readerDocument(bookID: bookID, sectionID: "s03"))
        renderedChapterTwo(in: state)
        await state.playReader(ch1, at: 0)
        await state.continueReading(after: try #require(ch1.item))
        #expect(state.player.item == .chapter(bookID: bookID, sectionID: "s04"))
        #expect(state.player.currentTime == 0)
        #expect(state.readerPlace(bookID: bookID).sectionID == "s04")
        #expect(state.readerMemory.paragraph(bookID: bookID) == "s04.title")
    }

    @Test func scrolledAwayInTheChapterThatEndsThePageStillGoesOn() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s03", bookID: bookID)
        let ch1 = try #require(state.readerDocument(bookID: bookID, sectionID: "s03"))
        await state.playReader(ch1, at: 0)
        state.readerFollow.userScrolled()          // reading ahead in ch. 1 while it plays
        renderedChapterTwo(in: state)
        await state.continueReading(after: try #require(ch1.item))
        #expect(state.player.item == .chapter(bookID: bookID, sectionID: "s04"))
        #expect(state.readerPlace(bookID: bookID).sectionID == "s04")
        #expect(state.readerFollow.isFollowing)
    }

    @Test func goingOnWhileYouReadAnotherChapterLeavesThePage() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s03", bookID: bookID)
        let ch1 = try #require(state.readerDocument(bookID: bookID, sectionID: "s03"))
        await state.playReader(ch1, at: 0)
        await state.openReaderSection("s05", bookID: bookID)
        renderedChapterTwo(in: state)
        await state.continueReading(after: try #require(ch1.item))
        #expect(state.player.item == .chapter(bookID: bookID, sectionID: "s04"))
        #expect(state.readerPlace(bookID: bookID).sectionID == "s05")
        #expect(!state.readerFollow.isFollowing)
    }

    @Test func aChapterThatIsntRenderedIsReadLiveNext() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        let segments = PreviewData.readerSegments(title: "Chapter 5. The Forests.", sectionID: "s07",
                                                  paragraphs: [SectionParagraph(id: "s07.p001", kind: .text, text: "Short.")], words: true)
        state.readings[AppState.readingKey(bookID, "s07")] = SectionReading(
            sectionId: "s07", rendered: true, audio: ReadingAudio(file: "/tmp/05.m4a", durationS: 5), timing: .words, segments: segments)
        state.sectionTexts["\(bookID)/s08"] = SectionText(id: "s08", title: "Ch. 6", paragraphs: [
            SectionParagraph(id: "s08.p001", kind: .text, text: "One sentence. Two sentences.")])
        await state.openReaderSection("s07", bookID: bookID)
        let ch5 = try #require(state.readerDocument(bookID: bookID, sectionID: "s07"))
        await state.playReader(ch5, at: 4)
        await state.continueReading(after: try #require(ch5.item))
        #expect(state.player.item == .live(bookID: bookID, sectionID: "s08"))
        #expect(state.live?.current == 0)                                       // its title first
        #expect(state.readerPlace(bookID: bookID).sectionID == "s08")
        // At the end of a chapter read live it goes on the same way.
        state.livePieceEnded(.live(bookID: bookID, sectionID: "s08"), piece: try #require(state.live?.plan.pieces.count) - 1)
        for _ in 0..<100 where state.readerPlace(bookID: bookID).sectionID == "s08" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(state.readerPlace(bookID: bookID).sectionID == "s09")
        #expect(state.player.item == .live(bookID: bookID, sectionID: "s09"))
    }

    @Test func withGoingOnOffPlaybackStopsAndOffersTheNextChapter() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        state.setReaderContinues(false)
        await state.openReaderSection("s03", bookID: bookID)
        let ch1 = try #require(state.readerDocument(bookID: bookID, sectionID: "s03"))
        await state.playReader(ch1, at: 0)
        renderedChapterTwo(in: state)
        await state.continueReading(after: try #require(ch1.item))
        #expect(state.player.item == ch1.item)
        #expect(state.readerEnded == AppState.readingKey(bookID, "s03"))
        #expect(state.readerPlace(bookID: bookID).sectionID == "s03")
        await state.playReader(ch1, at: 0)
        #expect(state.readerEnded == nil)
    }

    @Test func chaptersByKeyboard() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s05", bookID: bookID)
        #expect(state.canGoToReaderChapter(1) && state.canGoToReaderChapter(-1))
        await state.goToReaderChapter(1)
        #expect(state.readerPlace(bookID: bookID).sectionID == "s06")
        await state.goToReaderChapter(-1)
        await state.goToReaderChapter(-1)
        #expect(state.readerPlace(bookID: bookID).sectionID == "s04")
        state.tab = .tune
        #expect(!state.canGoToReaderChapter(1))
    }

    // MARK: Alignment

    private func stubClient(_ server: StubServer) -> APIClient {
        APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                  transport: { try await server.handle($0) })
    }

    @Test func aChapterTimedByParagraphsIsAlignedOnceAndReadAgainWhenDone() async throws {
        let server = StubServer()
        let route = "/studio/books/b_ab12cd34/sections/s05"
        try await server.on("GET \(route)/reading", fixture: "reading_sentences")
        await server.on("POST \(route)/align", json: #"{"id": "j_align_1", "kind": "align", "book_id": "b_ab12cd34", "status": "queued"}"#)
        let state = AppState(client: stubClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        await state.loadReading(bookID: "b_ab12cd34", sectionID: "s05")
        await state.loadReading(bookID: "b_ab12cd34", sectionID: "s05")
        var posts = await server.requests.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 1)
        #expect(state.jobs["j_align_1"]?.kind == .align)
        // The job finishes: the chapter is read again (now with words).
        try await server.on("GET \(route)/reading", fixture: "reading_words")
        state.merge(JobSummary(id: "j_align_1", kind: .align, bookId: "b_ab12cd34", bookTitle: nil, author: nil, status: .running,
                               phase: nil, phases: [:], progress: 0.5, createdAt: 1))
        state.merge(JobSummary(id: "j_align_1", kind: .align, bookId: "b_ab12cd34", bookTitle: nil, author: nil, status: .done,
                               phase: nil, phases: [:], progress: 1, createdAt: 1))
        for _ in 0..<100 where state.reading(bookID: "b_ab12cd34", sectionID: "s05")?.timing != .words {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.reading(bookID: "b_ab12cd34", sectionID: "s05")?.timing == .words)
        posts = await server.requests.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 1)
    }

    // MARK: Live reading

    private func liveState(_ server: StubServer) -> AppState {
        let state = AppState(client: stubClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.books = [PreviewData.book]
        state.sectionTexts["\(PreviewData.bookID)/s09"] = PreviewData.bigTreesText
        return state
    }

    private func bodies(_ server: StubServer) async -> [[String: Any]] {
        await server.requests.filter { $0.httpMethod == "POST" }.compactMap { request in
            request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }

    @Test func clickingASentenceOfAnUnrenderedChapterReadsItLive() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/\(PreviewData.bookID)/sections/s09/live", fixture: "live_piece")
        let state = liveState(server)
        let doc = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        let plan = LivePlan(segments: doc.segments)
        let clicked = SentenceRef(segment: 1, sentence: 3)
        let piece = try #require(plan.index(of: clicked))
        await state.playReader(doc, segment: 1, target: .sentence(3))
        let first = try #require(await bodies(server).first)
        #expect(first["paragraph_id"] as? String == "s09.p001")
        #expect(first["start_sentence"] as? Int == plan.pieces[piece].start)
        #expect(first["end_sentence"] as? Int == plan.pieces[piece].end)
        #expect(first["voice"] == nil)                                       // the book's voice
        #expect(state.player.item == .live(bookID: PreviewData.bookID, sectionID: "s09"))
        #expect(state.readerPlayingItem() == doc.item)
        #expect(state.live?.voice == "drama3-narrator")
        #expect(state.live?.ready[piece] != nil)
        // The next pieces are asked for while it plays (two at a time).
        for _ in 0..<200 where await bodies(server).count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        let next = await bodies(server).dropFirst().prefix(2).map { "\($0["paragraph_id"] ?? "")#\($0["start_sentence"] ?? "")" }
        #expect(next == [1, 2].map { "\(plan.pieces[piece + $0].paragraphID)#\(plan.pieces[piece + $0].start)" })
    }

    @Test func aFailedPieceSaysWhyAndAClickTriesAgain() async throws {
        let server = StubServer()
        await server.on("POST /studio/books/\(PreviewData.bookID)/sections/s09/live", status: 503,
                        json: #"{"error": {"message": "Server busy: GPU queue is full (16 jobs). Retry shortly."}}"#)
        let state = liveState(server)
        let doc = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        await state.playReader(doc, segment: 0, target: nil)
        #expect(state.live?.failure?.hasPrefix("Server busy") == true)
        #expect(state.alert == nil)                                          // said in the player, not an alert
        let asked = await bodies(server).count
        try await server.on("POST /studio/books/\(PreviewData.bookID)/sections/s09/live", fixture: "live_piece")
        await state.playReader(doc, segment: 0, target: nil)
        #expect(await bodies(server).count > asked)
        #expect(state.live?.failure == nil)
    }

    @Test func nearTheEndOfAChapterReadLiveTheNextOnesStartIsReadAhead() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/\(PreviewData.bookID)/sections/s09/live", fixture: "live_piece")
        let state = liveState(server)
        state.sectionTexts["\(PreviewData.bookID)/s08"] = SectionText(id: "s08", title: "Ch. 6", paragraphs: [
            SectionParagraph(id: "s08.p001", kind: .text, text: "One sentence. Two sentences.")])
        let ch6 = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s08"))
        let session = LiveSession(document: ch6, current: 1)
        await state.readNextChapterAhead(after: session)
        let asked = try #require(await bodies(server).first)
        #expect(asked["paragraph_id"] as? String == "s09.title")
        let ch7 = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        state.readerItem = ch6.item
        await state.playLive(ch7, from: SentenceRef(segment: 0, sentence: 0))
        #expect(state.live?.ready[0] != nil)                              // here before it is asked for
        #expect(await bodies(server).filter { $0["paragraph_id"] as? String == "s09.title" }.count == 1)
    }

    @Test func anOlderServiceShowsTheTextOnly() async throws {
        let server = StubServer()   // answers 404 to everything
        let state = AppState(client: stubClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        await state.loadReading(bookID: "b_ab12cd34", sectionID: "s05")
        let reading = try #require(state.reading(bookID: "b_ab12cd34", sectionID: "s05"))
        #expect(!reading.rendered)
        #expect(state.alert == nil)
    }
}
