import AppKit
import SwiftUI

/// The Aa menu: how the page looks and goes on, for this book and for new ones, or for all. Everything applies at once; the
/// two lines on top show it, a word being read in them (in Original, a sentence), and stay while the rest scrolls.
package struct ReaderAppearancePopover: View {
    private static let width: CGFloat = 340
    private static let margin: CGFloat = 16

    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var appScheme
    private var book: Book
    private var document: ReaderDocument?
    /// It scrolls where the window is shorter than all of it.
    private var maxHeight: CGFloat
    /// The room for the text on the page, which decides whether Width changes anything in Pages.
    private var pageSize: CGSize
    @State private var recorders = TextHitRecorders()

    /// `document`: the chapter showing.
    package init(book: Book, document: ReaderDocument?, maxHeight: CGFloat, pageSize: CGSize) {
        self.book = book
        self.document = document
        self.maxHeight = maxHeight
        self.pageSize = pageSize
    }

    package var body: some View {
        let place = state.readerPlace(bookID: book.id), look = ReaderLook(place, appScheme: appScheme)
        let isOriginal = place.view == .original && ReaderLook.hasOriginalPages(book), hasChinese = book.hasChinese(document)
        VStack(spacing: 0) {
            preview(look, isChinese: Self.showsChinese(book, document), isOriginal: isOriginal)
                .padding([.horizontal, .top], Self.margin)
            choices(place, look, hasChinese: hasChinese, isOriginal: isOriginal)
        }
        .foregroundStyle(Color.primary, Color.secondary)   // the app's: a popover takes the ink of the toolbar it hangs from
        .frame(width: Self.width)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choices(_ place: ReaderPlace, _ look: ReaderLook, hasChinese: Bool, isOriginal: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                themes(place, look)
                VStack(spacing: 6) {
                    fonts(hasChinese: hasChinese)
                    size(place)
                    row("Line spacing") {
                        if isOriginal {
                            Text("The book's own").foregroundStyle(.secondary)
                        } else {
                            bar("Line spacing", \.spacing, ReaderSpacing.allCases.map { ($0, $0.title) })
                        }
                    }
                    width(place, isOriginal: isOriginal)
                }
                advance(place, isOriginal: isOriginal)
                highlights(place, look, isOriginal: isOriginal)
                Color(nsColor: .separatorColor).frame(height: 1)   // a Divider would be in the ink, and too dark
                forAll(place)
            }
            .font(.system(size: 13))
            .padding(Self.margin)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// The sample is in the chapter's language: an English book that quotes some Chinese has a Chinese font to choose, and is
    /// in English all the same.
    static func showsChinese(_ book: Book, _ document: ReaderDocument?) -> Bool {
        document?.isChinese ?? book.language.lowercased().hasPrefix("zh")
    }

    // MARK: Parts

    /// As tall for every size, so the menu stays still while you change it.
    private func preview(_ look: ReaderLook, isChinese: Bool, isOriginal: Bool) -> some View {
        var style = look.textStyle
        style.gutter = 0
        let sample = isChinese ? ReaderSample.chinese : .english
        return sample.text(style, byWord: !isOriginal, recorder: recorders[-1])
            .lineLimit(2)
            .foregroundStyle(look.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 112, maxHeight: 112, alignment: .leading)
            .background(look.background)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.14)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview")
    }

    private func themes(_ place: ReaderPlace, _ look: ReaderLook) -> some View {
        section("Theme", value: place.theme?.rawValue ?? "Auto", detail: place.theme == nil ? "Follows your Mac's light or dark" : nil) {
            HStack(spacing: 4) {
                LookTile(title: "Auto", isSelected: place.theme == nil) { change { $0.theme = nil } } content: {
                    HStack(spacing: 0) {
                        Self.sample("A", .matching(dark: false), alignment: .trailing)
                        Self.sample("a", .matching(dark: true), alignment: .leading)
                    }
                }
                .help("White or Night, with your Mac's light or dark")
                .accessibilityHint("Follows your Mac's light or dark")
                ForEach(ReaderTheme.allCases) { theme in
                    LookTile(title: theme.rawValue, isSelected: theme == place.theme) { change { $0.theme = theme } } content: {
                        Self.sample("Aa", theme)
                    }
                }
            }
        }
    }

    /// Letters on a theme's page.
    private static func sample(_ letters: String, _ theme: ReaderTheme, alignment: Alignment = .center) -> some View {
        Text(letters)
            .font(.system(size: 16, design: .serif))
            .foregroundStyle(Color(hex: theme.colors.ink))
            .frame(maxWidth: .infinity, alignment: alignment)
            .frame(height: 36)
            .background(Color(hex: theme.colors.page))
    }

    @ViewBuilder private func fonts(hasChinese: Bool) -> some View {
        row("Font") {
            MenuField("Font", selection: binding(\.font), items: Self.fonts(hasOriginal: ReaderLook.hasOriginalPages(book))).frame(width: 196)
        }
        if hasChinese {
            row("Chinese font") { MenuField("Chinese font", selection: binding(\.chineseFont), items: Self.chineseFonts).frame(width: 196) }
        }
    }

    /// The fonts this Mac has, each in its own face; first, none picked.
    static func fonts(hasOriginal: Bool) -> [MenuFieldItem<ReaderFont?>] {
        [MenuFieldItem(value: nil, title: "Automatic", detail: ReaderFont.standard.title + (hasOriginal ? "; the book's own in Original" : ""))]
            + ReaderFont.installed.map { MenuFieldItem(value: $0, title: $0.title, font: Font($0.nsFont(13.5, bold: false))) }
    }

    static let chineseFonts = ChineseFont.installed.map { font in
        font == .automatic ? MenuFieldItem(value: font, title: font.title, detail: "Goes with the font above")
            : MenuFieldItem(value: font, title: "\(font.title) \(font.chineseName)",
                            font: Font(ReaderLook(theme: .white, chineseFont: font).nsFont(13.5, bold: false)))
    }

    private func size(_ place: ReaderPlace) -> some View {
        row("Size") {
            Button("A−") { change { $0.textSize = ReaderTextSize.smaller(than: $0.textSize) } }
                .disabled(!ReaderTextSize.canShrink(place.textSize))
                .help("Smaller text (⌘−)")
                .accessibilityLabel("Smaller text")
            Text(StepFormat.points.text(place.textSize))
                .monospacedDigit()
                .frame(width: 46)
                .accessibilityLabel("Text size")
                .accessibilityValue(StepFormat.points.text(place.textSize))
            Button("A+") { change { $0.textSize = ReaderTextSize.larger(than: $0.textSize) } }
                .disabled(!ReaderTextSize.canGrow(place.textSize))
                .help("Larger text (⌘+)")
                .accessibilityLabel("Larger text")
        }
        .buttonStyle(SecondaryActionStyle())
    }

    private func width(_ place: ReaderPlace, isOriginal: Bool) -> some View {
        let filling = isOriginal || place.layout != .pages ? nil : PageGeometry.pagesFilling(pageSize, textSize: place.textSize, columns: place.columns)
        return row("Width", why: filling == nil ? nil : "Fills the window") { bar("Width", \.width, ReaderWidth.allCases.map { ($0, $0.title) }) }
            .disabled(filling != nil)
            .help(Self.widthHelp(filling: filling))
    }

    /// `filling`: how many pages leave the width nothing to change (`PageGeometry.pagesFilling`).
    static func widthHelp(filling pages: Int?) -> String {
        switch pages {
        case nil: "How wide the text gets, where the window has the room"
        case 1: "The page fills this window. Make the window wider to set the width"
        default: "Two pages fill this window. Choose one column to set the width"
        }
    }

    private func advance(_ place: ReaderPlace, isOriginal: Bool) -> some View {
        section("Advance") {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach([[AdvanceMode.scrollWithVoice, .scrollByScreen], [.pagesSlide, .pagesAtOnce]], id: \.self) { modes in
                    GridRow {
                        ForEach(modes) { mode in
                            ChoiceCard(title: mode.title, isSelected: mode == place.advance) { change { $0.advance = mode } } drawing: {
                                AdvanceDrawing(mode: mode)
                            }
                        }
                    }
                }
            }
            .choiceCards("Advance")
            .disabled(isOriginal)
            if isOriginal {
                note("Original always scrolls. Choose Text to change it.")
            }
            row("Columns", why: isOriginal || place.layout == .pages ? nil : "Only in Pages") { bar("Columns", \.columns, [(.one, "One"), (.two, "Two")]) }
                .disabled(isOriginal || place.layout != .pages)
                .help(!isOriginal && place.layout != .pages ? "Choose Pages that slide or Pages that change at once to set the columns"
                      : "Pages side by side, where the window is wide enough for two")
        }
    }

    private func highlights(_ place: ReaderPlace, _ look: ReaderLook, isOriginal: Bool) -> some View {
        section("Highlight", value: place.highlight.title) {
            LazyVGrid(columns: Array(repeating: GridItem(spacing: 6), count: 4), spacing: 6) {
                ForEach(Array(HighlightStyle.allCases.enumerated()), id: \.element) { i, style in
                    LookTile(title: style.title, isSelected: style == place.highlight) { change { $0.highlight = style } } content: {
                        ReaderSample.tile.text(tileStyle(look, style), byWord: !isOriginal, recorder: recorders[i])
                            .foregroundStyle(look.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(look.background)
                    }
                }
            }
            if isOriginal { note("Original marks whole sentences, Text each word.") }
            HStack(spacing: 6) {
                ForEach(HighlightTint.allCases) { tint in
                    LookTile(title: tint.title, isSelected: tint == place.tint, isRound: true) { change { $0.tint = tint } } content: {
                        Color(hex: tint.bright).frame(width: 26, height: 26)
                    }
                }
            }
            .disabled(place.highlight == .off)
            .help("The highlight's colour")
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Highlight colour")
            switch place.highlight {
            case .off: note("Off marks nothing, so there is no colour to choose.")
            case .spotlight: note("Spotlight has its colour only while paused.")
            default: EmptyView()
            }
        }
    }

    private func tileStyle(_ look: ReaderLook, _ highlight: HighlightStyle) -> TimedTextStyle {
        let font = Font.system(size: 11.5, design: .serif)
        return TimedTextStyle(fonts: .init(body: font, heading: font), lineSpacing: 3, palette: look.palette, highlight: highlight)
    }

    private func forAll(_ place: ReaderPlace) -> some View {
        let (others, isAny) = state.readerLooksToReplace(of: book.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {   // both beside a scroll bar that takes room
                Button("Use for all books") {
                    state.useReaderLookForAllBooks(of: book.id)
                    AccessibilityNotification.Announcement("Used for all books").post()
                }
                .disabled(!isAny)
                .help("Give every book this look; each keeps its place, and Text or Original")
                Spacer(minLength: 0)
                Button("Back to the usual look") { state.useUsualReaderLook(bookID: book.id) }
                    .disabled(place.hasUsualLook)
                    .help("Undo everything chosen here, for this book and for new ones")
            }
            HStack(spacing: 8) {
                if state.readerLooksBefore != nil {
                    note("Used for all books")
                    Button("Undo") {
                        state.takeBackReaderLooks()
                        AccessibilityNotification.Announcement("The books have their own looks again").post()
                    }
                    .help("Give the books back the looks they had")
                } else {
                    note(Self.replaces(others, isAny: isAny))
                }
            }
            .frame(minHeight: SecondaryActionStyle.height)   // it stays as high
        }
        .buttonStyle(SecondaryActionStyle(padding: 9))
    }

    /// What *Use for all books* replaces.
    static func replaces(_ others: Int, isAny: Bool) -> String {
        switch others {
        case 0: isAny ? "New books will have this look too" : "All your books have this look"
        case 1: "1 other book has its own look"
        default: "\(others) other books have their own look"
        }
    }

    // MARK: Pieces

    /// `detail`: beside the title, so that nothing moves when it goes.
    private func section(_ title: String, value: String = "", detail: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let detail { Text(detail).font(.system(size: 11.5)) }
            }
            .foregroundStyle(.secondary)
            content()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    /// Under choices that do less, or nothing, in Original.
    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
    }

    /// `why` the control is off: under the title, so that nothing moves for it.
    private func row(_ title: String, why: String? = nil, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).accessibilityHidden(true)   // the control says it
                if let why { Text(why).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize() }
            }
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: 32)
    }

    private func bar<Value: Hashable>(_ label: String, _ path: WritableKeyPath<ReaderPlace, Value>, _ choices: [(Value, String)]) -> some View {
        ChoiceBar(label, selection: binding(path), items: choices.map { ChoiceItem(value: $0.0, title: $0.1) }, size: .compact)
    }

    private func binding<Value>(_ path: WritableKeyPath<ReaderPlace, Value>) -> Binding<Value> {
        Binding(get: { state.readerPlace(bookID: book.id)[keyPath: path] }, set: { value in change { $0[keyPath: path] = value } })
    }

    private func change(_ change: (inout ReaderPlace) -> Void) { state.changeReaderPlace(bookID: book.id, change) }
}

/// Something chosen by how it looks, with its name under it. The chosen one has a ring, a tick and a semibold name.
private struct LookTile<Content: View>: View {
    var title: String
    var isSelected: Bool
    var isRound = false
    var action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        let shape = isRound ? RoundedRectangle(cornerRadius: 100, style: .circular) : RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                content
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(isSelected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.2)), lineWidth: isSelected ? 2 : 1) }
                    .overlay(alignment: .topTrailing) {
                        if isSelected { ChosenTick().font(.system(size: 13)).offset(x: 4, y: -4) }
                    }
                Text(title).font(.system(size: 11, weight: ChosenLook(chosen: isSelected).weight)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(TileStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private struct TileStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            ActionBody(configuration: configuration, shape: shape) { look in
                configuration.label
                    .padding(.vertical, 4)
                    .background { shape.fill(.primary.opacity(look == .pressed ? 0.14 : look == .hover ? 0.07 : 0)) }
            }
        }
    }
}

/// Two sentences, the second being read, drawn as on the page.
private struct ReaderSample {
    private var segment: TakeSegment

    /// The second sentence in three parts: what is read already, the word being read, and the rest.
    private init(_ first: String, _ read: String, _ spoken: String, _ rest: String) {
        let start = first.unicodeScalars.count, word = start + read.unicodeScalars.count, next = word + spoken.unicodeScalars.count
        segment = TakeSegment(paragraphId: "sample", startS: 0, endS: 3, text: first + read + spoken + rest, cues: [],
                              words: [TextTiming(start: start, end: word, t0: 1, t1: 2), TextTiming(start: word, end: next, t0: 2, t1: 3)],
                              sentences: [TextTiming(start: 0, end: start, t0: 0, t1: 1),
                                          TextTiming(start: start, end: next + rest.unicodeScalars.count, t0: 1, t1: 3)])
    }

    static let english = ReaderSample("Snow fell all night. ", "By ", "morning", " every branch was bright with it, and the road was gone.")
    static let chinese = ReaderSample("雪下了一夜。", "早", "晨", " 7 点，每一根树枝都亮了起来，路也看不见了，只剩下一片白。")
    static let tile = ReaderSample("Then. ", "One ", "word", " more.")

    /// `byWord`: a word is marked in the sentence; else only the sentence, as Original does.
    @MainActor
    func text(_ style: TimedTextStyle, byWord: Bool, recorder: TextHitRecorder) -> some View {
        TimedParagraph(sourceID: segment.text, index: 0, segment: segment, mode: .plain, style: style,
                       highlight: byWord ? .word(1, sentence: 1) : .sentence(1), playing: true, recorder: recorder, click: .none) { _ in }
    }
}

/// What a way to advance does to the page: the line being read is dark.
private struct AdvanceDrawing: View {
    var mode: AdvanceMode

    var body: some View {
        HStack(spacing: 5) {
            switch mode {
            case .scrollWithVoice:
                page(read: 2)
                arrow("arrow.down")
            case .scrollByScreen:
                page(read: 4)
                arrow("arrow.right")
                page(read: 0)
            case .pagesSlide:
                HStack(spacing: 0) {
                    lines().frame(width: 12, alignment: .trailing).clipped()
                    Rectangle().fill(.primary.opacity(0.4)).frame(width: 1)
                    lines(read: 1).padding(.leading, 4).frame(width: 25, alignment: .leading).clipped()
                }
                .frame(width: 38, height: 34)
                .overlay(border)
                arrow("arrow.left")
            case .pagesAtOnce:
                page(read: 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: .controlBackgroundColor)))
                    .background(alignment: .topLeading) { page().offset(x: 7, y: 3) }
            }
        }
        .frame(height: 38, alignment: .topLeading)
        .compositingGroup()   // greyed as one: the page behind doesn't show through
    }

    private var border: some View { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.4)) }

    private func page(read: Int? = nil) -> some View {
        lines(read: read).frame(width: 28, height: 34).overlay(border)
    }

    private func lines(read: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Capsule().fill(.primary.opacity(i == read ? 0.9 : 0.25)).frame(width: i == 4 ? 12 : 18, height: 2)
            }
        }
        .frame(width: 18)
    }

    private func arrow(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    }
}

extension Book {
    /// Whether a Chinese font matters in it: it says so, or its title, its chapters' titles or the chapter showing have
    /// Chinese characters.
    func hasChinese(_ document: ReaderDocument?) -> Bool {
        func has(_ text: String) -> Bool { text.contains(where: \.isHan) }
        return language.lowercased().hasPrefix("zh") || has(title) || sections.contains { has($0.title) }
            || document?.segments.contains { has($0.text) } == true
    }
}

extension ReaderSpacing {
    var title: String { rawValue.capitalized }
}

extension ReaderWidth {
    var title: String { rawValue.capitalized }
}

extension HighlightTint {
    var title: String { rawValue.capitalized }
}

extension HighlightStyle {
    var title: String {
        switch self {
        case .marker: "Marker"
        case .box: "Box"
        case .underline: "Underline"
        case .colour: "Colour"
        case .readSoFar: "Read so far"
        case .spotlight: "Spotlight"
        case .sentence: "Sentence"
        case .off: "Off"
        }
    }
}

extension ChineseFont {
    /// Its name in Chinese, which shows how it looks.
    var chineseName: String {
        switch self {
        case .automatic: ""
        case .songti: "宋体"
        case .kaiti: "楷体"
        case .pingfang: "苹方"
        case .hiragino: "冬青黑体"
        }
    }
}
