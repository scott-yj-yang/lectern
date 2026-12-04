import Foundation
import Testing
@testable import AcademicTTSKit

/// Home (round 2): which book "Continue" offers, the activity lists, where a book opens, and the
/// Chapters tab's preselected section.
@Suite("Home and opening books")
struct HomeTests {

    static func book(_ id: String, added: Double, status: BookStatus = .new, sections: [BookSection] = []) -> Book {
        Book(id: id, title: id, author: "John Muir", addedAt: added, status: status, sections: sections)
    }

    static func job(_ id: String, _ kind: JobKind, book: String?, created: Double, status: JobStatus = .done) -> JobSummary {
        JobSummary(id: id, kind: kind, bookId: book, bookTitle: book, author: nil, status: status, phase: nil, phases: [:],
                   progress: 1, createdAt: created, finishedAt: created + 10)
    }

    static func take(_ id: String, book: String, created: Double) -> Take {
        Take(id: id, bookId: book, number: 1, createdAt: created, status: "done", favorite: false, settings: .defaults(),
             passage: Passage(sectionId: "s1", start: 0, end: 1, title: "Ch. 1", words: 50), durationS: 20,
             audioUrl: "/a", segments: [], checks: nil)
    }

    static func section(_ id: String, _ kind: SectionKind, include: Bool, rendered: Bool = false) -> BookSection {
        BookSection(id: id, index: 0, label: kind == .chapter ? "Chapter 1" : "", title: id, kind: kind, include: include,
                    words: 100, estAudioS: 39, rendered: rendered ? RenderedChapter(file: "/f.m4a", durationS: 39, finishedAt: 1) : nil)
    }

    @Test func continueOffersTheBookUsedLast() {
        let books = [Self.book("a", added: 100), Self.book("b", added: 200)]
        #expect(HomeModel.recentBook(books: books, takes: [:], jobs: [])?.id == "b")            // newest import
        let jobs = [Self.job("j1", .render, book: "a", created: 300)]
        #expect(HomeModel.recentBook(books: books, takes: [:], jobs: jobs)?.id == "a")          // a render since
        let takes = ["b": [Self.take("t1", book: "b", created: 400)]]
        #expect(HomeModel.recentBook(books: books, takes: takes, jobs: jobs)?.id == "b")        // a take since
        let calibration = [Self.job("c", .calibrate, book: nil, created: 900)]
        #expect(HomeModel.recentBook(books: books, takes: takes, jobs: jobs + calibration)?.id == "b")
        #expect(HomeModel.recentBook(books: [], takes: [:], jobs: []) == nil)
    }

    @Test func activityListsNewestFirst() {
        let takes = ["a": [Self.take("t1", book: "a", created: 100), Self.take("t3", book: "a", created: 300)],
                     "b": [Self.take("t2", book: "b", created: 200)]]
        #expect(HomeModel.recentTakes(takes, limit: 2).map(\.id) == ["t3", "t2"])
        let jobs = [Self.job("r1", .render, book: "a", created: 100), Self.job("t", .take, book: "a", created: 500),
                    Self.job("r2", .render, book: "b", created: 300), Self.job("r0", .render, book: "a", created: 50)]
        #expect(HomeModel.recentRenders(jobs, limit: 2).map(\.id) == ["r2", "r1"])
    }

    @Test func booksOpenWhereTheWorkIs() {
        #expect(Self.book("a", added: 0, status: .new).suggestedTab == .chapters)
        #expect(Self.book("a", added: 0, status: .tuning).suggestedTab == .tune)
        #expect(Self.book("a", added: 0, status: .rendering).suggestedTab == .render)
        #expect(Self.book("a", added: 0, status: .done).suggestedTab == .render)
        #expect(Self.book("a", added: 0, status: .unknown).suggestedTab == .chapters)
    }

    @Test func renderedChaptersCountIncludedSections() {
        let b = Self.book("a", added: 0, sections: [
            Self.section("s1", .front, include: false, rendered: true),
            Self.section("s2", .chapter, include: true, rendered: true),
            Self.section("s3", .chapter, include: true),
        ])
        #expect(b.renderedCount == 1)
        #expect(b.renderedFraction == 0.5)
        #expect(Self.book("x", added: 0).renderedFraction == 0)
    }

    /// The Chapters tab never opens on an empty preview.
    @Test func firstReadableSectionIsTheFirstIncludedChapter() {
        let b = Self.book("a", added: 0, sections: [
            Self.section("front", .front, include: false),
            Self.section("intro", .front, include: true),
            Self.section("ch1", .chapter, include: true),
        ])
        #expect(b.firstReadableSection?.id == "ch1")
        let noChapters = Self.book("b", added: 0, sections: [Self.section("x", .back, include: false), Self.section("y", .other, include: true)])
        #expect(noChapters.firstReadableSection?.id == "y")
        let nothingIncluded = Self.book("c", added: 0, sections: [Self.section("x", .back, include: false)])
        #expect(nothingIncluded.firstReadableSection?.id == "x")
        #expect(Self.book("d", added: 0).firstReadableSection == nil)
    }
}
