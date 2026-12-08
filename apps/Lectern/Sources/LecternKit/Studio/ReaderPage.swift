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

/// The theme on the EPUB's page: its background and ink, a reading measure (page numbers in its
/// margin), the highlight and hover colors and the ▶; the book's own fonts and layout otherwise stay.
public enum ReaderPageStyle {
    public static func css(theme: ReaderTheme) -> String {
        let (page, ink, link, sentence, hover, marker): (String, String, String, String, String, String)
        switch theme {
        case .light: (page, ink, link, sentence, hover, marker) = ("#ffffff", "#1d1d1f", "#0a6bd6", "rgba(255,204,0,0.26)", "rgba(29,29,31,0.07)", "#0a84ff")
        case .sepia: (page, ink, link, sentence, hover, marker) = ("#f8f1e3", "#4e3b28", "#8a5a1c", "rgba(226,169,59,0.3)", "rgba(78,59,40,0.09)", "#a86a1e")
        case .dark: (page, ink, link, sentence, hover, marker) = ("#1c1c1e", "#d8d8da", "#6cb4ff", "rgba(255,204,0,0.2)", "rgba(255,255,255,0.09)", "#0a84ff")
        }
        // Light keeps the book's colors; sepia and dark give the text the theme's ink.
        let recolor = theme == .light ? "" : """
            body * { color: inherit !important; background-color: transparent !important; border-color: \(ink) !important; }
            a, a * { color: \(link) !important; }
            """
        return """
            :root { color-scheme: \(theme == .dark ? "dark" : "light"); }
            html { background: \(page) !important; }
            body { background: transparent !important; color: \(ink) !important; max-width: 680px !important;
                   margin: 0 auto !important; padding: 36px 56px 140px !important; position: relative; }
            img, svg, video { max-width: 100% !important; height: auto; }
            /* Page numbers (Gutenberg's sit at "left: 92%", inside the narrower measure) go to the margin. */
            [class~="pagenum"], [class~="pageno"], [class~="page-number"] {
                position: absolute !important; left: auto !important; right: 6px !important; text-indent: 0 !important;
                font-size: 11px !important; font-style: normal !important; opacity: 0.55; }
            \(recolor)
            .lectern-now { background-color: \(sentence) !important; border-radius: 3px;
                           -webkit-box-decoration-break: clone; box-decoration-break: clone; }
            .lectern-hover:not(.lectern-now) { background-color: \(hover) !important; border-radius: 3px;
                           -webkit-box-decoration-break: clone; box-decoration-break: clone; }
            .lectern-playable .lectern-s, .lectern-playable .lectern-p { cursor: pointer; }
            #lectern-play { position: absolute; display: none; width: 20px; height: 20px; border-radius: 10px;
                            background: \(marker) !important; cursor: pointer; z-index: 2147483647; }
            #lectern-play::after { content: ""; position: absolute; left: 7.5px; top: 5.5px; border-left: 7px solid #fff;
                                   border-top: 4.5px solid transparent; border-bottom: 4.5px solid transparent; }
            """
    }
}
