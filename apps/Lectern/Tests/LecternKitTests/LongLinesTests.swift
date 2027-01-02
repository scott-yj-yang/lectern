import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// What used to end in "…" with nothing that showed the rest.
@MainActor @Suite("Long lines") struct LongLinesTests {
    private func height(_ view: some View, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: view.environment(PreviewData.appState()).frame(width: width)).fittingSize.height
    }

    @Test func aLongChapterTitleGoesOnInTheNextLine() {
        func grid(_ title: String) -> JobChapterGrid {
            JobChapterGrid(bookID: nil, chapters: [ChapterProgress(sectionId: "s_1", title: title, status: .pending, progress: 0, durationS: nil)])
        }
        let short = height(grid("Fog"), width: 700)
        #expect(short == 28)
        #expect(height(grid("In which the lighthouse keeper's daughter finds the letters that the sea brought back"), width: 700) > short)
    }

    @Test func aTakesLineGoesOnInTheNextLineWhenTheWindowIsSmall() throws {
        var take = try #require(PreviewData.takes.first)
        take.name = "Warm, slower, and a little further from the microphone"
        #expect(height(TakeIdentity(take: take), width: 300) > height(TakeIdentity(take: take), width: 900))
        #expect(TakeIdentity.line(take, voice: "Narrator", now: Date(timeIntervalSince1970: take.createdAt + 60))
            .hasPrefix("Warm, slower, and a little further from the microphone · Take \(take.number) · "))
    }
}
