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
            let isThere = try await page.settles { try !page.inSight().isEmpty }, (offset, height) = (try page.offset(), try page.height())
            #expect(isThere, "\(steps.prefix(n + 1).map(\.rawValue)): nothing in sight at \(offset) of \(height)")
            if !isThere { return }
        }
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
final class VoicesWindow {
    let state = PreviewData.appState()
    let tree: AccessibilityTree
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

    init(width: CGFloat = 1600, height: CGFloat = 880) {
        state.voiceLibrary = Self.library()
        state.voicesPage.language = .chinese
        let batch = VoicesModelTests.job("batch", .done, created: 1_000)
        state.jobs = [batch.id: batch]
        tree = AccessibilityTree(VoicesPage().environment(state).frame(height: height), width: width, height: height)
    }

    func press(_ label: String) async throws {
        try #require(await tree.find(label), "\(label)").perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    func column() throws -> NSScrollView { try #require(tree.views.compactMap { $0 as? NSScrollView }.first) }
    func offset() throws -> CGFloat { try column().contentView.bounds.minY }
    func height() throws -> CGFloat { try #require(column().documentView).frame.height }

    /// As far as the page goes.
    func scroll(to y: CGFloat) throws {
        let column = try column()
        column.contentView.scroll(to: CGPoint(x: 0, y: min(max(0, y), max(0, try height() - column.contentView.bounds.height))))
        column.reflectScrolledClipView(column.contentView)
    }

    /// The rows with a ▶ in the visible part of the list.
    func inSight() throws -> [String] {
        let column = try column()
        let visible = try #require(column.window).convertToScreen(column.convert(column.bounds, to: nil))
        return tree.leaves.filter { visible.contains(AccessibilityTree.frame($0)) }.map(AccessibilityTree.label).filter { $0.hasPrefix("Play ") }
    }

    /// Whether this is so once the page has had time to lay itself out.
    func settles(_ condition: () throws -> Bool) async throws -> Bool {
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(50))
            if try condition() { return true }
        }
        return false
    }
}
