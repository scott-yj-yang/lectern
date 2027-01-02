import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// What you meet on the Read page beside the text itself: the theme that goes with the Mac, one look for all books and the way
/// back, the toolbar that fades, the contents by keyboard, what a greyed choice says.
@Suite("How Read looks")
@MainActor
struct ReadLookTests {
    private static let bookID = PreviewData.bookID
    private static let size = CGSize(width: 1000, height: 556)

    /// The Read page of the demo's book, chapter 3, in a window nobody sees.
    private func page(width: CGFloat = 1000, app: ColorScheme = .light,
                      _ change: (AppState) async throws -> Void = { _ in }) async throws -> (state: AppState, tree: AccessibilityTree) {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        try await change(state)
        let book = state.selectedBook ?? PreviewData.book
        let view = ReaderView(book: book).environment(state).environment(\.colorScheme, app).frame(height: Self.size.height)
        return (state, AccessibilityTree(view, width: width, height: Self.size.height))
    }

    private func menu(_ state: AppState, pageSize: CGSize = Self.size) throws -> AccessibilityTree {
        let book = try #require(state.selectedBook), section = try #require(state.readerSection(of: book))
        let menu = ReaderAppearancePopover(book: book, document: state.readerDocument(bookID: book.id, sectionID: section.id), maxHeight: 2000,
                                           pageSize: pageSize)
        return AccessibilityTree(menu.environment(state), width: 340, height: 2000)
    }

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    private func play(_ sectionID: String, on state: AppState) async throws {
        await state.loadReader(bookID: Self.bookID, sectionID: sectionID)
        await state.playReader(try #require(state.readerDocument(bookID: Self.bookID, sectionID: sectionID)), at: 20)
    }

    // MARK: The theme that goes with the Mac

    /// It is the first of them, chosen until another one is, and the way back to it changes nothing else.
    @Test func theThemeCanGoWithTheMacAgain() async throws {
        let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.textSize, $0.highlight) = (22, .box) } }
        let menu = try menu(state), look = state.readerPlace(bookID: Self.bookID)
        let auto = try #require(await menu.find("Auto"))
        #expect(AccessibilityTree.isSelected(auto) && AccessibilityTree.frame(auto).height >= 28)
        #expect(ReaderTheme.allCases.allSatisfy { menu.element($0.rawValue).map(AccessibilityTree.isSelected) == false })
        let white = try #require(menu.element("White"))
        #expect(AccessibilityTree.frame(auto).maxX <= AccessibilityTree.frame(white).minX)

        press(white)
        #expect(state.readerPlace(bookID: Self.bookID).theme == .white)
        #expect(await eventually { menu.element("Auto").map(AccessibilityTree.isSelected) == false && menu.element("White").map(AccessibilityTree.isSelected) == true })
        press(try #require(menu.element("Auto")))
        #expect(state.readerPlace(bookID: Self.bookID) == look)
        #expect(await eventually { menu.element("Auto").map(AccessibilityTree.isSelected) == true && menu.says("your Mac's light or dark") })
        // And so for a book opened for the first time.
        #expect(state.readerPlace(bookID: "another").theme == nil)
    }

    /// A theme picked before there was this choice stays, White too, and a look that never named one goes with the Mac.
    @Test func oldLooksKeepTheThemeTheyHave() throws {
        func theme(_ json: String, _ app: ColorScheme) throws -> ReaderTheme {
            ReaderLook(try JSONDecoder().decode(ReaderPlace.self, from: Data(json.utf8)), appScheme: app).theme
        }
        for (app, usual) in [(ColorScheme.light, ReaderTheme.white), (.dark, .night)] {
            #expect(try theme(#"{"theme":"White","textSize":17}"#, app) == .white)
            #expect(try theme(#"{"theme":"Light"}"#, app) == .white)
            #expect(try theme(#"{"theme":"Sepia"}"#, app) == .sepia)
            #expect(try theme(#"{"textSize":20,"highlight":"box"}"#, app) == usual)
        }
    }

    // MARK: One look for all books, and the way back

    /// The menu says beforehand how many looks go, and offers them back for a while, also when it was closed and opened again.
    /// What you did in a book meanwhile stays: the chapter you went to, another look you gave it.
    @Test func aLookForAllBooksCanBeTakenBack() async throws {
        let ids = PreviewData.books.map(\.id).filter { $0 != Self.bookID }
        let (state, _) = try await page { state in
            state.changeReaderPlace(bookID: ids[0]) { ($0.sectionID, $0.theme, $0.highlight, $0.liveVoice) = ("s02", .sepia, .box, "v_1") }
            state.changeReaderPlace(bookID: ids[1]) { ($0.textSize, $0.view) = (24, .original) }
            state.changeReaderPlace(bookID: ids[2]) { ($0.theme, $0.advance) = (.grey, .pagesSlide) }
            state.changeReaderPlace(bookID: Self.bookID) { ($0.theme, $0.tint) = (.black, .pink) }
        }
        let before = ids.prefix(3).map { state.readerPlace(bookID: $0) }, menu = try menu(state)
        #expect(await eventually { menu.says("3 other books have their own look") })
        #expect(menu.element("Undo") == nil)
        press(try #require(menu.element("Use for all books")))
        #expect(await menu.find("Undo") != nil)
        #expect(menu.says("Used for all books") && !menu.says("have their own look"))
        #expect(ids.allSatisfy { state.readerPlace(bookID: $0).theme == .black })

        state.changeReaderPlace(bookID: ids[0]) { $0.sectionID = "s03" }
        state.changeReaderPlace(bookID: ids[2]) { $0.theme = .white }
        let again = try self.menu(state)
        let undo = try #require(await again.find("Undo"))
        #expect(AccessibilityTree.frame(undo).height >= 28)
        press(undo)
        var first = before[0]
        first.sectionID = "s03"
        #expect(state.readerPlace(bookID: ids[0]) == first && state.readerPlace(bookID: ids[1]) == before[1])
        #expect(state.readerPlace(bookID: ids[2]).theme == .white, "its own look since")
        #expect(state.readerPlace(bookID: Self.bookID).theme == .black)
        for id in ids.prefix(3) { #expect(state.readerMemory.place(bookID: id) == state.readerPlace(bookID: id)) }
        #expect(await eventually { again.element("Undo") == nil && again.says("3 other books have their own look") })
    }

    /// Undo is offered for a while only.
    @Test func theLooksCanBeHadBackForAWhile() async throws {
        let state = PreviewData.appState(tab: .read), other = PreviewData.books[1].id
        state.changeReaderPlace(bookID: other) { $0.theme = .sepia }
        state.changeReaderPlace(bookID: Self.bookID) { $0.theme = .black }
        state.useReaderLookForAllBooks(of: Self.bookID, undo: .milliseconds(50))
        #expect(state.readerLooksBefore != nil)
        #expect(await eventually { state.readerLooksBefore == nil })
        state.takeBackReaderLooks()
        #expect(state.readerPlace(bookID: other).theme == .black)
        #expect(AppState.undoesLooksFor >= .seconds(60))
    }

    /// As stored on the Mac: also for books that aren't open, and for new ones.
    @Test func theStoredLooksComeBackExactly() {
        withTestDefaults { defaults in
            let memory = ReaderMemory(defaults: defaults)
            let a = ReaderPlace(sectionID: "s02", view: .original, theme: .white, liveVoice: "v_1", highlight: .box)
            let b = ReaderPlace(sectionID: "s07", textSize: 24, chineseFont: .kaiti, advance: .pagesSlide, columns: .one)
            memory.save(ReaderPlace(theme: .sepia), bookID: "c")
            memory.save(a, bookID: "a")
            memory.save(b, bookID: "b")   // the last one: new books look like it
            let state = AppState(preview: true, readerMemory: memory)
            state.useReaderLookForAllBooks(of: "c")
            #expect(ReaderMemory(defaults: defaults).place(bookID: "new").theme == .sepia)
            state.changeReaderPlace(bookID: "opened since") { $0.sectionID = "s01" }
            state.takeBackReaderLooks()
            let again = ReaderMemory(defaults: defaults)
            #expect(again.place(bookID: "a") == a && again.place(bookID: "b") == b && again.place(bookID: "c") == ReaderPlace(theme: .sepia))
            #expect(again.place(bookID: "new") == b.look && again.place(bookID: "opened since").look == b.look)
        }
    }

    /// Nothing to replace: the button is off, and the line says why.
    @Test func whereEveryBookHasTheLookThereIsNothingToGive() async throws {
        let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.theme = .paper } }
        let menu = try menu(state)
        #expect(await eventually { menu.says("All your books have this look") })
        #expect(!AccessibilityTree.isEnabled(try #require(menu.element("Use for all books"))))
        state.changeReaderPlace(bookID: PreviewData.books[1].id) { $0.theme = .grey }
        #expect(await eventually { menu.says("1 other book has its own look") })
        #expect(AccessibilityTree.isEnabled(try #require(menu.element("Use for all books"))))
    }
}
