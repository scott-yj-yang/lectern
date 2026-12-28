import Foundation
import Testing
@testable import LecternKit

/// The Render page's chapter picker (render queue round): what state each section is in, the
/// filter chips and their counts, search, grouping, quick selections, ranges and the keyboard.
@Suite("Chapter picker")
struct ChapterStatesTests {

    static func section(_ id: String, _ label: String, _ title: String, _ kind: SectionKind = .chapter, words: Int = 1_000,
                        include: Bool = true, rendered: RenderedChapter? = nil, state: SectionRenderState? = nil) -> BookSection {
        BookSection(id: id, index: Int(id.dropFirst())!, label: label, title: title, kind: kind, include: include,
                    reason: include ? nil : "front matter", words: words, estAudioS: Double(words) * 0.39,
                    rendered: rendered, renderState: state)
    }

    static func file(_ failed: Int = 0, issues: [UnitIssue] = [], settings: StyleSettings? = nil) -> RenderedChapter {
        RenderedChapter(file: "/out/x.m4a", durationS: 522, finishedAt: 1_796_391_660, jobId: "j_old", failedUnits: failed,
                        issues: issues, settings: settings)
    }

    static let lively = StyleSettings(voice: "drama3-narrator", expressiveness: 55, direction: "", advanced: AdvancedSettings())

    /// Front matter, 8 chapters in every state, two appendices and the license.
    static let book = Book(id: "b", title: "The Yosemite", author: "John Muir", sections: [
        section("s1", "", "Project Gutenberg header", .front, include: false),
        section("s2", "", "Preface", .other),
        section("s3", "Chapter 1", "The Approach to the Valley", rendered: file(settings: lively)),
        section("s4", "Chapter 2", "Winter Storms", rendered: file(2, issues: [UnitIssue(unit: "s04.p004", problem: "words missing at the end", wer: 0.31),
                                                                            UnitIssue(unit: "s04.p011", problem: nil, wer: 0.18)])),
        section("s5", "Chapter 3", "Snow-Storms", state: SectionRenderState(state: .rendering, jobId: "j1", progress: 0.22, position: 1)),
        section("s6", "Chapter 4", "Snow Banners", state: SectionRenderState(state: .queued, jobId: "j1", position: 1)),
        section("s7", "Chapter 5", "The Big Trees", rendered: file(), state: SectionRenderState(state: .queued, jobId: "j3", position: 3)),
        section("s8", "Chapter 6", "Flowering Plants", state: SectionRenderState(state: .paused, jobId: "j4", progress: 0.1, position: 4)),
        section("s9", "Chapter 7", "The Water-Ouzel", state: SectionRenderState(state: .failed, jobId: "j0", progress: 0.35, message: "Drama 3 ran out of memory")),
        section("s10", "Chapter 8", "The Wild Sheep"),
        section("s11", "Appendix A", "Legislation", .appendix),
        section("s12", "Appendix B", "Table of Distances", .appendix, include: false),
        section("s13", "", "Project Gutenberg License", .back, include: false),
    ])

    static func s(_ id: String) -> BookSection { book.sections.first { $0.id == id }! }

    // MARK: States

    @Test func everySectionGetsOneState() {
        #expect(ChapterState(Self.s("s1")) == .excluded)
        #expect(ChapterState(Self.s("s2")) == .notRendered)
        #expect(ChapterState(Self.s("s3")) == .rendered)
        #expect(ChapterState(Self.s("s4")) == .renderedWithIssues(failed: 2))
        #expect(ChapterState(Self.s("s5")) == .rendering(progress: 0.22))
        #expect(ChapterState(Self.s("s6")) == .queued(position: 1))
        #expect(ChapterState(Self.s("s7")) == .queued(position: 3))  // a re-render queued: the queue wins
        #expect(ChapterState(Self.s("s8")) == .paused(progress: 0.1))
        #expect(ChapterState(Self.s("s9")) == .failed(message: "Drama 3 ran out of memory"))
        #expect(ChapterState(Self.s("s10")) == .notRendered)
    }

    @Test func attentionAndLocking() {
        #expect(ChapterState(Self.s("s4")).needsAttention)
        #expect(ChapterState(Self.s("s9")).needsAttention)
        #expect(!ChapterState(Self.s("s3")).needsAttention)
        #expect(!ChapterState(Self.s("s10")).needsAttention)  // not rendered yet is "to do"
        for id in ["s5", "s6", "s7", "s8"] { #expect(ChapterState(Self.s(id)).isLocked, "\(id)") }
        for id in ["s1", "s3", "s4", "s9", "s10"] { #expect(!ChapterState(Self.s(id)).isLocked, "\(id)") }
    }

    /// A state this app doesn't know is ignored (the section reads as if it had none).
    @Test func unknownRenderStateIsIgnored() {
        let odd = Self.section("s20", "Chapter 9", "X", state: SectionRenderState(state: .unknown, jobId: "j"))
        #expect(ChapterState(odd) == .notRendered)
        let excludedButQueued = Self.section("s21", "", "Header", .front, include: false,
                                             state: SectionRenderState(state: .queued, jobId: "j", position: 2))
        #expect(ChapterState(excludedButQueued) == .queued(position: 2))
    }

    /// A rendered chapter whose file was deleted or moved needs attention; it can be rendered again.
    @Test func aChapterWhoseFileIsGoneNeedsAttention() {
        let gone = Self.section("s20", "Chapter 9", "The South Dome",
                                state: SectionRenderState(state: .missing, jobId: "j0", progress: 1,
                                                          message: "The chapter file is gone: 09 - The South Dome.m4a"))
        let state = ChapterState(gone)
        #expect(state == .fileMissing(message: "The chapter file is gone: 09 - The South Dome.m4a"))
        #expect(state.needsAttention && !state.isLocked && !state.isInProgress)
        #expect(state.title == "File missing")
        #expect(ChapterStateText.detail(gone) == "The chapter file is gone: 09 - The South Dome.m4a")
        #expect(ChapterFilter.attention.includes(gone) && ChapterFilter.toDo.includes(gone))
        #expect(!ChapterFilter.rendered.includes(gone))
        // Excluded on the Chapters tab: the file being gone doesn't matter.
        var excluded = gone
        excluded.include = false
        #expect(ChapterState(excluded) == .excluded)
    }

    @Test func titlesSayWhatIsGoingOn() {
        #expect(ChapterState.rendering(progress: 0.22).title == "Rendering 22%")
        #expect(ChapterState.queued(position: 1).title == "Queued · this render")
        #expect(ChapterState.queued(position: 3).title == "Queued #3")
        #expect(ChapterState.queued(position: nil).title == "Queued")
        #expect(ChapterState.paused(progress: 0).title == "Paused")
        #expect(ChapterState.failed(message: "x").title == "Last render failed")
        #expect(ChapterState.renderedWithIssues(failed: 1).title == "1 paragraph failed")
        #expect(ChapterState.renderedWithIssues(failed: 2).title == "2 paragraphs failed")
        #expect(ChapterState.rendered.title == "Rendered")
        #expect(ChapterState.notRendered.title == "Not rendered")
        #expect(ChapterState.excluded.title == "Excluded")
    }

    @Test func renderedDetailSaysStyleAndWhen() {
        let now = Date(timeIntervalSince1970: 1_796_391_660 + 600)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        let detail = ChapterStateText.detail(Self.s("s3"), now: now, calendar: cal, locale: locale)
        // The length has its own column; the detail says the style and when.
        #expect(detail == "Natural, 55 · Today 13:41")
        // No style known (older services): when.
        #expect(ChapterStateText.detail(Self.s("s4"), now: now, calendar: cal, locale: locale) == "Today 13:41")
        #expect(ChapterStateText.detail(Self.s("s9"), now: now, calendar: cal, locale: locale) == "Drama 3 ran out of memory")
        #expect(ChapterStateText.detail(Self.s("s10"), now: now, calendar: cal, locale: locale) == nil)
    }

    /// The list has room for a word or two; the tooltip and VoiceOver say the rest.
    @Test func theListSaysTheStateInAWord() {
        let words = ["s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s12"].map {
            ChapterStateText.word(ChapterState(Self.s($0)), reason: Self.s($0).reason)
        }
        #expect(words == ["Not rendered", "Rendered", "2 to check", "Rendering 22%", "Queued", "Queued", "Paused", "Failed", "Front matter"])
        #expect(ChapterStateText.word(.excluded) == "Left out")
        #expect(ChapterStateText.word(.fileMissing(message: nil)) == "File missing")
    }

    @Test func aRowsTooltipSaysAllOfIt() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func summary(_ id: String) -> String {
            ChapterStateText.summary(Self.s(id), state: ChapterState(Self.s(id)), now: Date(timeIntervalSince1970: 1_796_391_660 + 600),
                                     calendar: cal, locale: Locale(identifier: "en_GB"))
        }
        #expect(summary("s3") == "Rendered, 8.7 min. Natural, 55 · Today 13:41")
        #expect(summary("s10") == "Not rendered, about 7 min")
        #expect(summary("s9") == "Last render failed, about 7 min. Drama 3 ran out of memory")
        #expect(summary("s5") == "Rendering 22%, about 7 min. It is in a render already")
        #expect(summary("s12") == "Left out on the Chapters tab, about 7 min. Front matter")
    }

    @Test func issuesReadAsParagraphs() {
        let lines = ChapterStateText.issueLines(Self.s("s4").rendered!.issues)
        #expect(lines == ["¶ 5 · words missing at the end · 31% word errors", "¶ 12 · 18% word errors"])
        #expect(ChapterStateText.paragraph(of: "s04.p000") == "¶ 1")
        #expect(ChapterStateText.paragraph(of: "weird") == "weird")
    }

    // MARK: Filters

    @Test func filterCountsOverlapWhereTheyShould() {
        let model = ChapterPickerModel(book: Self.book)
        #expect(model.count(.all) == 13)
        // Included, no file, not in an unfinished render: s2, s9 (failed), s10, s11.
        #expect(model.count(.toDo) == 4)
        #expect(model.count(.attention) == 2)
        #expect(model.count(.rendered) == 3)  // s3, s4 and s7 (being rendered again)
        #expect(model.count(.inProgress) == 4)
        #expect(model.count(.excluded) == 3)
        #expect(model.visible(filter: .attention, search: "").map(\.id) == ["s4", "s9"])
        #expect(model.visible(filter: .inProgress, search: "").map(\.id) == ["s5", "s6", "s7", "s8"])
    }

    @Test func searchMatchesTitleOrNumber() {
        let model = ChapterPickerModel(book: Self.book)
        #expect(model.visible(filter: .all, search: "snow").map(\.id) == ["s5", "s6"])
        #expect(model.visible(filter: .all, search: "7").map(\.id) == ["s9"])
        #expect(model.visible(filter: .all, search: " b ").map(\.id).contains("s12"))  // Appendix B by number
        #expect(model.visible(filter: .all, search: "appendix").map(\.id) == ["s11", "s12"])
        #expect(model.visible(filter: .toDo, search: "sheep").map(\.id) == ["s10"])
        #expect(model.visible(filter: .all, search: "").count == 13)
    }

    // MARK: Groups

    @Test func groupsFollowTheBooksShape() {
        let groups = ChapterGrouping.groups(Self.book.sections, in: Self.book.sections)
        #expect(groups.map(\.kind) == [.front, .chapters, .back])
        #expect(groups[0].sections.map(\.id) == ["s1", "s2"])
        #expect(groups[1].sections.map(\.id) == ["s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10"])
        #expect(groups[2].sections.map(\.id) == ["s11", "s12", "s13"])
        // Filtered lists keep each section's group; empty groups disappear.
        let attention = ChapterGrouping.groups([Self.s("s4")], in: Self.book.sections)
        #expect(attention.map(\.kind) == [.chapters])
    }

    @Test func booksWithoutChaptersGroupByKind() {
        let sections = [Self.section("s1", "", "Cover", .front), Self.section("s2", "", "Essay", .other),
                        Self.section("s3", "Appendix A", "Notes", .appendix), Self.section("s4", "", "Licence", .back)]
        let groups = ChapterGrouping.groups(sections, in: sections)
        #expect(groups.map(\.kind) == [.front, .chapters, .back])
        #expect(groups.map { $0.sections.map(\.id) } == [["s1"], ["s2"], ["s3", "s4"]])
    }

    // MARK: Quick selections and ranges

    @Test func quickSelectionsSkipLockedSections() {
        let model = ChapterPickerModel(book: Self.book)
        #expect(model.toDoIDs == ["s2", "s9", "s10", "s11"])
        #expect(model.attentionIDs == ["s4", "s9"])
        #expect(model.lockedIDs == ["s5", "s6", "s7", "s8"])
    }

    @Test func lockedSectionsCannotBeSelected() {
        let model = ChapterPickerModel(book: Self.book)
        var sel = SectionSelection(order: Self.book.sections.map(\.id), selected: ["s3", "s5"], locked: model.lockedIDs)
        #expect(sel.ordered == ["s3"])
        sel.click("s6", .plain)
        #expect(!sel.contains("s6"))
        sel.selectAll()
        #expect(sel.count == 9)
        #expect(sel.ordered.allSatisfy { !model.lockedIDs.contains($0) })
        sel.selectNone()
        sel.click("s4", .plain)
        sel.click("s10", .shift)  // the range passes over s5–s8: they stay out
        #expect(sel.ordered == ["s4", "s9", "s10"])
        sel.invert()
        #expect(sel.ordered == ["s1", "s2", "s3", "s11", "s12", "s13"])
        sel.select(["s5", "s9", "s10"])
        #expect(sel.ordered == ["s9", "s10"])
        sel.add(["s2", "s6"])
        #expect(sel.ordered == ["s2", "s9", "s10"])
    }

    @Test func defaultSelectionIsTheToDoList() {
        let sel = SectionSelection.defaults(for: Self.book)
        #expect(sel.ordered == ["s2", "s9", "s10", "s11"])
        #expect(sel.locked == ["s5", "s6", "s7", "s8"])
    }

    /// A render queued after you chose sections locks them; the stored choice drops them.
    @Test func lockingLaterDropsTheLockedChoices() {
        var sel = SectionSelection(order: ["a", "b", "c"], selected: ["a", "b"])
        sel = sel.locking(["b"])
        #expect(sel.ordered == ["a"])
        #expect(sel.locked == ["b"])
    }

    // MARK: Keyboard

    @Test func arrowsMoveThroughTheVisibleRows() {
        let ids = ["s2", "s3", "s4"]
        #expect(ChapterPickerModel.move(from: nil, by: 1, in: ids) == "s2")
        #expect(ChapterPickerModel.move(from: nil, by: -1, in: ids) == "s4")
        #expect(ChapterPickerModel.move(from: "s2", by: 1, in: ids) == "s3")
        #expect(ChapterPickerModel.move(from: "s4", by: 1, in: ids) == "s4")
        #expect(ChapterPickerModel.move(from: "s2", by: -1, in: ids) == "s2")
        #expect(ChapterPickerModel.move(from: "gone", by: 1, in: ids) == "s2")
        #expect(ChapterPickerModel.move(from: "s3", by: 1, in: []) == nil)
    }
}
