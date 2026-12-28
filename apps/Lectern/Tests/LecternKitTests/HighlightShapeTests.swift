import CoreGraphics
import Testing
@testable import LecternKit

/// The box behind the spoken word: tight around Chinese, where the neighbouring characters touch.
@Suite("Spoken-word highlight shape")
struct HighlightShapeTests {

    @Test func hanWordsGetATightBox() {
        #expect(HighlightShape.wordPadding("月") == 0.5)
        #expect(HighlightShape.wordPadding("月亮") == 0.5)
        #expect(HighlightShape.wordPadding("〇") == 0.5)
        #expect(HighlightShape.wordPadding("\u{20000}") == 0.5)        // supplementary plane
        #expect(HighlightShape.wordPadding("葛\u{E0100}") == 0.5)      // with a variation selector
    }

    @Test func otherWordsKeepTheUsualBox() {
        #expect(HighlightShape.wordPadding("moon") == 2.5)
        #expect(HighlightShape.wordPadding("snow.") == 2.5)
        #expect(HighlightShape.wordPadding("") == 2.5)
        #expect(HighlightShape.wordPadding("月。") == 2.5)
        #expect(HighlightShape.wordPadding("かな") == 2.5)
    }

    /// "用Python写": the letters touch the characters beside them.
    @Test func aWordBesideChineseStaysOffIt() {
        #expect(HighlightShape.wordPadding("Python", beside: "写") == 0.5)
        #expect(HighlightShape.wordPadding("Python", beside: "，") == 0.5)
        #expect(HighlightShape.wordPadding("Python", beside: "」") == 0.5)
        #expect(HighlightShape.wordPadding("Python", beside: " ") == 2.5)
        #expect(HighlightShape.wordPadding("Python", beside: "\u{3000}") == 2.5)   // a space as wide as a character
        #expect(HighlightShape.wordPadding("Python", beside: ".") == 2.5)
    }

    @Test func aViewKeepsItsOwnUsualBox() {
        #expect(HighlightShape.wordPadding("moon", usual: 3) == 3)
        #expect(HighlightShape.wordPadding("月", usual: 3) == 0.5)
    }
}
