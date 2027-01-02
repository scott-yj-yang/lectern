import SwiftUI

// How the Read page shows what is being read: the styles and their colours, and what a style does to each piece of the
// text (`HighlightStyle.look`). Scroll, Pages and the Original page draw what it says.

public enum HighlightStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The word on a marker, its sentence washed.
    case marker
    /// A frame around the word.
    case box
    case underline
    /// The word in the tint, with a thin line under it: on Sepia no tint is far from the text's own brown.
    case colour
    /// The sentence washed up to the word.
    case readSoFar
    /// Everything but the sentence dimmed.
    case spotlight
    /// The sentence washed.
    case sentence
    case off
    public var id: String { rawValue }
}

public enum HighlightTint: String, CaseIterable, Identifiable, Codable, Sendable {
    case yellow, green, blue, pink, orange, purple
    public var id: String { rawValue }

    /// Under black text, and on the dark themes as text and lines.
    public var bright: UInt32 {
        switch self {
        case .yellow: 0xFFD426
        case .green: 0x7FDB8A
        case .blue: 0x8EC5FF
        case .pink: 0xFF9EC4
        case .orange: 0xFFB057
        case .purple: 0xD0ABFF
        }
    }

    /// Text and lines on the light themes.
    public var deep: UInt32 {
        switch self {
        case .yellow: 0x8A6100
        case .green: 0x1B7533
        case .blue: 0x0B5FBF
        case .pink: 0xB5215F
        case .orange: 0xA64B00
        case .purple: 0x7A3FC4
        }
    }

    func line(on theme: ReaderTheme) -> UInt32 { theme.isDark ? bright : deep }
}

/// How one piece of the text (a word, or what stands between two) shows what is being read.
struct PieceLook: Equatable {
    /// `hairline`: a thin underline, under text that has the tint as well.
    enum Shape { case fill, outline, underline, hairline }
    enum Ink { case normal, onMarker, tint, dimmed }

    /// A light band of the tint behind it.
    var wash = false
    var shape: Shape?
    var ink = Ink.normal
}

extension HighlightStyle {
    /// The look of a piece of the text. `word`, `sentence`: what it belongs to (no word: a space or a mark between two).
    /// `highlight`: where the voice is in the paragraph it reads (`inPlayingParagraph`), by word, else by sentence, else only
    /// the paragraph. `playing`: the voice reads now; paused, nothing is dimmed.
    func look(word: Int?, sentence: Int?, inPlayingParagraph: Bool, highlight: TextHighlight, playing: Bool) -> PieceLook {
        // In the sentence being read, and in what is spoken: the smallest part that is timed.
        let isRead: Bool, isSpoken: Bool
        switch highlight {
        case _ where !inPlayingParagraph, .none: (isRead, isSpoken) = (false, false)
        case .paragraph: (isRead, isSpoken) = (true, true)
        case .sentence(let s): (isRead, isSpoken) = (sentence == s, sentence == s)
        case .word(let w, let s): (isRead, isSpoken) = (s == nil || sentence == s, word == w)
        }
        var look = PieceLook()
        switch self {
        case .marker:
            look.wash = isRead
            if isSpoken, highlight.word != nil { (look.shape, look.ink) = (.fill, .onMarker) }
        case .box: look.shape = isSpoken ? .outline : nil
        case .underline: look.shape = isSpoken ? .underline : nil
        case .colour: if isSpoken { (look.shape, look.ink) = (.hairline, .tint) }
        case .readSoFar:
            if let spoken = highlight.word { look.wash = isRead && word.map { $0 <= spoken } ?? false } else { look.wash = isRead }
        case .spotlight:
            if playing { look.ink = isRead ? .normal : .dimmed } else { look.wash = isRead }   // where it stopped
        case .sentence: look.wash = isRead
        case .off: break
        }
        return look
    }
}

/// A colour laid over the page, as much of it as `opacity` says.
struct Shade: Equatable {
    var hex: UInt32
    var opacity: Double

    var color: Color { Color(hex: hex, opacity: opacity) }
    var css: String { "rgba(\(hex >> 16 & 0xFF),\(hex >> 8 & 0xFF),\(hex & 0xFF),\(opacity))" }
}

/// What a tint lays behind the text: the marker, and the wash of a sentence or of a whole paragraph.
struct HighlightShades {
    var word: Shade, sentence: Shade, paragraph: Shade
    /// The sentence on the Original page, where no word is marked in it.
    var original: Shade
}

extension HighlightTint {
    func shades(on theme: ReaderTheme) -> HighlightShades {
        switch (self, theme) {   // yellow: what the page had before there was a choice, amber on Sepia
        case (.yellow, .white), (.yellow, .paper):
            HighlightShades(word: Shade(hex: bright, opacity: 0.9), sentence: Shade(hex: 0xFFCC00, opacity: 0.2),
                            paragraph: Shade(hex: 0xFFCC00, opacity: 0.13), original: Shade(hex: 0xFFCC00, opacity: 0.26))
        case (.yellow, .sepia):
            HighlightShades(word: Shade(hex: 0xF0BE48, opacity: 0.9), sentence: Shade(hex: 0xE2A93B, opacity: 0.22),
                            paragraph: Shade(hex: 0xE2A93B, opacity: 0.15), original: Shade(hex: 0xE2A93B, opacity: 0.3))
        case (.yellow, _):
            HighlightShades(word: Shade(hex: 0xFFD60A, opacity: 1), sentence: Shade(hex: 0xFFCC00, opacity: 0.15),
                            paragraph: Shade(hex: 0xFFCC00, opacity: 0.1), original: Shade(hex: 0xFFCC00, opacity: 0.2))
        default:
            HighlightShades(word: Shade(hex: bright, opacity: theme.isDark ? 1 : 0.9), sentence: Shade(hex: bright, opacity: theme.isDark ? 0.25 : 0.3),
                            paragraph: Shade(hex: bright, opacity: 0.2), original: Shade(hex: bright, opacity: theme.isDark ? 0.25 : 0.3))
        }
    }
}
