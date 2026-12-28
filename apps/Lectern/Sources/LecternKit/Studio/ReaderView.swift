import AppKit
import SwiftUI

/// Read: the book like in Books, and its rendered chapters played from any sentence with the
/// text following the voice (reader round). Contents on the left; the chapter in the middle,
/// as Lectern's text or the EPUB's own page. The window's player (`PlaybackBar`) plays it.
struct ReaderView: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var appScheme
    var book: Book

    var body: some View {
        let place = state.readerPlace(bookID: book.id)
        let look = ReaderLook(place, appScheme: appScheme)
        let section = state.readerSection(of: book)
        let document = section.flatMap { state.readerDocument(bookID: book.id, sectionID: $0.id) }
        HStack(spacing: 0) {
            if state.readerShowsContents {
                ReaderContents(book: book, current: section?.id, look: look) { id in
                    Task { await state.openReaderSection(id, bookID: book.id) }
                }
                .frame(width: 250)
                .overlay(alignment: .trailing) { Rectangle().fill(look.hairline).frame(width: 1) }
            }
            VStack(spacing: 0) {
                ReaderToolbar(book: book, section: section, document: document, place: place, look: look,
                              showsContents: Binding(get: { state.readerShowsContents }, set: { state.readerShowsContents = $0 }))
                ZStack(alignment: .bottom) {
                    if let section {
                        content(section: section, document: document, place: place, look: look)
                    }
                    // Over Pages, above the page numbers.
                    let inset: CGFloat = showsPages(place) ? PageGeometry.bottom : 16
                    backToPlaying(look: look, inset: inset)
                    if let section { chapterEnded(section: section, look: look, inset: inset) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(look.background)
        .environment(\.colorScheme, look.colorScheme)
        .task(id: section.map { "\(book.id)/\($0.id)" }) {
            guard let section else { return }
            await state.loadReader(bookID: book.id, sectionID: section.id)
        }
    }

    private func showsPages(_ place: ReaderPlace) -> Bool {
        place.showsPages(hasOriginalPages: ReaderLook.hasOriginalPages(book))
    }

    @ViewBuilder
    private func content(section: BookSection, document: ReaderDocument?, place: ReaderPlace, look: ReaderLook) -> some View {
        if place.view == .original && ReaderLook.hasOriginalPages(book) {
            ReaderOriginalView(book: book, section: section, document: document, look: look)
                .id("\(book.id)/\(section.id)")
        } else if let document, showsPages(place) {
            ReaderPagesView(book: book, section: section, document: document, look: look)
                .id(document.id)
        } else if let document {
            ReaderTextView(book: book, section: section, document: document, look: look)
                .id(document.id)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Playback stopped at this chapter's end (going on is off): the next chapter, one click away.
    @ViewBuilder private func chapterEnded(section: BookSection, look: ReaderLook, inset: CGFloat) -> some View {
        if state.readerEnded == AppState.readingKey(book.id, section.id), state.readerPlayingItem()?.chapter?.sectionID == section.id,
           !state.player.isPlaying,
           let next = state.chapterToOffer(after: section.id, in: book) {
            Button {
                Task { await state.playOffered(next.id, bookID: book.id) }
            } label: {
                Label("Next: \(next.shortTitle)", systemImage: "arrow.right.circle.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(look.chrome).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                    .overlay(Capsule().strokeBorder(look.hairline))
                    .foregroundStyle(look.ink)
            }
            .buttonStyle(.plain)
            .padding(.bottom, inset)
            .help("Play the next chapter (⌘] opens it)")
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// Shown while the voice reads somewhere you scrolled away from.
    @ViewBuilder private func backToPlaying(look: ReaderLook, inset: CGFloat) -> some View {
        let playing = state.readerPlayingItem()
        if state.readerFollow.showsBackToPlaying(playing: playing != nil && state.player.isPlaying) {
            Button { Task { await state.returnToPlaying() } } label: {
                Label("Back to Playing", systemImage: "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(look.chrome).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                    .overlay(Capsule().strokeBorder(look.hairline))
                    .foregroundStyle(look.ink)
            }
            .buttonStyle(.plain)
            .padding(.bottom, inset)
            .help("Go back to the sentence being read and follow the voice again")
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

/// The Read page's colors, type and spacing for a theme and text size.
struct ReaderLook: Equatable {
    var theme: ReaderTheme
    var size: Double

    init(theme: ReaderTheme, size: Double) { (self.theme, self.size) = (theme, size) }

    /// A book's look: its theme (else the app's, light or dark) and its text size, no larger than `largest`.
    init(_ place: ReaderPlace, appScheme: ColorScheme, largest: Double = .infinity) {
        self.init(theme: place.theme ?? .matching(dark: appScheme == .dark), size: min(place.textSize, largest))
    }

    /// The text's measure (points) and the margin left of it where ▶ shows.
    static let measure: CGFloat = 680
    static let gutter: CGFloat = 34

    struct Colors {
        var page: UInt32, chrome: UInt32, ink: UInt32, secondary: UInt32, link: UInt32
    }

    var colors: Colors {
        switch theme {
        case .light: return Colors(page: 0xFFFFFF, chrome: 0xF7F6F3, ink: 0x1D1D1F, secondary: 0x86868B, link: 0x0A6BD6)
        case .sepia: return Colors(page: 0xF8F1E3, chrome: 0xF0E7D4, ink: 0x4E3B28, secondary: 0x927C60, link: 0x8A5A1C)
        case .dark: return Colors(page: 0x1C1C1E, chrome: 0x242426, ink: 0xD8D8DA, secondary: 0x8E8E93, link: 0x6CB4FF)
        }
    }

    var colorScheme: ColorScheme { theme == .dark ? .dark : .light }
    var background: Color { Color(hex: colors.page) }
    var chrome: Color { Color(hex: colors.chrome) }
    var ink: Color { Color(hex: colors.ink) }
    var secondaryInk: Color { Color(hex: colors.secondary) }
    var hairline: Color { Color(hex: colors.ink, opacity: theme == .dark ? 0.14 : 0.1) }
    var accent: Color { theme == .sepia ? Color(hex: 0xA86A1E) : Tint.blue }

    var palette: HighlightPalette {
        switch theme {
        case .light: return Self.lightPalette
        case .sepia: return Self.sepiaPalette
        case .dark: return Self.darkPalette
        }
    }

    static let lightPalette = HighlightPalette(
        name: "reader-light", isDark: false, word: Color(hex: 0xFFD426, opacity: 0.9), sentence: Color(hex: 0xFFCC00, opacity: 0.2),
        paragraph: Color(hex: 0xFFCC00, opacity: 0.13), hover: Color(hex: 0x1D1D1F, opacity: 0.06), marker: Tint.blue)
    static let sepiaPalette = HighlightPalette(
        name: "reader-sepia", isDark: false, word: Color(hex: 0xF0BE48, opacity: 0.9), sentence: Color(hex: 0xE2A93B, opacity: 0.22),
        paragraph: Color(hex: 0xE2A93B, opacity: 0.15), hover: Color(hex: 0x4E3B28, opacity: 0.08), marker: Color(hex: 0xA86A1E),
        selection: Color(hex: 0x9A6A2E, opacity: 0.2))
    static let darkPalette = HighlightPalette(
        name: "reader-dark", isDark: true, word: Color(hex: 0xFFD60A), sentence: Color(hex: 0xFFCC00, opacity: 0.15),
        paragraph: Color(hex: 0xFFCC00, opacity: 0.1), hover: Color(hex: 0xFFFFFF, opacity: 0.08), marker: Tint.blue)

    // MARK: Type

    /// Iowan Old Style (Books' default face) when the Mac has it, else the system serif.
    static let serifFamily: String? = NSFontManager.shared.availableFontFamilies.contains("Iowan Old Style") ? "Iowan Old Style" : nil

    static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let family = serifFamily { return Font.custom(family, size: size).weight(weight) }
        return .system(size: size, weight: weight, design: .serif)
    }

    var body: CGFloat { CGFloat(size) }
    var fonts: CueLayout.Fonts { CueLayout.Fonts(body: Self.serif(body), heading: Self.serif(body * 1.08, weight: .semibold)) }
    var titleFont: Font { Self.serif(body * 1.75) }
    var labelFont: Font { .system(size: max(10, body * 0.66), weight: .semibold) }
    var lineSpacing: CGFloat { (body * 0.42).rounded() }
    var paragraphSpacing: CGFloat { (body * 0.8).rounded() }

    var textStyle: TimedTextStyle {
        TimedTextStyle(fonts: fonts, lineSpacing: lineSpacing, palette: palette, granularity: .sentence, gutter: Self.gutter,
                       accessibilityHint: "Plays the chapter from this sentence")
    }

    /// The EPUB's own pages exist (PDF books have only Lectern's text).
    static func hasOriginalPages(_ book: Book) -> Bool { book.source.lowercased() != "pdf" }
}

/// The book's sections in order; rendered ones carry a ▸ waveform and their length.
private struct ReaderContents: View {
    var book: Book
    var current: String?
    var look: ReaderLook
    var open: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    // The book's title is the window's; the list is its contents.
                    Text("Contents")
                        .font(.system(size: 11, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(look.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(ReaderChapterRow.rows(for: book)) { row in
                        ReaderContentsRow(row: row, isCurrent: row.id == current, look: look) { open(row.id) }
                            .id(row.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
        }
        .background(look.chrome)
    }
}

struct ReaderContentsRow: View {
    var row: ReaderChapterRow
    var isCurrent: Bool
    var look: ReaderLook
    var open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "waveform")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(look.accent)
                    .opacity(row.isRendered ? 1 : 0)
                    .frame(width: 12)
                Text(row.title)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(row.isExcluded ? look.secondaryInk : look.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let detail = row.detail {
                    Text(detail)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(look.secondaryInk)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(look.ink.opacity(isCurrent ? 0.09 : (hovered ? 0.045 : 0))))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(row.isRendered ? "\(row.title) · rendered: click a sentence to listen" : "\(row.title) · not rendered: click a sentence to hear it read live")
        .accessibilityLabel("\(row.title)\(row.isRendered ? ", rendered" : "")\(row.detail.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Contents toggle and chapter arrows · Play this chapter (while something else plays) · Tune This Passage (while
/// sentences are selected) · Text | Original · Scroll | Pages · A− A+ · Light, Sepia, Dark · ⋯.
private struct ReaderToolbar: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection?
    var document: ReaderDocument?
    var place: ReaderPlace
    var look: ReaderLook
    @Binding var showsContents: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                iconButton("sidebar.leading", help: showsContents ? "Hide contents" : "Show contents") { showsContents.toggle() }
                iconButton("chevron.left", help: "Previous section (⌘[)", disabled: neighbor(-1) == nil) { go(-1) }
                iconButton("chevron.right", help: "Next section (⌘])", disabled: neighbor(1) == nil) { go(1) }
            }
            if let document, PlaybackBarModel.offersPage(document, nowPlaying: state.nowPlaying, isOffline: state.isOffline) {
                // The button's words come before the rest of the title, which the page shows too.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        chapterTitle.frame(minWidth: 110, idealWidth: 110, maxWidth: .infinity, alignment: .leading)
                        playPage(document).labelStyle(.titleAndIcon).fixedSize()
                    }
                    HStack(spacing: 8) {
                        chapterTitle.frame(maxWidth: .infinity, alignment: .leading)
                        playPage(document).labelStyle(.iconOnly).fixedSize()
                    }
                }
                .layoutPriority(1)
            } else {
                chapterTitle.frame(maxWidth: .infinity, alignment: .leading)
            }
            if place.view == .text, let document, let count = state.readerSelectedSentences(in: document) {
                tuneSelection(count: count)
            }
            Picker("View", selection: Binding(get: { place.view }, set: { v in state.changeReaderPlace(bookID: book.id) { $0.view = v } })) {
                ForEach(ReaderViewMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!ReaderLook.hasOriginalPages(book))
            .help(ReaderLook.hasOriginalPages(book)
                  ? "Text: the words the narrator reads · Original: the EPUB's own pages"
                  : "Original pages are only kept for EPUB books; this book is a PDF, so it shows Lectern's text")
            layoutSwitch
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    iconButton("textformat.size.smaller", help: "Smaller text", disabled: !ReaderTextSize.canShrink(place.textSize)) {
                        state.changeReaderPlace(bookID: book.id) { $0.textSize = ReaderTextSize.smaller(than: $0.textSize) }
                    }
                    iconButton("textformat.size.larger", help: "Larger text", disabled: !ReaderTextSize.canGrow(place.textSize)) {
                        state.changeReaderPlace(bookID: book.id) { $0.textSize = ReaderTextSize.larger(than: $0.textSize) }
                    }
                }
                HStack(spacing: 7) {
                    ForEach(ReaderTheme.allCases) { theme in themeSwatch(theme) }
                }
                optionsMenu
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(look.background)
        .overlay(alignment: .bottom) { Rectangle().fill(look.hairline).frame(height: 1) }
    }

    private var chapterTitle: some View {
        Text(section?.shortTitle ?? "")
            .font(.system(size: 12))
            .foregroundStyle(look.secondaryInk)
            .lineLimit(1)
    }

    /// Something else is playing: this page's chapter, a click away.
    private func playPage(_ document: ReaderDocument) -> some View {
        Button("Play this chapter", systemImage: "play.fill") { Task { await state.playPage(document) } }
            .buttonStyle(SecondaryActionStyle())
            .foregroundStyle(look.ink)
            .help("Play this chapter from the paragraph you are reading")
    }

    /// "2 sentences  [Tune This Passage]": the selection, made the passage Tune reads (the count
    /// is of the sentences selected).
    private func tuneSelection(count: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(count) sentence\(count == 1 ? "" : "s")")
                .font(.system(size: 12))
                .foregroundStyle(look.secondaryInk)
                .lineLimit(1)
                .fixedSize()
            Button("Tune This Passage") { Task { await state.tuneReaderSelection(bookID: book.id) } }
                .help("Make the selected sentences the passage on Tune, to try takes of them")
                .fixedSize()
        }
    }

    /// Scroll | Pages for the Text view (two buttons: window snapshots can't draw a segmented
    /// control's selection). The Original view only scrolls.
    private var layoutSwitch: some View {
        let original = place.view == .original && ReaderLook.hasOriginalPages(book)
        return HStack(spacing: 1) {
            ForEach(ReaderLayout.allCases) { layout in
                let selected = place.layout == layout && !original || original && layout == .scroll
                Button {
                    state.changeReaderPlace(bookID: book.id) { $0.layout = layout }
                } label: {
                    Image(systemName: layout == .scroll ? "scroll" : "book.pages")
                        .font(.system(size: 12.5))
                        .foregroundStyle(look.ink.opacity(original ? 0.3 : (selected ? 0.9 : 0.6)))
                        .frame(width: 28, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(look.ink.opacity(selected && !original ? 0.1 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(original)
                .help(original ? "The Original view scrolls; Pages are for the Text view"
                      : layout == .scroll ? "Scroll: the chapter in one column" : "Pages: turn pages like a book (← →, swipe, or click a margin)")
                .accessibilityLabel(layout.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(1.5)
        .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(look.hairline))
    }

    /// ⋯: going on into the next chapter at a chapter's end.
    private var optionsMenu: some View {
        Menu {
            Toggle("Continue to Next Chapter", isOn: Binding(get: { state.readerContinues }, set: { state.setReaderContinues($0) }))
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13))
                .foregroundStyle(look.ink.opacity(0.75))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Reading options")
    }

    private func neighbor(_ offset: Int) -> BookSection? {
        section.flatMap { ReaderNavigation.neighbor(of: $0.id, in: book, offset: offset) }
    }

    private func go(_ offset: Int) {
        guard let next = neighbor(offset) else { return }
        Task { await state.openReaderSection(next.id, bookID: book.id) }
    }

    private func iconButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(look.ink.opacity(disabled ? 0.3 : 0.75))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private func themeSwatch(_ theme: ReaderTheme) -> some View {
        let selected = look.theme == theme
        let swatch = ReaderLook(theme: theme, size: place.textSize)
        return Button {
            state.changeReaderPlace(bookID: book.id) { $0.theme = theme }
        } label: {
            Circle()
                .fill(swatch.background)
                .overlay(Circle().strokeBorder(Color(hex: 0x000000, opacity: 0.18), lineWidth: 0.5))
                .frame(width: 16, height: 16)
                .padding(2.5)
                .overlay(Circle().strokeBorder(selected ? look.accent : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help("\(theme.rawValue) theme")
        .accessibilityLabel("\(theme.rawValue) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#Preview("Read") {
    ReaderView(book: PreviewData.book)
        .environment(PreviewData.appState(tab: .read))
        .frame(width: 1040, height: 700)
}
