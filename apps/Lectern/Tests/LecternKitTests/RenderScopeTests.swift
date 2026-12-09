import Foundation
import Testing
@testable import LecternKit

/// The simplified Render page (spec 2026-12-08-render-page-simplified-design): "What to render" offers
/// the chapters still to do, the ones that need attention, or a free choice; the list below is plain.
@Suite("What to render")
struct RenderScopeTests {
    static let book = ChapterStatesTests.book

    @Test func choicesSayWhichChaptersAndHowLong() {
        let model = RenderScopeModel(book: Self.book)
        // Still to do: s2 Preface, s9 Ch. 7 (its render failed), s10 Ch. 8, s11 Appendix A (s5–s8 are in renders).
        #expect(model.options.map(\.scope) == [.toDo, .attention, .choose])
        #expect(model.options.map(\.title) == ["The 4 sections still to do", "The 2 chapters that need attention", "Choose chapters"])
        #expect(model.options[0].ids == ["s2", "s9", "s10", "s11"])
        #expect(model.options[0].detail == "Preface, chapters 7–8 and Appendix A · ≈ 26 min")
        #expect(model.options[1].ids == ["s4", "s9"])
        #expect(model.options[1].detail == "Chapters 2, 7 · ≈ 13 min")
        #expect(model.options[2].ids.isEmpty)
    }

    @Test func emptyChoicesAreLeftOut() {
        let done = Book(id: "b2", title: "Done", author: "A", sections: [
            ChapterStatesTests.section("s1", "Chapter 1", "One", rendered: ChapterStatesTests.file()),
            ChapterStatesTests.section("s2", "Chapter 2", "Two", rendered: ChapterStatesTests.file()),
        ])
        let model = RenderScopeModel(book: done)
        #expect(model.options.map(\.scope) == [.choose])
        #expect(model.allDone)
        #expect(!RenderScopeModel(book: Self.book).allDone)
    }

    @Test func theSelectionTellsWhichChoiceIsOn() {
        let model = RenderScopeModel(book: Self.book)
        let order = Self.book.sections.map(\.id)
        let locked = ChapterPickerModel(book: Self.book).lockedIDs
        #expect(model.scope(of: SectionSelection.defaults(for: Self.book), choosing: false) == .toDo)
        #expect(model.scope(of: SectionSelection(order: order, selected: ["s9", "s4"], locked: locked), choosing: false) == .attention)
        #expect(model.scope(of: SectionSelection(order: order, selected: ["s3"], locked: locked), choosing: false) == .choose)
        // Picking "Choose chapters" keeps the selection but shows the choice.
        #expect(model.scope(of: SectionSelection.defaults(for: Self.book), choosing: true) == .choose)
        #expect(model.scope(of: SectionSelection(order: order, locked: locked), choosing: false) == .choose)
    }

    @Test func describingChapters() {
        func ids(_ list: [String]) -> [BookSection] { list.map { id in Self.book.sections.first { $0.id == id }! } }
        #expect(RenderScopeModel.describe(ids(["s9"])) == "Chapter 7")
        #expect(RenderScopeModel.describe(ids(["s3", "s4", "s5", "s9"])) == "Chapters 1–3, 7")
        #expect(RenderScopeModel.describe(ids(["s1", "s11"])) == "Project Gutenberg header and Appendix A")
        let long = Book(id: "b3", title: "Long", author: "A", sections: (1...30).map {
            ChapterStatesTests.section("s\($0)", "Chapter \($0)", "C\($0)")
        })
        let odd = long.sections.filter { Int($0.id.dropFirst())! % 2 == 1 }
        #expect(RenderScopeModel.describe(odd) == "Chapters 1, 3, 5, 7 +11 more")
    }

    @Test func theListPutsLeftOutSectionsLast() {
        let model = RenderScopeModel(book: Self.book)
        let list = model.list(search: "")
        #expect(list.included.map(\.id) == ["s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11"])
        #expect(list.leftOut.map(\.id) == ["s1", "s12", "s13"])
        #expect(model.list(search: "snow").included.map(\.id) == ["s5", "s6"])
        #expect(model.list(search: "gutenberg").leftOut.map(\.id) == ["s1", "s13"])
        #expect(RenderScopeModel.showsSearch(sectionCount: 12) == false)
        #expect(RenderScopeModel.showsSearch(sectionCount: 13))
    }
}
