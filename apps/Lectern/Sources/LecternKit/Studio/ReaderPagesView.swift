import AppKit
import SwiftUI

/// The Read page's Text view in Pages (live-reading round): the chapter laid out in pages the size
/// of the window, like Apple Books, two side by side when it is wide enough. ← / →, Page Up / Down
/// and Space, a sideways swipe, or a click in a margin turn pages; past the last page comes the next
/// chapter, before the first the previous one's end. A click on a sentence plays from it. While the
/// voice reads, the sentence is highlighted and the page turns when the voice moves off the spread,
/// unless you turned pages yourself (*Back to playing* then brings you back). A turn changes the page
/// at once or pushes it sideways, as the reader chose.
///
/// TextKit lays the pages out (one layout manager, one text container per page), so a page breaks
/// between lines; the look is the Scroll view's. The math is in `ReaderPaging.swift`.
struct ReaderPagesView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var book: Book
    var section: BookSection
    var document: ReaderDocument
    var look: ReaderLook
    @State private var info = PagesInfo()

    var body: some View {
        let place = state.readerPlace(bookID: book.id), textID = document.textID
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !state.isReadAloud(document))) { _ in
            let spoken = state.spokenPlace(for: document)
            PagedTextRepresentable(
                content: PagedContent(documentID: textID, segments: document.segments, titleIndex: document.titleIndex,
                                      label: section.label, title: section.title, look: look, playable: document.isPlayable,
                                      columns: place.columns),
                cursor: spoken?.cursor,
                offset: spoken?.offset,
                playing: state.isReadAloud(document),
                following: state.readerFollow.isFollowing,
                startParagraph: state.readerMemory.opening(bookID: book.id, sectionID: section.id),
                startAtEnd: state.readerOpensAtEnd == AppState.readingKey(book.id, section.id),
                events: PagedEvents(
                    tap: { i, target in click(segment: i, target: target) },
                    turned: { state.readerFollow.userScrolled() },
                    edge: { step in edge(step) },
                    top: { state.readerMemory.saveSpot($0, bookID: book.id) },
                    pages: { info = $0; if state.readerOpensAtEnd != nil { state.readerOpensAtEnd = nil } }),
                slides: place.advance == .pagesSlide && !reduceMotion)
                .clipped()   // the pages that slide out don't go over what is beside them
        }
        .overlay(alignment: .bottom) { chrome }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(section.shortTitle), pages")
    }

    /// Under the pages: their numbers; on the last spread, the next chapter.
    private var chrome: some View {
        HStack(spacing: 12) {
            note
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(info.label)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(look.secondaryInk)
                .fixedSize()
            Group {
                if info.isLast, let next = ReaderNavigation.neighbor(of: section.id, in: book, offset: 1) {
                    Button {
                        Task { await state.openReaderSection(next.id, bookID: book.id) }
                    } label: {
                        Label("Next: \(next.shortTitle)", systemImage: "arrow.right").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(QuietLinkStyle(ink: look.link))
                    .padding(.trailing, -QuietLinkStyle.padding)   // its words end where the text does
                    .help(ReaderNextChapter.detail(next, continues: state.readerContinues, stored: state.playableOffline(in: book)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, PageGeometry.outerMargin)
        .frame(height: PageGeometry.bottom - 10)
    }

    @ViewBuilder private var note: some View {
        let problem = document.isLive ? state.readingProblem(document) : nil
        let isUntimed = document.untimedLength != nil
        if document.isLive || isUntimed, state.readerPlayingItem() != document.item {
            Label(problem ?? (isUntimed ? PlaybackBarModel.untimed : "Not rendered: click a sentence to hear it read live"),
                  systemImage: problem != nil ? "exclamationmark.triangle" : isUntimed ? "text.alignleft" : "waveform.badge.mic")
                .font(.system(size: 11))
                .foregroundStyle(look.secondaryInk)
                .lineLimit(1)
        }
    }

    private func click(segment: Int, target: TextTarget?) {
        guard document.isPlayable else { return }
        state.clearReaderSelection()
        Task { await state.playReader(document, segment: segment, target: target) }
    }

    /// Turning past the last page opens the next chapter; before the first, the previous one's end.
    private func edge(_ step: Int) {
        guard let next = ReaderNavigation.neighbor(of: section.id, in: book, offset: step) else { return }
        if step < 0 { state.readerOpensAtEnd = AppState.readingKey(book.id, next.id) }
        Task { await state.openReaderSection(next.id, bookID: book.id) }
    }
}

/// A line of small text that is a button: as high as one, with a fill under the pointer.
private struct QuietLinkStyle: ButtonStyle {
    static let padding: CGFloat = 8
    var ink: Color

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ActionBody(configuration: configuration, shape: shape) { look in
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, Self.padding)
                .frame(height: SecondaryActionStyle.height)
                .foregroundStyle(ink)
                .background { shape.fill(ink.opacity(look == .pressed ? 0.18 : look == .hover ? 0.09 : 0)) }
        }
    }
}

/// What the pages show now (for the numbers under them).
struct PagesInfo: Equatable {
    var pages: Range<Int> = 0..<0
    var count = 0
    var isLast = false

    var label: String {
        guard count > 0, !pages.isEmpty else { return "" }
        let shown = pages.count > 1 ? "\(pages.lowerBound + 1)–\(pages.upperBound)" : "\(pages.lowerBound + 1)"
        return "\(shown) of \(count)"
    }
}

/// The text and look the pages are made of.
struct PagedContent: Equatable {
    /// `ReaderDocument.textID`: the pages open anew for another one.
    var documentID: String
    var segments: [TakeSegment]
    var titleIndex: Int?
    var label: String
    var title: String
    var look: ReaderLook
    var playable: Bool
    var columns: ReaderColumns = .two

    func geometry(in viewport: CGSize) -> PageGeometry {
        PageGeometry(viewport: viewport, textSize: look.size, measure: look.measure, columns: columns)
    }

    /// Whether both have the same lines in the same places: another theme is only drawn.
    func hasSameLayout(as other: PagedContent) -> Bool {
        var other = other
        guard look.layoutKey == other.look.layoutKey else { return false }
        other.look = look
        return self == other
    }
}

struct PagedEvents {
    var tap: (Int, TextTarget?) -> Void
    /// You turned a page (the page stops following the voice).
    var turned: () -> Void
    /// Past the last page (+1) or before the first (-1).
    var edge: (Int) -> Void
    /// Your place, after the pages were laid out or turned: where they opened, else the top of the first one shown.
    var top: (ReaderSpot) -> Void
    var pages: (PagesInfo) -> Void
}

struct PagedTextRepresentable: NSViewRepresentable {
    var content: PagedContent
    var cursor: PlaybackCursor?
    /// How far the voice is in the cursor's paragraph (`SpokenPlace`).
    var offset: Int?
    /// The voice reads the chapter now (it isn't paused).
    var playing = false
    var following: Bool
    var startParagraph: ReaderSpot?
    var startAtEnd: Bool
    var events: PagedEvents
    /// Turning pushes the pages sideways.
    var slides = false

    func makeNSView(context: Context) -> PagedTextCanvas {
        let view = PagedTextCanvas()
        view.update(self)
        return view
    }

    func updateNSView(_ view: PagedTextCanvas, context: Context) {
        view.update(self)
    }
}

/// Draws the pages of a spread and handles clicks, keys and swipes.
final class PagedTextCanvas: NSView {
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private var containers: [NSTextContainer] = []
    private var map: PagedTextMap?
    private var content: PagedContent?
    private var geometry = PageGeometry(viewport: .zero, textSize: ReaderTextSize.standard)
    private var turner = PageTurner(pageCount: 0, columns: 1)
    private var events: PagedEvents?
    private var cursor: PlaybackCursor?
    private var offset: Int?
    private var playing = false
    /// What shows where the voice is, and the parts of the text its inks were put on.
    private var voice = PagedHighlight()
    private var inked: [NSRange] = []
    private var following = true
    private var hover: NSRange?
    /// The mouse; a test has its own.
    var pointer = PointerRest.mouse
    /// Waits for the pointer to rest on the sentence, while the voice reads.
    private var resting: Task<Void, Never>?
    private var opened = false
    private var pendingStart: (paragraph: ReaderSpot?, atEnd: Bool) = (nil, false)
    /// The character the pages opened at or were turned to: another layout shows its page.
    private var place: Int?
    private var slides = false
    private var swipe = CGPoint.zero
    private var swipeTurned = false
    private var lastWheelTurn = Date.distantPast
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true   // what slides: AppKit makes one by itself only when it first draws the page
        storage.addLayoutManager(layoutManager)
        layoutManager.allowsNonContiguousLayout = false
        layoutManager.usesFontLeading = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Updates from SwiftUI

    func update(_ view: PagedTextRepresentable) {
        events = view.events
        slides = view.slides
        let wasFollowing = following
        following = view.following
        var laidOut = false
        let moved = cursor != view.cursor || playing != view.playing, readOn = offset != view.offset
        (cursor, offset, playing) = (view.cursor, view.offset, view.playing)
        if let content, content != view.content, content.hasSameLayout(as: view.content) {
            self.content = view.content
            showVoice(repaint: true)
        } else if content != view.content {
            if content?.documentID != view.content.documentID {
                opened = false
                place = nil
                pendingStart = (view.startParagraph, view.startAtEnd)
            }
            content = view.content
            rebuild()
            relayout()
            laidOut = true
        }
        if moved || following != wasFollowing || laidOut {
            showVoice()
            if following { followCursor(slides: slides && !laidOut) }
            needsDisplay = true
        } else if readOn, following {
            followCursor(slides: slides)   // in the same sentence, which may go on over the page's end
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        guard newSize != old, let content else { return }
        let next = content.geometry(in: newSize)
        if next.pageSize != geometry.pageSize || next.columns != geometry.columns || next.pageRects != geometry.pageRects {
            relayout()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { PageFocus.take(self) }
    }

    // MARK: Text and layout

    private func rebuild() {
        guard let content else { return }
        let map = PagedTextMap(segments: content.segments, titleIndex: content.titleIndex, label: content.label, title: content.title)
        self.map = map
        hover = nil   // a place in the text before
        let look = content.look
        let attributed = NSMutableAttributedString(string: map.text)
        let body = look.nsFont(look.body, bold: false)
        var lineHeights: [NSFont: CGFloat] = [:]   // as SwiftUI makes them, which rounds them by a rule of its own
        for (part, range) in map.parts {
            let style = NSMutableParagraphStyle()
            var font = body
            var kern = Han.kern(for: (map.text as NSString).substring(with: range))
            switch part {
            case .label:
                font = NSFont.systemFont(ofSize: max(10, look.body * 0.66), weight: .semibold)
                kern = 2
                style.alignment = .center
                style.paragraphSpacingBefore = 12
                style.paragraphSpacing = 10
            case .title:
                font = look.nsFont(look.body * 1.75, bold: false)
                style.alignment = .center
                style.paragraphSpacingBefore = map.parts.first?.part == .title ? 12 : 0
                style.paragraphSpacing = 34
            case .paragraph(let i):
                let kind = content.segments[i].kind ?? .text
                style.lineSpacing = look.lineSpacing
                style.paragraphSpacing = look.paragraphSpacing
                style.hyphenationFactor = 0.2
                if kind != .text {
                    font = look.nsFont(look.body * 1.08, bold: true)
                    style.paragraphSpacingBefore = look.paragraphSpacing * 0.8
                }
                if kern != nil {   // with Chinese in it: its lines would be as high as the Chinese font, and aren't in Scroll
                    let height = lineHeights[font] ?? NSHostingView(rootView: Text(verbatim: "国").font(Font(font))).fittingSize.height
                    lineHeights[font] = height
                    (style.minimumLineHeight, style.maximumLineHeight) = (height, height)
                }
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style]
            if let kern { attributes[.kern] = kern }
            // The paragraph's line break takes its style too.
            let styled = NSRange(location: range.location, length: min(range.length + 1, (map.text as NSString).length - range.location))
            attributed.setAttributes(attributes, range: styled)
            if part == .label { attributed.replaceCharacters(in: range, with: (map.text as NSString).substring(with: range).uppercased()) }
        }
        storage.setAttributedString(attributed)
        showVoice(repaint: true)
    }

    /// Finds what the highlight draws where the voice is, and gives the text its inks: temporary attributes, which the
    /// pages are drawn with and not laid out for. `repaint`: all of the text, for another look or another text.
    private func showVoice(repaint: Bool = false) {
        guard let content, let map else { return }
        let before = voice.ink
        voice = cursor.map { PagedHighlight(content.look.highlight, at: $0, playing: playing, in: content.segments, map: map) } ?? PagedHighlight()
        if repaint || voice.ink != before {
            paint(NSRange(location: 0, length: storage.length))
        } else {
            inked.forEach(paint)
        }
        inked = []
        if let wash = voice.wash { ink(wash, .normal) }   // a label read as the heading: its own ink is too faint there
        if let part = voice.inked { ink(part.range, part.look) }
        if voice.ink == .dimmed, isHeadingRead, let label = map.parts.first(where: { $0.part == .label })?.range, label != voice.inked?.range {
            ink(label, Self.color(content.look.colors.secondary))   // it belongs to the title
        }
        if voice.ink == .dimmed, let hover { ink(hover, .normal) }   // what you point at is for reading too
        awaitRest()
        needsDisplay = true
    }

    /// Lets go of the sentence pointed at once the pointer has rested on it while the voice reads.
    private func awaitRest() {
        guard playing, hover != nil else {
            resting?.cancel()
            resting = nil
            return
        }
        guard resting == nil else { return }
        resting = Task { [weak self, pointer] in
            guard await pointer.rested() else { return }
            self?.letGo()
        }
    }

    private func letGo() {
        pointer.letGo()
        hover = nil
        showVoice()
    }

    /// The ink of what isn't read, on the lines in a range.
    private func paint(_ range: NSRange) {
        guard let map, let look = content?.look else { return }
        for (part, line) in map.parts {
            let range = NSIntersectionRange(line, range)
            guard range.length > 0 else { continue }
            let color = part == .label && voice.ink == .normal ? Self.color(look.colors.secondary) : Self.color(voice.ink, look)
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
        }
    }

    private func ink(_ range: NSRange, _ ink: PieceLook.Ink) {
        guard let look = content?.look else { return }
        self.ink(range, Self.color(ink, look))
    }

    private func ink(_ range: NSRange, _ color: NSColor) {
        layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
        inked.append(range)
    }

    /// The voice reads the heading.
    private var isHeadingRead: Bool { cursor.map { $0.segment == map?.titleIndex } ?? false }

    /// Lays the text out in pages for the current size, with your place still in view.
    private func relayout() {
        guard let content else { return }
        geometry = content.geometry(in: bounds.size)
        while !layoutManager.textContainers.isEmpty { layoutManager.removeTextContainer(at: layoutManager.textContainers.count - 1) }
        containers = []
        if bounds.width > 40, bounds.height > 40, storage.length > 0 {
            let size = geometry.pageSize
            while containers.count < 4000 {
                let container = NSTextContainer(size: size)
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                containers.append(container)
                while let height = heightBeforeLastHeading(of: container) { container.size.height = height }
                let range = layoutManager.glyphRange(for: container)
                if NSMaxRange(range) >= layoutManager.numberOfGlyphs || range.length == 0 && containers.count > 1 { break }
            }
        }
        if opened, following, let spoken = spokenCharacter() { place = spoken }
        turner.relayout(pageCount: containers.count, columns: geometry.columns, keeping: place.flatMap(page(ofCharacter:)) ?? turner.first)
        if !opened, !containers.isEmpty {
            opened = true
            openAtStart()
        }
        needsDisplay = true
        report()
    }

    /// How tall a page is without the heading it ends with, which goes to the next page, where its text is; nil: it ends with
    /// text, or is nothing but that heading.
    private func heightBeforeLastHeading(of container: NSTextContainer) -> CGFloat? {
        let glyphs = layoutManager.glyphRange(for: container)
        guard let map, let content, glyphs.length > 0, NSMaxRange(glyphs) < layoutManager.numberOfGlyphs else { return nil }
        let last = layoutManager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
        guard case (.paragraph(let i), let line)? = map.parts.last(where: { $0.range.location <= last }), content.segments[i].kind ?? .text != .text else { return nil }
        let first = layoutManager.glyphIndexForCharacter(at: line.location)
        guard first > glyphs.location else { return nil }
        return layoutManager.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY + 0.5
    }

    /// Where a chapter opens: at the voice while it is followed, else the paragraph you were at
    /// (or the previous chapter's last page, when you turned back into it).
    private func openAtStart() {
        let start = following ? spokenCharacter() ?? startCharacter() : startCharacter()
        if !pendingStart.atEnd, let start, let page = page(ofCharacter: start) {
            turner.show(page: page)
            place = start
        } else {
            turner.show(lastSpread: pendingStart.atEnd)
            place = firstShownCharacter()
        }
    }

    private func startCharacter() -> Int? { pendingStart.paragraph.flatMap { map?.character(at: $0) } }

    private func page(ofCharacter location: Int) -> Int? {
        guard !containers.isEmpty, storage.length > 0 else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(location, storage.length - 1))
        return containers.firstIndex { NSLocationInRange(glyph, layoutManager.glyphRange(for: $0)) }
    }

    private func firstShownCharacter() -> Int? {
        guard containers.indices.contains(turner.first) else { return nil }
        let glyphs = layoutManager.glyphRange(for: containers[turner.first])
        return glyphs.length > 0 ? layoutManager.characterIndexForGlyph(at: glyphs.location) : nil
    }

    // MARK: The voice

    private func sentenceRange(_ cursor: PlaybackCursor?) -> NSRange? {
        guard let cursor, let map else { return nil }
        if let s = cursor.highlight.sentence { return map.sentenceRange(segment: cursor.segment, sentence: s) }
        return map.paragraphRange(segment: cursor.segment)
    }

    private func spokenCharacter() -> Int? {
        guard let cursor, let map else { return nil }
        return PageFollow.character(of: cursor, offset: offset, in: map)
    }

    private func followCursor(slides: Bool) {
        guard let spoken = spokenCharacter(),
              let page = PageFollow.page(toShow: page(ofCharacter: spoken), turner: turner, following: following) else { return }
        if slides { slide(forward: page > turner.first) }
        turner.show(page: page)
        turned(to: spoken)
    }

    // MARK: Turning

    /// `held`: a key repeats, and one slide after the other would only begin.
    private func turn(_ step: Int, held: Bool = false) {
        switch turner.turn(step) {
        case .turned:
            if slides, !held { slide(forward: step > 0) }
            events?.turned()
            turned(to: firstShownCharacter())
        case .pastEnd:
            events?.edge(1)
        case .beforeStart:
            events?.edge(-1)
        }
    }

    /// Other pages show. The sentence pointed at was on the ones before, though it may go on here.
    private func turned(to place: Int?) {
        self.place = place
        if hover != nil {
            hover = nil
            showVoice()
        }
        needsDisplay = true
        report()
    }

    /// The next picture of the pages comes in from the side and pushes the one there now out. Another turn meanwhile starts
    /// a push of its own, from the page that was coming.
    private func slide(forward: Bool) {
        let push = CATransition()
        push.type = .push
        push.subtype = forward ? .fromRight : .fromLeft
        push.duration = 0.28
        push.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(push, forKey: kCATransition)
    }

    private func report() {
        let info = PagesInfo(pages: turner.pages, count: turner.pageCount, isLast: turner.isLastSpread)
        // Where they opened, as it was given: Scroll goes back to the very line.
        let spot = place.flatMap { $0 == startCharacter() ? pendingStart.paragraph : map?.spot(at: $0) }
        DispatchQueue.main.async { [weak self] in
            guard let events = self?.events else { return }
            events.pages(info)
            if let spot { events.top(spot) }
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 126, 116: turn(-1, held: event.isARepeat)       // ←, ↑, Page Up
        case 124, 125, 121: turn(1, held: event.isARepeat)        // →, ↓, Page Down
        case 49: turn(event.modifierFlags.contains(.shift) ? -1 : 1, held: event.isARepeat)   // Space, ⇧Space
        default: super.keyDown(with: event)
        }
    }

    /// A trackpad swipe (sideways, or up and down) turns one page per gesture, the way the content
    /// would move (left or up: the next page); a mouse wheel turns a page per notch.
    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }          // one turn per swipe: ignore the glide
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if event.phase.contains(.began) {
            swipe = .zero
            swipeTurned = false
        }
        if !event.phase.isEmpty {
            swipe.x += dx
            swipe.y += dy
            if !swipeTurned, max(abs(swipe.x), abs(swipe.y)) > 36 {
                swipeTurned = true
                turn((abs(swipe.x) >= abs(swipe.y) ? swipe.x : swipe.y) < 0 ? 1 : -1)
            }
        } else if abs(dy) > 0.5 || abs(dx) > 0.5, Date().timeIntervalSince(lastWheelTurn) > 0.35 {
            lastWheelTurn = Date()                                 // a mouse wheel: a page per notch
            turn((abs(dx) > abs(dy) ? dx : dy) < 0 ? 1 : -1)
        }
    }

    override func swipe(with event: NSEvent) {
        if event.deltaX != 0 { turn(event.deltaX > 0 ? -1 : 1) }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityRoleDescription() -> String? { "pages" }

    /// The text of the pages shown.
    override func accessibilityValue() -> Any? {
        let shown = turner.pages.compactMap { containers.indices.contains($0) ? layoutManager.glyphRange(for: containers[$0]) : nil }
        guard let first = shown.first, let last = shown.last else { return "" }
        let glyphs = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        return (storage.string as NSString).substring(with: layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }

    // MARK: Clicks and hover

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch PageMargins.zone(x: point.x, width: bounds.width, pages: geometry.pageRects) {
        case .previous: turn(-1)
        case .next: turn(1)
        case .text:
            guard content?.playable == true, let ref = sentence(at: point) else { return }
            events?.tap(ref.segment, .sentence(ref.sentence))
            letGo()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let ref = content?.playable == true && !isCovered(at: event.locationInWindow) && pointer.isPointing() ? sentence(at: point) : nil
        let range = ref.flatMap { map?.sentenceRange(segment: $0.segment, sentence: $0.sentence) }
        if range != hover {
            hover = range
            showVoice()
        }
        if ref != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    /// Whether something lies over the pages there (the contents do): a tracking area hears of the pointer all the same.
    private func isCovered(at point: CGPoint) -> Bool {
        guard let top = window?.contentView, let hit = top.hitTest(top.superview?.convert(point, from: nil) ?? point) else { return false }
        return hit !== self
    }

    override func mouseExited(with event: NSEvent) {
        if hover != nil {
            hover = nil
            showVoice()
        }
        NSCursor.arrow.set()
    }

    /// The sentence under a point of a page shown.
    private func sentence(at point: CGPoint) -> SentenceRef? {
        for (slot, page) in turner.pages.enumerated() where geometry.pageRects.indices.contains(slot) {
            let rect = geometry.pageRects[slot]
            guard rect.insetBy(dx: -6, dy: -6).contains(point) else { continue }
            let container = containers[page]
            let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
            var fraction: CGFloat = 0
            let glyph = layoutManager.glyphIndex(for: local, in: container, fractionOfDistanceThroughGlyph: &fraction)
            let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            guard line.insetBy(dx: -4, dy: -3).contains(local) else { return nil }
            return map?.target(at: layoutManager.characterIndexForGlyph(at: glyph))
        }
        return nil
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        Self.color(content.look.colors.page).setFill()
        bounds.fill()
        let palette = content.look.palette
        for (slot, page) in turner.pages.enumerated() where geometry.pageRects.indices.contains(slot) && containers.indices.contains(page) {
            let rect = geometry.pageRects[slot]
            let container = containers[page]
            let glyphs = layoutManager.glyphRange(for: container)
            if let hover, hover != voice.wash { fill(hover, color: palette.hover, in: container, at: rect.origin, glyphs: glyphs) }
            if let wash = voice.wash {
                let endsAtWord = content.look.highlight == .readSoFar && cursor?.highlight.word != nil
                fill(wash, color: cursor?.highlight.sentence == nil ? palette.paragraph : palette.sentence, in: container, at: rect.origin,
                     glyphs: glyphs, after: endsAtWord ? padding(wash).after : 3)
            }
            if let shape = voice.shape {
                let padding = padding(shape.range)
                fill(shape.range, as: shape.look, color: shape.look == .fill ? palette.word : palette.tint, in: container, at: rect.origin,
                     glyphs: glyphs, before: padding.before, after: padding.after, isOne: isHeadingRead && shape.look == .outline)
            }
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: rect.origin)
        }
    }

    /// How far a shape around a range reaches past it, on each side.
    private func padding(_ range: NSRange) -> (before: CGFloat, after: CGFloat) {
        let text = (storage.string as NSString).substring(with: range)
        return (HighlightShape.wordPadding(text, beside: character(range.location - 1), usual: 3),
                HighlightShape.wordPadding(text, beside: character(NSMaxRange(range)), usual: 3))
    }

    /// A shape behind a character range, line by line, on one page: as tall as the type (not
    /// the line's spacing) and as wide as the words on the line plus `before` and `after`, like the
    /// Scroll view's. `isOne`: one shape around all the lines, as around a title.
    private func fill(_ range: NSRange, as shape: PieceLook.Shape = .fill, color: Color, in container: NSTextContainer, at origin: CGPoint,
                      glyphs pageGlyphs: NSRange, before: CGFloat = 3, after: CGFloat = 3, isOne: Bool = false) {
        let glyphs = NSIntersectionRange(layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), pageGlyphs)
        guard glyphs.length > 0 else { return }
        var lines: [CGRect] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { [self] fragment, _, _, lineGlyphs, _ in
            var line = NSIntersectionRange(lineGlyphs, glyphs)
            // Not the space or line break a line ends with.
            while line.length > 1, let c = character(layoutManager.characterIndexForGlyph(at: NSMaxRange(line) - 1)), c.isWhitespace {
                line.length -= 1
            }
            guard line.length > 0 else { return }
            // Not `boundingRect`: Chinese is higher than its line, and then that has the font's widest glyph in it too.
            var box = CGRect.null
            layoutManager.enumerateEnclosingRects(forGlyphRange: line, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                  in: container) { rect, _ in box = box.union(rect) }
            let index = layoutManager.characterIndexForGlyph(at: line.location)
            let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont ?? NSFont.systemFont(ofSize: 17)
            let baseline = fragment.minY + layoutManager.location(forGlyphAt: line.location).y
            lines.append(CGRect(x: box.minX, y: baseline - font.ascender, width: box.width, height: font.ascender - font.descender))
        }
        if isOne, let first = lines.first { lines = [lines.dropFirst().reduce(first) { $0.union($1) }] }
        NSColor(color).setFill()
        for line in lines {
            NSBezierPath(cgPath: HighlightShape.path(shape, around: line.offsetBy(dx: origin.x, dy: origin.y), before: before, after: after,
                                                     fillReach: 2.5)).fill()
        }
    }

    /// The character at a place in the text (nil: past its ends).
    private func character(_ location: Int) -> Character? {
        guard location >= 0, location < storage.length else { return nil }
        let text = storage.string as NSString
        return text.substring(with: text.rangeOfComposedCharacterSequence(at: location)).first
    }

    // MARK: Look

    private static func color(_ ink: PieceLook.Ink, _ look: ReaderLook) -> NSColor {
        switch ink {
        case .normal: color(look.colors.ink)
        case .onMarker: NSColor(look.palette.wordInk)
        case .tint: NSColor(look.palette.tint)
        case .dimmed: color(look.colors.ink).withAlphaComponent(look.colors.dimmed)
        }
    }

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
