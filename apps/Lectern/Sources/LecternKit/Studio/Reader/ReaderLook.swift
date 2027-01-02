import AppKit
import SwiftUI

/// The Read page's colours, type and spacing: a book's choices (`ReaderPlace`), made of what this Mac has.
struct ReaderLook: Equatable {
    var theme: ReaderTheme
    var size: Double
    /// nil: none picked. The text is in the usual serif, and the Original page in the book's own fonts.
    var font: ReaderFont?
    var chineseFont: ChineseFont
    var spacing: ReaderSpacing
    var width: ReaderWidth
    var highlight: HighlightStyle
    var tint: HighlightTint

    init(theme: ReaderTheme, size: Double = ReaderTextSize.standard, font: ReaderFont? = nil, chineseFont: ChineseFont = .automatic,
         spacing: ReaderSpacing = .normal, width: ReaderWidth = .normal, highlight: HighlightStyle = .marker,
         tint: HighlightTint = .yellow) {
        self.theme = theme
        self.size = size
        self.font = font
        self.chineseFont = chineseFont
        self.spacing = spacing
        self.width = width
        self.highlight = highlight
        self.tint = tint
    }

    /// A book's look: its theme (else the app's, light or dark), its text size, no larger than `largest`, and its fonts
    /// where they are installed.
    init(_ place: ReaderPlace, appScheme: ColorScheme, largest: Double = .infinity, fonts: [ReaderFont] = ReaderFont.installed,
         chineseFonts: [ChineseFont] = ChineseFont.installed) {
        self.init(theme: place.theme ?? .matching(dark: appScheme == .dark), size: min(place.textSize, largest),
                  font: place.font.flatMap { fonts.contains($0) ? $0 : nil },
                  chineseFont: chineseFonts.contains(place.chineseFont) ? place.chineseFont : .automatic,
                  spacing: place.spacing, width: place.width, highlight: place.highlight, tint: place.tint)
    }

    /// What decides where the text's lines are. Two looks with the same one are only drawn differently.
    struct LayoutKey: Equatable {
        var font: ReaderFont?
        var chineseFont: ChineseFont
        var size: Double
        var spacing: ReaderSpacing
        var width: ReaderWidth
    }

    var layoutKey: LayoutKey { LayoutKey(font: font, chineseFont: chineseFont, size: size, spacing: spacing, width: width) }

    // MARK: Colours

    var colors: ReaderColors { theme.colors }
    var colorScheme: ColorScheme { theme.isDark ? .dark : .light }
    var background: Color { Color(hex: colors.page) }
    var chrome: Color { Color(hex: colors.chrome) }
    var ink: Color { Color(hex: colors.ink) }
    var secondaryInk: Color { Color(hex: colors.secondary) }
    /// Text that steps back on a control's own fill, where `secondaryInk` has less than 4.5:1.
    var quietInk: Color { ink.opacity(0.8) }
    /// Text on a control's raised fill, which is light on the dark themes: Grey's ink has 4:1 there.
    var strongInk: Color { theme.isDark ? .white : ink }
    var link: Color { Color(hex: colors.link) }
    var hairline: Color { Color(hex: colors.ink, opacity: theme.isDark ? 0.14 : 0.1) }
    /// Symbols; text that is a link takes `link`.
    var accent: Color { Color(hex: colors.accent) }

    /// A paragraph is drawn again when its palette has another name.
    var palette: HighlightPalette {
        let shades = tint.shades(on: theme)
        let hover = theme.isDark ? Color(hex: 0xFFFFFF, opacity: 0.08) : Color(hex: colors.ink, opacity: theme == .sepia ? 0.08 : 0.06)
        return HighlightPalette(
            name: "reader-\(theme.rawValue)-\(tint.rawValue)", isDark: theme.isDark, word: shades.word.color,
            sentence: shades.sentence.color, paragraph: shades.paragraph.color, hover: hover, marker: accent,
            selection: theme == .sepia ? Color(hex: 0x9A6A2E, opacity: 0.2) : nil, tint: Color(hex: tint.line(on: theme)),
            dimmed: colors.dimmed)
    }

    /// How the heading shows that it is read (`isRead`), or that something else is: its words aren't timed as it shows them.
    func heading(isRead: Bool, playing: Bool) -> PieceLook {
        highlight.look(word: nil, sentence: nil, inPlayingParagraph: isRead, highlight: .paragraph, playing: playing)
    }

    /// Where the page's colours go on under what surrounds it: not under the window's title and tabs, which have the app's own
    /// ink, dark on a dark page in a light app.
    static let pageEdges: Edge.Set = [.horizontal, .bottom]

    // MARK: Type

    /// The font of all text of the chapter, at a size: the Latin face, with the Chinese one after it for the characters
    /// it doesn't have, so one font draws mixed text.
    func nsFont(_ size: CGFloat, bold: Bool) -> NSFont {
        let latin = (font ?? .standard).nsFont(size, bold: bold)
        guard let family = chineseFont.family else { return latin }
        let weight: NSFont.Weight = bold ? .bold : .regular
        let chinese = NSFontDescriptor(fontAttributes: [.family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]])
        return NSFont(descriptor: latin.fontDescriptor.addingAttributes([.cascadeList: [chinese]]), size: size) ?? latin
    }

    var body: CGFloat { CGFloat(size) }
    var fonts: CueLayout.Fonts {
        CueLayout.Fonts(body: Font(nsFont(body, bold: false)), heading: Font(nsFont(body * 1.08, bold: true)))
    }
    var titleFont: Font { Font(nsFont(body * 1.75, bold: false)) }
    var labelFont: Font { .system(size: max(10, body * 0.66), weight: .semibold) }

    // MARK: Measures

    /// The margin left of the text where ▶ shows.
    static let gutter: CGFloat = 34

    /// How wide the text gets (points).
    var measure: CGFloat { width.points }
    var lineSpacing: CGFloat { (body * spacing.factor).rounded() }
    /// From one line to the next.
    var lineHeight: CGFloat {
        let font = nsFont(body, bold: false)
        return font.ascender - font.descender + lineSpacing
    }
    var paragraphSpacing: CGFloat { (body * spacing.paragraphFactor).rounded() }

    var textStyle: TimedTextStyle {
        TimedTextStyle(fonts: fonts, lineSpacing: lineSpacing, palette: palette, highlight: highlight, granularity: .sentence, gutter: Self.gutter,
                       accessibilityHint: "Plays the chapter from this sentence")
    }

    /// The EPUB's own pages exist (PDF books have only Lectern's text).
    static func hasOriginalPages(_ book: Book) -> Bool { book.source.lowercased() != "pdf" }
}
