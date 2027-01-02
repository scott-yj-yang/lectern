import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// A view that scrolls, in a window nobody sees: where it is, and what of it is in sight.
@MainActor
class LongList {
    let tree: AccessibilityTree
    /// The list, where the view has others beside it: no wider than this.
    private let listWidth: CGFloat

    init(_ view: some View, width: CGFloat, height: CGFloat, listWidth: CGFloat = .infinity) {
        self.listWidth = listWidth
        tree = AccessibilityTree(view.frame(height: height), width: width, height: height)
    }

    func press(_ label: String) async throws {
        try #require(await tree.find(label), "\(label)").perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    func column() throws -> NSScrollView {
        try #require(tree.views.compactMap { $0 as? NSScrollView }.first { $0.documentView != nil && $0.frame.width <= listWidth && $0.frame.height > 100 })
    }

    func offset() throws -> CGFloat { try column().contentView.bounds.minY }
    func height() throws -> CGFloat { try #require(column().documentView).frame.height }

    /// As far as the page goes.
    func scroll(to y: CGFloat) throws {
        let column = try column()
        column.contentView.scroll(to: CGPoint(x: 0, y: min(max(0, y), max(0, try height() - column.contentView.bounds.height))))
        column.reflectScrolledClipView(column.contentView)
    }

    /// The labels of the buttons and texts in the visible part. Asked for them, SwiftUI builds much of a lazy stack: to find
    /// one blank, look at what is drawn (`isBlank`).
    func inSight() throws -> [String] {
        let column = try column()
        let visible = try #require(column.window).convertToScreen(column.convert(column.bounds, to: nil))
        return tree.leaves.filter { visible.contains(AccessibilityTree.frame($0)) }.map(AccessibilityTree.label)
    }

    /// Next to nothing but one colour is drawn in the visible part (the scroll bar's edge left out).
    func isBlank() throws -> Bool {
        let column = try column()
        let image = try #require(column.bitmapImageRepForCachingDisplay(in: column.bounds))
        column.cacheDisplay(in: column.bounds, to: image)
        let bytes = try #require(image.bitmapData), size = image.bitsPerPixel / 8
        var (counts, seen): ([UInt32: Int], Int) = ([:], 0)
        for y in stride(from: 0, to: image.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: image.pixelsWide - 40, by: 3) {
                let pixel = bytes + y * image.bytesPerRow + x * size
                counts[UInt32(pixel[0]) << 16 | UInt32(pixel[1]) << 8 | UInt32(pixel[2]), default: 0] += 1
                seen += 1
            }
        }
        return Double(counts.values.max() ?? 0) > Double(seen) * 0.998
    }

    /// Whether this is so once the page has had time to lay itself out.
    func settles(_ condition: () throws -> Bool) async throws -> Bool {
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(50))
            if try condition() { return true }
        }
        return false
    }

    /// Takes each step in turn, until after one of them the page is blank.
    func alwaysShowsSomething(_ steps: [(name: String, take: () async throws -> Void)]) async throws {
        for (n, step) in steps.enumerated() {
            try await step.take()
            let isThere = try await settles { try !isBlank() }, (offset, height) = (try offset(), try height())
            #expect(isThere, "\(steps.prefix(n + 1).map(\.name)): nothing in sight at \(offset) of \(height)")
            if !isThere { return }
        }
    }
}

/// The other pages with long lists. A lazy stack guesses at the heights it hasn't laid out: after a jump, a search or a
/// shorter list it could leave the page blank.
@Suite("Long lists")
@MainActor
struct LongListTests {
    private static let line = "The valley is narrow here and the river runs fast over the stones in the early light of the morning. "

    @Test func aChaptersTextAtItsEnd() async throws {
        let state = PreviewData.appState(), book = PreviewData.book
        let like = try #require(PreviewData.demoTexts["s05"]?.paragraphs.first)
        for (id, count) in [("long", 200), ("short", 12)] {
            state.sectionTexts["\(book.id)/\(id)"] = SectionText(id: id, title: id, paragraphs: (0..<count).map { i in
                var paragraph = like
                (paragraph.id, paragraph.text) = ("\(id)\(i)", String(repeating: Self.line, count: 1 + (i * 7) % 23))
                return paragraph
            })
        }
        struct Preview: View {
            @Environment(AppState.self) private var state
            var body: some View { SectionPreview(book: PreviewData.book, sectionID: state.selectedSectionID) }
        }
        for round in 1...3 {   // it wasn't blank each time
            state.selectedSectionID = "long"
            let list = LongList(Preview().environment(state), width: 500, height: 700)
            try await Task.sleep(for: .milliseconds(200))
            try await list.alwaysShowsSomething([
                ("\(round): end", { try list.scroll(to: .infinity) }), ("another chapter", { state.selectedSectionID = "short" }),
                ("its end", { try list.scroll(to: .infinity) }), ("back", { state.selectedSectionID = "long" }), ("end", { try list.scroll(to: .infinity) }),
            ])
        }
    }

    @Test func theLibraryWhileSearching() async throws {
        let state = PreviewData.appState()
        state.libraryInfo?.items += (0..<300).map {
            LibraryItem(key: "discovered:\($0)", kind: "discovered", name: "n\($0)", title: "Book number \($0)", author: "Author \($0 % 20)",
                        tags: $0 % 11 == 0 ? ["few"] : [])
        }
        let list = LongList(LibraryView {}.environment(state), width: 1200, height: 800)
        func find(_ text: String) -> (String, () async throws -> Void) { (text.isEmpty ? "all" : text, { state.libraryQuery.search = text }) }
        func by(_ y: CGFloat) -> (String, () async throws -> Void) { ("by \(y)", { try list.scroll(to: list.offset() + y) }) }
        let end = ("end", { try list.scroll(to: .infinity) }), shelf = ("the shelf", { state.libraryView.appleShelfCollapsed.toggle() })
        try await list.alwaysShowsSomething([
            end, find("number 12"), end, find("number 1"), shelf, find("number 12"), by(817), ("wider", { state.libraryView.coverWidth = 220 }), end,
            by(977), find("number 1"), shelf, by(-1_051), shelf, ("top", { try list.scroll(to: 0) }), find("number 12"), shelf, find(""), by(2_874), shelf,
        ])
    }

    @Test func whatThePassagePickerFinds() async throws {
        let state = PreviewData.appState()
        state.pickerSearch = "an"
        let list = LongList(PassagePicker(book: PreviewData.book, choose: { _ in }, cancel: {}).environment(state), width: 1000, height: 620,
                            listWidth: 300)
        #expect(try await list.settles { try list.height() > 5_000 })
        try await list.alwaysShowsSomething([
            ("open", {}), ("down", { try list.scroll(to: 2_326) }), ("end", { try list.scroll(to: .infinity) }),
            ("mountain", { state.pickerSearch = "mountain" }), ("end", { try list.scroll(to: .infinity) }),
        ])
    }
}
