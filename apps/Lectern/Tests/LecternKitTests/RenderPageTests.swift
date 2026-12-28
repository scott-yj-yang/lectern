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

    /// Listening changes nothing: ▶ on the card, on a take in the editor and in Add to Queue leaves Tune as it was.
    @Test func listeningLeavesTuneAlone() async throws {
        let take = try #require(state.takes(for: book.id).first { $0.number == 4 })
        state.useForWholeBook(take)
        let mine = Passage(sectionId: "s03", start: 2, end: 3, title: "My own choice", words: 40)
        state.passages[book.id] = mine
        state.selectedTakeID = nil
        let page = page()
        press(try #require(await page.find("Play \(take.displayName)")))
        #expect(await eventually { state.player.takeID == take.id })
        #expect(state.passages[book.id] == mine && state.selectedTakeID == nil)
        let other = try #require(state.takes(for: book.id).first { $0.number == 6 })
        let editor = editor(Used(), BookStyle(source: .take(id: take.id), settings: take.settings))
        press(try #require(await editor.find("Play \(other.displayName)")))
        #expect(await eventually { state.player.takeID == other.id })
        #expect(state.passages[book.id] == mine && state.selectedTakeID == nil)
        await state.toggleTake(take)   // in Tune the take one plays is the one shown
        #expect(state.passages[book.id] == take.passage && state.selectedTakeID == take.id)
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

    /// A search belongs to its book: a short one has no field to clear another's with, and a long one doesn't show it.
    @Test(.typing) func aSearchStaysWithItsBook() async throws {
        func book(_ id: String, _ count: Int) -> Book {
            Book(id: id, title: id, author: "", sections: (1...count).map {
                RenderPlanTests.section("s\($0)", "Chapter \($0)", "Part \($0)", .chapter, words: 1_000)
            }, output: OutputInfo())
        }
        let long = book("long", 14), short = book("short", 3), other = book("other", 14)
        func list(_ book: Book) -> some View { ChapterPicker(book: book).environment(state) }
        let window = TypingWindow(list(long))
        #expect(await window.edit())
        window.type("nothing")
        window.leave()
        let none = "No chapter matches"
        let again = AccessibilityTree(list(long), height: 700)
        #expect(await eventually { again.says(none) })
        for book in [short, other] {
            let page = AccessibilityTree(list(book), height: 700)
            #expect(await eventually { page.says("Part 2") || page.says(none) })
            #expect(!page.says(none), "\(book.id)")
        }
    }

    /// The service is gone: no hour is promised beside the line that says so.
    @Test func withoutTheServiceNoTimeIsGiven() async throws {
        let books = [PreviewData.walkBook.id]
        state.setBookStyle(.custom(.defaults(voice: "drama3-narrator")), bookID: books[0])
        state.queue = RenderQueue()
        state.jobs = [:]
        state.changeRenderSelection(for: book) { $0.selectAll() }
        let pages = [page(), AccessibilityTree(AddToQueueSheet(bookIDs: books).environment(state), width: 640, height: 500)]
        for page in pages { #expect(await eventually { page.says("Ready about") }) }
        state.connection = .unreachable("gone")
        for page in pages {
            #expect(await eventually { page.says(ConnectionCopy.serviceDownTitle(remote: false)) })
            #expect(!page.says("Ready about"))
        }
    }

    /// A render of the book started elsewhere: the page turns to its progress once the editor is closed.
    @Test func aRenderStartedElsewhereLeavesTheEditorOpen() async throws {
        let book = PreviewData.secondBook
        state.jobs = [:]
        state.renderPages = [:]
        let page = AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700)
        #expect(await eventually { page.says("What to render") })
        state.styleEdit = StyleEdit(bookID: book.id)
        var job = PreviewData.renderJob
        (job.id, job.bookId) = ("j_elsewhere", book.id)
        state.merge(job)
        #expect(await eventually { page.says("Set Up Another…") || page.says("Show Progress") })
        #expect(state.styleEdit == StyleEdit(bookID: book.id) && page.says("What to render"))
        state.styleEdit = nil
        #expect(await page.find("Set Up Another…") != nil)
    }

    // MARK: Add to Queue

    /// The row that holds the button back may be out of sight: the reason stands above the button.
    @Test func addToQueueSaysWhatItWaitsFor() async throws {
        let books = PreviewData.books.map(\.id), other = PreviewData.steepBook, walk = PreviewData.walkBook
        for id in books { state.setBookStyle(.custom(.defaults(voice: "drama3-narrator")), bookID: id) }
        let sheet = AccessibilityTree(AddToQueueSheet(bookIDs: books).environment(state), width: 640, height: 700)
        #expect(await sheet.find("Change how \(other.title) will sound") != nil)
        #expect(!sheet.says("Choose a voice for"))
        state.setBookStyle(.custom(.defaults(voice: "drama3-gone")), bookID: other.id)
        #expect(await eventually(within: 5) { sheet.says("Choose a voice for \(other.title).") })
        #expect(!sheet.says("Couldn't read the style of"))
        let unread = PreviewData.unreadStyleState()
        let waiting = AccessibilityTree(AddToQueueSheet(bookIDs: [walk.id]).environment(unread), width: 640, height: 500)
        #expect(await eventually(within: 5) { waiting.says("Couldn't read the style of \(walk.title).") })
    }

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

    /// The style is the last render's: your own settings from before are one click away, and used only then.
    @Test func yourEarlierSettingsAreOffered() async throws {
        let used = Used()
        var earlier = StyleSettings.defaults(voice: "drama3-2008")
        earlier.direction = "typed earlier"
        let style = BookStyle(source: .lastRender(jobID: "j"), settings: .defaults(voice: "drama3-narrator"))
        let editor = AccessibilityTree(StyleEditor(book: book, draft: StyleDraft(style: style, custom: style.settings, kept: earlier)) { draft, _ in
            used.all.append(draft.result(takes: []))
        }.environment(state), width: 560, height: 540)
        let use = try #require(await editor.find("Use This Style"))
        press(use)
        press(try #require(await eventually(within: 5) { editor.element("Use your own settings from before") != nil }
            ? editor.element("Use your own settings from before") : nil))
        press(use)
        #expect(used.all == [nil, .custom(earlier)])
        #expect(await eventually { editor.element("Use your own settings from before") == nil })
    }

    @Test func takesThatCouldNotBeReadAreNotWaitedFor() async throws {
        let unread = PreviewData.unreadStyleState(), book = PreviewData.walkBook
        func takes(_ state: AppState) -> AccessibilityTree {
            var draft = StyleDraft(style: BookStyle(source: .standard, settings: .defaults(voice: "drama3-narrator")),
                                   custom: .defaults(voice: "drama3-narrator"))
            draft.kind = .take
            return AccessibilityTree(StyleEditor(book: book, draft: draft) { _, _ in }.environment(state), width: 560, height: 540)
        }
        let failed = takes(unread)
        #expect(await eventually(within: 5) { failed.says("Couldn't read this book's takes.") })
        #expect(!failed.says("Reading this book's takes…"))
        unread.failedReads = [:]
        #expect(await eventually(within: 5) { failed.says("Reading this book's takes…") })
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
