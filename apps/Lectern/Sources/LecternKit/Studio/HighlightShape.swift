import CoreGraphics

/// The shape of the box drawn behind the spoken word.
enum HighlightShape {
    /// How far the box reaches past each side of the word. Han characters are timed one by one and
    /// set solid, so their box stays off the neighbours. Other words get the view's `usual` reach.
    static func wordPadding(_ text: some StringProtocol, usual: CGFloat = 2.5) -> CGFloat {
        !text.isEmpty && text.allSatisfy(\.isHan) ? 0.5 : usual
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
}
