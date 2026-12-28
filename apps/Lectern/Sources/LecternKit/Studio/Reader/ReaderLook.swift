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

    init(theme: ReaderTheme, size: Double = ReaderTextSize.standard, font: ReaderFont? = nil, chineseFont: ChineseFont = .automatic,
         spacing: ReaderSpacing = .normal, width: ReaderWidth = .normal) {
        self.theme = theme
        self.size = size
        self.font = font
        self.chineseFont = chineseFont
        self.spacing = spacing
        self.width = width
    }

    /// A book's look: its theme (else the app's, light or dark), its text size, no larger than `largest`, and its fonts
    /// where they are installed.
    init(_ place: ReaderPlace, appScheme: ColorScheme, largest: Double = .infinity, fonts: [ReaderFont] = ReaderFont.installed,
         chineseFonts: [ChineseFont] = ChineseFont.installed) {
        self.init(theme: place.theme ?? .matching(dark: appScheme == .dark), size: min(place.textSize, largest),
                  font: place.font.flatMap { fonts.contains($0) ? $0 : nil },
                  chineseFont: chineseFonts.contains(place.chineseFont) ? place.chineseFont : .automatic,
                  spacing: place.spacing, width: place.width)
    }

    /// What decides where the text's lines are. Two looks with the same one differ only in colour.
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
    var link: Color { Color(hex: colors.link) }
    var hairline: Color { Color(hex: colors.ink, opacity: theme.isDark ? 0.14 : 0.1) }
    /// Symbols; text that is a link takes `link`.
    var accent: Color { Color(hex: colors.accent) }

    var palette: HighlightPalette { Self.palettes[theme] ?? .for(colorScheme) }

    /// One instance a theme: a paragraph is drawn again when its palette is another one.
    private static let palettes = Dictionary(uniqueKeysWithValues: ReaderTheme.allCases.map { ($0, palette($0)) })

    private static func palette(_ theme: ReaderTheme) -> HighlightPalette {
        let name = "reader-" + theme.rawValue.lowercased()
        let accent = Color(hex: theme.colors.accent)
        switch theme {
        case .white, .paper:
            return HighlightPalette(
                name: name, isDark: false, word: Color(hex: 0xFFD426, opacity: 0.9), sentence: Color(hex: 0xFFCC00, opacity: 0.2),
                paragraph: Color(hex: 0xFFCC00, opacity: 0.13), hover: Color(hex: theme.colors.ink, opacity: 0.06), marker: accent)
        case .sepia:
            return HighlightPalette(
                name: name, isDark: false, word: Color(hex: 0xF0BE48, opacity: 0.9), sentence: Color(hex: 0xE2A93B, opacity: 0.22),
                paragraph: Color(hex: 0xE2A93B, opacity: 0.15), hover: Color(hex: theme.colors.ink, opacity: 0.08), marker: accent,
                selection: Color(hex: 0x9A6A2E, opacity: 0.2))
        case .grey, .night, .black:
            return HighlightPalette(
                name: name, isDark: true, word: Color(hex: 0xFFD60A), sentence: Color(hex: 0xFFCC00, opacity: 0.15),
                paragraph: Color(hex: 0xFFCC00, opacity: 0.1), hover: Color(hex: 0xFFFFFF, opacity: 0.08), marker: accent)
        }
    }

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
    var paragraphSpacing: CGFloat { (body * 0.8).rounded() }

    var textStyle: TimedTextStyle {
        TimedTextStyle(fonts: fonts, lineSpacing: lineSpacing, palette: palette, granularity: .sentence, gutter: Self.gutter,
                       accessibilityHint: "Plays the chapter from this sentence")
    }

    /// The EPUB's own pages exist (PDF books have only Lectern's text).
    static func hasOriginalPages(_ book: Book) -> Bool { book.source.lowercased() != "pdf" }
}
