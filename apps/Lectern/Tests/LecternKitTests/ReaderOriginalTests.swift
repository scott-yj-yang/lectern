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
        /// How often the page said that you scrolled away from the voice. It stops following then, as the Read page does.
        private(set) var scrolledAway = 0

        /// `paragraphs`: the sentences Lectern read, by the paragraph's id. `start`: the one it opens at. `onScreen`: in
        /// a window that says so, for WebKit animates nothing in a hidden one, and with a scroll bar that is always there.
        init(_ body: String, style: String = "", paragraphs: KeyValuePairs<String, [String]>, start: String? = nil, onScreen: Bool = false,
             _ look: ReaderLook) async throws {
            window.shows = onScreen
            let style = onScreen ? style + "::-webkit-scrollbar { width: 20px; } ::-webkit-scrollbar-thumb { background: grey; }" : style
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
            var play: (String) -> Void = { _ in }, scrolled = {}
            let view = BookPageView(bookID: "b", sectionID: "s", sync: sync, highlight: nil, following: false, css: Self.css(look), zoom: 1,
                                    background: .white, startParagraph: start, fetch: { _ in (html, "text/html") },
                                    onEvent: {
                                        if case .play(let pid, let s) = $0 { play("\(pid) \(s ?? -1)") }
                                        if case .scrolled = $0 { scrolled() }
                                    })
            host = NSHostingView(rootView: view)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            func find(_ view: NSView) -> BookWebView? { view as? BookWebView ?? view.subviews.lazy.compactMap(find).first }
            web = try #require(find(host))
            play = { [unowned self] in played.append($0) }
            scrolled = { [unowned self] in
                scrolledAway += 1
                host.rootView.following = false
            }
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

        /// Gives the page another look, or the voice another place, as the Read page does.
        func change(_ change: (inout BookPageView) -> Void) {
            change(&host.rootView)
            host.layoutSubtreeIfNeeded()
        }

        /// A click in the scroll bar near its end.
        func pressScrollBar() async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let place = web.convert(NSPoint(x: web.bounds.maxX - 6, y: web.isFlipped ? web.bounds.maxY - 30 : 30), to: nil)
                let event = try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                                            pressure: type == .leftMouseDown ? 1 : 0))
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        /// The paragraph on top.
        func top() async throws -> String? { try await run("return lectern.topParagraph()") as? String }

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
        // The ones another style doesn't show take no room at the page's end.
        #expect(try await page.run("return getComputedStyle(document.querySelector('lectern-frame')).position") as? String == "absolute")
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

    /// A lowered figure makes its line taller, and a small raised one after it is on that line all the same.
    @Test func aLoweredAndARaisedFigureAreOnOneLine() async throws {
        let box = ReaderLook(theme: .white, highlight: .box)
        let page = try await Page("<p data-pid=\"p\">Take H<sub>2</sub> and x<sup>2</sup> here.</p>",
                                  style: "p { font-size: 17px; line-height: 30px; } sub, sup { position: relative; vertical-align: baseline; } "
                                      + "sub { font-size: 13px; top: 7px; } sup { font-size: 10px; top: -5px; }",
                                  paragraphs: ["p": ["Take H2 and x2 here."]], box)
        try await page.read("p", 0, box)
        let frames = try #require(try await page.run("""
            return [...document.querySelectorAll("lectern-frame")].map((e) => e.getBoundingClientRect()).map((r) => [r.top, r.bottom]);
            """) as? [[Double]])
        #expect(frames.count == 1, "\(frames)")
        let figures = try #require(try await page.run("""
            return [...document.querySelectorAll("sub, sup")].map((e) => e.getBoundingClientRect()).map((r) => [r.top, r.bottom]);
            """) as? [[Double]])
        #expect(figures.allSatisfy { $0[0] >= frames[0][0] && $0[1] <= frames[0][1] })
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
            let band = "return getComputedStyle(sentence('p2', 0)[0]).backgroundColor"
            #expect(try await page.run(band) as? String != "rgba(0, 0, 0, 0)")
            // The one that is read has the same, not the tint it has when paused.
            let other = try await page.run(band) as? String
            try await page.run("pointer(sentence('\(pid)', \(s))[0])")
            #expect(try await page.run("return getComputedStyle(sentence('\(pid)', \(s))[0]).backgroundColor") as? String == other)
            try await page.run("pointer(document.body)")
        }
        // Paused, White has the book's box again.
        try await page.read("p1", 0, look)
        let ground = try await page.run("return getComputedStyle(document.querySelector('.tip')).backgroundColor") as? String
        #expect(ground == (theme == .white ? "rgb(34, 48, 60)" : "rgba(0, 0, 0, 0)"))
        #expect(try await page.contrast("sentence('p2', 0)[0]", page: theme.colors.page) >= 4.5)
    }

    /// White keeps a book's dark box, and there the deep tint, which is made for the page, couldn't be seen: the line, the frame and
    /// the coloured text take the bright one.
    @Test(arguments: [HighlightStyle.colour, .underline, .box]) func aTintIsSeenInADarkBox(_ style: HighlightStyle) async throws {
        let night = ReaderLook(theme: .night, highlight: style)
        let page = try await Page(Self.boxed, style: ".tip { background: #22303c; color: #fff; }",
                                  paragraphs: ["p1": ["The first one.", "The second one."], "p2": ["A tip in a dark box.", "Read it."]], night)
        func line(_ pid: String) async throws -> UInt32 {
            let property = switch style {
            case .box: "getComputedStyle(document.querySelector('lectern-frame')).boxShadow"
            case .underline: "getComputedStyle(sentence('\(pid)', 0)[0]).textDecorationColor"
            default: "getComputedStyle(sentence('\(pid)', 0)[0]).color"
            }
            let values = try #require(try await page.run("return \(property).match(/rgba?\\(([^)]*)/)[1].split(',').map(Number)") as? [Double])
            return values.prefix(3).reduce(0) { $0 << 8 | UInt32($1) }
        }
        for tint in HighlightTint.allCases {
            let white = ReaderLook(theme: .white, highlight: style, tint: tint)
            // Read in White, and in White after Night, which has no boxes.
            for before in [white, night] {
                for (pid, colour, ground) in [("p1", tint.deep, UInt32(0xFFFFFF)), ("p2", tint.bright, 0x22303C)] {
                    try await page.read(pid, 0, before)
                    try await page.run("lectern.setStyle(`\(Page.css(white))`)")
                    let seen = try await line(pid)
                    #expect(seen == colour && contrast(seen, over: ground) >= 4.5, "\(tint), \(pid): \(String(seen, radix: 16))")
                }
            }
        }
    }

    /// Also where the book insists on the box's colour, or draws it as a picture.
    @Test func aSpotlightTakesAnyDarkGroundAway() async throws {
        let look = ReaderLook(theme: .white, highlight: .spotlight)
        let page = try await Page(Self.boxed, style: "#tip { background: linear-gradient(#22303c, #22303c); color: #fff; } div.tip p { background: #22303c !important; }",
                                  paragraphs: ["p1": ["The first one.", "The second one."], "p2": ["A tip in a dark box.", "Read it."]], look)
        try await page.run("document.querySelector('.tip').id = 'tip'")
        try await page.read("p1", 0, look, playing: true)
        #expect(try await page.contrast("sentence('p2', 0)[0]", page: 0xFFFFFF) >= 4.5)
        #expect(try await page.run("return getComputedStyle(document.querySelector('.tip')).backgroundImage") as? String == "none")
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

        // On the ▶ beside it, which is there to be clicked, the pointer may rest.
        try await page.run("window.due = null; pointer(document.getElementById('lectern-play'))")
        #expect(try await page.run("return window.due") is NSNull?)
        #expect(try await page.number("return hovered()") == 1)
        try await page.run("pointer(sentence('p1', 0)[0])")
        #expect(try await page.number("return window.due.ms") == 2000)

        // Paused, it stays; and the voice may start with the pointer already there.
        try await page.read("p1", 1, look)
        try await ring()
        #expect(try await page.number("return hovered()") == 1)
        try await page.read("p1", 1, look, playing: true)
        try await ring()
        #expect(try await page.number("return hovered()") == 0)
    }

    // MARK: The place

    private static let long = (1...200).map { "<p data-pid=\"p\($0)\">\(text($0))</p>" }.joined()

    private static func text(_ i: Int) -> String {
        "Paragraph \(i) is long enough for more than one line of a page this narrow, whatever size its text has, for it goes on and on until it does."
    }

    /// Another size or width moves every line. What was on top still is, also after several of them.
    @Test func anotherSizeOrWidthKeepsYourPlace() async throws {
        let look = ReaderLook(theme: .white)
        let page = try await Page(Self.long, paragraphs: [:], start: "p100", look)
        #expect(try await page.top() == "p100")
        for size in [18.0, 24, 30, 13, 17] {
            page.change { $0.zoom = size / 17 }
            #expect(try await page.top() == "p100", "at \(size) pt")
        }
        for width in [ReaderWidth.wide, .narrow, .normal] {
            page.change { $0.css = Page.css(ReaderLook(theme: .white, width: width)) }
            #expect(try await page.top() == "p100", "\(width)")
        }
        // The very line, not only its paragraph; and where you scroll to since is the place that counts.
        try await page.run("lectern.scrollToParagraph('p150'); scrollBy(0, 12);")
        let line = "const r = document.querySelector('[data-pid=p150]').getBoundingClientRect(); return -r.top / r.height;"
        let before = try await page.number(line)
        page.change { $0.zoom = 24.0 / 17 }
        let after = try await page.number(line)
        #expect(abs(after - before) < 0.05, "\(before), then \(after)")
    }

    /// A paragraph can have no height of its own, like one whose text floats: it is a place like the others.
    @Test func aParagraphWithoutAHeightIsAPlaceToo() async throws {
        let body = Self.long.replacingOccurrences(of: "<p data-pid=\"p101\">", with: "<div data-pid=\"flat\"></div><p data-pid=\"p101\">")
        let page = try await Page(body, style: "[data-pid=flat] { height: 0; margin: 60px 0; }", paragraphs: [:], start: "flat", ReaderLook(theme: .white))
        try await page.run("scrollBy(0, -20)")
        #expect(try await page.top() == "flat")
        for size in [24.0, 13, 17] {
            page.change { $0.zoom = size / 17 }
            #expect(try await page.top() == "flat", "at \(size) pt")
        }
        page.change { $0.css = Page.css(ReaderLook(theme: .white, width: .narrow)) }
        #expect(try await page.top() == "flat")
    }

    /// Tables and code listings aren't read, so no paragraph says where you are in them.
    @Test(arguments: ["tr", "pre"]) func aLongTableOrListingKeepsItsPlace(_ kind: String) async throws {
        let rows = (1...150).map { "<tr><td>Row \($0)</td><td>\(Self.text($0))</td><td>\($0 % 3 == 0 ? Self.text($0) : "short")</td></tr>" }.joined()
        let code = (1...600).map { "line \($0)" }.joined(separator: "\n")
        let paragraphs = (1...40).map { "<p data-pid=\"p\($0)\">\(Self.text($0))</p>" }
        let page = try await Page((paragraphs[..<20] + ["<div><table>\(rows)</table></div><pre>\(code)</pre>"] + paragraphs[20...]).joined(),
                                  paragraphs: [:], ReaderLook(theme: .white))
        /// The row, or the line of code, at the window's top.
        let onTop = kind == "tr" ? "return [...document.querySelectorAll('tr')].findIndex((e) => e.getBoundingClientRect().bottom > 8);"
            : "const r = document.querySelector('pre').getBoundingClientRect(); return -r.top / r.height * 600;"
        try await page.run(kind == "tr" ? "document.querySelectorAll('tr')[100].scrollIntoView(); scrollBy(0, 4);"
            : "const r = document.querySelector('pre').getBoundingClientRect(); scrollBy(0, r.top + r.height * 0.6);")
        let start = try await page.number(onTop)
        #expect(abs(start - (kind == "tr" ? 100 : 360)) <= 1, "\(start)")
        for size in [18.0, 24, 30, 13, 17] {
            page.change { $0.zoom = size / 17 }
            let now = try await page.number(onTop)
            #expect(abs(now - start) < 1, "at \(size) pt: \(now)")
        }
        for width in [ReaderWidth.narrow, .wide, .normal] {
            page.change { $0.css = Page.css(ReaderLook(theme: .white, width: width)) }
            let now = try await page.number(onTop)
            #expect(abs(now - start) < 1, "\(width): \(now)")
        }
    }

    /// The scroll bar moves the page without a word to its script. That is scrolling away like any other, and then the page
    /// stays, whatever you change. What the page does by itself isn't.
    @Test(arguments: [false, true]) func movedWithTheScrollBarThePageStays(still: Bool) async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)], "p103": [Self.text(103)]], onScreen: true, ReaderLook(theme: .white))
        let place = "return document.querySelector('.lectern-now').getBoundingClientRect().top / innerHeight"
        func comes() async throws {
            var share = 0.0
            for _ in 0..<200 {
                share = try await page.number(place)
                if share > 0, share < 0.8 { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(share > 0 && share < 0.8, "\(share)")
        }
        page.change { ($0.highlight, $0.following, $0.still, $0.playing) = (.init(pid: "p100", sentence: 0), true, still, true) }
        try await comes()
        page.change { $0.highlight = .init(pid: "p103", sentence: 0) }
        try await comes()
        page.change { $0.zoom = 24.0 / 17 }
        page.change { $0.css = Page.css(ReaderLook(theme: .white, width: .narrow)) }
        page.window.setContentSize(NSSize(width: 600, height: 420))
        page.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        #expect(page.scrolledAway == 0)

        page.change { $0.highlight = .init(pid: "p100", sentence: 0) }
        try await comes()
        try await Task.sleep(for: .milliseconds(600))
        try await page.pressScrollBar()
        #expect(await eventually { page.scrolledAway == 1 })
        var there = -1.0
        while true {   // it glides
            let now = try await page.number("return scrollY")
            if now == there { break }
            there = now
            try await Task.sleep(for: .milliseconds(200))
        }
        for look in [ReaderLook(theme: .night), ReaderLook(theme: .night, highlight: .spotlight), ReaderLook(theme: .sepia, tint: .green)] {
            page.change { ($0.css, $0.spotlight) = (Page.css(ReaderLook(theme: look.theme, width: .narrow, highlight: look.highlight, tint: look.tint)), look.highlight == .spotlight) }
            #expect(try await page.number("return scrollY") == there, "\(look.theme), \(look.highlight)")
        }
        page.change { $0.following = true }   // Back to playing
        try await comes()
        #expect(page.scrolledAway == 1)
    }

    /// However long a slow Mac takes over it, the glide is the page's own, on its way and there. Back again isn't.
    @Test func aSlowGlideIsNotYourScrolling() async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)]], onScreen: true, ReaderLook(theme: .white))
        try await page.run("""
            const scroll = window.scrollTo, now = Date.now;
            window.scrollTo = (to) => { window.goal = to.top; };
            window.step = async (share, later) => {   // how far it has come, so many ms after it began
              Date.now = () => now() + later;
              scroll.call(window, { top: goal * share, behavior: "instant" });
              await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            };
            """)
        page.change { ($0.highlight, $0.following) = (.init(pid: "p100", sentence: 0), true) }
        #expect(await eventually { (try? await page.number("return window.goal || 0")) ?? 0 > 2000 })
        for (share, later) in [(0.2, 5000), (0.7, 60_000), (1, 61_000)] {
            try await page.run("await step(\(share), \(later))")
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(page.scrolledAway == 0)
        try await page.run("await step(0.9, 62_000)")
        #expect(await eventually { page.scrolledAway == 1 })
    }

    /// You scrolled away while the page glided to the voice: hidden and shown again, it stays with you. Otherwise it goes on to
    /// where it was going, as the glide stops in a hidden page.
    @Test(arguments: [true, false]) func scrolledAwayFromAGlideThePageStaysThere(_ scrolls: Bool) async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)]], onScreen: true, ReaderLook(theme: .white))
        try await page.run("window.goals = []; window.scrollTo = (to) => { goals.push(to.top); };")
        page.change { ($0.highlight, $0.following) = (.init(pid: "p100", sentence: 0), true) }
        #expect(await eventually { (try? await page.number("return goals.length")) == 1 })
        if scrolls {
            try await page.run("dispatchEvent(new WheelEvent('wheel', { deltaY: -40 }))")
            #expect(await eventually { page.scrolledAway == 1 })
        }
        try await page.run("document.dispatchEvent(new Event('visibilitychange'))")
        #expect(try await page.number("return goals.length") == (scrolls ? 1 : 2))
    }

    /// At another text size a glide ends up to 4 px off its goal, for WebKit cuts places to whole numbers. Having been at the
    /// goal on the way there doesn't make its last step yours.
    @Test func theLastStepOfAGlideIsNotYourScrolling() async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)]], onScreen: true, ReaderLook(theme: .white))
        try await page.run("""
            const scroll = window.scrollTo;
            window.scrollTo = (to) => { window.goal = to.top; };
            window.step = async (off) => {
              scroll.call(window, { top: goal + off, behavior: "instant" });
              await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            };
            """)
        page.change { ($0.highlight, $0.following) = (.init(pid: "p100", sentence: 0), true) }
        #expect(await eventually { (try? await page.number("return window.goal || 0")) ?? 0 > 2000 })
        for off in [40, 0, -2] { try await page.run("await step(\(off))") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(page.scrolledAway == 0)
        try await page.run("await step(-6)")
        #expect(await eventually { page.scrolledAway == 1 })
    }

    /// Another colour moves nothing, not even before the page has heard that you scrolled. Nor does the voice's next sentence
    /// before the app has.
    @Test func anotherColourNeverMovesThePage() async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)], "p103": [Self.text(103)]], ReaderLook(theme: .white))
        page.change { ($0.highlight, $0.following, $0.still, $0.playing) = (.init(pid: "p100", sentence: 0), true, true, true) }
        try await page.run("scrollBy(0, 2000)")
        let there = try await page.number("return scrollY")
        page.change { ($0.css, $0.spotlight) = (Page.css(ReaderLook(theme: .night, highlight: .spotlight)), true) }
        #expect(try await page.number("return scrollY") == there)
        #expect(await eventually { page.scrolledAway == 1 })
        try await page.run("lectern.highlight('p103', 0, true, true, true, true, false)")
        #expect(try await page.number("return scrollY") == there)
    }

    /// Nor does another highlight while the page still follows: a narrower window left the sentence below, and the page goes
    /// there with the voice's next one, not with the Aa menu.
    @Test func anotherHighlightNeverMovesAPageThatFollows() async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)], "p103": [Self.text(103)]], onScreen: true, ReaderLook(theme: .white))
        page.change { ($0.highlight, $0.following, $0.still, $0.playing) = (.init(pid: "p100", sentence: 0), true, true, true) }
        page.window.setContentSize(NSSize(width: 420, height: 500))
        page.host.layoutSubtreeIfNeeded()
        let place = "return document.querySelector('.lectern-now').getBoundingClientRect().top / innerHeight"
        #expect(await eventually { (try? await page.number(place)) ?? 0 > 1 })
        let there = try await page.number("return scrollY")
        page.change { ($0.css, $0.spotlight) = (Page.css(ReaderLook(theme: .white, highlight: .spotlight)), true) }
        #expect(try await page.run("return document.body.classList.contains('lectern-spotlight')") as? Bool == true)
        #expect(try await page.number("return scrollY") == there && page.scrolledAway == 0)
        page.change { $0.highlight = .init(pid: "p103", sentence: 0) }
        #expect(try await page.number(place) < 0.8)
    }

    /// The page hears of its size late, just as you scroll: it had that size already, so the scroll is still yours.
    @Test func lateNewsOfTheSizeDoesNotHideYourScroll() async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)]], onScreen: true, ReaderLook(theme: .white))
        page.change { ($0.highlight, $0.following, $0.still) = (.init(pid: "p100", sentence: 0), true, true) }
        try await page.run("scrollBy(0, 2000); dispatchEvent(new Event('resize'));")
        #expect(await eventually { page.scrolledAway == 1 })
    }

    /// While the page follows the voice, the sentence read is what stays in the window.
    @Test func anotherSizeKeepsTheVoiceInTheWindow() async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)]],
                                  ReaderLook(theme: .white))
        page.change { ($0.highlight, $0.following, $0.still) = (.init(pid: "p100", sentence: 0), true, true) }
        for size in [17.0, 24, 30, 13] {
            page.change { $0.zoom = size / 17 }
            let share = try await page.number("return document.querySelector('.lectern-now').getBoundingClientRect().top / innerHeight")
            #expect(share > 0 && share < 0.8, "at \(size) pt: \(share)")
        }
    }

    /// The page glides after the voice, and goes there at once under Reduce Motion, or while nobody sees it: a hidden page
    /// would stop on the way.
    @Test(arguments: [(false, true), (true, true), (false, false)]) func thePageGlidesOnlyWhereMotionIsWelcome(still: Bool, onScreen: Bool) async throws {
        let page = try await Page(Self.long, paragraphs: ["p100": [Self.text(100)]], onScreen: onScreen, ReaderLook(theme: .white))
        try await page.run("window.behaviors = []; const scroll = window.scrollTo; window.scrollTo = (to) => { behaviors.push(to.behavior); scroll.call(window, to); };")
        page.change { ($0.highlight, $0.following, $0.still) = (.init(pid: "p100", sentence: 0), true, still) }
        #expect(try await page.run("return behaviors") as? [String] == [still || !onScreen ? "instant" : "smooth"])
    }

    /// The Read page of the demo's chapter 3 in Original, the chapter loaded in the player and paused.
    private func readPage(_ change: (AppState, ReaderDocument) async -> Void) async throws -> (state: AppState, tree: AccessibilityTree, web: BookWebView) {
        let state = PreviewData.appState(tab: .read), bookID = PreviewData.bookID
        await state.openReaderSection("s05", bookID: bookID)
        let document = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
        state.changeReaderPlace(bookID: bookID) { $0.view = .original }
        await change(state, document)
        let window = CoverableWindow.make(width: 1000, height: 556)
        window.shows = true   // in a hidden one WebKit hardly says that the page has scrolled
        window.contentView = NSHostingView(rootView: ReaderView(book: PreviewData.book).environment(state)
            .environment(\._accessibilityReduceMotion, true).frame(width: 1000, height: 556))
        let tree = try AccessibilityTree(of: window)
        var web: BookWebView?
        #expect(await eventually { web = tree.views.lazy.compactMap { $0 as? BookWebView }.first; return web?.isLoadingPage == false })
        return (state, tree, try #require(web))
    }

    private func ask(_ web: BookWebView, _ script: String) async throws -> Any? {
        try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .world(name: ReaderPageScript.worldName))
    }

    /// From Text to Original you are where you were, also with the chapter in the player and the voice elsewhere in it.
    @Test func originalOpensWhereYouWereReading() async throws {
        let (_, _, web) = try await readPage { state, document in
            await state.playReader(document, at: 0, autoplay: false)
            state.readerFollow.userScrolled()
            state.rememberReaderParagraph("s05.p003", bookID: PreviewData.bookID)
        }
        #expect(try await ask(web, "return lectern.topParagraph()") as? String == "s05.p003")
    }

    /// Followed, the voice is where it opens: at once under Reduce Motion, which the page's script is told.
    @Test func originalOpensAtTheVoiceItFollows() async throws {
        let (state, tree, web) = try await readPage { state, document in
            state.changeReaderPlace(bookID: PreviewData.bookID) { $0.highlight = .spotlight }
            await state.playReader(document, at: document.segments[3].startS + 0.1)
        }
        let share = "return document.querySelector('.lectern-now').getBoundingClientRect().top / innerHeight"
        let opened = try #require(try await ask(web, share) as? Double)
        #expect(opened > 0 && opened < 0.8, "\(opened)")
        // Everything else is dimmed while it plays, not while it is paused.
        #expect(try await ask(web, "return document.body.classList.contains('lectern-spotlight')") as? Bool == true)
        state.player.pause()
        var dimmed: Bool? = true
        for _ in 0..<40 where dimmed == true {
            _ = tree.views
            try await Task.sleep(for: .milliseconds(25))
            dimmed = try await ask(web, "return document.body.classList.contains('lectern-spotlight')") as? Bool
        }
        #expect(dimmed == false)
    }

    /// The app knows it too: *Back to playing* is offered, and the Aa menu leaves the page where you are.
    @Test func theScrollBarTakesYouAwayFromTheVoice() async throws {
        let (state, tree, web) = try await readPage { state, document in
            await state.playReader(document, at: document.segments[3].startS + 0.1)
        }
        #expect(state.readerFollow.isFollowing)
        _ = try await ask(web, "scrollTo(0, 0)")
        #expect(await eventually { !state.readerFollow.isFollowing })
        state.changeReaderPlace(bookID: PreviewData.bookID) { ($0.theme, $0.tint) = (.night, .green) }
        #expect(await eventually {
            _ = tree.views
            return (try? await ask(web, "return document.getElementById('lectern-style').textContent.includes('color-scheme: dark')")) as? Bool == true
        })
        #expect(try await ask(web, "return scrollY") as? Double == 0)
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
