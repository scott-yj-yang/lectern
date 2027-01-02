import Foundation
import Testing
@testable import LecternKit

/// The Render page (round 2): choosing sections (click, ⇧-click range, ⌘-click, bulk buttons),
/// the default selection, and the summary of what Start will do.
@Suite("Render page")
struct RenderPlanTests {

    static func section(_ id: String, _ label: String, _ title: String, _ kind: SectionKind, words: Int,
                        include: Bool = true, rendered: Double? = nil) -> BookSection {
        BookSection(id: id, index: Int(id.dropFirst())!, label: label, title: title, kind: kind, include: include,
                    reason: include ? nil : "front matter", words: words, estAudioS: Double(words) / 117 * 60,
                    rendered: rendered.map { RenderedChapter(file: "/out/\(id).m4a", durationS: $0, finishedAt: 1) })
    }

    static let book = Book(id: "b", title: "The Yosemite", author: "John Muir", sections: [
        section("s1", "", "Project Gutenberg header", .front, words: 318, include: false),
        section("s2", "Chapter 1", "The Approach to the Valley", .chapter, words: 10_936, rendered: 4_262),
        section("s3", "Chapter 2", "Winter Storms and Spring Floods", .chapter, words: 2_181),
        section("s4", "Chapter 3", "Snow-Storms", .chapter, words: 1_878, rendered: 729),
        section("s5", "Appendix A", "Legislation", .appendix, words: 1_823),
        section("s6", "", "Project Gutenberg License", .back, words: 2_913, include: false),
    ], output: OutputInfo(folder: "/Users/scottyang/Audiobooks/John Muir – The Yosemite"))

    static var ids: [String] { book.sections.map(\.id) }

    // MARK: Defaults

    @Test func defaultSelectsIncludedSectionsNotYetRendered() {
        let sel = SectionSelection.defaults(for: Self.book)
        #expect(sel.ordered == ["s3", "s5"])
    }

    @Test func defaultWithNothingRenderedSelectsEveryIncludedSection() {
        var book = Self.book
        for i in book.sections.indices { book.sections[i].rendered = nil }
        #expect(SectionSelection.defaults(for: book).ordered == ["s2", "s3", "s4", "s5"])
    }

    /// Everything rendered: nothing is preselected (re-rendering is hours of work; you choose).
    @Test func defaultWithEverythingRenderedSelectsNothing() {
        var book = Self.book
        for i in book.sections.indices where book.sections[i].include {
            book.sections[i].rendered = RenderedChapter(file: "/x.m4a", durationS: 60, finishedAt: 1)
        }
        #expect(SectionSelection.defaults(for: book).ordered.isEmpty)
    }

    // MARK: Clicks

    @Test func clickTogglesShiftClickSelectsARangeCommandClickTogglesOne() {
        var sel = SectionSelection(order: Self.ids)
        sel.click("s2", .plain)
        #expect(sel.ordered == ["s2"])
        sel.click("s5", .shift)                       // s2…s5
        #expect(sel.ordered == ["s2", "s3", "s4", "s5"])
        sel.click("s4", .command)                     // one off
        #expect(sel.ordered == ["s2", "s3", "s5"])
        sel.click("s2", .plain)                       // plain click toggles too
        #expect(sel.ordered == ["s3", "s5"])
        sel.click("s1", .plain)
        sel.click("s3", .shift)                       // from the anchor s1 (selected) to s3
        #expect(sel.ordered == ["s1", "s2", "s3", "s5"])
    }

    /// ⇧-click from an unselected row clears the range: bulk unselect.
    @Test func shiftClickFromAnUnselectedRowClearsTheRange() {
        var sel = SectionSelection(order: Self.ids)
        sel.selectAll()
        sel.click("s2", .plain)                       // s2 off, anchor s2
        sel.click("s5", .shift)                       // s2…s5 off
        #expect(sel.ordered == ["s1", "s6"])
        sel.click("s1", .shift)                       // backwards from the same anchor
        #expect(sel.ordered == ["s6"])
    }

    @Test func shiftClickWithoutAnAnchorTogglesTheRow() {
        var sel = SectionSelection(order: Self.ids)
        sel.click("s4", .shift)
        #expect(sel.ordered == ["s4"])
        #expect(sel.anchor == "s4")
    }

    /// A range is what one sees between the two rows: not what the search hides, nor the closed group of those left out.
    @Test func aRangeCoversTheRowsShown() {
        var sel = SectionSelection(order: Self.ids)
        let shown = ["s2", "s4", "s6"]
        sel.click("s2", .plain, among: shown)
        sel.click("s6", .shift, among: shown)
        #expect(sel.ordered == shown)
        // The list has the left out ones at its end, whatever their place in the book.
        sel = SectionSelection(order: Self.ids)
        sel.click("s5", .plain, among: ["s2", "s3", "s4", "s5", "s1", "s6"])
        sel.click("s1", .shift, among: ["s2", "s3", "s4", "s5", "s1", "s6"])
        #expect(sel.ordered == ["s1", "s5"])
    }

    /// The row clicked last is out of sight: there is nothing to range from.
    @Test func aRangeDoesNotStartFromARowOutOfSight() {
        var sel = SectionSelection(order: Self.ids)
        sel.click("s2", .plain)
        sel.click("s5", .shift, among: ["s4", "s5"])
        #expect(sel.ordered == ["s2", "s5"] && sel.anchor == "s5")
    }

    @Test func unknownIdsAreIgnored() {
        var sel = SectionSelection(order: Self.ids, selected: ["s9", "s3"])
        #expect(sel.ordered == ["s3"])
        sel.click("s9", .plain)
        sel.click("s9", .shift)
        #expect(sel.ordered == ["s3"])
    }

    // MARK: Bulk buttons

    @Test func bulkButtons() {
        var sel = SectionSelection(order: Self.ids)
        sel.selectAll()
        #expect(sel.count == 6)
        sel.selectNone()
        #expect(sel.count == 0)
        sel.selectIncluded(in: Self.book)             // "Chapters only": what the Chapters tab includes
        #expect(sel.ordered == ["s2", "s3", "s4", "s5"])
        sel.invert()
        #expect(sel.ordered == ["s1", "s6"])
        sel.selectNotRendered(in: Self.book)
        #expect(sel.ordered == ["s3", "s5"])
    }

    /// A bulk button starts over: the next ⇧-click has no stale anchor to copy.
    @Test func bulkButtonsResetTheShiftClickAnchor() {
        var sel = SectionSelection(order: Self.ids)
        sel.click("s3", .plain)
        sel.selectNone()
        #expect(sel.anchor == nil)
        sel.click("s5", .shift)                       // toggles, like a plain click
        #expect(sel.ordered == ["s5"])
        for bulk: (inout SectionSelection) -> Void in [{ $0.selectAll() }, { $0.invert() },
                                                         { $0.selectIncluded(in: Self.book) }, { $0.selectNotRendered(in: Self.book) }] {
            sel.click("s2", .plain)
            bulk(&sel)
            #expect(sel.anchor == nil)
        }
    }

    @Test func orderFollowsTheBookNotTheClicks() {
        var sel = SectionSelection(order: Self.ids)
        for id in ["s5", "s1", "s3"] { sel.click(id, .command) }
        #expect(sel.ordered == ["s1", "s3", "s5"])
    }

    @Test func aChangedBookKeepsTheChoicesThatStillExist() {
        var sel = SectionSelection(order: Self.ids, selected: ["s2", "s5"])
        sel.click("s3", .plain)
        let rebuilt = sel.adapted(to: ["s2", "s3", "s4"])
        #expect(rebuilt.ordered == ["s2", "s3"])
        #expect(rebuilt.anchor == "s3")
    }

    // MARK: Summary

    @Test func planSummarisesWhatStartWillDo() {
        let sel = SectionSelection(order: Self.ids, selected: ["s2", "s3", "s4"])
        let plan = RenderPlan(book: Self.book, selection: sel, settings: .defaults(), enrich: true)
        #expect(plan.sections.map(\.id) == ["s2", "s3", "s4"])
        #expect(plan.words == 14_995)
        #expect(abs(plan.audioS - 14_995.0 / 117 * 60) < 0.01)                          // 117 words a minute
        #expect(abs(plan.enrichS - 14_995.0 / RenderEstimate.enrichWordsPerMinute * 60) < 0.01)
        #expect(plan.replaced.map(\.id) == ["s2", "s4"])
        let noCues = RenderPlan(book: Self.book, selection: sel, settings: .defaults(), enrich: false)
        #expect(noCues.enrichS == 0)
        #expect(RenderPlan(book: Self.book, selection: SectionSelection(order: Self.ids), settings: .defaults(), enrich: true).isEmpty)
    }

    /// The time under Details and the time it is ready come from the same estimate: the service's
    /// measured seconds per word once it has one, the default rate before.
    @Test func timeMatchesTheQueuePlacement() {
        let sel = SectionSelection(order: Self.ids, selected: ["s2", "s3", "s4"])
        let plan = RenderPlan(book: Self.book, selection: sel, settings: .defaults(), enrich: true)
        for queue in [RenderQueue(secondsPerWord: 0.308), RenderQueue(), RenderQueue(secondsPerWord: 0)] {
            let placement = QueuePlacement.estimate(queue: queue, narrateS: plan.narrateS(in: queue), extraS: plan.enrichS, now: 1_000)
            let time = plan.narrateS(in: queue) + plan.enrichS
            #expect(abs(time - (placement.finishAt - placement.startAt)) < 0.01)
        }
        #expect(abs(plan.narrateS(in: RenderQueue(secondsPerWord: 0.308)) - 14_995 * 0.308) < 0.01)
    }

    /// A Chinese character takes less time than an English word: a Chinese book after English ones isn't timed as they were.
    @Test func eachLanguageHasItsOwnSpeed() {
        let sel = SectionSelection(order: Self.ids, selected: ["s2", "s3", "s4"])
        var chinese = Self.book
        chinese.textLanguage = .chinese
        let plan = RenderPlan(book: chinese, selection: sel, settings: .defaults(), enrich: false)
        func time(_ queue: RenderQueue) -> Double { plan.narrateS(in: queue) }
        #expect(abs(time(RenderQueue(secondsPerWord: 0.3, secondsPerWordIn: [.english: 0.4, .chinese: 0.2])) - 14_995 * 0.2) < 0.01)
        #expect(abs(time(RenderQueue(secondsPerWord: 0.3, secondsPerWordIn: [.english: 0.4])) - 14_995 * 0.3) < 0.01)   // an older service
        #expect(abs(time(RenderQueue()) - 14_995.0 / 183 * 60 * RenderEstimate.realTimeFactor) < 0.01)                  // nothing measured
        let both = QueuePlacement.narrateS([(.english, 100), (.chinese, 1_000)], in: RenderQueue(secondsPerWordIn: [.english: 0.4, .chinese: 0.2]))
        #expect(abs(both - 240) < 0.01)   // several books added at once
    }

    @Test func takeChoicesPutFavoritesFirst() {
        let p = Passage(sectionId: "s4", start: 0, end: 2, title: "Ch. 3", words: 90)
        func take(_ n: Int, _ created: Double, favorite: Bool = false, status: String = "done") -> Take {
            Take(id: "t\(n)", bookId: "b", number: n, createdAt: created, status: status, favorite: favorite,
                 settings: .defaults(), passage: p, durationS: 30, audioUrl: status == "done" ? "/a" : nil, segments: [], checks: nil)
        }
        let choices = RenderPlan.takeChoices([take(1, 10), take(2, 20, favorite: true), take(3, 30), take(4, 40, status: "failed"),
                                              take(5, 5, favorite: true)])
        #expect(choices.map(\.number) == [2, 5, 3, 1])
    }

    @Test func sectionNumbersAndLengths() {
        #expect(Self.book.sections[1].number == "1")
        #expect(Self.book.sections[4].number == "A")
        #expect(Self.book.sections[0].number == "—")
        #expect(Self.section("s7", "Part IV", "The Return", .other, words: 10).number == "IV")
        #expect(Self.section("s8", "Prologue", "Before", .front, words: 10).number == "—")
        var zero = Self.book.sections[2]
        zero.estAudioS = 0
        #expect(abs(zero.estimatedAudioS - 2_181.0 / 117 * 60) < 0.01)
        #expect(Format.minutes(522) == "8.7 min")
        #expect(Format.minutes(4_262) == "1 h 11 min")
        #expect(Format.minutes(30) == "0.5 min")
    }
}
