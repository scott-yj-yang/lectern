import CoreGraphics

/// The shapes drawn at the spoken word, or at the sentence when words aren't timed.
enum HighlightShape {
    /// How far the shape reaches past a side of the word. Han characters are timed one by one and set solid, so their box
    /// stays off the neighbours, and so does another word's beside one (`beside`: the character on that side). Other words
    /// get the view's `usual` reach.
    static func wordPadding(_ text: some StringProtocol, beside neighbour: Character? = nil, usual: CGFloat = 2.5) -> CGFloat {
        neighbour?.isSetSolid == true || !text.isEmpty && text.allSatisfy(\.isHan) ? 0.5 : usual
    }

    /// A shape to fill: a box, a frame of 1.5 points (its sides 1 where there is no room for more, beside Chinese) or, under the
    /// descenders, a line of 2, or of 1. `type`: the text's place on a line, y downward, from its ascenders to its descenders;
    /// `before`, `after`: how far a box or frame reaches past it, and `fillReach` how far a box does above and below.
    static func path(_ shape: PieceLook.Shape, around type: CGRect, before: CGFloat, after: CGFloat, fillReach: CGFloat = 1) -> CGPath {
        func box(_ reach: CGFloat) -> CGRect {
            CGRect(x: type.minX - before, y: type.minY - reach, width: type.width + before + after, height: type.height + 2 * reach)
        }
        func rounded(_ rect: CGRect, _ corner: CGFloat) -> CGPath {
            let corner = min(corner, rect.width / 2, rect.height / 2)   // CGPath takes no larger one
            return CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        }
        switch shape {
        case .fill:
            return rounded(box(fillReach), 4)
        case .outline:
            // Over, under and beside the letters, not on them.
            return rounded(box(2), 4).subtracting(rounded(box(2).insetBy(dx: min(before, after) < 1 ? 1 : 1.5, dy: 1.5), 2.5))
        case .underline:
            return CGPath(rect: CGRect(x: type.minX, y: type.maxY + 0.5, width: type.width, height: 2), transform: nil)
        case .hairline:   // on a whole point: between two, it is a pale line of 2
            return CGPath(rect: CGRect(x: type.minX, y: (type.maxY + 0.5).rounded(), width: type.width, height: 1), transform: nil)
        }
    }
}

extension Character {
    /// A Chinese character: the ranges the service counts and times one by one (`text_units.HAN`).
    var isHan: Bool {
        switch unicodeScalars.first?.value ?? 0 {
        case 0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x3347F: true
        default: false
        }
    }

    /// Set with no room around it: a Chinese character, or the kana and punctuation as wide as one. A dash, a quotation mark or
    /// "…" is only ever beside a word in Chinese: in other text it is timed with the word.
    var isSetSolid: Bool {
        switch unicodeScalars.first?.value ?? 0 {
        case 0x2014, 0x2018...0x201D, 0x2026, 0x3001...0x30FF, 0xFF01...0xFF60: true
        default: isHan
        }
    }
}

extension Character {
    /// Drawn as a small picture in its own colours.
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || first.properties.isEmoji && unicodeScalars.contains { $0.value == 0xFE0F }
    }
}
