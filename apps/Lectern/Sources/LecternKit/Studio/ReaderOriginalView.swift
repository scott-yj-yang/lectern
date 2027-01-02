import SwiftUI
import WebKit

/// The Read page's Original view: the EPUB's own page (its styles and images) with the same sync
/// on the paragraphs Lectern read. The page's JavaScript is off; our script (its own content
/// world) wraps sentences, highlights the one being read, follows the voice and reports clicks.
/// Pages and resources come only from the service, through `BookPageScheme`.
struct ReaderOriginalView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var book: Book
    var section: BookSection
    var document: ReaderDocument?
    var look: ReaderLook
    /// Why the book's page couldn't be had ("": nobody said it in words). It says so in its place, until it is asked for
    /// again: once the service answers, or, offline, from what is stored.
    @State private var problem: String?
    /// Each is a web page of its own: one that failed asks for nothing any more.
    @State private var attempt = 0

    var body: some View {
        Group {
            if problem == nil { page.id(attempt) } else if state.serviceIsAway { ServiceDownPage() } else { missing }
        }
        .onChange(of: state.serviceAnswers) { _, answers in if answers, problem != nil { askAgain() } }
        .onChange(of: state.isOffline) { if problem != nil { askAgain() } }
    }

    private func askAgain() {
        problem = nil
        attempt += 1
    }

    private var missing: some View {
        ContentUnavailableView {
            Label("The original page couldn't be loaded", systemImage: "exclamationmark.triangle")
        } description: {
            Text([problem ?? "", document == nil ? "" : "You can read the chapter in Text meanwhile."].filter { !$0.isEmpty }.joined(separator: " "))
        } actions: {
            Button("Try again") { askAgain() }.buttonStyle(PrimaryActionStyle())
        }
    }

    private var page: some View {
        let css = ReaderPageStyle.css(look, isChinese: document?.isChinese ?? false)
        let playing = document.map(state.isReadAloud) ?? false
        return TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !playing)) { _ in
            let cursor = document.flatMap { state.readerCursor(for: $0) }
            BookPageView(
                bookID: book.id, sectionID: section.id, sync: ReaderPageSync(document: document),
                highlight: ReaderPageHighlight(cursor: cursor, document: document), following: state.readerFollow.isFollowing,
                spotlight: look.highlight == .spotlight && playing, playing: playing, still: reduceMotion,
                css: css, zoom: look.size / ReaderTextSize.standard,
                background: NSColor(look.background),
                startParagraph: ReaderNavigation.openingParagraph(remembered: state.readerMemory.paragraph(bookID: book.id),
                                                                  sectionID: section.id),
                fetch: state.bookPageFetcher(), onEvent: handle)
        }
    }

    private func handle(_ event: BookPageView.Event) {
        switch event {
        case .play(let pid, let sentence):
            guard let document, let i = document.index(ofParagraph: pid) else { return }
            Task { await state.playReader(document, segment: i, target: sentence.map { .sentence($0) }) }
        case .scrolled:
            state.readerFollow.userScrolled()
        case .top(let pid):
            state.rememberReaderParagraph(pid, bookID: book.id)
        case .failed(let error):
            if case APIClientError.unreachable? = error as? APIClientError {
                state.report(error)   // so the whole app knows
                if state.isOffline { return askAgain() }   // what is stored
            }
            problem = state.isOffline ? AppState.notDownloaded : (error as? LocalizedError)?.errorDescription ?? ""
        }
    }
}

extension AppState {
    /// Fetches a page or EPUB resource for the Original view: from the service, the offline store, or the demo's pages.
    /// A page gets a `<base>` at its place in the EPUB (Content-Location), so its own CSS,
    /// images and fonts resolve to `/studio/books/{id}/epub/{path}`. Store or service is decided per request: a page
    /// opened online reads the store after a drop, and one opened offline reads the Studio once it is back.
    func bookPageFetcher() -> @Sendable (String) async throws -> (Data, String?) {
        if isPreview {
            return { path in
                let parts = path.split(separator: "/")   // studio, books, {id}, pages, {sid}
                guard parts.count == 5, parts[3] == "pages",
                      let page = PreviewData.originalPage(bookID: String(parts[2]), sectionID: String(parts[4])) else {
                    throw URLError(.fileDoesNotExist)
                }
                return (page, "text/html")
            }
        }
        let client = self.client
        let store = offline   // nil: this Mac's service, never offline
        return { [weak self] path in
            if let store, await self?.isOffline == true {
                return try Self.storedBookResource(path, store: store, serviceBase: client.baseURL)
            }
            let resource = try await client.bookResource(path: path)
            guard path.contains("/pages/"), let book = path.split(separator: "/").dropFirst(2).first else {
                return (resource.data, resource.mimeType)
            }
            let page = BookPageScheme.localized(resource.data, serviceBase: client.baseURL)
            return (BookPageScheme.based(page, location: resource.location, bookID: String(book)), resource.mimeType)
        }
    }

    /// Offline: `/studio/books/{id}/pages/{sid}` from the stored page (based at its place in the EPUB) and
    /// `/studio/books/{id}/epub/{path}` from the stored EPUB's styles, images and fonts (the path percent-encoded as
    /// requested); anything else isn't there.
    nonisolated static func storedBookResource(_ path: String, store: OfflineStore, serviceBase: URL) throws -> (Data, String?) {
        let prefix = "/studio/books/"
        let parts = path.hasPrefix(prefix)
            ? path.dropFirst(prefix.count).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false) : []
        guard parts.count == 3, let book = parts[0].removingPercentEncoding else { throw URLError(.fileDoesNotExist) }
        switch parts[1] {
        case "pages":
            guard let section = parts[2].removingPercentEncoding,
                  let page = store.page(bookID: book, sectionID: section) else { throw URLError(.fileDoesNotExist) }
            let localized = BookPageScheme.localized(page.data, serviceBase: serviceBase)
            return (BookPageScheme.based(localized, location: page.location, bookID: book), "text/html")
        case "epub":
            guard let (data, type) = store.resource(bookID: book, epubPath: String(parts[2])) else {
                throw URLError(.fileDoesNotExist)
            }
            return (data, type)
        default:
            throw URLError(.fileDoesNotExist)
        }
    }
}

/// WebKit registers for dragged files, and AppKit gives a drag to the deepest view registered for it: a book dropped
/// on the page would reach the web view, which opens nothing but the book's own pages. This one takes no drags, so the
/// window gets them.
public final class BookWebView: WKWebView {
    /// Whether the book's page isn't there yet: from the start, before anything is asked for, until it is loaded and has
    /// its look and its sentences. It stays so when the page can't be loaded.
    public fileprivate(set) var isLoadingPage = true

    public override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    /// ↑ ↓ and Page Up / Down scroll it without a click in it first, as the text.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { PageFocus.take(self) }
    }

    /// Esc is the window's (it closes the contents over the page): the page has no use for it, and WebKit would keep it.
    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { nextResponder?.keyDown(with: event) } else { super.keyDown(with: event) }
    }
}

/// A `WKWebView` showing one book page.
struct BookPageView: NSViewRepresentable {
    enum Event {
        case play(pid: String, sentence: Int?)
        case scrolled
        case top(pid: String)
        case failed(any Error)
    }

    var bookID: String
    var sectionID: String
    var sync: ReaderPageSync
    var highlight: ReaderPageHighlight?
    var following: Bool
    /// Dims everything but the highlight.
    var spotlight = false
    /// The voice reads the page now.
    var playing = false
    /// Reduce Motion is on: the page goes to the voice at once.
    var still = false
    var css: String
    var zoom: Double
    var background: NSColor
    var startParagraph: String?
    var fetch: @Sendable (String) async throws -> (Data, String?)
    var onEvent: (Event) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(context.coordinator.scheme, forURLScheme: BookPageScheme.scheme)
        let world = WKContentWorld.world(name: ReaderPageScript.worldName)
        config.userContentController.addUserScript(WKUserScript(source: ReaderPageScript.source, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: world))
        config.userContentController.add(context.coordinator, contentWorld: world, name: ReaderPageScript.handlerName)
        let web = BookWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false
        web.underPageBackgroundColor = background
        context.coordinator.web = web
        context.coordinator.update(self)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var view: BookPageView
        let scheme: BookSchemeHandler
        weak var web: BookWebView?
        private var page: URL?
        private var ready = false
        private var sent: (sync: ReaderPageSync?, highlight: ReaderPageHighlight?, following: Bool?, spotlight: Bool?, playing: Bool?, css: String?)
            = (nil, nil, nil, nil, nil, nil)
        private let world = WKContentWorld.world(name: ReaderPageScript.worldName)

        init(_ view: BookPageView) {
            self.view = view
            scheme = BookSchemeHandler(bookID: view.bookID, fetch: view.fetch)
        }

        func update(_ view: BookPageView) {
            self.view = view
            scheme.bookID = view.bookID
            scheme.fetch = view.fetch
            guard let web else { return }
            if web.underPageBackgroundColor != view.background { web.underPageBackgroundColor = view.background }
            let url = BookPageScheme.pageURL(bookID: view.bookID, sectionID: view.sectionID)
            if url != page {
                load(url, in: web)
                return
            }
            guard ready else { return }
            if abs(web.pageZoom - view.zoom) > 0.001 {   // the web process takes these three in their order
                run("lectern.holdPlace()")
                web.pageZoom = view.zoom
                run("lectern.returnToPlace()")
            }
            push()
        }

        private func load(_ url: URL, in web: BookWebView) {
            page = url
            ready = false
            web.isLoadingPage = true
            sent = (nil, nil, nil, nil, nil, nil)
            Task {
                // Nothing but the page's own scheme may load (images, fonts, stylesheets included).
                guard let rules = await OfflineRules.shared.list() else {
                    view.onEvent(.failed(NoRules()))
                    return
                }
                let controller = web.configuration.userContentController
                controller.remove(rules)
                controller.add(rules)
                guard page == url else { return }
                web.load(URLRequest(url: url))
            }
        }

        /// Sends what changed to the page's script.
        private func push() {
            var calls: [(String, [String: Any])] = []
            if sent.css != view.css {
                sent.css = view.css
                calls.append(("lectern.setStyle(css)", ["css": view.css]))
            }
            if sent.sync != view.sync {
                let first = sent.sync == nil
                sent.sync = view.sync
                calls.append(("lectern.setup(json)", ["json": view.sync.json]))
                // Else it goes to the voice, with the highlight.
                if first, view.highlight == nil || !view.following, let start = view.startParagraph {
                    calls.append(("lectern.scrollToParagraph(pid)", ["pid": start]))
                }
            }
            if sent.highlight != view.highlight || sent.following != view.following || sent.spotlight != view.spotlight || sent.playing != view.playing {
                let again = sent.following == false && view.following   // "Back to playing"
                sent.highlight = view.highlight
                sent.following = view.following
                sent.spotlight = view.spotlight
                sent.playing = view.playing
                let args: [String: Any] = ["pid": view.highlight?.pid ?? NSNull(), "s": view.highlight?.sentence.map { $0 as Any } ?? NSNull(),
                                           "follow": view.following, "spotlight": view.spotlight, "playing": view.playing, "still": view.still,
                                           "again": again]
                calls.append(("lectern.highlight(pid, s, follow, spotlight, playing, still, again)", args))
            }
            for (body, args) in calls { run(body, args) }
        }

        private func run(_ body: String, _ arguments: [String: Any] = [:]) {
            web?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { _ in }
        }

        // MARK: Navigation: only the page we load, and jumps inside it.

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
            preferences.allowsContentJavaScript = false
            guard let url = action.request.url, let page, url.scheme == BookPageScheme.scheme else { return (.cancel, preferences) }
            var bare = URLComponents(url: url, resolvingAgainstBaseURL: false)
            bare?.fragment = nil
            if bare?.url == page && (action.navigationType == .other || url.fragment != nil) { return (.allow, preferences) }
            return (.cancel, preferences)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            if abs(webView.pageZoom - view.zoom) > 0.001 { webView.pageZoom = view.zoom }
            push()
            // Calls run in their order: once this one is back, the page has what was pushed.
            webView.callAsyncJavaScript("", arguments: [:], in: nil, in: world) { [weak self, page] _ in
                if let self, self.page == page { web?.isLoadingPage = false }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            failed(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            failed(error)
        }

        private func failed(_ error: any Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            view.onEvent(.failed(scheme.pageFailure ?? error))
        }

        // MARK: Messages from the page's script

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "play":
                guard let pid = body["pid"] as? String else { return }
                view.onEvent(.play(pid: pid, sentence: (body["s"] as? NSNumber)?.intValue))
            case "scrolled":
                sent.following = false
                view.onEvent(.scrolled)
            case "top":
                if let pid = body["pid"] as? String { view.onEvent(.top(pid: pid)) }
            default:
                break
            }
        }
    }
}

/// The page isn't shown without the rules that keep it from the network.
private struct NoRules: LocalizedError {
    var errorDescription: String? { "Its offline rules didn't compile." }
}

/// Serves `lectern-book://` requests from the service: the book's pages and EPUB resources only
/// (`BookPageScheme.apiPath`); everything else fails.
@MainActor
final class BookSchemeHandler: NSObject, WKURLSchemeHandler {
    var bookID: String
    var fetch: @Sendable (String) async throws -> (Data, String?)
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Why the page itself, not one of its pictures, couldn't be had. WebKit hands on no more than an error's number.
    private(set) var pageFailure: (any Error)?

    init(bookID: String, fetch: @escaping @Sendable (String) async throws -> (Data, String?)) {
        self.bookID = bookID
        self.fetch = fetch
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        guard let url = urlSchemeTask.request.url, let path = BookPageScheme.apiPath(for: url, bookID: bookID) else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let fetch = self.fetch
        running[id] = Task { [weak self] in
            let result: Result<(Data, String?), any Error>
            do { result = .success(try await fetch(path)) } catch { result = .failure(error) }
            guard let self, self.running.removeValue(forKey: id) != nil else { return }   // stopped meanwhile
            switch result {
            case .success(let (data, mime)):
                let type = mime ?? BookPageScheme.mimeType(forPath: path)
                urlSchemeTask.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count,
                                                     textEncodingName: BookPageScheme.isText(type) ? "utf-8" : nil))
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            case .failure(let error):
                if url == urlSchemeTask.request.mainDocumentURL { pageFailure = error }
                urlSchemeTask.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }
}

/// The compiled "block everything but `lectern-book:`" content rules, shared by every page view.
@MainActor
final class OfflineRules {
    static let shared = OfflineRules()
    private var compiled: WKContentRuleList?

    func list() async -> WKContentRuleList? {
        if let compiled { return compiled }
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "lectern-reader-offline", encodedContentRuleList: BookPageScheme.blockRules)
        compiled = list
        return list
    }
}
