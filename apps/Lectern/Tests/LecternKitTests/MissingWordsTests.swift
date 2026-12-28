import Testing
@testable import LecternKit

struct MissingWordsTests {
    private func segment(_ text: String, timed: Bool = false, kind: ParagraphKind? = nil) -> TakeSegment {
        TakeSegment(paragraphId: "p", startS: 0, endS: 1, text: text, cues: [], kind: kind,
                    words: timed ? [TextTiming(start: 0, end: 1, t0: 0, t1: 1)] : [])
    }

    @Test func chineseTextWithoutWordsIsMissingThem() {
        #expect(DownloadManager.lacksWords([segment("月亮升起来。")]))
        #expect(DownloadManager.lacksWords([segment("1984", kind: .text)]))
    }

    @Test func textWithoutLettersOrDigitsHasNoneToMiss() {
        #expect(!DownloadManager.lacksWords([segment("* * *"), segment("……")]))
        #expect(!DownloadManager.lacksWords([]))
    }

    @Test func aChapterWithWordsIsNotMissingThem() {
        #expect(!DownloadManager.lacksWords([segment("月亮升起来。", timed: true), segment("* * *")]))
    }

    /// The service's own rule (`needs_timing` on each unit): one untimed paragraph is enough.
    @Test func oneUntimedParagraphAmongTimedOnesIsMissingWords() {
        #expect(DownloadManager.lacksWords([segment("Hello.", timed: true), segment("月亮升起来。")]))
    }

    /// As in the service (`reading_segments`), titles and headings don't decide a chapter's timing.
    @Test func headingsDontCount() {
        #expect(!DownloadManager.lacksWords([segment("第一章", kind: .heading), segment("Part", kind: .subheading),
                                             segment("月亮。", timed: true)]))
    }
}
