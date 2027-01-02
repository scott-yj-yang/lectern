import Foundation
import JavaScriptCore
import Testing
@testable import LecternKit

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
        // Not rendered: read live, so a click plays there too (the title is the page's heading).
        let live = ReaderPageSync(document: ReaderDocument(bookID: book, text: PreviewData.bigTreesText, title: "Chapter 7. The Big Trees."))
        #expect(live.playable && live.paragraphs.first?.pid == "s09.title")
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

    @Test func themesRecolorThePageButWhiteKeepsTheBooksColors() {
        for theme in ReaderTheme.allCases {
            let css = ReaderPageStyle.css(ReaderLook(theme: theme), isChinese: false)
            #expect(css.contains("html { background: #\(String(format: "%06x", theme.colors.page)) !important; }"))
            #expect(css.contains("color: #\(String(format: "%06x", theme.colors.ink)) !important"))
            #expect(css.contains("color: inherit !important") == (theme != .white))
            #expect(css.contains("color-scheme: \(theme.isDark ? "dark" : "light")"))
            #expect(css.contains("max-width: 680px") && css.contains(".lectern-now"))
            #expect(css.contains(#"[class~="pagenum"]"#))   // out of the text, in the margin
        }
        #expect(ReaderPageStyle.css(ReaderLook(theme: .white, width: .wide), isChinese: false).contains("max-width: 840px"))
    }

    /// The style on the sentence read, in the picked colour: the Original page knows no words.
    @Test func theOriginalPageShowsTheHighlightStyle() {
        func rule(_ style: HighlightStyle, _ selector: String = ".lectern-now", theme: ReaderTheme = .white, tint: HighlightTint = .blue) -> String {
            let css = ReaderPageStyle.css(ReaderLook(theme: theme, highlight: style, tint: tint), isChinese: false)
            return css.components(separatedBy: "}").filter { block in
                block.components(separatedBy: "{")[0].split(separator: "\n").last?.trimmingCharacters(in: .whitespaces) == selector
            }.joined()
        }
        let deep = String(format: "#%06x", HighlightTint.blue.deep), bright = String(format: "#%06x", HighlightTint.blue.bright)
        for style in [HighlightStyle.marker, .readSoFar, .sentence, .spotlight] { #expect(rule(style).contains("background-color: rgba(")) }
        #expect(rule(.box, "lectern-frame").contains("1.5px \(deep)") && rule(.box, "lectern-frame", theme: .night).contains(bright))
        #expect(rule(.underline).contains("underline 2px \(deep)"))
        #expect(rule(.colour, ".lectern-now, .lectern-now *").contains("color: \(deep) !important"))
        for style in [HighlightStyle.box, .underline, .colour, .off] { #expect(!rule(style).contains("background-color")) }
        for style in HighlightStyle.allCases {
            let css = ReaderPageStyle.css(ReaderLook(theme: .white, highlight: style), isChinese: false)
            #expect(css.contains("body.lectern-spotlight") == (style == .spotlight))
            #expect(css.contains(".lectern-hover { background-color"))
            #expect(!css.contains("border: "), "a border would move the words")
        }
        // The yellow marker is the wash the page had.
        #expect(rule(.marker, tint: .yellow).contains("rgba(255,204,0,0.26)"))
        #expect(rule(.marker, theme: .sepia, tint: .yellow).contains("rgba(226,169,59,0.3)"))
        #expect(rule(.marker, theme: .night, tint: .yellow).contains("rgba(255,204,0,0.2)"))
    }

    /// The book's own fonts stay until you pick one; a Chinese font says nothing about an English chapter.
    @Test func theOriginalPageKeepsItsFontsUntilYouPickOne() {
        func family(_ font: ReaderFont?, _ chinese: ChineseFont = .automatic, isChinese: Bool = false) -> String? {
            let css = ReaderPageStyle.css(ReaderLook(theme: .sepia, font: font, chineseFont: chinese), isChinese: isChinese)
            return css.firstMatch(of: /font-family: ([^;]*) !important;/).map { String($0.1) }
        }
        #expect(!ReaderPageStyle.css(ReaderLook(theme: .sepia), isChinese: true).contains("font-family"))
        #expect(family(nil, .kaiti) == nil)
        #expect(family(.georgia) == #""Georgia""#)
        #expect(family(.georgia, .kaiti) == #""Georgia", "Kaiti SC""#)
        #expect(family(.newYork) == "ui-serif" && family(.sanFrancisco) == "system-ui")
        #expect(family(nil, .songti, isChinese: true)?.hasSuffix(#", "Songti SC""#) == true)
    }

    @MainActor
    @Test func aChapterIsChineseWhenItOpensInChinese() throws {
        #expect(try !ReaderDocument(bookID: book, reading: decodeFixture(SectionReading.self, "reading_words")).isChinese)
        let state = PreviewData.appState(tab: .read)
        PreviewData.openChineseBook(on: state)
        let section = try #require(PreviewData.chineseBook.sections.first)
        #expect(try #require(state.readerDocument(bookID: PreviewData.chineseBook.id, sectionID: section.id)).isChinese)
    }

    @Test func theDemoPageMarksTheTitleAndEveryParagraph() throws {
        let page = String(decoding: try #require(PreviewData.originalPage(bookID: book, sectionID: "s05")), as: UTF8.self)
        #expect(page.contains(#"data-pid="s05.title""#))
        for p in PreviewData.snowStormParagraphs { #expect(page.contains(#"data-pid="\#(p.id)""#)) }
        #expect(page.contains(#"class="pagenum""#))
        #expect(PreviewData.originalPage(bookID: book, sectionID: "s99") == nil)
    }

    // MARK: The page's script (run in JavaScriptCore on a small stand-in for the DOM)

    /// Just enough of a DOM for the script's setup, text reading, wrapping and highlighting.
    private static let fakeDOM = #"""
        var window = this;
        class Text { constructor(data) { this.nodeType = 3; this.data = data; this.parentNode = null; } }
        class ClassList {
          constructor(el) { this.el = el; }
          names() { return (this.el.attrs["class"] || "").split(/\s+/).filter(Boolean); }
          add(c) { const l = this.names(); if (!l.includes(c)) l.push(c); this.el.attrs["class"] = l.join(" "); }
          remove(...cs) { this.el.attrs["class"] = this.names().filter((x) => !cs.includes(x)).join(" "); }
          contains(c) { return this.names().includes(c); }
          toggle(c, on) { on ? this.add(c) : this.remove(c); }
        }
        class El {
          constructor(tag, attrs, children) {
            this.nodeType = tag === "#fragment" ? 11 : 1; this.localName = tag; this.attrs = attrs || {};
            this.childNodes = []; this.parentNode = null; this.style = {}; this.classList = new ClassList(this);
            for (const c of children || []) this.appendChild(typeof c === "string" ? new Text(c) : c);
          }
          getAttribute(n) { return n in this.attrs ? this.attrs[n] : null; }
          setAttribute(n, v) { this.attrs[n] = String(v); }
          set className(v) { this.attrs["class"] = v; }
          set id(v) { this.attrs.id = v; }
          get id() { return this.attrs.id || ""; }
          get isConnected() { return !!this.parentNode; }
          appendChild(c) {
            const list = c.nodeType === 11 ? c.childNodes.splice(0) : [c];
            for (const k of list) { k.parentNode = this; this.childNodes.push(k); }
            return c;
          }
          replaceChild(n, old) {
            const list = n.nodeType === 11 ? n.childNodes.splice(0) : [n];
            for (const k of list) k.parentNode = this;
            this.childNodes.splice(this.childNodes.indexOf(old), 1, ...list);
          }
          removeChild(c) { this.childNodes.splice(this.childNodes.indexOf(c), 1); c.parentNode = null; }
          set textContent(v) { this.childNodes = []; this.appendChild(new Text(v)); }
          get textContent() { return this.childNodes.map((c) => c.nodeType === 3 ? c.data : c.textContent).join(""); }
          all() { const out = []; (function w(n) { for (const c of n.childNodes) if (c.nodeType === 1) { out.push(c); w(c); } })(this); return out; }
          querySelectorAll(sel) {
            const m = /^\[data-pid="(.*)"\]$/.exec(sel);
            return this.all().filter((e) => m ? e.getAttribute("data-pid") === m[1] : e.localName === sel);
          }
          querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
          addEventListener() {}
          getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, height: 0 }; }
          getClientRects() { return [this.getBoundingClientRect()]; }
        }
        const body = new El("body"), head = new El("head"), root = new El("html", {}, [head, body]);
        var document = {
          body, head, documentElement: root, addEventListener() {},
          createElement: (tag) => new El(tag), createTextNode: (s) => new Text(s),
          createDocumentFragment: () => new El("#fragment"),
          getElementById: (id) => root.all().find((e) => e.getAttribute("id") === id) || null,
          querySelector: (sel) => root.querySelector(sel), querySelectorAll: (sel) => root.querySelectorAll(sel),
        };
        var CSS = { escape: (s) => s }, innerHeight = 800, scrollY = 0;
        function addEventListener() {}
        class ResizeObserver { observe() {} }
        function clearTimeout() {}
        function scrollTo() {}
        function getSelection() { return ""; }
        function getComputedStyle() { return { color: "rgb(0, 0, 0)" }; }
        // A paragraph with markup the way books have it, and one whose text isn't what was read.
        var p = new El("p", { "data-pid": "s05.p001" }, [
          "Hello,\n   ", new El("em", {}, ["wide"]), " world!", new El("br"),
          "Soft­ly ", new El("sup", {}, [new El("a", { href: "#n1" }, ["1"])]),
          new El("span", { "class": "pagenum" }, ["[12]"]), " 🌲 trees grow.​ "]);
        var q = new El("p", { "data-pid": "s05.p002" }, ["Text with a ", new El("img"), "figure."]);
        body.appendChild(p); body.appendChild(q);
        function sentence(k) {
          return document.querySelectorAll("span").filter((s) => s.getAttribute("data-lectern-s") === String(k))
        }
        """#

    @Test func theScriptReadsAParagraphLikeIngestAndWrapsItsSentences() throws {
        // The source must parse: U+2028/U+2029 inside a regex literal end the line (a syntax error).
        #expect(!ReaderPageScript.source.unicodeScalars.contains { $0.value == 0x2028 || $0.value == 0x2029 })
        let context = try #require(JSContext())
        var errors: [String] = []
        context.exceptionHandler = { _, value in errors.append(value?.toString() ?? "?") }
        context.evaluateScript(Self.fakeDOM)
        context.evaluateScript(ReaderPageScript.source)
        #expect(errors.isEmpty, "\(errors)")
        func js(_ code: String) -> String? { context.evaluateScript(code)?.toString() }

        // `_text_of` + `_norm`: <br> and whitespace runs are one space, footnote marks, page
        // numbers, soft hyphens and zero-width spaces are gone, the ends are trimmed.
        let text = "Hello, wide world! Softly 🌲 trees grow."
        #expect(js("lectern.textOf(p)") == text)
        #expect(js("lectern.textOf(q)") == "Text with a figure.")
        #expect(text.unicodeScalars.count == 39)   // offsets count code points; 🌲 is two UTF-16 units

        let sync = #"{"playable": true, "paragraphs": [{"pid": "s05.p001", "text": "\#(text)", "sentences": [[0, 18], [19, 39]]},"#
            + #" {"pid": "s05.p002", "text": "A sentence the page doesn't have.", "sentences": [[0, 33]]}]}"#
        context.setObject(sync, forKeyedSubscript: "sync" as NSString)
        context.evaluateScript("lectern.setup(sync)")
        #expect(errors.isEmpty, "\(errors)")
        // Each sentence is wrapped in the book's own markup, across the elements it spans.
        #expect(js(#"sentence(0).map((s) => s.textContent).join("|")"#) == "Hello,\n|wide|\u{a0}world!")
        #expect(js(#"sentence(1).map((s) => s.textContent).join("|")"#) == "Soft\u{ad}ly |🌲 trees\u{2028}grow.")
        #expect(js("lectern.textOf(p)") == text)   // the words are unchanged
        // A paragraph whose text differs is highlighted whole.
        #expect(js(#"q.classList.contains("lectern-p")"#) == "true")

        context.evaluateScript(#"lectern.highlight("s05.p001", 1, true)"#)
        #expect(js(#"sentence(1).every((s) => s.classList.contains("lectern-now"))"#) == "true")
        #expect(js(#"sentence(0).some((s) => s.classList.contains("lectern-now"))"#) == "false")
        context.evaluateScript(#"lectern.highlight("s05.p002", 0, false)"#)
        #expect(js(#"q.classList.contains("lectern-now") && !sentence(1).some((s) => s.classList.contains("lectern-now"))"#) == "true")
        // Spotlight: the page is dimmed only while a sentence on it is read.
        context.evaluateScript(#"lectern.highlight("s05.p001", 1, true, true)"#)
        #expect(js(#"document.body.classList.contains("lectern-spotlight")"#) == "true")
        context.evaluateScript(#"lectern.highlight("s05.p009", 0, true, true)"#)
        #expect(js(#"document.body.classList.contains("lectern-spotlight")"#) == "false")
        context.evaluateScript(#"lectern.highlight("s05.p001", 1, true, true); lectern.highlight("s05.p001", 1, true, false)"#)
        #expect(js(#"document.body.classList.contains("lectern-spotlight")"#) == "false")
        context.evaluateScript(#"lectern.setStyle(".lectern-now { color: red; }")"#)
        #expect(js(#"document.getElementById("lectern-style").textContent"#) == ".lectern-now { color: red; }")
        #expect(errors.isEmpty, "\(errors)")
    }
}
