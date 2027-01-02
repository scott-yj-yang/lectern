import Foundation

// The Read page's Original view (reader round), the parts that need no web view: which URLs the
// page may load, what the sync script is told, and the theme's CSS. `ReaderOriginalView` uses them.

/// The page's own URL scheme. A page is `lectern-book://book/studio/books/{id}/pages/{sid}`; its
/// relative or service-absolute resource URLs (`/studio/books/{id}/epub/{path}`) resolve on the
/// same scheme, and the scheme handler fetches exactly those two kinds of routes of that one
/// book from the service. Everything else is refused (and a content rule blocks every other
/// scheme), so the Original view never loads anything from the network.
public enum BookPageScheme {
    public static let scheme = "lectern-book"
    public static let host = "book"

    public static func pageURL(bookID: String, sectionID: String) -> URL {
        URL(string: "\(scheme)://\(host)/studio/books/\(bookID)/pages/\(sectionID)")!
    }

    /// The service route a request of the page may load, nil for anything else: the book's
    /// pages (`pages/{sid}`) and EPUB resources (`epub/{path}`), no other book, no `..`.
    public static func apiPath(for url: URL, bookID: String) -> String? {
        guard url.scheme == scheme, url.host == host else { return nil }
        let path = url.path(percentEncoded: true)
        let prefix = "/studio/books/\(bookID)/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let names = parts.dropFirst().map { $0.removingPercentEncoding ?? "" }
        guard !names.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("/") }) else { return nil }
        switch parts[0] {
        case "pages": return parts.count == 2 ? path : nil
        case "epub": return path
        default: return nil
        }
    }

    /// The page with a `<base>` at its place in the EPUB (`location`, a `/studio/books/{id}/epub/…`
    /// route from Content-Location), so its relative CSS, image and font URLs load through
    /// `epub/{path}` on the page's scheme. Unchanged without a location of this book.
    public static func based(_ page: Data, location: String?, bookID: String) -> Data {
        guard let location, location.hasPrefix("/studio/books/\(bookID)/epub/"),
              var text = String(data: page, encoding: .utf8) else { return page }
        let href = "\(scheme)://\(host)\(location)".replacingOccurrences(of: "\"", with: "%22")
        let base = "<base href=\"\(href)\">"
        if let head = text.range(of: #"<head(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            text.insert(contentsOf: base, at: head.upperBound)
        } else if let html = text.range(of: #"<html(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            text.insert(contentsOf: "<head>\(base)</head>", at: html.upperBound)
        } else {
            text = base + text
        }
        return Data(text.utf8)
    }

    /// A page with absolute links to the service ("http://127.0.0.1:8000/studio/…") gets them on
    /// the page's scheme instead (they would be blocked otherwise).
    public static func localized(_ page: Data, serviceBase: URL) -> Data {
        var origin = serviceBase.absoluteString
        while origin.hasSuffix("/") { origin.removeLast() }
        let needle = origin + "/studio/"
        guard let text = String(data: page, encoding: .utf8), text.contains(needle) else { return page }
        return Data(text.replacingOccurrences(of: needle, with: "\(scheme)://\(host)/studio/").utf8)
    }

    /// Content rules for the web view: block every load, then allow the page's own scheme.
    public static let blockRules = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^\(scheme):"}, "action": {"type": "ignore-previous-rules"}}]
        """

    /// The MIME type for a resource the service sent without one.
    public static func mimeType(forPath path: String) -> String {
        if path.contains("/pages/") { return "text/html" }
        switch (path as NSString).pathExtension.lowercased() {
        case "css": return "text/css"
        case "xhtml", "xht": return "application/xhtml+xml"
        case "html", "htm": return "text/html"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "otf": return "font/otf"
        case "ttf": return "font/ttf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }

    /// Text resources are sent as UTF-8.
    public static func isText(_ mimeType: String) -> Bool {
        mimeType.hasPrefix("text/") || mimeType.contains("xml") || mimeType.contains("html")
    }
}

/// What the page's script is told: each paragraph Lectern read (its `data-pid`, text and
/// sentence offsets), so it can wrap the sentences in the EPUB's own markup.
public struct ReaderPageSync: Equatable, Sendable, Encodable {
    public struct Paragraph: Equatable, Sendable, Encodable {
        public var pid: String
        public var text: String
        /// [start, end) in Unicode scalars (code points), like the service sends them.
        public var sentences: [[Int]]
    }

    public var paragraphs: [Paragraph]
    /// Clicks play (the chapter is rendered).
    public var playable: Bool

    public init(document: ReaderDocument?) {
        paragraphs = (document?.segments ?? []).map {
            Paragraph(pid: $0.paragraphId, text: $0.text, sentences: $0.sentences.map { [$0.start, $0.end] })
        }
        playable = document?.isPlayable ?? false
    }

    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? #"{"paragraphs":[],"playable":false}"#
    }
}

/// The sentence the page highlights: a paragraph and its sentence (nil: the whole paragraph,
/// while only paragraphs are timed).
public struct ReaderPageHighlight: Equatable, Sendable {
    public var pid: String
    public var sentence: Int?

    public init(pid: String, sentence: Int?) {
        self.pid = pid
        self.sentence = sentence
    }

    public init?(cursor: PlaybackCursor?, document: ReaderDocument?) {
        guard let cursor, let document, document.segments.indices.contains(cursor.segment) else { return nil }
        pid = document.segments[cursor.segment].paragraphId
        sentence = cursor.highlight.sentence
    }
}

/// The look on the EPUB's page: its background and ink, a reading measure (page numbers in its margin), the font you
/// picked, the highlight in its style, the hover colour and the ▶; the book's own fonts (until you pick one) and layout stay.
enum ReaderPageStyle {
    /// `isChinese`: the chapter is in Chinese, so a Chinese font alone is a choice for its text too.
    static func css(_ look: ReaderLook, isChinese: Bool) -> String {
        func hex(_ color: UInt32) -> String { String(format: "#%06x", color) }
        let colors = look.colors, dark = look.theme.isDark
        let (page, ink, link, marker) = (hex(colors.page), hex(colors.ink), hex(colors.link), hex(colors.accent))
        let hover = dark ? "rgba(255,255,255,0.09)" : ink + "14"
        // White keeps the book's colours; the others give the text the theme's ink.
        let recolor = look.theme == .white ? "" : """
            body * { color: inherit !important; background-color: transparent !important; border-color: \(ink) !important; }
            a, a * { color: \(link) !important; }
            """
        let fonts = fontFamilies(look, isChinese: isChinese)
        let refont = fonts.isEmpty ? "" : """
            body, body *:not(pre, pre *, code, code *, kbd, samp, tt, math, math *) { font-family: \(fonts.joined(separator: ", ")) !important; }
            """
        return """
            :root { color-scheme: \(dark ? "dark" : "light"); }
            html { background: \(page) !important; }
            body { background: transparent !important; color: \(ink) !important; max-width: \(Int(look.measure))px !important;
                   margin: 0 auto !important; padding: 36px 56px 140px !important; position: relative; }
            img, svg, video { max-width: 100% !important; height: auto; }
            /* Page numbers (Gutenberg's sit at "left: 92%", inside the narrower measure) go to the margin. */
            [class~="pagenum"], [class~="pageno"], [class~="page-number"] {
                position: absolute !important; left: auto !important; right: 6px !important; text-indent: 0 !important;
                font-size: 11px !important; font-style: normal !important; opacity: 0.55; }
            \(recolor)
            \(refont)
            .lectern-hover { background-color: \(hover) !important; border-radius: 3px;
                           -webkit-box-decoration-break: clone; box-decoration-break: clone; }
            lectern-frame { position: absolute; pointer-events: none; }
            \(highlight(look, hover: hover))
            .lectern-playable .lectern-s, .lectern-playable .lectern-p { cursor: pointer; }
            #lectern-play { position: absolute; display: none; width: 20px; height: 20px; border-radius: 10px;
                            background: \(marker) !important; cursor: pointer; z-index: 2147483647; }
            #lectern-play::after { content: ""; position: absolute; left: 7.5px; top: 5.5px; border-left: 7px solid #fff;
                                   border-top: 4.5px solid transparent; border-bottom: 4.5px solid transparent; }
            """
    }

    /// The sentence being read, in the look's style. A line isn't a border, and the frames lie over the page: neither moves a word.
    private static func highlight(_ look: ReaderLook, hover: String) -> String {
        let read = look.highlight.look(word: nil, sentence: 0, inPlayingParagraph: true, highlight: .sentence(0), playing: false)
        let line = String(format: "#%06x", look.tint.line(on: look.theme))
        let wash = read.wash ? "background-color: \(look.tint.shades(on: look.theme).original.css) !important;" : ""
        let thick: Int? = switch read.shape { case .underline: 2; case .hairline: 1; default: nil }
        let shape = thick.map {
            "text-decoration: underline \($0)px \(line) !important; text-underline-offset: 0.25em !important; text-decoration-skip-ink: none !important;"
        } ?? ""
        var css = """
            .lectern-now { \(wash) \(shape) border-radius: 3px; -webkit-box-decoration-break: clone; box-decoration-break: clone; }
            """
        if read.shape == .outline {   // the script puts one around each line
            css += "\nlectern-frame { z-index: 2147483646; border-radius: 4px; box-shadow: inset 0 0 0 1.5px \(line); }"
        }
        if read.ink == .tint { css += "\n.lectern-now, .lectern-now * { color: \(line) !important; }" }
        if look.theme == .white {   // the book's dark boxes stay, and the line is made for the page
            let bright = String(format: "#%06x", look.tint.bright)
            if read.shape != nil { css += "\n.lectern-on-dark { text-decoration-color: \(bright) !important; }" }
            if read.shape == .outline { css += "\nlectern-frame.lectern-on-dark { box-shadow: inset 0 0 0 1.5px \(bright); }" }
            if read.ink == .tint { css += "\n.lectern-on-dark, .lectern-on-dark * { color: \(bright) !important; }" }
        }
        let ink = String(format: "#%06x", look.colors.ink)
        if read.wash {
            // A link's colour is made for the page and is too faint on the wash; there its line says what it is. In White it is the book's.
            if look.theme != .white { css += "\n.lectern-now, .lectern-now * { color: \(ink) !important; }" }
            css += "\n:any-link .lectern-now, .lectern-now :any-link { text-decoration: underline !important; }"
        }
        guard look.highlight == .spotlight else { return css }
        // While it plays: the rest dimmed, the sentence (and the one you point at) in full ink. The ink is made for the
        // page, so White's boxes, which are the book's, have the page's colour meanwhile, as on the other themes: also those
        // drawn as a picture, or whose colour the book insists on (an id in `:not` counts for more than its classes).
        let dimmed = Shade(hex: look.colors.ink, opacity: look.colors.dimmed).css
        return css + """

            body.lectern-spotlight *:not(.lectern-hover, #lectern-play) { background-color: transparent !important; background-image: none !important; }
            body.lectern-spotlight .lectern-hover { background-color: \(hover) !important; }
            body.lectern-spotlight, body.lectern-spotlight *:not(.lectern-now, .lectern-now *, .lectern-hover, .lectern-hover *) { color: \(dimmed) !important; }
            body.lectern-spotlight .lectern-now, body.lectern-spotlight .lectern-hover { color: \(ink) !important; }
            """
    }

    /// The picked fonts as CSS names, the Latin one first as in `ReaderLook.nsFont`; empty: the book's own.
    private static func fontFamilies(_ look: ReaderLook, isChinese: Bool) -> [String] {
        let chinese = look.chineseFont.family.map { "\"\($0)\"" }
        guard look.font != nil || (isChinese && chinese != nil) else { return [] }
        let latin = look.font ?? .standard
        let name = latin.family.map { "\"\($0)\"" } ?? (latin == .newYork ? "ui-serif" : "system-ui")
        return [name] + [chinese].compactMap { $0 }
    }
}
