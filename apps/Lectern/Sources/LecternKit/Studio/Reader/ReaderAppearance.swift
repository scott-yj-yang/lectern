import AppKit
import CoreText

// How the Read page can look: the themes and their colours, the fonts, the line spacing and the column's width.
// `ReaderPlace` remembers what you chose for a book, `ReaderLook` makes colours, fonts and measures of it.

public enum ReaderTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case white = "White", paper = "Paper", sepia = "Sepia", grey = "Grey", night = "Night", black = "Black"
    public var id: String { rawValue }

    /// The theme that matches the app's appearance (until you pick one).
    public static func matching(dark: Bool) -> ReaderTheme { dark ? .night : .white }

    public var isDark: Bool {
        switch self {
        case .white, .paper, .sepia: false
        case .grey, .night, .black: true
        }
    }

    /// Also the names from when there were three.
    public init(from decoder: any Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        switch name {
        case "Light": self = .white
        case "Dark": self = .night
        default:
            guard let theme = ReaderTheme(rawValue: name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown theme"))
            }
            self = theme
        }
    }
}

/// A theme's colours (0xRRGGBB), for the app and for the Original page's CSS. Text (ink, secondary, link) has 4.5:1 or
/// more on the page and on the chrome, symbols (accent) 3:1 (`ReaderAppearanceTests`). `dimmed`: as little of the ink as
/// still has 4.5:1 on the page, for the text outside a spotlight.
struct ReaderColors: Equatable {
    var page: UInt32, chrome: UInt32, ink: UInt32, secondary: UInt32, link: UInt32, accent: UInt32, dimmed: Double
}

extension ReaderTheme {
    var colors: ReaderColors {
        switch self {
        case .white: ReaderColors(page: 0xFFFFFF, chrome: 0xF7F6F3, ink: 0x1D1D1F, secondary: 0x6E6E73, link: 0x0A6BD6, accent: 0x0A84FF, dimmed: 0.61)
        case .paper: ReaderColors(page: 0xFAF8F3, chrome: 0xF1EEE6, ink: 0x2A2723, secondary: 0x6B655B, link: 0x8A5A1C, accent: 0xA86A1E, dimmed: 0.65)
        case .sepia: ReaderColors(page: 0xF5EAD3, chrome: 0xECDFC5, ink: 0x4A3826, secondary: 0x756044, link: 0x85561A, accent: 0xA86A1E, dimmed: 0.74)
        case .grey: ReaderColors(page: 0x3A3A3C, chrome: 0x444447, ink: 0xE6E6E8, secondary: 0xB4B4B9, link: 0x8CC4FF, accent: 0x8CC4FF, dimmed: 0.61)
        case .night: ReaderColors(page: 0x1C1C1E, chrome: 0x242426, ink: 0xD8D8DA, secondary: 0x98989D, link: 0x6CB4FF, accent: 0x0A84FF, dimmed: 0.55)
        case .black: ReaderColors(page: 0x000000, chrome: 0x101012, ink: 0xCFCFD2, secondary: 0x8E8E93, link: 0x6CB4FF, accent: 0x0A84FF, dimmed: 0.57)
        }
    }
}

/// The faces the text can be set in.
public enum ReaderFont: String, CaseIterable, Identifiable, Codable, Sendable {
    case iowan, newYork, charter, georgia, palatino, athelas, avenirNext, seravek, sanFrancisco
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .iowan: "Iowan"
        case .newYork: "New York"
        case .charter: "Charter"
        case .georgia: "Georgia"
        case .palatino: "Palatino"
        case .athelas: "Athelas"
        case .avenirNext: "Avenir Next"
        case .seravek: "Seravek"
        case .sanFrancisco: "San Francisco"
        }
    }

    /// nil: one of the system's own designs, which have no family name and are always there.
    public var family: String? {
        switch self {
        case .iowan: "Iowan Old Style"
        case .newYork, .sanFrancisco: nil
        case .charter: "Charter"
        case .georgia: "Georgia"
        case .palatino: "Palatino"
        case .athelas: "Athelas"
        case .avenirNext: "Avenir Next"
        case .seravek: "Seravek"
        }
    }

    /// The ones to offer when these families are on the Mac.
    public static func available(_ installed: Set<String>) -> [ReaderFont] {
        allCases.filter { $0.family.map(installed.contains) ?? true }
    }

    /// The ones this Mac has.
    public static let installed = available(InstalledFonts.families(among: allCases.compactMap(\.family)))

    /// The face until you pick one: the one the page had before there was a choice, so a book you are reading looks the
    /// same. That was Iowan where the font manager lists it, which macOS 26 doesn't (though it has the font).
    static let standard: ReaderFont = NSFontManager.shared.availableFontFamilies.contains("Iowan Old Style") ? .iowan : .newYork

    /// This face alone, without a Chinese one.
    func nsFont(_ size: CGFloat, bold: Bool) -> NSFont {
        if let family, let font = NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [],
                                                            weight: bold ? 9 : 5, size: size) {
            return font
        }
        let base = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        guard self != .sanFrancisco else { return base }
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}

/// The faces Chinese characters can be set in, beside the Latin ones.
public enum ChineseFont: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic, songti, kaiti, pingfang, hiragino
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .songti: "Songti"
        case .kaiti: "Kaiti"
        case .pingfang: "PingFang"
        case .hiragino: "Hiragino Sans"
        }
    }

    /// nil: the one macOS picks to go with the Latin face.
    public var family: String? {
        switch self {
        case .automatic: nil
        case .songti: "Songti SC"
        case .kaiti: "Kaiti SC"
        case .pingfang: "PingFang SC"
        case .hiragino: "Hiragino Sans GB"
        }
    }

    /// The ones to offer when these families are on the Mac.
    public static func available(_ installed: Set<String>) -> [ChineseFont] {
        allCases.filter { $0.family.map(installed.contains) ?? true }
    }

    /// The ones this Mac has.
    public static let installed = available(InstalledFonts.families(among: allCases.compactMap(\.family)))
}

/// Which font families are on this Mac. CoreText is asked: `NSFontManager.availableFontFamilies` leaves out some that
/// macOS has (Iowan Old Style, Athelas, Seravek). A family macOS would download first has no file yet, so it isn't one.
enum InstalledFonts {
    static func families(among names: [String]) -> Set<String> {
        Set(names.filter { name in
            NSFontDescriptor(fontAttributes: [.family: name]).matchingFontDescriptors(withMandatoryKeys: [.family]).contains {
                let file = CTFontDescriptorCopyAttribute($0, kCTFontURLAttribute) as? URL
                return file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            }
        })
    }
}

/// The room between lines.
public enum ReaderSpacing: String, CaseIterable, Identifiable, Codable, Sendable {
    case tight, normal, loose
    public var id: String { rawValue }

    /// Of the text's size.
    public var factor: Double {
        switch self {
        case .tight: 0.28
        case .normal: 0.42
        case .loose: 0.62
        }
    }

    /// The room between paragraphs, of the text's size: clearly more than between lines.
    var paragraphFactor: Double { self == .loose ? 1.05 : 0.8 }
}

/// How wide a column of text gets (in Pages, each page's).
public enum ReaderWidth: String, CaseIterable, Identifiable, Codable, Sendable {
    case narrow, normal, wide
    public var id: String { rawValue }

    public var points: CGFloat {
        switch self {
        case .narrow: 560
        case .normal: 680
        case .wide: 840
        }
    }
}
