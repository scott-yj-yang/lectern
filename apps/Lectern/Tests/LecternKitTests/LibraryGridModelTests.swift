import Foundation
import Testing
@testable import LecternKit

/// The Library cover grid's model: collections, shelves, cover badges, click selection, remembered view settings.
@Suite("Library grid model")
struct LibraryGridModelTests {

    static func row(_ key: String, _ title: String = "T", author: String = "John Muir", listed: Bool = false,
                    status: LibraryStatus? = nil, availability: Availability? = nil) -> LibraryRow {
        let item = LibraryItem(key: key, kind: listed ? "discovered" : "book", title: title, author: author,
                               autoDiscovered: listed, availability: availability)
        return LibraryRow(item: item, book: nil, status: listed ? nil : status, lastActivity: 0)
    }

    // MARK: Collections

    @Test func collectionsInOrder() {
        let fixed: [LibraryCollection] = [.all, .toRead, .reading, .finished, .inQueue, .needsAttention, .done, .appleBooks]
        #expect(LibraryCollection.list(tags: ["Travel"], remote: false) == fixed + [.tag("Travel")])
        #expect(LibraryCollection.list(tags: ["Travel"], remote: true) == fixed + [.downloaded, .tag("Travel")])
        #expect(LibraryCollection.list(tags: [], remote: false).map(\.title) == [
            "All Books", "To Read", "Reading", "Finished", "In the Queue", "Needs Attention", "Done", "In Apple Books"])
        #expect(LibraryCollection.downloaded.title == "Downloaded")
        #expect(LibraryCollection.tag("Travel").title == "Travel")
    }

    @Test func collectionQueryKeepsSearchAndSort() {
        let base = LibraryQuery(search: "muir", sort: .title)
        let done = LibraryCollection.done.query(base: base)
        #expect(done.search == "muir")
        #expect(done.sort == .title)
        #expect(done.render == .done)
        #expect(LibraryCollection.all.query(base: base) == base)
        #expect(LibraryCollection.toRead.query(base: base).reading == .toRead)
        #expect(LibraryCollection.reading.query(base: base).reading == .reading)
        #expect(LibraryCollection.finished.query(base: base).reading == .finished)
        #expect(LibraryCollection.inQueue.query(base: base).render == .active)
        #expect(LibraryCollection.needsAttention.query(base: base).render == .attention)
        #expect(LibraryCollection.appleBooks.query(base: base).source == .appleBooks)
        #expect(LibraryCollection.downloaded.query(base: base).downloaded)
        #expect(LibraryCollection.tag("Travel").query(base: base).tags == ["Travel"])
    }

    @Test func collectionQueryReplacesTheBaseFilters() {
        let base = LibraryQuery(reading: .finished, tags: ["x"], source: .imported, render: .done, downloaded: true)
        let q = LibraryCollection.reading.query(base: base)
        #expect(q.reading == .reading)
        #expect(q.tags.isEmpty && q.source == .all && q.render == .all && !q.downloaded)
    }

    // MARK: Shelves

    @Test func shelvesSplitAndOrder() {
        let rows = [Self.row("a"), Self.row("d1", listed: true), Self.row("b"), Self.row("d2", listed: true)]
        let shelves = LibraryShelves.split(rows)
        #expect(shelves.studio.map(\.id) == ["a", "b"])
        #expect(shelves.appleBooks.map(\.id) == ["d1", "d2"])
        #expect(shelves.ordered.map(\.id) == ["a", "b", "d1", "d2"])
    }

    @Test func emptyShelvesAreEmpty() {
        let shelves = LibraryShelves.split([Self.row("d1", listed: true), Self.row("d2", listed: true)])
        #expect(shelves.studio.isEmpty)
        #expect(LibraryShelves.split([]).ordered.isEmpty)
    }

    // MARK: Badges

    @Test func badgesForEachStatus() {
        func badges(_ status: LibraryStatus?) -> CoverBadges { CoverBadges.of(Self.row("a", status: status), download: nil) }
        #expect(badges(.rendering(progress: 0.41, paused: false)).render == "41%")
        #expect(badges(.inQueue(position: 2)).render == "#2")
        #expect(badges(.partlyRendered(rendered: 5, of: 17)).render == "5/17")
        #expect(badges(.notStarted).render == nil)
        #expect(badges(.notStarted).renderSymbol == nil)
        #expect(badges(nil).render == nil)
        #expect(badges(.rendering(progress: 0.41, paused: false)).renderSymbol != nil)

        let listed = Self.row("d", listed: true, availability: .inIcloud)
        #expect(CoverBadges.of(listed, download: nil).availability == "In iCloud")
        #expect(CoverBadges.of(Self.row("d", listed: true, availability: .protected), download: nil).availability == "Protected")
        #expect(CoverBadges.of(Self.row("d", listed: true, availability: .missing), download: nil).availability
                == "No longer in Apple Books")
        #expect(CoverBadges.of(Self.row("d", listed: true, availability: .available), download: nil).availability == nil)
        #expect(CoverBadges.of(Self.row("d", listed: true), download: nil).availability == nil)
        // Availability is for listed items only.
        #expect(CoverBadges.of(Self.row("b", availability: .inIcloud), download: nil).availability == nil)
    }

    @Test func badgesCarryReadingAndDownload() {
        func reading(_ s: ReadingStatus?) -> ReadingStatus? {
            var r = Self.row("a"); r.item.status = s
            return CoverBadges.of(r, download: nil).reading
        }
        #expect(reading(.reading) == .reading)
        #expect(reading(nil) == nil)
        #expect(reading(.unknown) == nil)
        #expect(CoverBadges.of(Self.row("a"), download: .downloaded).download == .downloaded)
    }

    @Test func accessibilityLabelNamesTheBook() {
        let row = Self.row("a", "Walden", author: "Thoreau", status: .partlyRendered(rendered: 5, of: 17))
        let label = CoverBadges.of(row, download: .downloaded).accessibilityLabel
        #expect(label.contains("Walden") && label.contains("Thoreau") && label.contains("5/17"))
        #expect(label.contains("Downloaded"))
        let noAuthor = CoverBadges.of(Self.row("b", "Solo", author: ""), download: nil).accessibilityLabel
        #expect(noAuthor.contains("Solo"))
    }

    // MARK: Selection

    @Test func clickSelection() {
        let order = ["a", "b", "c", "d", "e"]
        func click(_ key: String, _ m: ClickModifiers = [], _ cur: Set<String> = [], _ anchor: String? = nil)
            -> (selection: Set<String>, anchor: String?) {
            LibraryGridSelection.click(key, modifiers: m, current: cur, anchor: anchor, order: order)
        }
        let plain = click("c", [], ["a", "b"], "a")
        #expect(plain.selection == ["c"] && plain.anchor == "c")

        let add = click("d", .command, ["a"], "a")
        #expect(add.selection == ["a", "d"] && add.anchor == "d")
        let remove = click("d", .command, ["a", "d"], "d")
        #expect(remove.selection == ["a"])

        let down = click("d", .shift, ["b"], "b")
        #expect(down.selection == ["b", "c", "d"] && down.anchor == "b")
        let up = click("a", .shift, ["c"], "c")
        #expect(up.selection == ["a", "b", "c"] && up.anchor == "c")

        let none = click("c", .shift, [], nil)
        #expect(none.selection == ["c"] && none.anchor == "c")
        let gone = click("c", .shift, ["x"], "x")   // anchor no longer visible
        #expect(gone.selection == ["c"] && gone.anchor == "c")
    }

    // MARK: Settings

    @Test func settingsRoundTripAndClamp() {
        withTestDefaults { defaults in
            #expect(LibraryViewSettings.load(defaults) == LibraryViewSettings())
            let s = LibraryViewSettings(mode: .list, sort: .author, coverWidth: 180, appleShelfCollapsed: true)
            s.save(defaults)
            #expect(LibraryViewSettings.load(defaults) == s)

            defaults.set(9999.0, forKey: "library.coverWidth")
            #expect(LibraryViewSettings.load(defaults).coverWidth == 220)
            defaults.set(10.0, forKey: "library.coverWidth")
            #expect(LibraryViewSettings.load(defaults).coverWidth == 110)
            defaults.set("nonsense", forKey: "library.coverWidth")
            #expect(LibraryViewSettings.load(defaults).coverWidth == 150)

            defaults.set("table", forKey: "library.view")
            #expect(LibraryViewSettings.load(defaults).mode == .grid)
            defaults.set("bogus", forKey: "library.sort")
            #expect(LibraryViewSettings.load(defaults).sort == .recent)
        }
        let d = LibraryViewSettings()
        #expect(d.mode == .grid && d.sort == .recent && d.coverWidth == 150 && !d.appleShelfCollapsed)
        #expect(LibraryViewSettings.load(nil) == d)
        d.save(nil)   // nothing to write to; must not crash
    }

    @Test func settingsClampOnInit() {
        #expect(LibraryViewSettings(coverWidth: 5000).coverWidth == 220)
    }
}
