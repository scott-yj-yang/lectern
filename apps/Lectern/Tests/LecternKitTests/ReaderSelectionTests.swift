import Foundation
import Testing
@testable import LecternKit

/// Selecting sentences on the Read page and Tune This Passage; Tune showing a take that read part
/// of a paragraph (passage picker round).
@MainActor
@Suite("Read page selection")
struct ReaderSelectionTests {
    func ref(_ segment: Int, _ sentence: Int) -> SentenceRef { SentenceRef(segment: segment, sentence: sentence) }

    @Test func tuneThisPassageMakesTheSelectionTheBooksPassage() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s05", bookID: bookID)
        let doc = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
        #expect(doc.titleIndex == 0 && doc.segments[1].paragraphId == "s05.p001")
        // From the third sentence of ¶ 1 to the first of ¶ 3 (segments 1 and 3: the title is 0).
        state.changeReaderSelection(doc) { $0.drag(from: ref(3, 0), to: ref(1, 2)) }
        #expect(state.readerSelectedSentences(in: doc) == doc.segments[1].sentences.count - 2 + 1 + 1)
        await state.tuneReaderSelection(bookID: bookID)
        let p = try #require(state.passages[bookID])
        #expect((p.sectionId, p.start, p.end, p.startSentence, p.endSentence) == ("s05", 0, 3, 2, 1))
        #expect(p.title == "Ch. 3 · Snow-Storms")
        #expect(p.rangeText.hasPrefix("¶ 1.3–3.1 · "))
        #expect(state.tab == .tune)
        #expect(state.shownTake(bookID: bookID) == nil)          // no takes of it yet: Tune offers to make one
    }

    @Test func aSelectionBelongsToTheChapterDocumentItWasMadeIn() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        await state.openReaderSection("s05", bookID: bookID)
        let rendered = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
        state.changeReaderSelection(rendered) { $0.click(ref(1, 0), extend: false) }
        #expect(state.readerSelection(for: rendered)?.range == SentenceRange(ref(1, 0)))
        // The same chapter as text only (another layout of segments) has no selection.
        let text = ReaderDocument(bookID: bookID, text: try #require(state.sectionText(bookID: bookID, sectionID: "s05")), title: "")
        #expect(state.readerSelection(for: text) == nil)
        #expect(state.readerSelectedSentences(in: text) == nil)
        state.clearReaderSelection()
        #expect(state.readerSelection == nil)
    }

    @Test func aChapterThatIsntRenderedCanBeSelected() throws {
        let doc = ReaderDocument(bookID: PreviewData.bookID, text: PreviewData.bigTreesText, title: "")
        #expect(doc.isLive)                                      // read live; ⇧-click and drags still select
        #expect(doc.segments.allSatisfy { !$0.sentences.isEmpty })
        #expect(doc.sentence(segment: 1, target: .sentence(2)) == ref(1, 2))
        let section = try #require(PreviewData.book.sections.first { $0.id == "s09" })
        let p = try #require(PassageBuilder.passage(SentenceRange(ref(0, 1), ref(0, 2)), segments: doc.segments,
                                                    in: PreviewData.bigTreesText, section: section))
        #expect((p.start, p.end, p.startSentence, p.endSentence) == (0, 1, 1, 3))
        #expect(p.rangeText.hasPrefix("¶ 1 · sentences 2–3 · "))
    }

    /// Tune draws a take's segments (`text` is what the take read), so a take of part of a
    /// paragraph shows exactly its sentences, with its cues and words where they belong.
    @Test func tuneShowsATakeOfPartOfAParagraphAsItRead() throws {
        let take = try decodeFixture(Take.self, "take_sentences")
        for (i, segment) in take.segments.enumerated() {
            for mode in TextMode.allCases {
                let text = CueLayout.attributed(segment: segment, index: i, mode: mode, highlighted: false)
                #expect(CueLayout.bookText(of: text) == segment.text)
            }
        }
        let cursor = try #require(PlaybackCursor(segments: take.segments, time: take.segments[2].words[3].t0 + 0.01))
        #expect(cursor.segment == 2 && cursor.highlight.word == 3)
        #expect(take.segments[2].words[3].text(in: take.segments[2].text) == "ever")
    }
}
