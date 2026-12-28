import AppKit
import SwiftUI
import Testing
import WebKit
@testable import LecternKit

/// The highlight on the EPUB's own page, in WebKit: books have italics, links and boxes of their own.
@Suite("The Original page's highlight")
@MainActor
struct ReaderOriginalTests {

    /// A book's page as the Read page shows it, never on screen. Its script's clock stands still until `ring`.
    @MainActor
    private final class Page {
        let window = CoverableWindow.make(width: 760, height: 500)
        let host: NSHostingView<BookPageView>
        let web: BookWebView
        private(set) var played: [String] = []

        /// `paragraphs`: the sentences Lectern read, by the paragraph's id.
        init(_ body: String, style: String = "", paragraphs: KeyValuePairs<String, [String]>, _ look: ReaderLook) async throws {
            var sync = ReaderPageSync(document: nil)
            sync.playable = true
            sync.paragraphs = paragraphs.map { pid, sentences in
                var end = -1
                return .init(pid: pid, text: sentences.joined(separator: " "), sentences: sentences.map {
                    let start = end + 1
                    end = start + $0.unicodeScalars.count
                    return [start, end]
                })
            }
            let html = Data("<html><head><style>\(style)</style></head><body>\(body)</body></html>".utf8)
            var play: (String) -> Void = { _ in }
            let view = BookPageView(bookID: "b", sectionID: "s", sync: sync, highlight: nil, following: false, css: Self.css(look), zoom: 1,
                                    background: .white, startParagraph: nil, fetch: { _ in (html, "text/html") },
                                    onEvent: { if case .play(let pid, let s) = $0 { play("\(pid) \(s ?? -1)") } })
            host = NSHostingView(rootView: view)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            func find(_ view: NSView) -> BookWebView? { view as? BookWebView ?? view.subviews.lazy.compactMap(find).first }
            web = try #require(find(host))
            play = { [unowned self] in played.append($0) }
            #expect(await eventually { !self.web.isLoadingPage })
            try await run("""
                window.clearTimeout = () => { window.due = null; };
                window.setTimeout = (f, ms) => { if (ms >= 1000) window.due = { f, ms }; return 1; };
                window.x = 0;
                // What WebKit sends as the pointer comes to an element, or moves on it.
                window.pointer = (e, moved = true) => {
                  if (moved) x += 1;
                  for (const type of ["mouseover", "mousemove"]) e.dispatchEvent(new MouseEvent(type, { bubbles: true, screenX: x, screenY: 5 }));
                };
                window.sentence = (pid, k) => [...document.querySelectorAll(`[data-pid=${pid}] [data-lectern-s="${k}"]`)];
                window.hovered = () => document.querySelectorAll(".lectern-hover").length;
                """)
        }

        static func css(_ look: ReaderLook) -> String { ReaderPageStyle.css(look, isChinese: false) }

        @discardableResult
        func run(_ script: String) async throws -> Any? {
            try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .world(name: ReaderPageScript.worldName))
        }

        func number(_ script: String) async throws -> Double { try #require(try await run(script) as? NSNumber).doubleValue }

        /// Reads a sentence (nil: a paragraph) in a look.
        func read(_ pid: String, _ sentence: Int?, _ look: ReaderLook, playing: Bool = false) async throws {
            _ = try await web.callAsyncJavaScript(
                "lectern.setStyle(css); lectern.highlight(pid, s, false, spotlight, playing);",
                arguments: ["css": Self.css(look), "pid": pid, "s": sentence.map { $0 as Any } ?? NSNull(), "spotlight": playing && look.highlight == .spotlight,
                            "playing": playing],
                in: nil, contentWorld: .world(name: ReaderPageScript.worldName))
        }

        /// The contrast of an element's text with what is behind it. `element`: JavaScript.
        func contrast(_ element: String, page: UInt32) async throws -> Double {
            let colours = try #require(try await run("""
                let e = \(element), list = [getComputedStyle(e).color];
                for (; e; e = e.parentElement) if (e.localName !== "html") list.push(getComputedStyle(e).backgroundColor);
                return list.map((c) => c.match(/[\\d.]+/g).map(Number));
                """) as? [[Double]])
            func over(_ ground: [Double], _ c: [Double]) -> [Double] {
                let a = c.count > 3 ? c[3] : 1
                return (0..<3).map { c[$0] * a + ground[$0] * (1 - a) }
            }
            func hex(_ c: [Double]) -> UInt32 { c.prefix(3).reduce(0) { $0 << 8 | UInt32($1.rounded()) } }
            let ground = colours.dropFirst().reversed().reduce([16, 8, 0].map { Double(page >> UInt32($0) & 0xFF) }, over)
            return LecternKitTests.contrast(hex(colours[0]), over: hex(ground), opacity: colours[0].count > 3 ? colours[0][3] : 1)
        }
    }

    private static let marked = """
        <p data-pid="p1">Before this there was another one. In the <i>Principia</i>, Newton cites <a href="#k">Kepler</a> and
        <span>Galileo</span> often,<sup><a href="#n1">1</a></sup> and the whole argument of the book rests on them from its first page to
        the <b><i>very</i></b> last. After it comes another.</p>
        <p data-pid="p2">A <a href="#k">link</a> in another text than the one that was read.</p>
        """
    private static let sentences: KeyValuePairs<String, [String]> = [
        "p1": ["Before this there was another one.",
               "In the Principia, Newton cites Kepler and Galileo often, and the whole argument of the book rests on them from its first page to the very last.",
               "After it comes another."],
        "p2": ["Not this."]]

    /// One frame around what is on a line, whatever markup the book has in the sentence.
    @Test func aFrameGoesAroundTheSentenceLineByLine() async throws {
        let box = ReaderLook(theme: .white, highlight: .box, tint: .green)
        let page = try await Page(Self.marked, paragraphs: Self.sentences, box)
        try await page.read("p1", 1, box)
        #expect(try await page.number("return sentence('p1', 1).length") > 6, "in pieces")
        #expect(try await page.run("return sentence('p1', 1).map((e) => getComputedStyle(e).boxShadow).join('')") as? String
                == String(repeating: "none", count: Int(page.number("return sentence('p1', 1).length"))), "no frame around a piece")
        /// The frames, and the lines of the sentence: left, top, right, bottom.
        func frames() async throws -> [[Double]] {
            try #require(try await page.run("""
                return [...document.querySelectorAll("lectern-frame")].filter((e) => getComputedStyle(e).boxShadow !== "none")
                  .map((e) => e.getBoundingClientRect()).map((r) => [r.left, r.top, r.right, r.bottom]);
                """) as? [[Double]])
        }
        func lines() async throws -> [[Double]] {
            try #require(try await page.run("""
                const lines = [];
                for (const r of sentence("p1", 1).flatMap((e) => [...e.getClientRects()])) {
                  const last = lines[lines.length - 1];
                  if (last && r.left >= last[2] - 1) { last[1] = Math.min(last[1], r.top); last[2] = r.right; last[3] = Math.max(last[3], r.bottom); }
                  else lines.push([r.left, r.top, r.right, r.bottom]);
                }
                return lines;
                """) as? [[Double]])
        }
        func fit(_ what: Comment) async throws -> Int {
            let (frames, lines) = (try await frames(), try await lines())
            #expect(frames.count == lines.count, what)
            for (frame, line) in zip(frames, lines) {
                let reach = [line[0] - frame[0], line[1] - frame[1], frame[2] - line[2], frame[3] - line[3]]
                #expect(reach.allSatisfy { $0 > 0.5 && $0 < 4 }, "\(what): \(reach)")
            }
            return lines.count
        }
        #expect(try await fit("drawn") >= 2)

        // Larger text has other lines, and so has a narrower window.
        try await page.run("document.body.style.fontSize = '24px'; dispatchEvent(new Event('resize'));")
        let larger = try await fit("larger")
        #expect(larger >= 3)
        // A picture above comes late.
        try await page.run("""
            const picture = document.createElement("img");
            picture.style = "display: block; height: 90px";
            document.body.prepend(picture);
            picture.dispatchEvent(new Event("load"));
            """)
        #expect(try await fit("under a picture") == larger)
        try await page.read("p1", 1, ReaderLook(theme: .white, width: .narrow, highlight: .box, tint: .green))
        #expect(try await fit("narrower") > larger)

        // They go with the voice, and another style has none. A paragraph that couldn't be matched has one around it.
        try await page.read("p1", 0, box)
        #expect(try await frames().count == 1)
        try await page.read("p2", 0, box)
        #expect(try await frames().count == 1)
        try await page.read("p1", 1, ReaderLook(theme: .white, highlight: .marker))
        #expect(try await frames().isEmpty)
        try await page.run("lectern.highlight(null, null, false, false, false)")
        #expect(try await page.number("return document.querySelectorAll('lectern-frame').length") == 0)
    }

    /// A large first letter has a frame of its own, or the one of its line would go around the lines beside it.
    @Test func aLargeFirstLetterDoesNotStretchTheFrame() async throws {
        let box = ReaderLook(theme: .white, highlight: .box)
        let page = try await Page("<p data-pid=\"p\"><span class=\"cap\">T</span>he snow fell on all of the valley. "
                                  + String(repeating: "Then it fell on the hills. ", count: 12) + "</p>",
                                  style: ".cap { float: left; font-size: 60px; line-height: 50px; } p { font-size: 17px; line-height: 24px; }",
                                  paragraphs: ["p": ["The snow fell on all of the valley."] + Array(repeating: "Then it fell on the hills.", count: 12)], box)
        try await page.read("p", 0, box)
        let heights = try #require(try await page.run("""
            return [...document.querySelectorAll("lectern-frame")].map((e) => e.getBoundingClientRect().height);
            """) as? [Double])
        #expect(heights.count == 2 && heights[0] > 50 && heights[1] < 30, "\(heights)")
    }

    /// A link in the sentence read has the ink while a wash is under it, and a line that says it is one.
    @Test(arguments: ReaderTheme.allCases)
    func aLinkIsReadableOnTheWash(_ theme: ReaderTheme) async throws {
        let page = try await Page(Self.marked, style: "a { text-decoration: none; }", paragraphs: Self.sentences, ReaderLook(theme: theme))
        for style in [HighlightStyle.marker, .readSoFar, .sentence, .spotlight] {
            for tint in HighlightTint.allCases {
                let look = ReaderLook(theme: theme, highlight: style, tint: tint)
                for (pid, link) in [("p1", "document.querySelector('[data-pid=p1] a .lectern-now')"), ("p2", "document.querySelector('[data-pid=p2] a')")] {
                    try await page.read(pid, 1, look)
                    let ratio = try await page.contrast(link, page: theme.colors.page)
                    #expect(ratio >= 4.5, "\(style), \(tint), \(pid): \(ratio)")
                    #expect(try await page.run("return getComputedStyle(\(link)).textDecorationLine") as? String == "underline", "\(style), \(pid)")
                }
            }
        }
        // Not washed, it keeps its colour.
        try await page.read("p1", 1, ReaderLook(theme: theme, highlight: .off))
        let link = "getComputedStyle(document.querySelector('[data-pid=p1] a .lectern-now')).color"
        let ink = "getComputedStyle(sentence('p1', 1)[0]).color"
        #expect(try await page.run("return \(link) !== \(ink)") as? Bool == true)
    }

    private static let boxed = """
        <p data-pid="p1">The first one. The second one.</p>
        <div class="tip"><p data-pid="p2">A tip in a dark box. Read it.</p><table><tr><th>Head</th></tr></table></div>
        """

    /// White keeps the colours of a book's boxes, but not the light text in them, so while the rest is dimmed they have
    /// the page's colour, as on the other themes.
    @Test(arguments: ReaderTheme.allCases)
    func aSpotlightKeepsTheTextOfADarkBoxReadable(_ theme: ReaderTheme) async throws {
        let look = ReaderLook(theme: theme, highlight: .spotlight)
        let page = try await Page(Self.boxed, style: ".tip { background: #22303c; color: #fff; } th { background: #444; color: #eee; }",
                                  paragraphs: ["p1": ["The first one.", "The second one."], "p2": ["A tip in a dark box.", "Read it."]], look)
        for (pid, s) in [("p1", 0), ("p2", 1)] {
            try await page.read(pid, s, look, playing: true)
            for text in ["sentence('p1', 0)[0]", "sentence('p1', 1)[0]", "sentence('p2', 0)[0]", "sentence('p2', 1)[0]", "document.querySelector('th')"] {
                let ratio = try await page.contrast(text, page: theme.colors.page)
                #expect(ratio >= 4.5, "\(text) while \(pid) is read: \(ratio)")
                let isRead = text == "sentence('\(pid)', \(s))[0]"
                #expect((ratio > 6) == isRead, "\(text) while \(pid) is read: \(ratio)")
            }
            // What you point at still has its band.
            try await page.run("pointer(sentence('p2', 0)[0])")
            #expect(try await page.run("return getComputedStyle(sentence('p2', 0)[0]).backgroundColor") as? String != "rgba(0, 0, 0, 0)")
            try await page.run("pointer(document.body)")
        }
        // Paused, White has the book's box again.
        try await page.read("p1", 0, look)
        let ground = try await page.run("return getComputedStyle(document.querySelector('.tip')).backgroundColor") as? String
        #expect(ground == (theme == .white ? "rgb(34, 48, 60)" : "rgba(0, 0, 0, 0)"))
        #expect(try await page.contrast("sentence('p2', 0)[0]", page: theme.colors.page) >= 4.5)
    }

    /// The sentence under a pointer that isn't moved doesn't stay lit beside the one that is read.
    @Test func aRestingPointerLetsGoWhileTheVoiceReads() async throws {
        let look = ReaderLook(theme: .white, highlight: .spotlight)
        let page = try await Page(Self.boxed, paragraphs: ["p1": ["The first one.", "The second one."], "p2": ["A tip in a dark box.", "Read it."]], look)
        func ring() async throws { try await page.run("const due = window.due; window.due = null; if (due) due.f();") }

        // Nothing plays: it stays.
        try await page.run("pointer(sentence('p1', 0)[0])")
        try await ring()
        #expect(try await page.number("return hovered()") == 1)

        // A click plays, and lets go of it until the pointer moves.
        try await page.run("sentence('p1', 0)[0].click()")
        #expect(await eventually { page.played == ["p1 0"] })
        #expect(try await page.number("return hovered()") == 0)
        try await page.read("p1", 0, look, playing: true)
        try await page.run("pointer(sentence('p1', 1)[0], false)")   // the page scrolled under it
        #expect(try await page.number("return hovered()") == 0)
        #expect(try await page.run("return getComputedStyle(document.getElementById('lectern-play')).display") as? String == "none")
        try await page.run("pointer(sentence('p1', 0)[0])")
        #expect(try await page.number("return hovered()") == 1)

        // So does resting for two seconds.
        #expect(try await page.number("return window.due.ms") == 2000)
        try await page.read("p1", 1, look, playing: true)
        #expect(try await page.number("return hovered()") == 1, "the voice moving on isn't resting")
        try await ring()
        #expect(try await page.number("return hovered()") == 0)
        try await page.run("pointer(sentence('p1', 0)[0], false)")
        #expect(try await page.number("return hovered()") == 0)
        try await page.run("pointer(sentence('p1', 0)[0])")
        #expect(try await page.number("return hovered()") == 1)

        // Paused, it stays; and the voice may start with the pointer already there.
        try await page.read("p1", 1, look)
        try await ring()
        #expect(try await page.number("return hovered()") == 1)
        try await page.read("p1", 1, look, playing: true)
        try await ring()
        #expect(try await page.number("return hovered()") == 0)
    }

    /// The demo's page has italics and a link, and its sentences are still found in it.
    @Test func theDemosPageHasMarkupInItsSentences() async throws {
        let text = String(decoding: try #require(PreviewData.originalPage(bookID: PreviewData.bookID, sectionID: "s05")), as: UTF8.self)
        let body = try #require(text.components(separatedBy: "<body>").last?.components(separatedBy: "</body>").first)
        #expect(body.contains("<i>") && body.contains("<a href="))
        let page = try await Page(body, paragraphs: [:], ReaderLook(theme: .white))
        for p in PreviewData.snowStormParagraphs {
            #expect(try await page.run("return lectern.textOf(document.querySelector('[data-pid=\"\(p.id)\"]'))") as? String == p.text)
        }
    }
}
