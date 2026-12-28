import LecternKit
import SwiftUI

/// The Read page in each theme and font (`read-theme-*`, `read-font-*`), a Chinese chapter in two faces
/// (`read-chinese-*`), and pages one or two to a window (`read-columns-*`), in small windows while the voice reads.
extension Snapshot {
    static func readerShots(to dir: URL) async {
        let english = PreviewData.appState(tab: .read)
        for theme in ReaderTheme.allCases {
            await readerShot(english, "read-theme-\(theme.rawValue.lowercased())", to: dir) { $0.theme = theme }
        }
        for font in ReaderFont.installed {
            await readerShot(english, "read-font-\(font.rawValue)", to: dir) { ($0.theme, $0.font) = (.white, font) }
        }
        let chinese = PreviewData.appState(tab: .read)
        PreviewData.openChineseBook(on: chinese)
        for font in [ChineseFont.songti, .kaiti] {
            await readerShot(chinese, "read-chinese-\(font.rawValue)", to: dir) { ($0.theme, $0.chineseFont) = (.paper, font) }
            await readerShot(chinese, "read-chinese-\(font.rawValue)-pages", to: dir) { $0.layout = .pages }
            chinese.changeReaderPlace(bookID: PreviewData.chineseBook.id) { $0.layout = .scroll }
        }
        let pages = PreviewData.appState(tab: .read), wide = CGSize(width: 1000, height: 600)
        for columns in ReaderColumns.allCases {
            await readerShot(pages, "read-columns-\(columns.rawValue)", size: wide, to: dir) {
                ($0.theme, $0.advance, $0.columns) = (.paper, .pagesAtOnce, columns)
            }
        }
        // Two asked for, but the text is too large for them.
        await readerShot(pages, "read-columns-large-text", size: wide, to: dir) { $0.textSize = 30 }
    }

    /// The page of the state's book as `change` makes it look, and the player under it, a third into the first paragraph.
    private static func readerShot(_ state: AppState, _ name: String, size: CGSize = CGSize(width: 760, height: 520), to dir: URL,
                                   change: (inout ReaderPlace) -> Void) async {
        guard let book = state.selectedBook, let section = state.readerSection(of: book) else { return }
        state.readerShowsContents = false
        state.changeReaderPlace(bookID: book.id, change)
        let url = dir.appendingPathComponent("\(name).png")
        guard draws(url) else { return }
        await state.loadReader(bookID: book.id, sectionID: section.id)
        guard let document = state.readerDocument(bookID: book.id, sectionID: section.id), document.segments.count > 1 else { return }
        let words = document.segments[1].words   // after the title
        guard !words.isEmpty else { return }
        await state.playReader(document, at: words[words.count / 3].t0 + 0.05)
        let page = VStack(spacing: 0) { ReaderView(book: book); PlaybackBar() }.environment(state)
        let (view, window) = hosted(page, size: size)
        try? await Task.sleep(for: .seconds(0.6))   // the page goes to the voice
        view.layoutSubtreeIfNeeded()
        withExtendedLifetime(window) { write(view, to: url) }
        state.stopPlayback()
    }
}
