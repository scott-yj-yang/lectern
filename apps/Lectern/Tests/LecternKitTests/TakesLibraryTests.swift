import Foundation
import Testing
@testable import LecternKit

/// The Tune tab's takes library (round 2): grouped by passage, filters, row text, the explicit
/// A/B pair.
@Suite("Takes library")
struct TakesLibraryTests {

    static let avalanche = Passage(sectionId: "s05", start: 2, end: 6, title: "Ch. 3 · A Ride on an Avalanche", words: 166)
    static let bigTrees = Passage(sectionId: "s09", start: 6, end: 8, title: "Ch. 7 · The Big Trees", words: 169)

    static func take(_ number: Int, _ passage: Passage, created: Double, favorite: Bool = false, name: String? = nil,
                     expressiveness: Int = 35, direction: String = "", status: String = "done",
                     checks: TakeChecks? = TakeChecks(fidelityOk: true, cues: 6, cuesPer1000: 13, wer: 0.04, droppedEdits: 0, failedUnits: 0)) -> Take {
        Take(id: "t_\(number)", bookId: "b", number: number, createdAt: created, status: status, favorite: favorite,
             settings: StyleSettings(voice: "drama3-narrator", expressiveness: expressiveness, direction: direction, advanced: AdvancedSettings()),
             passage: passage, durationS: 70, audioUrl: status == "done" ? "/studio/takes/t_\(number)/audio" : nil,
             segments: [], checks: checks, name: name)
    }

    static let takes = [
        take(1, avalanche, created: 100),
        take(2, avalanche, created: 200, favorite: true),
        take(3, bigTrees, created: 300),
        take(4, avalanche, created: 400, name: "Warm, slower"),
        take(5, bigTrees, created: 500, favorite: true),
    ]

    // MARK: Groups and filters

    @Test func groupedByPassageNewestFirst() {
        let groups = TakesLibrary.groups(Self.takes)
        #expect(groups.map(\.passage.title) == ["Ch. 7 · The Big Trees", "Ch. 3 · A Ride on an Avalanche"])
        #expect(groups[0].takes.map(\.number) == [5, 3])
        #expect(groups[1].takes.map(\.number) == [4, 2, 1])
        #expect(groups[1].detail == "¶ 3–6 · 166 words · 3 takes")
        #expect(groups[0].detail == "¶ 7–8 · 169 words · 2 takes")
    }

    @Test func filtersThisPassageAndFavorites() {
        let one = TakesLibrary.groups(Self.takes, scope: .passage(Self.avalanche.key))
        #expect(one.map(\.passage.key) == [Self.avalanche.key])
        #expect(one[0].takes.map(\.number) == [4, 2, 1])
        let favorites = TakesLibrary.groups(Self.takes, favoritesOnly: true)
        #expect(favorites.map { $0.takes.map(\.number) } == [[5], [2]])
        #expect(favorites[1].detail == "¶ 3–6 · 166 words · 1 take")
        #expect(TakesLibrary.groups(Self.takes, scope: .passage(Self.bigTrees.key), favoritesOnly: true).map { $0.takes.map(\.number) } == [[5]])
        #expect(TakesLibrary.groups([], scope: .all).isEmpty)
    }

    @Test func passageKeyIgnoresTitleAndWords() {
        var renamed = Self.avalanche
        renamed.title = "Ch. 3 · Snow-Storms"
        renamed.words = 170
        #expect(renamed.key == Self.avalanche.key)
        var other = Self.avalanche
        other.end = 5
        #expect(other.key != Self.avalanche.key)
    }

    // MARK: Row text

    @Test func rowText() {
        let t = Self.take(7, Self.avalanche, created: 0, expressiveness: 55,
                          direction: "  Calm and unhurried, like a ranger telling a story by the fire.  ")
        #expect(t.directionExcerpt(limit: 30) == "“Calm and unhurried, like a…”")
        #expect(t.directionExcerpt(limit: 200) == "“Calm and unhurried, like a ranger telling a story by the fire.”")
        #expect(Self.take(8, Self.avalanche, created: 0).directionExcerpt() == nil)
        #expect(t.checksLine == "WER 4% · 6 cues")
        let oneCue = Self.take(9, Self.avalanche, created: 0,
                               checks: TakeChecks(fidelityOk: true, cues: 1, cuesPer1000: 2, wer: nil, droppedEdits: 0, failedUnits: 0))
        #expect(oneCue.checksLine == "1 cue")
        #expect(Self.take(10, Self.avalanche, created: 0, checks: nil).checksLine == nil)
    }

    /// The level in the words Render has for it, and the length before the voice: a long name is cut off, the length isn't.
    @Test @MainActor func aRowSaysTheLengthBeforeTheVoice() async {
        let state = PreviewData.appState(tab: .tune)
        let named = Self.take(7, Self.avalanche, created: 0, expressiveness: 55), plain = Self.take(8, Self.avalanche, created: 1, expressiveness: 0)
        let failed = Self.take(9, Self.avalanche, created: 2, status: "failed")
        state.takes[PreviewData.bookID] = [failed, plain, named]
        state.takesFilter = .all
        let list = AccessibilityTree(TakesLibraryView(book: PreviewData.book).environment(state), width: 320, height: 600)
        for line in ["Natural, 55 · 1:10 · Narrator", "Plain read · 1:10 · Narrator", "Failed · Natural, 35"] {
            #expect(await eventually(within: 5) { list.says(line) }, "\(line)")
        }
    }

    @Test func relativeTimes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let gb = Locale(identifier: "en_GB")
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Double {
            calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970
        }
        let now = Date(timeIntervalSince1970: at(2026, 12, 4, 10, 0))   // a Friday
        func when(_ t: Double) -> String { Format.when(t, now: now, calendar: calendar, locale: gb) }
        // The clock follows the locale (en_GB: 24-hour; leading zeros depend on ICU data).
        let morning = Format.time(at(2026, 12, 4, 8, 35), calendar: calendar, locale: gb)
        #expect(morning.hasSuffix("8:35"))
        #expect(when(at(2026, 12, 4, 8, 35)) == "Today \(morning)")
        #expect(when(at(2026, 12, 3, 21, 10)) == "Yesterday 21:10")
        #expect(when(at(2026, 11, 30, 8, 35)) == "Mon \(morning)")
        #expect(when(at(2026, 11, 2, 8, 35)) == "2 Nov \(morning)")
        #expect(when(at(2025, 12, 2, 8, 35)) == "2 Dec 2025")
        let us = Format.when(at(2026, 12, 4, 20, 5), now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(us.hasPrefix("Today 8:05"))
    }

    // MARK: A/B

    @Test func comparisonFillsAThenB() {
        var c = TakeComparison()
        #expect(!c.isComplete)
        c.toggle(Self.takes[3])              // Take 4 → A
        c.toggle(Self.takes[1])              // Take 2 → B
        #expect(c.a == "t_4")
        #expect(c.b == "t_2")
        #expect(c.isComplete)
        #expect(c.side(of: "t_4") == .a)
        #expect(c.side(of: "t_2") == .b)
        #expect(c.side(of: "t_1") == nil)
        #expect(c.other(than: "t_4") == "t_2")
        c.toggle(Self.takes[0])              // a third take of the passage replaces B
        #expect(c.a == "t_4")
        #expect(c.b == "t_1")
    }

    @Test func comparisonTogglesOffAndKeepsLabels() {
        var c = TakeComparison()
        c.toggle(Self.takes[3])
        c.toggle(Self.takes[1])
        c.toggle(Self.takes[3])              // A off: B stays B
        #expect(c.a == nil)
        #expect(c.b == "t_2")
        c.toggle(Self.takes[0])              // fills the empty side
        #expect(c.a == "t_1")
        #expect(c.b == "t_2")
        c.remove("t_2")
        c.remove("t_1")
        #expect(c == TakeComparison())
    }

    @Test func comparisonStaysWithinOnePassage() {
        var c = TakeComparison()
        c.toggle(Self.takes[3])              // avalanche A
        c.toggle(Self.takes[1])              // avalanche B
        c.toggle(Self.takes[4])              // a Big Trees take starts over as A
        #expect(c.a == "t_5")
        #expect(c.b == nil)
        #expect(c.passage == Self.bigTrees.key)
        #expect(c.accepts(Self.takes[2]))
        #expect(!c.accepts(Self.takes[0]))
    }

    @Test func comparisonSetAndSwap() {
        var c = TakeComparison()
        c.set(Self.takes[0], as: .b)
        #expect(c.b == "t_1")
        c.set(Self.takes[1], as: .a)
        c.set(Self.takes[1], as: .b)         // moving a take to the other side
        #expect(c.a == nil)
        #expect(c.b == "t_2")
        c.set(Self.takes[3], as: .a)
        c.swap()
        #expect(c.a == "t_2")
        #expect(c.b == "t_4")
        c.set(Self.takes[2], as: .b)         // another passage: the other side is cleared
        #expect(c.a == nil)
        #expect(c.b == "t_3")
    }
}
