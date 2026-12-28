import Foundation
import Testing
@testable import LecternKit

/// The simplified Render page (spec 2026-12-08-render-page-simplified-design): "What to render" offers
/// the chapters still to do, the ones that need attention, or a free choice; the list below is plain.
@Suite("What to render")
struct RenderScopeTests {
    static let book = ChapterStatesTests.book

    @Test func choicesSayWhichChaptersAndHowLong() {
        let model = RenderScopeModel(book: Self.book)
        // Still to do: s2 Preface, s9 Ch. 7 (its render failed), s10 Ch. 8, s11 Appendix A (s5–s8 are in renders).
        #expect(model.options().map(\.scope) == [.toDo, .attention, .choose])
        #expect(model.options().map(\.title) == ["Still to do", "Need attention", "Choose chapters"])
        #expect(model.options()[0].ids == ["s2", "s9", "s10", "s11"])
        #expect(model.options()[0].detail == "4 chapters, 26 min")
        #expect(model.options()[0].help == "Preface, chapters 7–8 and Appendix A")
        #expect(model.options()[1].ids == ["s4", "s9"])
        #expect(model.options()[1].detail == "2 chapters, 13 min")
        #expect(model.options()[1].help == "Chapters 2, 7")
        #expect(model.options()[2].ids.isEmpty)
    }

    /// "Choose chapters" says how many are ticked once it is on; it always has a line, so the cards keep their height.
    @Test func chooseChaptersCountsWhatIsTicked() {
        let model = RenderScopeModel(book: Self.book)
        let order = Self.book.sections.map(\.id)
        #expect(model.options()[2].detail == "Tick them in the list")
        #expect(model.options(ticked: SectionSelection(order: order)).last?.detail == "Tick them in the list")
        #expect(model.options(ticked: SectionSelection(order: order, selected: ["s9"])).last?.detail == "1 chapter, \(Format.duration(Self.book.sections[8].estimatedAudioS))")
        #expect(model.options(ticked: SectionSelection(order: order, selected: ["s4", "s9"])).last?.detail == "2 chapters, 13 min")
    }

    @Test func withNothingLeftToDoOneLineSaysSo() {
        let file = ChapterStatesTests.file()
        let one = ChapterStatesTests.section("s1", "Chapter 1", "One", rendered: file)
        let two = ChapterStatesTests.section("s2", "Chapter 2", "Two", state: SectionRenderState(state: .queued, jobId: "j"))
        func note(_ sections: [BookSection]) -> String? {
            RenderScopeModel(book: Book(id: "b", title: "B", author: "A", sections: sections)).note
        }
        #expect(note([one]) == "Every chapter is rendered. Tick the ones to render again.")
        #expect(note([one, two]) == "Every chapter is rendered or in the queue. Tick the ones to render again.")
        #expect(note([]) == "Tick the chapters to render.")
        #expect(RenderScopeModel(book: Self.book).note == nil)
    }

    @Test func emptyChoicesAreLeftOut() {
        let done = Book(id: "b2", title: "Done", author: "A", sections: [
            ChapterStatesTests.section("s1", "Chapter 1", "One", rendered: ChapterStatesTests.file()),
            ChapterStatesTests.section("s2", "Chapter 2", "Two", rendered: ChapterStatesTests.file()),
        ])
        let model = RenderScopeModel(book: done)
        #expect(model.options().map(\.scope) == [.choose])
    }

    @Test func theSelectionTellsWhichChoiceIsOn() {
        let model = RenderScopeModel(book: Self.book)
        let order = Self.book.sections.map(\.id)
        let locked = ChapterPickerModel(book: Self.book).lockedIDs
        #expect(model.scope(of: SectionSelection.defaults(for: Self.book), choosing: false) == .toDo)
        #expect(model.scope(of: SectionSelection(order: order, selected: ["s9", "s4"], locked: locked), choosing: false) == .attention)
        #expect(model.scope(of: SectionSelection(order: order, selected: ["s3"], locked: locked), choosing: false) == .choose)
        // Picking "Choose chapters" keeps the selection but shows the choice.
        #expect(model.scope(of: SectionSelection.defaults(for: Self.book), choosing: true) == .choose)
        #expect(model.scope(of: SectionSelection(order: order, locked: locked), choosing: false) == .choose)
    }

    @Test func describingChapters() {
        func ids(_ list: [String]) -> [BookSection] { list.map { id in Self.book.sections.first { $0.id == id }! } }
        #expect(RenderScopeModel.describe(ids(["s9"])) == "Chapter 7")
        #expect(RenderScopeModel.describe(ids(["s3", "s4", "s5", "s9"])) == "Chapters 1–3, 7")
        #expect(RenderScopeModel.describe(ids(["s1", "s11"])) == "Project Gutenberg header and Appendix A")
        let long = Book(id: "b3", title: "Long", author: "A", sections: (1...30).map {
            ChapterStatesTests.section("s\($0)", "Chapter \($0)", "C\($0)")
        })
        let odd = long.sections.filter { Int($0.id.dropFirst())! % 2 == 1 }
        #expect(RenderScopeModel.describe(odd) == "Chapters 1, 3, 5, 7 +11 more")
    }

    @Test func theListPutsLeftOutSectionsLast() {
        let model = RenderScopeModel(book: Self.book)
        let list = model.list(search: "")
        #expect(list.included.map(\.id) == ["s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11"])
        #expect(list.leftOut.map(\.id) == ["s1", "s12", "s13"])
        #expect(model.list(search: "snow").included.map(\.id) == ["s5", "s6"])
        #expect(model.list(search: "gutenberg").leftOut.map(\.id) == ["s1", "s13"])
        #expect(RenderScopeModel.showsSearch(sectionCount: 12) == false)
        #expect(RenderScopeModel.showsSearch(sectionCount: 13))
    }
}

/// The sentence, the warnings and the button at the bottom of Render and of Add to Queue.
@Suite("The line above the button")
struct RenderSentenceTests {
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    /// Monday 7 December 2026, 5:05 PM.
    static let now = Date(timeIntervalSince1970: 1_796_663_100)

    static func text(_ chapters: Int, audioS: Double = 3_600, books: Int = 1, _ placement: QueuePlacement?) -> String {
        RenderSentence.lines(chapters: chapters, audioS: audioS, books: books, placement: placement, now: now, calendar: utc,
                             locale: Locale(identifier: "en_US")).joined(separator: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    static func placement(ahead: Int = 0, after seconds: Double = 3_600, held: Bool = false, estimated: Bool = true) -> QueuePlacement {
        let start = now.timeIntervalSince1970
        return QueuePlacement(ahead: ahead, startAt: start, finishAt: start + seconds, held: held, estimated: estimated)
    }

    @Test func oneChapterOrMany() {
        #expect(Self.text(3, Self.placement()) == "3 chapters, about 1 h of audio. Ready about 6:05 PM.")
        #expect(Self.text(1, audioS: 840, Self.placement()) == "1 chapter, about 14 min of audio. Ready about 6:05 PM.")
        #expect(Self.text(31, audioS: 50_400, books: 3, Self.placement())
                == "31 chapters in 3 books, about 14 h of audio. Ready about 6:05 PM.")
    }

    @Test func nothingChosen() {
        #expect(Self.text(0, audioS: 0, Self.placement()) == "Choose at least one chapter.")
        #expect(Self.text(0, audioS: 0, nil) == "Choose at least one chapter.")
    }

    @Test func aHeldQueueStartsWhenYouResumeIt() {
        #expect(Self.text(3, Self.placement(held: true)) == "3 chapters, about 1 h of audio. Starts when you resume the queue.")
        #expect(Self.text(3, Self.placement(ahead: 2, held: true)) == "3 chapters, about 1 h of audio. Starts when you resume the queue.")
    }

    @Test func behindOthersTheTimeIsTheQueues() {
        #expect(Self.text(3, Self.placement(ahead: 2, after: 7_200)) == "3 chapters, about 1 h of audio. Ready about 7:05 PM.")
        #expect(Self.text(3, Self.placement(ahead: 2, estimated: false)) == "3 chapters, about 1 h of audio. Starts after 2 renders.")
        #expect(Self.text(3, Self.placement(ahead: 1, estimated: false)) == "3 chapters, about 1 h of audio. Starts after 1 render.")
    }

    @Test func anotherDayIsNamed() {
        #expect(Self.text(3, Self.placement(after: 25 * 3_600)) == "3 chapters, about 1 h of audio. Ready about 6:05 PM tomorrow.")
        #expect(Self.text(3, Self.placement(after: 49 * 3_600)) == "3 chapters, about 1 h of audio. Ready about 6:05 PM on Wednesday.")
        #expect(Self.text(3, Self.placement(after: 24 * 7 * 3_600)) == "3 chapters, about 1 h of audio. Ready about 5:05 PM on Dec 14.")
    }

    /// The style isn't known yet, so neither is the time.
    @Test func withoutAnEstimateOnlyWhatIsMade() {
        #expect(Self.text(3, nil) == "3 chapters, about 1 h of audio.")
    }

    @Test func whatGetsReplacedIsNamed() {
        let book = RenderScopeTests.book
        func replaced(_ ids: [String]) -> String? { RenderSentence.replaces(book.sections.filter { ids.contains($0.id) }) }
        #expect(replaced([]) == nil)
        #expect(replaced(["s4"]) == "Replaces the file of chapter 2.")
        #expect(replaced(["s3", "s4", "s9"]) == "Replaces the files of chapters 1–2, 7.")
        #expect(replaced(["s2", "s4"]) == "Replaces the files of Preface and chapter 2.")
        #expect([0, 1, 5].map { RenderSentence.replaces(count: $0) }
                == [nil, "Replaces the file of 1 chapter.", "Replaces the files of 5 chapters."])
    }

    /// A book whose headings are plain titles has no numbers to put together: its names are cut short as well.
    @Test func manyPlainTitlesAreCutShort() {
        let titles = ["Wild Wool", "Shasta Rambles", "Summer Days", "The City of the Saints", "A Great Storm"]
        func sections(_ count: Int) -> [BookSection] {
            (0..<count).map { ChapterStatesTests.section("s\($0)", "", $0 < titles.count ? titles[$0] : "A plain title, number \($0)") }
        }
        #expect(RenderSentence.replaces(sections(3)) == "Replaces the files of Wild Wool, Shasta Rambles and Summer Days.")
        #expect(RenderSentence.replaces(sections(4)) == "Replaces the files of Wild Wool, Shasta Rambles, Summer Days and 1 more.")
        #expect(RenderSentence.replaces(sections(40)) == "Replaces the files of Wild Wool, Shasta Rambles, Summer Days and 37 more.")
        // Numbered chapters stand where the first of them is, and aren't counted among the names left out.
        let numbered = (1...9).map { ChapterStatesTests.section("c\($0)", "Chapter \($0)", "C\($0)") }
        #expect(RenderScopeModel.describe(sections(2) + numbered + Array(sections(5).suffix(3)))
                == "Wild Wool, Shasta Rambles, chapters 1–9, Summer Days and 2 more")
    }

    /// The Studio was lost while books were being added.
    @Test func howManyBooksWereAdded() {
        func said(_ added: Int, _ books: Int, remote: Bool = true) -> String { RenderSentence.cutShort(added: added, of: books, remote: remote) }
        #expect(said(1, 3) == "1 of 3 books was added. Add the rest once the Studio answers.")
        #expect(said(2, 3, remote: false) == "2 of 3 books were added. Add the rest once the service is running.")
        #expect(said(0, 3) == "None of the 3 books was added. Try again once the Studio answers.")
        #expect(said(0, 1) == "The book wasn't added. Try again once the Studio answers.")
    }

    /// Why Add to Queue is off, for rows that may be out of sight.
    @Test func whatHoldsTheButtonBack() {
        func held(_ noVoice: [String] = [], _ reading: [String] = [], _ failed: [String] = []) -> [String] {
            RenderSentence.held(noVoice: noVoice, reading: reading, failed: failed)
        }
        #expect(held() == [])
        #expect(held(["Steep Trails"]) == ["Choose a voice for Steep Trails."])
        #expect(held(["a", "b"], ["c", "d"], ["e", "f"])
                == ["Choose a voice for 2 books.", "Still reading the style of 2 books.", "Couldn't read the style of 2 books."])
        #expect(held([], ["Stickeen"], ["Travels in Alaska"])
                == ["Still reading the style of Stickeen.", "Couldn't read the style of Travels in Alaska."])
    }

    @Test func whatTheButtonDoes() {
        #expect(RenderAction(voiceIsGone: false, queueIsEmpty: true, held: false) == .renderNow)
        #expect(RenderAction(voiceIsGone: false, queueIsEmpty: false, held: false) == .addToQueue)
        #expect(RenderAction(voiceIsGone: false, queueIsEmpty: true, held: true) == .addToQueue)   // nothing starts now
        for (empty, held) in [(true, false), (false, false), (true, true)] {
            #expect(RenderAction(voiceIsGone: true, queueIsEmpty: empty, held: held) == .chooseVoice)
        }
        #expect([RenderAction.renderNow, .addToQueue, .chooseVoice].map(\.title) == ["Render Now", "Add to Queue", "Choose a voice"])
    }
}
