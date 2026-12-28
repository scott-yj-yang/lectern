import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Render page and the style editor as one uses them.
@Suite("The Render page")
@MainActor
struct RenderPageTests {
    private let state = PreviewData.appState(tab: .render)
    private let book = PreviewData.book

    init() { state.setRenderPage(.setup, bookID: book.id) }

    private func page() -> AccessibilityTree { AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700) }

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    @Test func aCardChoosesItsChapters() async throws {
        let page = page(), model = RenderScopeModel(book: book)
        press(try #require(await page.find("Need attention")))
        #expect(state.renderSelection(for: book).ordered == model.attentionIDs)
        let choose = try #require(await page.find("Choose chapters"))
        press(choose)
        #expect(state.renderSelection(for: book).ordered == model.attentionIDs)   // what was ticked stays to start from
        #expect(await eventually { AccessibilityTree.isSelected(choose) })
        #expect(AccessibilityTree.value(choose) == RenderScopeModel.detail(book.sections.filter { model.attentionIDs.contains($0.id) }))
    }

    @Test func aRowTicksItsChapterAndPlaysIt() async throws {
        let page = page()
        let rendered = try #require(book.sections.first { ChapterState($0) == .rendered })
        let summary = ChapterStateText.summary(rendered, state: .rendered, now: state.now)
        let row = try #require(await page.find("\(rendered.displayTitle). \(summary)"))
        #expect(AccessibilityTree.value(row) == "Not ticked")
        press(row)
        #expect(state.renderSelection(for: book).contains(rendered.id) && state.renderChoosing.contains(book.id))
        #expect(await eventually { AccessibilityTree.value(row) == "Ticked" })
        // Out of sight, but there: how it was rendered, and ▶.
        #expect(await page.find("About \(rendered.displayTitle)") != nil)
        press(try #require(await page.find("Play \(rendered.displayTitle)")))
        #expect(await eventually { state.player.item == .chapter(bookID: book.id, sectionID: rendered.id) })
    }

    @Test func aChapterInARenderCantBeTicked() async throws {
        let locked = try #require(book.sections.first { ChapterState($0).isLocked })
        let page = page()
        let start = "\(locked.displayTitle). "
        let row = try #require(await page.first(where: { $0.hasPrefix(start) }))
        #expect(!AccessibilityTree.isEnabled(row) && AccessibilityTree.value(row) == "In a render")
    }

    @Test func theCardPlaysItsTakeAndOpensTheEditor() async throws {
        let take = try #require(state.takes(for: book.id).first { $0.number == 4 })
        state.useForWholeBook(take)
        let page = page()
        press(try #require(await page.find("Play \(take.displayName)")))
        #expect(await page.find("Pause \(take.displayName)") != nil)
        #expect(state.player.takeID == take.id)
        press(try #require(await page.find("Change how it will sound")))
        #expect(state.styleEdit == StyleEdit(bookID: book.id))
    }

    /// Also with nothing ticked: the voice comes first.
    @Test func aVoiceThatIsGoneIsTheButtonsBusiness() async throws {
        var settings = state.bookStyle(book.id).settings
        settings.voice = "drama3-gone"
        state.setBookStyle(.custom(settings), bookID: book.id)
        state.changeRenderSelection(for: book) { $0.selectNone() }
        let page = page()
        let button = try #require(await page.find("Choose a voice"))
        #expect(page.element("Add to Queue", "Render Now") == nil && AccessibilityTree.isEnabled(button))
        press(button)
        #expect(state.styleEdit == StyleEdit(bookID: book.id, choosingVoice: true))
    }

    @Test func aStyleBeingReadHoldsTheButton() async throws {
        let unread = PreviewData.unreadStyleState()
        let book = try #require(unread.selectedBook)
        let page = AccessibilityTree(RenderView(book: book).environment(unread), width: 1000, height: 700)
        let button = try #require(await page.find("Add to Queue", "Render Now"))
        #expect(!AccessibilityTree.isEnabled(button))
        #expect(page.element("Change how it will sound") == nil)
    }

    // MARK: Add to Queue

    @Test func aBookWhoseVoiceIsGoneHoldsBackAddToQueue() async throws {
        let sheet = AccessibilityTree(AddToQueueSheet(bookIDs: [book.id, PreviewData.secondBook.id]).environment(state), width: 640, height: 500)
        let add = try #require(await sheet.find("Add to Queue"))
        #expect(await sheet.find("Change how \(book.title) will sound") != nil && AccessibilityTree.isEnabled(add))
        var settings = state.bookStyle(book.id).settings
        settings.voice = "drama3-gone"
        state.setBookStyle(.custom(settings), bookID: book.id)
        #expect(await sheet.find("Choose a voice for \(book.title)") != nil)
        #expect(await eventually { !AccessibilityTree.isEnabled(add) })
    }

    // MARK: The editor

    private final class Used { var all: [BookStyle?] = [] }

    private func editor(_ used: Used, _ style: BookStyle) -> AccessibilityTree {
        let takes = state.takes(for: book.id)
        let draft = StyleDraft(style: style, custom: .defaults(voice: "drama3-narrator"))
        return AccessibilityTree(StyleEditor(book: book, draft: draft) { draft, _ in used.all.append(draft.result(takes: takes)) }
            .environment(state), width: 560, height: 540)
    }

    @Test func theEditorHandsBackTheTakeChosen() async throws {
        let used = Used(), takes = state.takes(for: book.id)
        let four = try #require(takes.first { $0.number == 4 }), six = try #require(takes.first { $0.number == 6 })
        let editor = editor(used, BookStyle(source: .take(id: four.id), settings: four.settings))
        let use = try #require(await editor.find("Use This Style"))
        press(use)   // as it was
        press(try #require(await editor.find("\(six.displayName), take 6")))
        press(use)
        #expect(used.all == [nil, BookStyle(source: .take(id: six.id), settings: six.settings)])
    }

    @Test func aLevelsCardSetsTheNumber() async throws {
        let used = Used()
        let style = BookStyle(source: .standard, settings: .defaults(voice: "drama3-narrator"))
        let editor = editor(used, style)
        press(try #require(await editor.find("Slightly lively")))
        press(try #require(await editor.find("Use This Style")))
        var lively = style.settings
        lively.expressiveness = 75
        #expect(used.all == [.custom(lively)])
        press(try #require(await editor.find("Cancel")))
        #expect(used.all.count == 1)
    }
}
