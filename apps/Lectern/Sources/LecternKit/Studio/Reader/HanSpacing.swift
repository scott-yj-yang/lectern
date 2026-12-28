import SwiftUI

/// Beside its own fonts (New York, San Francisco) macOS sets a Chinese comma or full stop of Songti or Kaiti one and a
/// half characters wide. Any kerning of the text turns that off, so text with Chinese in it gets one too small to see.
/// Other text gets none: kerning would replace the font's own.
enum Han {
    static func kern(for text: some StringProtocol) -> CGFloat? {
        text.contains(where: \.isHan) ? 0.001 : nil
    }
}

extension Text {
    /// The text with its Chinese punctuation one character wide (`text`: what it says).
    func spacedForHan(_ text: some StringProtocol) -> Text {
        Han.kern(for: text).map { kerning($0) } ?? self
    }
}
