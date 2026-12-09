import Foundation
import Testing
@testable import LecternKit

/// The passage picker's contract: passages with sentence bounds (`start_sentence`, `end_sentence`),
/// takes whose segments cover part of a paragraph, and section text with each paragraph's sentences.
/// Old JSON (no sentence fields) means whole paragraphs, as before.
@Suite("Passage picker contract")
struct PassagePickerContractTests {

    @Test func aTakeOfSentencesEchoesItsBounds() throws {
        let t = try decodeFixture(Take.self, "take_sentences")
        #expect(t.passage.start == 1)
        #expect(t.passage.end == 4)
        #expect(t.passage.startSentence == 3)
        #expect(t.passage.endSentence == 1)
        #expect(!t.passage.isWholeParagraphs)
        #expect(t.passage.rangeText == "¶ 2.4–4.1 · 29 words")
        // Its segments carry the trimmed text the take read, with offsets into that text.
        #expect(t.segments.map(\.paragraphId) == ["s05.p002", "s05.p003", "s05.p004"])
        #expect(t.segments[0].text == "Those of Clouds’ Rest descend like thunderbolts for more than a mile.")
        #expect(t.segments[2].text == "Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them.")
        for segment in t.segments {
            let n = segment.text.unicodeScalars.count
            #expect(segment.words.allSatisfy { $0.end <= n })
            #expect(segment.sentences.last?.end == n)
        }
        #expect(t.segments[0].words.first?.text(in: t.segments[0].text) == "Those")
    }

    @Test func oldPassagesAreWholeParagraphs() throws {
        let list = try decodeFixture(PassagesResponse.self, "passages")
        #expect(list.passages.allSatisfy { $0.startSentence == 0 && $0.endSentence == nil && $0.isWholeParagraphs })
        let take = try decodeFixture(Take.self, "take")
        #expect(take.passage.isWholeParagraphs)
        #expect(take.passage.rangeText == "¶ 1–3 · 146 words")
    }

    @Test func passagesSendTheirSentenceBounds() throws {
        let p = Passage(sectionId: "s05", start: 2, end: 3, startSentence: 1, endSentence: 3, title: "Ch. 3", words: 41)
        let json = try #require(String(data: StudioJSON.encode(p), encoding: .utf8))
        #expect(json.contains(#""start_sentence":1"#))
        #expect(json.contains(#""end_sentence":3"#))
        // To the paragraph's end: no end bound (the service reads null or a missing key as its end).
        let whole = Passage(sectionId: "s05", start: 2, end: 4, title: "Ch. 3", words: 300)
        let wholeJSON = try #require(String(data: StudioJSON.encode(whole), encoding: .utf8))
        #expect(wholeJSON.contains(#""start_sentence":0"#))
        #expect(!wholeJSON.contains("end_sentence"))
        #expect(try StudioJSON.decode(Passage.self, from: StudioJSON.encode(p)) == p)
    }

    @Test func rangeText() {
        func text(_ start: Int, _ end: Int, _ s: Int = 0, _ e: Int? = nil, words: Int = 41) -> String {
            Passage(sectionId: "s05", start: start, end: end, startSentence: s, endSentence: e, title: "", words: words).rangeText
        }
        // Whole paragraphs: unchanged.
        #expect(text(0, 1, words: 468) == "¶ 1 · 468 words")
        #expect(text(1, 5, words: 1_468) == "¶ 2–5 · 1,468 words")
        // Inside one paragraph.
        #expect(text(2, 3, 1, 3) == "¶ 3 · sentences 2–3 · 41 words")
        #expect(text(2, 3, 1, 2, words: 18) == "¶ 3 · sentence 2 · 18 words")
        #expect(text(2, 3, 0, 2) == "¶ 3 · sentences 1–2 · 41 words")
        #expect(text(2, 3, 3, nil) == "¶ 3 · from sentence 4 · 41 words")
        // Across paragraphs, starting or ending inside one.
        #expect(text(2, 5, 1, 1, words: 212) == "¶ 3.2–5.1 · 212 words")
        #expect(text(2, 5, 0, 1, words: 212) == "¶ 3–5.1 · 212 words")
        #expect(text(2, 5, 1, nil, words: 212) == "¶ 3.2–5 · 212 words")
    }

    @Test func aPassageIsKeyedByItsSentencesToo() {
        let whole = Passage(sectionId: "s05", start: 2, end: 3, title: "Ch. 3", words: 100)
        let part = Passage(sectionId: "s05", start: 2, end: 3, startSentence: 1, endSentence: 3, title: "Ch. 3", words: 41)
        #expect(whole.key != part.key)
        var renamed = part
        renamed.title = "Ch. 3 · Snow"
        renamed.words = 40
        #expect(renamed.key == part.key)
    }

    @Test func sectionTextCarriesSentences() throws {
        let s = try decodeFixture(SectionText.self, "section_sentences")
        #expect(s.paragraphs.map(\.kind) == [.subheading, .text, .subheading, .text])
        let p = s.paragraphs[1]
        #expect(p.sentences.count == 4)
        #expect(p.sentenceText(1) == "The only place about the Valley where one may be sure to see the annual kind is on the north slope of Clouds’ Rest.")
        #expect(p.sentenceText(3) == "Those of Clouds’ Rest descend like thunderbolts for more than a mile.")
        #expect(s.paragraphs[0].sentences == [TextSpan(start: 0, end: 10)])
    }

    @Test func sectionTextFromAnOlderServiceIsOneSentencePerParagraph() throws {
        let s = try decodeFixture(SectionText.self, "section")
        #expect(s.paragraphs.map(\.sentences.count) == [1, 1, 1])
        let p = s.paragraphs[2]
        #expect(p.sentenceText(0) == p.text)
        // Unreadable entries are skipped; a paragraph with none readable is one sentence.
        let json = #"{"id": "s01", "title": "T", "paragraphs": [{"id": "s01.p001", "kind": "text", "text": "One. Two.", "sentences": [[0, 4], "x", [5]]}, {"id": "s01.p002", "kind": "text", "text": "", "sentences": []}]}"#
        let odd = try StudioJSON.decode(SectionText.self, from: Data(json.utf8))
        #expect(odd.paragraphs[0].sentences == [TextSpan(start: 0, end: 4)])
        #expect(odd.paragraphs[1].sentences.isEmpty)
    }
}
