import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Voices page with a long list, in a window nobody sees: wherever you are in it, and whatever changes, there is
/// something to see. With a lazy stack, which guesses how tall the rows are that it hasn't built, the page went blank.
@Suite("The Voices page's long list")
@MainActor
struct VoicesScrollTests {
    enum Step: String, CaseIterable {
        case start, far, end, top, lower, higher, earlier, language, higherVoices, linden, clear, noBatch, fewer, library, none
    }

    /// Each leaves the list shorter, longer or somewhere else. The first ones went blank before the list was a plain stack.
    @Test(arguments: [
        [Step.start, .noBatch, .far],
        [.start, .library, .lower, .language, .top, .end],
        [.start, .end, .earlier, .end, .fewer, .higherVoices],
        [.start, .far, .lower, .earlier, .earlier, .higher, .top, .lower, .end],
        [.start, .end, .earlier, .far, .language, .end, .fewer, .higherVoices, .end, .clear, .library, .end, .linden, .clear, .end, .earlier, .none],
    ]) func thereAreAlwaysRowsInSight(_ steps: [Step]) async throws {
        let page = VoicesWindow(), state = page.state
        for (n, step) in steps.enumerated() {
            switch step {
            case .start: break
            case .far: try page.scroll(to: 1_667)
            case .end: try page.scroll(to: .infinity)
            case .top: try page.scroll(to: 0)
            case .lower: try page.scroll(to: page.offset() + 704)
            case .higher: try page.scroll(to: page.offset() - 347)
            case .earlier:   // its row may have to come into view first
                if page.tree.element(page.earlier) == nil { try page.scroll(to: .infinity) }
                try await page.press(page.earlier)
            case .language: state.voicesPage.language = state.voicesPage.language == .chinese ? .english : .chinese
            case .higherVoices: state.voicesPage.query = "higher"
            case .linden: state.voicesPage.query = "linden"
            case .clear: state.voicesPage.query = ""
            case .noBatch: state.voiceLibrary?.candidates.removeAll { $0.madeAt >= 1_000 }
            case .fewer: state.voiceLibrary?.candidates.removeLast(60)
            case .library: state.voiceLibrary = VoicesWindow.library()
            case .none: state.voiceLibrary?.candidates = []
            }
            let isThere = try await page.settles { try !page.isBlank() && !page.inSight().isEmpty }, (offset, height) = (try page.offset(), try page.height())
            #expect(isThere, "\(steps.prefix(n + 1).map(\.rawValue)): nothing in sight at \(offset) of \(height)")
            if !isThere { return }
        }
    }

    /// Kept from far down in a search, the voice stands among yours, which is where the page goes.
    @Test func thePageGoesToTheVoiceJustKept() async throws {
        let page = VoicesWindow(marksFor: .seconds(1)), state = page.state
        try await page.press(page.earlier)
        try page.scroll(to: .infinity)
        #expect(try await page.settles { try page.offset() > 5_000 })
        state.voicesPage.query = "mandarin, higher"
        #expect(try await page.settles { try !page.inSight().isEmpty && !page.inSight().contains("Play Juniper") })
        state.voiceLibrary?.voices.append(VoicesModelTests.voice("juniper", .english, .lower))
        state.voicesPage.kept = "juniper"
        #expect(try await page.settles { try page.inSight().contains("Play Juniper") })
        #expect(state.voicesPage.query.isEmpty && page.tree.says("Just kept"))
        #expect(await eventually { state.voicesPage.kept == nil && !page.tree.says("Just kept") })
    }

    /// With scroll bars always shown the rows are narrower than the page: the header's buttons end where they do.
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func theHeaderEndsWhereTheRowsDo(_ style: NSScroller.Style) async throws {
        let page = VoicesWindow(width: 800), column = try page.column()
        func end(_ label: String) -> CGFloat { page.tree.element(label).map { AccessibilityTree.frame($0).maxX } ?? 0 }
        var seen = ""
        let lined = try await page.settles {
            if column.scrollerStyle != style || column.autohidesScrollers {   // macOS sets it back once it has seen the mouse
                (column.scrollerStyle, column.hasVerticalScroller, column.autohidesScrollers) = (style, true, false)
                column.tile()
            }
            let list = try #require(column.window).convertToScreen(column.contentView.convert(column.contentView.bounds, to: nil))
            let (button, row) = (end("New voices…"), end("Discard Voice 5000"))
            seen = "the list ends at \(list.maxX), \(list.width) wide; New voices… at \(button), Discard at \(row)"
            // Inside the page's margin; the row also inside its card's. Where this Mac always shows scroll bars, SwiftUI goes on
            // leaving room for one that the test has taken away.
            let room = list.maxX - 24 - button, bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            let isInside = abs(room) < 1 || style == .overlay && NSScroller.preferredScrollerStyle == .legacy && abs(room - bar) < 1
            return (list.width < 800) == (style == .legacy) && isInside && abs(row - (button - 10)) < 1
        }
        #expect(lined, "\(seen)")
    }

    /// The scroll bar tells the truth from the start: what is further down has its height already.
    @Test func theListsHeightIsNoGuess() async throws {
        let page = VoicesWindow(), height = try page.height()
        for y in stride(from: 0, to: height, by: 700) {
            try page.scroll(to: y)
            _ = page.tree.views
            #expect(try page.height() == height)
        }
    }

    /// The rows are all built, so that none is guessed at: as many at once as that takes no time.
    @Test func aLongListComesInParts() async throws {
        let page = VoicesWindow()
        func count() -> Int { page.tree.leaves.filter { AccessibilityTree.label($0).hasPrefix("Play Voice 4") }.count }
        try await page.press(page.earlier)
        #expect(await eventually { count() == 100 })
        #expect(page.tree.element("Play Voice 4153") != nil)
        try await page.press("Show 54 more")
        #expect(await eventually { count() == 154 })
        #expect(page.tree.element { $0.hasSuffix(" more") } == nil)
        // The first ones of each group are where they were: what comes, comes at the end.
        #expect(VoiceGroups.first(3, of: VoiceGroups.make([
            VoicesModelTests.candidate("a", at: 1), VoicesModelTests.candidate("b", at: 2), VoicesModelTests.candidate("c", at: 3, band: .higher),
            VoicesModelTests.candidate("d", at: 4, band: .higher), VoicesModelTests.candidate("e", at: 5, language: .chinese),
        ])).map { $0.candidates.map(\.id).joined() } == ["ab", "c"])
    }
}

/// The page over a Studio with 11 voices, a batch of 30 and 154 made earlier.
@MainActor
final class VoicesWindow: LongList {
    let state: AppState
    let earlier = "New voices made earlier, 154"

    static func library() -> VoiceLibrary {
        let bands: [VoiceBand] = [.lower, .middle, .higher]
        var library = PreviewData.voiceLibrary
        library.voices += (0..<2).map { VoicesModelTests.voice("more\($0)", .chinese, .middle) }
        library.candidates = (0..<154).map {
            VoicesModelTests.candidate("old\($0)", at: Double($0), language: $0 < 100 ? .chinese : .english, band: bands[$0 % 3], seed: 4000 + $0)
        } + (0..<30).map {
            VoicesModelTests.candidate("new\($0)", at: 1_000 + Double($0), language: .chinese, band: bands[$0 % 3], seed: 5000 + $0)
        }
        return library
    }

    init(width: CGFloat = 1600, height: CGFloat = 880, marksFor: Duration = .seconds(6)) {
        let state = PreviewData.appState()
        state.voiceLibrary = Self.library()
        state.voicesPage.language = .chinese
        let batch = VoicesModelTests.job("batch", .done, created: 1_000)
        state.jobs = [batch.id: batch]
        self.state = state
        super.init(VoicesPage(marksFor: marksFor).environment(state), width: width, height: height)
    }

    /// The rows with a ▶ in the visible part of the list.
    override func inSight() throws -> [String] { try super.inSight().filter { $0.hasPrefix("Play ") } }
}
