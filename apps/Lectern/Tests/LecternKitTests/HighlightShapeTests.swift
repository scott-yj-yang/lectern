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
        for mark in ["」", "“", "”", "‘", "…", "—"] as [Character] { #expect(HighlightShape.wordPadding("Python", beside: mark) == 0.5, "\(mark)") }
        #expect(HighlightShape.wordPadding("Python", beside: " ") == 2.5)
        #expect(HighlightShape.wordPadding("Python", beside: "\u{3000}") == 2.5)   // a space as wide as a character
        #expect(HighlightShape.wordPadding("Python", beside: ".") == 2.5)
    }

    /// The frame's lines are off the letters, which fill the type from top to bottom in Chinese, and within what a scroll keeps in view.
    @Test func aFrameDoesNotTouchTheLetters() {
        let type = CGRect(x: 10, y: 10, width: 50, height: 20)
        let frame = HighlightShape.path(.outline, around: type, before: 2.5, after: 2.5)
        #expect(!frame.contains(CGPoint(x: 35, y: 9.8)) && frame.contains(CGPoint(x: 35, y: 8.5)))
        #expect(!frame.contains(CGPoint(x: 35, y: 30.2)) && frame.contains(CGPoint(x: 35, y: 31.5)))
        #expect(10 - frame.boundingBox.minY <= ScreenAdvance.reach)
    }

    /// Chinese characters stand side by side: the frame's sides share the little room between two of them, and lie on neither.
    @Test func aFrameAroundChineseStaysOffTheCharacter() {
        let type = CGRect(x: 10, y: 10, width: 17, height: 20)
        let frame = HighlightShape.path(.outline, around: type, before: 0.5, after: 0.5)
        for x in [10.6, 26.4] { #expect(!frame.contains(CGPoint(x: x, y: 20)), "on the character at \(x)") }
        for x in [9.6, 10.3, 26.7, 27.4] { #expect(frame.contains(CGPoint(x: x, y: 20)), "no line at \(x)") }
        #expect(frame.boundingBox.minX == 9.5 && frame.boundingBox.maxX == 27.5)
    }

    @Test func aViewKeepsItsOwnUsualBox() {
        #expect(HighlightShape.wordPadding("moon", usual: 3) == 3)
        #expect(HighlightShape.wordPadding("月", usual: 3) == 0.5)
    }
}
