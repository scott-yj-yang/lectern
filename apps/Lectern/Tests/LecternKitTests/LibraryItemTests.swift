import Foundation
import Testing
@testable import LecternKit

@Suite("Library items") struct LibraryItemTests {
    @Test func decodesTheServiceAnswer() throws {
        let info = try decodeFixture(LibraryInfo.self, "library")
        #expect(info.items.count == 3 && info.discoverEnabled)
        #expect(info.entries == 3 && info.removed == 0 && info.scanError == nil && info.scannedAt != nil)
        #expect(info.tags == ["Book club", "winter"])
        let listed = try #require(info.items.first { $0.isListed })
        #expect(listed.autoDiscovered && listed.bookId == nil && listed.availability == .available)
        #expect(listed.status == .toRead && listed.tags == ["Winter"] && listed.name == "Snow.epub")
        #expect(listed.hasCover && listed.coverUrl == "/studio/discovered/\(listed.key)/cover" && listed.firstSeen != nil)
        let matched = try #require(info.items.first { $0.link == "matched" })
        #expect(!matched.autoDiscovered && matched.renderStatus == .new && matched.status == .finished && matched.addedAt != nil)
        let opened = try #require(info.items.first { $0.link == "opened" })
        #expect(opened.autoDiscovered && opened.status == .reading && opened.lastOpenedAt != nil && opened.id == opened.key)
    }

    @Test func oldOrThinAnswersStillDecode() throws {
        let info = try decodeFixture(LibraryInfo.self, "library-minimal")
        #expect(info.items.first?.tags == [] && info.items.first?.status == nil && info.removed == 0)
        #expect(info.items.first?.isListed == true && info.items.first?.availability == nil && !info.discoverEnabled)
        let prefs = try decodeFixture(StudioPrefs.self, "settings")   // the existing prefs fixture, without the new keys
        #expect(prefs.discoverAppleBooks && prefs.discoverIntervalS == 300)
        #expect(prefs.appleBooksDir == "~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents")
    }

    @Test func unknownStatusFallsBack() throws {
        let item = try StudioJSON.decode(LibraryItem.self, from: Data(#"{"key":"b_1","kind":"book","title":"T","status":"someday","availability":"elsewhere"}"#.utf8))
        #expect(item.status == .unknown && item.availability == .unknown)
    }

    @Test func scanErrorsDecode() throws {
        let info = try StudioJSON.decode(LibraryInfo.self, from: Data(#"{"scan_error":{"code":"not_allowed","message":"macOS doesn't let Lectern read it."},"items":[]}"#.utf8))
        #expect(info.scanError == ScanError(code: "not_allowed", message: "macOS doesn't let Lectern read it."))
    }

    @Test func statusTitlesAndAvailabilityNotesUseTheFixedCopy() {
        #expect([ReadingStatus.toRead, .reading, .finished, .abandoned].map(\.title) == ["To read", "Reading", "Finished", "Abandoned"])
        #expect(Availability.inIcloud.note == "In iCloud" && Availability.protected.note == "Protected")
        #expect(Availability.missing.note == "No longer in Apple Books" && Availability.available.note == nil)
    }
}
