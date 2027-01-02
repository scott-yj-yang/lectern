import LecternKit
import SwiftUI

/// The Read page in each theme and font (`read-theme-*`, `read-font-*`), a Chinese chapter in two faces
/// (`read-chinese-*`) and with loose lines (`read-loose`), pages one or two to a window (`read-columns-*`), and each highlight style (`read-highlight-*`), in
/// small windows while the voice reads; the contents (`read-contents*`), the smallest window (`read-minimum*`), a chapter that
/// can't be had as the service is stopped (`read-stopped*`) or refuses (`read-refused*`), a page of the book's own that can't
/// (`read-original-missing`) and the Aa menu (`read-aa*`).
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
        await readerShot(chinese, "read-loose", to: dir) { $0.spacing = .loose }
        let pages = PreviewData.appState(tab: .read), wide = CGSize(width: 1000, height: 600)
        for columns in ReaderColumns.allCases {
            await readerShot(pages, "read-columns-\(columns.rawValue)", size: wide, to: dir) {
                ($0.theme, $0.advance, $0.columns) = (.paper, .pagesAtOnce, columns)
            }
        }
        // Two asked for, but the text is too large for them.
        await readerShot(pages, "read-columns-large-text", size: wide, to: dir) { $0.textSize = 30 }
        await highlightShots(to: dir)
        await chromeShots(to: dir)
    }

    /// What stands round the text, in the smallest window (600 points, 52 of them its title bar).
    private static func chromeShots(to dir: URL) async {
        let smallest = CGSize(width: 1000, height: 548)
        for (name, change) in [("read-minimum", { $0.theme = .white }), ("read-minimum-pages", { ($0.theme, $0.advance) = (.sepia, .pagesSlide) }),
                               ("read-minimum-original", { ($0.theme, $0.view) = (.white, .original) })] as [(String, (inout ReaderPlace) -> Void)] {
            await readerShot(PreviewData.appState(tab: .read), name, size: smallest, to: dir, change: change)
        }
        for (name, theme) in [("read-contents", ReaderTheme.white), ("read-contents-night", .night)] {
            let state = PreviewData.appState(tab: .read)
            state.readerShowsContents = true
            await readerShot(state, name, size: smallest, to: dir) { $0.theme = theme }
        }
        func missing(_ state: AppState, _ theme: ReaderTheme, _ view: ReaderViewMode = .text) -> some View {
            state.changeReaderPlace(bookID: PreviewData.bookID) { ($0.theme, $0.sectionID, $0.view) = (theme, "s11", view) }
            return VStack(spacing: 0) { ReaderView(book: PreviewData.book); PlaybackBar() }.environment(state)
        }
        for (suffix, theme) in [("", ReaderTheme.white), ("-night", .night)] {
            let stopped = PreviewData.appState(status: nil, connection: .unreachable("down"), tab: .read)
            host(missing(stopped, theme), size: smallest, to: dir.appendingPathComponent("read-stopped\(suffix).png"))
            let refused = PreviewData.appState(status: nil, connection: .live, tab: .read)
            refused.handle(.problem(APIClientError.unauthorized.localizedDescription))
            host(missing(refused, theme), size: smallest, to: dir.appendingPathComponent("read-refused\(suffix).png"))
            let failed = PreviewData.appState(tab: .read)
            failed.sectionProblems["\(PreviewData.bookID)/s11"] = "The book's text couldn't be read."
            host(missing(failed, theme), size: smallest, to: dir.appendingPathComponent("read-not-loaded\(suffix).png"))
        }
        let original = dir.appendingPathComponent("read-original-missing.png")
        if draws(original) {
            await write(hosted(missing(PreviewData.appState(tab: .read), .sepia, .original), size: smallest).window, within: 6, to: original)
        }
        // Left alone while the voice reads.
        for (name, theme) in [("read-faded", ReaderTheme.paper), ("read-faded-night", .night)] {
            await readerShot(PreviewData.appState(tab: .read), name, size: smallest, fades: true, to: dir) { $0.theme = theme }
        }
    }

    /// The Aa menu, all of it; in the light run also with a Chinese book's own pages showing, in a short window.
    static func readerMenuShots(light: Bool, suffix: String, to dir: URL) {
        func menu(_ state: AppState, height: CGFloat) -> some View {
            let book = state.selectedBook ?? PreviewData.chineseBook, section = state.readerSection(of: book)
            let document = section.flatMap { state.readerDocument(bookID: book.id, sectionID: $0.id) }
            return ReaderAppearancePopover(book: book, document: document, maxHeight: height, pageSize: CGSize(width: 1240, height: 740))
                .popoverLook().environment(state).padding(16)
        }
        host(menu(PreviewData.appState(tab: .read), height: 2000), to: dir.appendingPathComponent("read-aa-\(suffix).png"))
        guard light else { return }
        let chinese = PreviewData.appState(tab: .read)
        PreviewData.openChineseBook(on: chinese)
        chinese.changeReaderPlace(bookID: PreviewData.chineseBook.id) {
            ($0.view, $0.theme, $0.chineseFont, $0.highlight, $0.tint) = (.original, .sepia, .kaiti, .underline, .blue)
        }
        host(menu(chinese, height: 2000), to: dir.appendingPathComponent("read-aa-chinese-original-light.png"))
        // Scrolled to its end.
        let url = dir.appendingPathComponent("read-aa-short-light.png")
        guard draws(url) else { return }
        let (view, window) = hosted(menu(chinese, height: 440), size: nil)
        func scrolls(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
        if let scroll = scrolls(view).first, let all = scroll.documentView { all.scroll(NSPoint(x: 0, y: all.isFlipped ? all.frame.maxY : 0)) }
        view.layoutSubtreeIfNeeded()
        withExtendedLifetime(window) { write(view, to: url) }
    }

    /// Each style in a colour, so that the pictures have all of both.
    private static let highlights = Array(zip(HighlightStyle.allCases, HighlightTint.allCases + [.yellow, .yellow]))

    /// Each style in White and in Night: Scroll beside Pages, English over Chinese. Then all of them on the Original page,
    /// also in both.
    private static func highlightShots(to dir: URL) async {
        let states = [ReaderLayout.scroll, .pages].map { layout in
            [PreviewData.appState(tab: .read), PreviewData.appState(tab: .read)].enumerated().map { i, state in
                if i == 1 { PreviewData.openChineseBook(on: state) }
                if let book = state.selectedBook { state.changeReaderPlace(bookID: book.id) { $0.layout = layout } }
                return state
            }
        }
        for theme in [ReaderTheme.white, .night] {
            for (style, tint) in highlights {
                let url = dir.appendingPathComponent("read-highlight-\(style.rawValue)-\(theme.rawValue.lowercased()).png")
                guard draws(url) else { continue }
                for state in states.joined() {
                    await play(state) { ($0.theme, $0.highlight, $0.tint) = (theme, style, tint) }
                }
                let pages = HStack(spacing: 1) {
                    ForEach(states.indices, id: \.self) { column in
                        VStack(spacing: 1) { ForEach(states[column].indices, id: \.self) { Page(state: states[column][$0]) } }
                    }
                }
                let (view, window) = hosted(pages, size: CGSize(width: 1521, height: 861))
                try? await Task.sleep(for: .seconds(0.6))
                view.layoutSubtreeIfNeeded()
                withExtendedLifetime(window) { write(view, to: url) }
            }
        }
        for (theme, name) in [(ReaderTheme.white, "read-highlight-original"), (.night, "read-highlight-original-night")] {
            let url = dir.appendingPathComponent("\(name).png")
            guard draws(url) else { continue }
            var originals: [AppState] = []
            for (style, tint) in highlights {
                let state = PreviewData.appState(tab: .read)
                await play(state) { ($0.view, $0.theme, $0.highlight, $0.tint) = (.original, theme, style, tint) }
                originals.append(state)
            }
            let grid = Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                ForEach(0..<4, id: \.self) { row in
                    GridRow { ForEach(0..<2, id: \.self) { Page(state: originals[row * 2 + $0]) } }
                }
            }
            let (_, window) = hosted(grid, size: CGSize(width: 1521, height: 1723))
            await write(window, within: 6, to: url)
        }
    }

    /// The Read page of a state's book.
    private struct Page: View {
        var state: AppState

        var body: some View {
            if let book = state.selectedBook { ReaderView(book: book).environment(state).frame(width: 760, height: 430) }
        }
    }

    /// Reads the first paragraph of the state's book aloud, a third into it, the page as `change` makes it look. Whether it
    /// can.
    @discardableResult
    private static func play(_ state: AppState, fades: Bool = false, change: (inout ReaderPlace) -> Void) async -> Bool {
        guard let book = state.selectedBook, let section = state.readerSection(of: book) else { return false }
        state.setReaderFadesToolbar(fades)
        state.changeReaderPlace(bookID: book.id, change)
        await state.loadReader(bookID: book.id, sectionID: section.id)
        guard let document = state.readerDocument(bookID: book.id, sectionID: section.id), document.segments.count > 1 else { return false }
        let words = document.segments[1].words   // after the title
        guard !words.isEmpty else { return false }
        await state.playReader(document, at: words[words.count / 3].t0 + 0.05)
        return true
    }

    /// The page of the state's book as `change` makes it look, and the player under it, a third into the first paragraph.
    private static func readerShot(_ state: AppState, _ name: String, size: CGSize = CGSize(width: 760, height: 520), fades: Bool = false,
                                   to dir: URL, change: (inout ReaderPlace) -> Void) async {
        guard let book = state.selectedBook else { return }
        let url = dir.appendingPathComponent("\(name).png")
        guard draws(url) else { return state.changeReaderPlace(bookID: book.id, change) }   // a later picture starts from it
        guard await play(state, fades: fades, change: change) else { return }
        let page = VStack(spacing: 0) { ReaderView(book: book); PlaybackBar() }.environment(state)
        let (view, window) = hosted(page, size: size)
        if state.readerPlace(bookID: book.id).view == .original {
            await write(window, within: 6, to: url)
        } else {
            try? await Task.sleep(for: .seconds(fades ? 3.2 : 0.6))   // the page goes to the voice; the toolbar goes
            view.layoutSubtreeIfNeeded()
            withExtendedLifetime(window) { write(view, to: url) }
        }
        state.stopPlayback()
    }
}
