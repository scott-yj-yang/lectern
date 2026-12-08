import Foundation
import Testing
@testable import AcademicTTSKit

/// The Original view's rules (reader round): what the page may load, where its relative URLs
/// resolve, and what its script is told.
@Suite("Read page · Original view")
struct ReaderPageTests {

    let book = "b_ab12cd34"

    @Test func thePageLoadsOnlyItsBooksPagesAndEPUBFiles() throws {
        let page = BookPageScheme.pageURL(bookID: book, sectionID: "s05")
        #expect(page.absoluteString == "lectern-book://book/studio/books/b_ab12cd34/pages/s05")
        #expect(BookPageScheme.apiPath(for: page, bookID: book) == "/studio/books/b_ab12cd34/pages/s05")
        // A stylesheet next to the page's place in the EPUB, as the <base> resolves it.
        let base = try #require(URL(string: "lectern-book://book/studio/books/b_ab12cd34/epub/OEBPS/text/ch%203.xhtml"))
        let css = try #require(URL(string: "../css/style.css", relativeTo: base)?.absoluteURL)
        #expect(BookPageScheme.apiPath(for: css, bookID: book) == "/studio/books/b_ab12cd34/epub/OEBPS/css/style.css")
        #expect(BookPageScheme.apiPath(for: base, bookID: book) == "/studio/books/b_ab12cd34/epub/OEBPS/text/ch%203.xhtml")
        // Nothing else: other books, other routes, other schemes, climbing out.
        for refused in ["lectern-book://book/studio/books/b_other/pages/s05",
                        "lectern-book://book/studio/books/b_ab12cd34/takes/t_1/audio",
                        "lectern-book://book/studio/books/b_ab12cd34/pages/s05/extra",
                        "lectern-book://book/studio/books/b_ab12cd34/epub/OEBPS/%2E%2E/%2E%2E/secret",
                        "lectern-book://book/studio/books/b_ab12cd34/epub/",
                        "lectern-book://elsewhere/studio/books/b_ab12cd34/pages/s05",
                        "http://127.0.0.1:8000/studio/books/b_ab12cd34/pages/s05",
                        "https://example.com/style.css"] {
            #expect(BookPageScheme.apiPath(for: try #require(URL(string: refused)), bookID: book) == nil, "\(refused)")
        }
    }

    @Test func aPageGetsABaseAtItsPlaceInTheEPUB() {
        let location = "/studio/books/b_ab12cd34/epub/OEBPS/text/ch3.xhtml"
        let page = Data(#"<html lang="en"><head><link href="../1.css" rel="stylesheet"></head><body><p data-pid="s05.p001">A</p></body></html>"#.utf8)
        let based = String(decoding: BookPageScheme.based(page, location: location, bookID: book), as: UTF8.self)
        #expect(based.hasPrefix(#"<html lang="en"><head><base href="lectern-book://book/studio/books/b_ab12cd34/epub/OEBPS/text/ch3.xhtml"><link"#))
        // No <head>: one is made; no location (or another book's): unchanged.
        let bare = String(decoding: BookPageScheme.based(Data("<HTML><body>x</body></HTML>".utf8), location: location, bookID: book), as: UTF8.self)
        #expect(bare.hasPrefix("<HTML><head><base href="))
        #expect(BookPageScheme.based(page, location: nil, bookID: book) == page)
        #expect(BookPageScheme.based(page, location: "/studio/books/b_other/epub/x.xhtml", bookID: book) == page)
    }

    @Test func absoluteServiceLinksMoveToThePagesScheme() {
        let page = Data(#"<img src="http://127.0.0.1:8000/studio/books/b_ab12cd34/epub/OEBPS/a.png"/>"#.utf8)
        let local = String(decoding: BookPageScheme.localized(page, serviceBase: URL(string: "http://127.0.0.1:8000/")!), as: UTF8.self)
        #expect(local == #"<img src="lectern-book://book/studio/books/b_ab12cd34/epub/OEBPS/a.png"/>"#)
    }

    @Test func offlineRulesBlockEverythingButThePagesScheme() throws {
        let rules = try #require(JSONSerialization.jsonObject(with: Data(BookPageScheme.blockRules.utf8)) as? [[String: [String: String]]])
        #expect(rules.count == 2)
        #expect(rules[0]["trigger"]?["url-filter"] == ".*" && rules[0]["action"]?["type"] == "block")
        #expect(rules[1]["trigger"]?["url-filter"] == "^lectern-book:" && rules[1]["action"]?["type"] == "ignore-previous-rules")
        #expect(BookPageScheme.mimeType(forPath: "/studio/books/b/pages/s05") == "text/html")
        #expect(BookPageScheme.mimeType(forPath: "/studio/books/b/epub/OEBPS/fonts/a.woff2") == "font/woff2")
        #expect(BookPageScheme.isText("text/css") && !BookPageScheme.isText("image/png"))
    }

    @Test func theScriptIsToldEachParagraphsSentences() throws {
        let reading = try decodeFixture(SectionReading.self, "reading_words")
        let doc = ReaderDocument(bookID: book, reading: reading)
        let sync = ReaderPageSync(document: doc)
        #expect(sync.playable)
        #expect(sync.paragraphs.map(\.pid) == ["s05.title", "s05.p001", "s05.p002", "s05.p003"])
        #expect(sync.paragraphs[1].sentences == [[0, 143], [144, 513]])
        let json = try #require(JSONSerialization.jsonObject(with: Data(sync.json.utf8)) as? [String: Any])
        #expect(json["playable"] as? Bool == true)
        #expect((json["paragraphs"] as? [[String: Any]])?.first?["text"] as? String == "Chapter 3. Snow-Storms.")
        // Not rendered: the page shows, nothing plays.
        #expect(!ReaderPageSync(document: ReaderDocument(bookID: book, text: PreviewData.bigTreesText)).playable)
        #expect(ReaderPageSync(document: nil).paragraphs.isEmpty)
    }

    @Test func thePageHighlightsTheSentenceElseTheParagraph() throws {
        let words = ReaderDocument(bookID: book, reading: try decodeFixture(SectionReading.self, "reading_words"))
        let p = words.segments[1]
        #expect(ReaderPageHighlight(cursor: words.cursor(at: p.words[30].t0), document: words)
                == ReaderPageHighlight(pid: "s05.p001", sentence: 1))
        let paragraphs = ReaderDocument(bookID: book, reading: try decodeFixture(SectionReading.self, "reading_paragraphs"))
        #expect(ReaderPageHighlight(cursor: paragraphs.cursor(at: p.startS + 20), document: paragraphs)
                == ReaderPageHighlight(pid: "s05.p001", sentence: nil))
        #expect(ReaderPageHighlight(cursor: nil, document: words) == nil)
    }

    @Test func themesRecolorThePageButLightKeepsTheBooksColors() {
        let light = ReaderPageStyle.css(theme: .light), sepia = ReaderPageStyle.css(theme: .sepia), dark = ReaderPageStyle.css(theme: .dark)
        #expect(light.contains("#ffffff") && !light.contains("color: inherit"))
        #expect(sepia.contains("#f8f1e3") && sepia.contains("color: inherit !important"))
        #expect(dark.contains("color-scheme: dark") && dark.contains("#1c1c1e"))
        for css in [light, sepia, dark] { #expect(css.contains("max-width: 680px") && css.contains(".lectern-now")) }
    }

    @Test func theDemoPageMarksTheTitleAndEveryParagraph() throws {
        let page = String(decoding: try #require(PreviewData.originalPage(bookID: book, sectionID: "s05")), as: UTF8.self)
        #expect(page.contains(#"data-pid="s05.title""#))
        for p in PreviewData.snowStormParagraphs { #expect(page.contains(#"data-pid="\#(p.id)""#)) }
        #expect(page.contains(#"class="pagenum""#))
        #expect(PreviewData.originalPage(bookID: book, sectionID: "s99") == nil)
    }
}
