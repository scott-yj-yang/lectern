import CoreGraphics
import Foundation
import Testing
@testable import LecternKit

/// The passage picker's logic: selecting runs of whole sentences, turning a selection into the
/// passage the service reads, finding the sentence under the pointer across paragraphs, and
/// searching the whole book.
@Suite("Passage picker")
struct PassagePickerTests {
    static let section = BookSection(id: "s05", index: 5, label: "Chapter 3", title: "Snow-Storms", kind: .chapter,
                                     include: true, words: 1_878, estAudioS: 727)

    static var text: SectionText { get throws { try decodeFixture(SectionText.self, "section_sentences") } }

    func ref(_ segment: Int, _ sentence: Int) -> SentenceRef { SentenceRef(segment: segment, sentence: sentence) }

    // MARK: Selection

    @Test func aRangeIsOrderedAndCoversWholeSentencesOfEachParagraph() {
        let r = SentenceRange(ref(3, 0), ref(1, 2))
        #expect(r.lower == ref(1, 2) && r.upper == ref(3, 0))
        #expect(r.contains(ref(2, 0)) && r.contains(ref(1, 2)) && !r.contains(ref(1, 1)) && !r.contains(ref(3, 1)))
        #expect(r.sentences(inSegment: 1, count: 4) == 2...3)
        #expect(r.sentences(inSegment: 2, count: 1) == 0...0)
        #expect(r.sentences(inSegment: 3, count: 4) == 0...0)
        #expect(r.sentences(inSegment: 0, count: 4) == nil)
        #expect(r.sentences(inSegment: 2, count: 0) == nil)
        #expect(SentenceRange(ref(1, 1), ref(1, 2)).sentences(inSegment: 1, count: 4) == 1...2)
        #expect(r.count(in: [4, 4, 1, 4]) == 2 + 1 + 1)
    }

    @Test func clickSelectsOneSentenceShiftClickExtendsFromTheAnchor() {
        var s = SentenceSelection()
        s.click(ref(1, 1), extend: true)                        // nothing to extend: selects it
        #expect(s.range == SentenceRange(ref(1, 1)))
        s.click(ref(3, 0), extend: true)
        #expect(s.range == SentenceRange(ref(1, 1), ref(3, 0)))
        s.click(ref(0, 0), extend: true)                        // from the same anchor, the other way
        #expect(s.range == SentenceRange(ref(0, 0), ref(1, 1)))
        s.click(ref(2, 0), extend: false)
        #expect(s.range == SentenceRange(ref(2, 0)) && s.anchor == ref(2, 0))
        s.drag(from: ref(3, 2), to: ref(3, 0))
        #expect(s.range == SentenceRange(ref(3, 0), ref(3, 2)) && s.anchor == ref(3, 2))
        s.clear()
        #expect(s.range == nil && s.anchor == nil && s.isEmpty)
    }

    // MARK: Passages

    @Test func sentencesInsideOneParagraph() throws {
        let p = try #require(PassageBuilder.passage(SentenceRange(ref(1, 1), ref(1, 2)), in: Self.text, section: Self.section))
        #expect(p.sectionId == "s05")
        #expect((p.start, p.end, p.startSentence, p.endSentence) == (1, 2, 1, 3))
        #expect(p.words == 24 + 18)
        #expect(p.title == "Ch. 3 · Avalanches")
        #expect(p.rangeText == "¶ 2 · sentences 2–3 · 42 words")
    }

    @Test func aRangeThatEndsAParagraphHasNoEndBound() throws {
        let last = try #require(PassageBuilder.passage(SentenceRange(ref(1, 3)), in: Self.text, section: Self.section))
        #expect((last.start, last.end, last.startSentence, last.endSentence) == (1, 2, 3, nil))
        #expect(last.rangeText == "¶ 2 · from sentence 4 · 12 words")
        let whole = try #require(PassageBuilder.passage(SentenceRange(ref(1, 0), ref(1, 3)), in: Self.text, section: Self.section))
        #expect(whole.isWholeParagraphs && whole.rangeText == "¶ 2 · 99 words")
    }

    @Test func acrossParagraphsTrimmedAtBothEnds() throws {
        let p = try #require(PassageBuilder.passage(SentenceRange(ref(1, 3), ref(3, 0)), in: Self.text, section: Self.section))
        #expect((p.start, p.end, p.startSentence, p.endSentence) == (1, 4, 3, 1))
        // Words count what is read: the subheading between them is not counted (like the service).
        #expect(p.words == 12 + 17)
        #expect(p.rangeText == "¶ 2.4–4.1 · 29 words")
        #expect(p == (try decodeFixture(Take.self, "take_sentences")).passage)   // what the service echoes
        // From a subheading: the passage's title is that subheading.
        let fromHeading = try #require(PassageBuilder.passage(SentenceRange(ref(2, 0), ref(3, 1)), in: Self.text, section: Self.section))
        #expect(fromHeading.title == "Ch. 3 · A Ride On An Avalanche")
        #expect((fromHeading.start, fromHeading.startSentence, fromHeading.endSentence) == (2, 0, 2))
    }

    @Test func aPassageSelectsItsOwnSentences() throws {
        let take = try decodeFixture(Take.self, "take_sentences")
        let counts = try Self.text.paragraphs.map(\.sentences.count)
        #expect(PassageBuilder.range(of: take.passage, sentenceCounts: counts) == SentenceRange(ref(1, 3), ref(3, 0)))
        let whole = Passage(sectionId: "s05", start: 1, end: 2, title: "", words: 0)
        #expect(PassageBuilder.range(of: whole, sentenceCounts: counts) == SentenceRange(ref(1, 0), ref(1, 3)))
        let outside = Passage(sectionId: "s05", start: 3, end: 9, title: "", words: 0)
        #expect(PassageBuilder.range(of: outside, sentenceCounts: counts) == nil)
    }

    @Test func selectionsOutsideTheTextMakeNoPassage() throws {
        #expect(PassageBuilder.passage(SentenceRange(ref(1, 0), ref(9, 0)), in: try Self.text, section: Self.section) == nil)
    }

    @Test func chapterTextAsSegmentsCarriesItsSentences() throws {
        let segments = try Self.text.segments
        #expect(segments.map(\.paragraphId) == ["s05.p001", "s05.p002", "s05.p003", "s05.p004"])
        #expect(segments[1].sentences.map(\.start) == [0, 271, 387, 506])
        #expect(segments.allSatisfy { $0.words.isEmpty && $0.cues.isEmpty })
    }

    /// The Read page selects over the chapter's reading (its spoken title first): its selection is
    /// mapped to the section text by paragraph id.
    @Test func aReaderSelectionBecomesAPassageByParagraphID() throws {
        let text = try Self.text
        let title = TakeSegment(paragraphId: "s05.title", startS: 0, endS: 2, text: "Chapter 3. Snow-Storms.", cues: [],
                                kind: .heading, sentences: [TextTiming(start: 0, end: 23, t0: 0, t1: 2)])
        let segments = [title] + text.segments
        let range = SentenceRange(ref(2, 1), ref(2, 2))                  // ¶ 2 of the section is segment 2 here
        let p = try #require(PassageBuilder.passage(range, segments: segments, in: text, section: Self.section))
        #expect((p.start, p.end, p.startSentence, p.endSentence) == (1, 2, 1, 3))
        // The spoken title isn't a paragraph of the section: a range that starts on it starts at ¶ 1.
        let fromTitle = try #require(PassageBuilder.passage(SentenceRange(ref(0, 0), ref(1, 0)), segments: segments, in: text,
                                                            section: Self.section))
        #expect((fromTitle.start, fromTitle.end) == (0, 1))
        #expect(PassageBuilder.passage(SentenceRange(ref(0, 0)), segments: segments, in: text, section: Self.section) == nil)
    }

    // MARK: Pointing

    /// Two paragraphs laid out one under the other (column coordinates), the second with two lines.
    static let frames: [Int: CGRect] = [1: CGRect(x: 0, y: 100, width: 700, height: 24),
                                        3: CGRect(x: 0, y: 140, width: 700, height: 50)]
    static let maps: [Int: TextHitMap] = [
        1: TextHitMap(boxes: [.init(rect: CGRect(x: 0, y: 0, width: 300, height: 20), word: nil, sentence: 0, line: 0),
                              .init(rect: CGRect(x: 304, y: 0, width: 200, height: 20), word: nil, sentence: 1, line: 0)]),
        3: TextHitMap(boxes: [.init(rect: CGRect(x: 0, y: 0, width: 640, height: 20), word: nil, sentence: 0, line: 0),
                              .init(rect: CGRect(x: 0, y: 28, width: 120, height: 20), word: nil, sentence: 0, line: 1),
                              .init(rect: CGRect(x: 124, y: 28, width: 400, height: 20), word: nil, sentence: 1, line: 1)]),
    ]

    func hit(_ x: CGFloat, _ y: CGFloat, inset: CGFloat = 0) -> SentenceRef? {
        SentenceHitTest.sentence(at: CGPoint(x: x, y: y), frames: Self.frames, inset: inset) { Self.maps[$0] }
    }

    @Test func thePointerFindsTheSentenceInWhicheverParagraphItIsOver() {
        #expect(hit(10, 105) == ref(1, 0))
        #expect(hit(400, 105) == ref(1, 1))
        #expect(hit(690, 105) == ref(1, 1))         // past the end of the line: its last sentence
        #expect(hit(200, 175) == ref(3, 1))
        #expect(hit(60, 175) == ref(3, 0))
        // Between paragraphs, above or below the text: the nearest paragraph's nearest line.
        #expect(hit(10, 132) == ref(1, 0))
        #expect(hit(10, 137) == ref(3, 0))
        #expect(hit(450, 20) == ref(1, 1))
        #expect(hit(450, 900) == ref(3, 1))
        // The text starts `inset` in from the paragraph's left (the reader's margin for ▶).
        #expect(hit(330, 105, inset: 34) == ref(1, 0))
        #expect(SentenceHitTest.sentence(at: .zero, frames: [:], inset: 0) { _ in nil } == nil)
    }

    // MARK: Search

    static var book: Book {
        Book(id: "b1", title: "The Yosemite", author: "John Muir", sections: [
            BookSection(id: "s03", index: 3, label: "Chapter 1", title: "The Approach to the Valley", kind: .chapter, include: true,
                        words: 100, estAudioS: 40),
            section,
            BookSection(id: "s07", index: 7, label: "", title: "Index", kind: .back, include: false, words: 10, estAudioS: 4),
        ])
    }

    static var texts: [String: SectionText] {
        get throws {
            ["s03": SectionText(id: "s03", title: "The Approach to the Valley", paragraphs: [
                SectionParagraph(id: "s03.p001", kind: .text, text: "Clouds’ Rest was white. The AVALANCHE came. Nothing else.",
                                 sentences: [TextSpan(start: 0, end: 23), TextSpan(start: 24, end: 43), TextSpan(start: 44, end: 57)]),
             ]),
             "s05": try text,
             "s07": SectionText(id: "s07", title: "Index", paragraphs: [SectionParagraph(id: "s07.p001", kind: .text, text: "Avalanche, 12")])]
        }
    }

    @Test func searchFindsAPhraseInBookOrderWithItsSentenceAndASnippet() throws {
        let index = BookSearchIndex(book: Self.book, texts: try Self.texts)
        #expect(index.sectionIDs == ["s03", "s05"])                  // included chapters, in order
        let results = index.results(for: "avalanche")
        #expect(results.map(\.sectionID) == ["s03", "s05", "s05", "s05", "s05", "s05", "s05"])
        let first = results[0]
        #expect((first.paragraph, first.sentence) == (0, 1))
        #expect(first.snippet.match == "AVALANCHE")
        #expect(first.snippet.before.hasSuffix("white. The "))
        #expect(first.chapterTitle == "Ch. 1 · The Approach to the Valley")
        // Each result points at the sentence it is in.
        #expect(results.dropFirst().map { "\($0.paragraph).\($0.sentence)" } == ["0.0", "1.0", "1.0", "2.0", "3.0", "3.1"])
    }

    @Test func searchIgnoresCaseAccentsQuotesAndExtraSpaces() throws {
        let index = BookSearchIndex(book: Self.book, texts: try Self.texts)
        #expect(index.results(for: "clouds' rest").map(\.sectionID) == ["s03", "s05", "s05"])
        #expect(index.results(for: "  CANON   of the ").map(\.sectionID) == ["s05"])     // cañon
        #expect(index.results(for: "sheer–walled").count == 1)                           // a dash is a dash
        #expect(index.results(for: "a").isEmpty)                                         // too short to mean anything
        #expect(index.results(for: "thunderbolts for more than a mile").first?.ref == ref(1, 3))
        #expect(index.results(for: "nowhere in the book").isEmpty)
    }

    @Test func snippetsAreCutAtWords() throws {
        let index = BookSearchIndex(book: Self.book, texts: try Self.texts)
        let r = try #require(index.results(for: "thunderbolts").first)
        #expect(r.snippet.match == "thunderbolts")
        #expect(r.snippet.before.hasPrefix("…"))
        #expect(!r.snippet.before.dropFirst().hasPrefix(" "))
        #expect(r.snippet.after == " for more than a mile.")
        #expect(r.snippet.before.count <= BookSearchIndex.contextBefore + 1)
    }

    @Test func resultsAreCappedAndTheCountSaysSo() throws {
        let words = Array(repeating: "Snow fell.", count: 400).joined(separator: " ")
        let spans = (0..<400).map { TextSpan(start: $0 * 11, end: $0 * 11 + 10) }
        let texts = ["s03": SectionText(id: "s03", title: "T", paragraphs: [SectionParagraph(id: "s03.p001", kind: .text, text: words, sentences: spans)])]
        let index = BookSearchIndex(book: Self.book, texts: texts)
        let all = index.search("snow", limit: 100)
        #expect(all.results.count == 100 && all.total == 400 && all.chapters == 1)
    }

    @Test func movingThroughResultsAndReturn() {
        var nav = SearchNavigation(count: 3)
        #expect(nav.highlighted == nil)
        nav.move(1)
        #expect(nav.highlighted == 0)
        nav.move(1); nav.move(1); nav.move(1)
        #expect(nav.highlighted == 2)                                     // stays on the last
        nav.move(-1)
        #expect(nav.highlighted == 1)
        nav.move(-5)
        #expect(nav.highlighted == 0)
        // ⏎ shows the highlighted result (the first, when none is) until it is the selection; then it uses it.
        var fresh = SearchNavigation(count: 3)
        #expect(fresh.returnAction(showing: nil) == .show(0))
        fresh.highlighted = 2
        #expect(fresh.returnAction(showing: 1) == .show(2))
        #expect(fresh.returnAction(showing: 2) == .use)
        #expect(SearchNavigation(count: 0).returnAction(showing: nil) == .use)
    }

    /// The search runs in the app over every loaded chapter (bench/picker_search.py measures the
    /// service's side): a book the size of The Yosemite (21 chapters, ~75,000 words) decodes,
    /// indexes and answers a phrase quickly enough to search as you type.
    @Test func searchingABookTheSizeOfTheYosemiteIsQuick() throws {
        let vocabulary = "the valley snow granite river light forest cliff water fall meadow storm wind pine glacier summit dome rock stream ice cloud morning evening sun shadow trail mountain spring flower bird tree deep high wide long slow bright white silent sudden great small cold warm over under through across along above beyond into from with and but while where when as if though so yet I we they he it was were is are had has seemed came went stood fell rose ran grew lay saw heard found made took gave walked climbed watched".split(separator: " ").map(String.init)
        var generator = SeededGenerator(seed: 7)
        var sections: [BookSection] = []
        var payloads: [Data] = []
        for si in 1...21 {
            var paragraphs: [[String: Any]] = []
            var words = 0
            while words < 75_000 / 21 {
                var text = "", spans: [[Int]] = [], target = Int.random(in: 60...320, using: &generator)
                while target > 0 {
                    let n = Int.random(in: 8...36, using: &generator)
                    let sentence = (0..<n).map { _ in vocabulary.randomElement(using: &generator)! }.joined(separator: " ").capitalized + "."
                    let start = text.unicodeScalars.count + (text.isEmpty ? 0 : 1)
                    text += (text.isEmpty ? "" : " ") + sentence
                    spans.append([start, text.unicodeScalars.count])
                    target -= n
                    words += n
                }
                paragraphs.append(["id": "s\(si).p\(paragraphs.count + 1)", "kind": "text", "text": text, "sentences": spans])
            }
            sections.append(BookSection(id: "s\(si)", index: si, label: "Chapter \(si)", title: "T", kind: .chapter, include: true,
                                        words: words, estAudioS: 0))
            payloads.append(try JSONSerialization.data(withJSONObject: ["id": "s\(si)", "title": "T", "paragraphs": paragraphs]))
        }
        let clock = ContinuousClock()
        var texts: [String: SectionText] = [:]
        let decode = try clock.measure {
            for (section, data) in zip(sections, payloads) { texts[section.id] = try StudioJSON.decode(SectionText.self, from: data) }
        }
        var index: BookSearchIndex?
        let build = clock.measure { index = BookSearchIndex(book: Book(id: "b", title: "B", author: "A", sections: sections), texts: texts) }
        var found = 0
        let query = clock.measure { for q in ["granite dome", "the valley", "silent", "glacier summit"] { found += index!.search(q).total } }
        let words = texts.values.reduce(0) { $0 + $1.paragraphs.reduce(0) { $0 + $1.text.split(separator: " ").count } }
        print("search bench: \(words) words, \(payloads.reduce(0) { $0 + $1.count }) bytes; decode \(decode), index \(build), 4 queries \(query) (\(found) matches)")
        #expect(words > 70_000 && found > 0)
        #expect(decode < .seconds(2) && build < .seconds(1) && query < .seconds(1))   // debug build, generous
    }
}

/// A small deterministic generator for the synthetic book (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
