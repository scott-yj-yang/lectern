import AppKit
import Testing
@testable import AcademicTTSKit

/// The status item shows one template image (symbols + text drawn by us). A SwiftUI `Text` with
/// inline symbols became a bare attachment character (U+FFFC) in the button title, which the menu
/// bar never drew: the icon was blank whenever nothing was loaded (2026-12-04).
@MainActor
@Suite("Menu bar icon image")
struct MenuBarIconTests {

    /// Largest alpha in the image's pixels (0…1).
    private func maxAlpha(_ image: NSImage) -> Double {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        let rep = NSBitmapImageRep(cgImage: cg)
        var best = 0.0
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh {
            best = max(best, Double(rep.colorAt(x: x, y: y)?.alphaComponent ?? 0))
        } }
        return best
    }

    @Test func loadedStateIsAVisibleTemplateImageWithText() {
        let image = MenuBarIcon.image(for: MenuBarLabelModel(symbols: ["waveform"], text: "72 GB"))
        #expect(image.isTemplate)
        #expect(image.size.height >= 16 && image.size.height <= 22)
        #expect(image.size.width > 40)            // symbol + "72 GB"
        #expect(maxAlpha(image) > 0.9)
    }

    @Test func idleStateIsFaintButVisible() {
        let image = MenuBarIcon.image(for: MenuBarLabelModel(symbols: ["waveform"], dimmed: true))
        let a = maxAlpha(image)
        #expect(image.isTemplate && a > 0.3 && a < 0.6)
        #expect(image.size.width >= 14 && image.size.width < 30)
    }

    @Test func twoSymbolsAreWiderThanOne() {
        let one = MenuBarIcon.image(for: MenuBarLabelModel(symbols: ["book"], text: "41%"))
        let two = MenuBarIcon.image(for: MenuBarLabelModel(symbols: ["book", "pause.fill"], text: "41%"))
        #expect(two.size.width > one.size.width + 8)
    }
}
