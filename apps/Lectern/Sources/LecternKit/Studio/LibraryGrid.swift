import AppKit
import SwiftUI

/// The Library as covers, like the Books app: the "In the Studio" shelf, then the "In Apple Books" shelf, whose
/// header collapses it. A click selects, ⌘-click toggles, ⇧-click selects a range in display order (⌘⇧ adds it);
/// a double-click opens (a listed book is imported first); a right-click offers the table's actions
/// (`BookActionsMenu`). From the keyboard (once a click has put it in focus): the arrow keys move the selection as the
/// covers are laid out, ⇧-arrows extend it, ⌘A selects every cover shown, Return opens the selected book and Escape
/// clears the selection; the row moved to scrolls into view. The selection is the table's,
/// `AppState.librarySelection`; collapsing the shelf drops its cards from it (`AppState.libraryView`). The decisions
/// are `LibraryShelves`, `CoverBadges`, `LibraryGridSelection` and `LibraryViewSettings.columns`.
struct LibraryGrid: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var shelves: LibraryShelves
    @Binding var settings: LibraryViewSettings
    /// Where a ⇧-click or ⇧-arrow range starts: the card clicked last without ⇧, or moved to with a plain arrow.
    @State private var anchor: String?
    /// Where the arrow keys move from: the card clicked or moved to last.
    @State private var cursor: String?
    /// The width the shelves get, which sets how many covers a row holds (0 until laid out).
    @State private var shelvesWidth = 0.0
    @FocusState private var focused: Bool
    @State private var selectAllKey = SelectAllKey()

    static let columnSpacing: CGFloat = 24
    static let rowSpacing: CGFloat = 26
    private static let margin: CGFloat = 20
    private static let headerSpacing: CGFloat = 14
    private static let shelfSpacing: CGFloat = 30
    private static let arrowKeys: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow]

    init(shelves: LibraryShelves, settings: Binding<LibraryViewSettings>) {
        self.shelves = shelves
        self._settings = settings
    }

    var body: some View {
        // The cards shown, shelf by shelf: a collapsed shelf shows none, so it has no part in a ⇧-click range or in the
        // arrow keys' moves.
        let visible = shelves.visibleShelves(appleBooksCollapsed: settings.appleShelfCollapsed).map { $0.map(\.id) }
        let order = visible.flatMap { $0 }
        GeometryReader { page in
            // The shelves' width once laid out (the page's, less the margins, until then) sets the columns, so the rows
            // the arrow keys move over are the ones on screen.
            let width = shelvesWidth > 0 ? shelvesWidth : page.size.width - 2 * Self.margin
            let columns = settings.columns(fitting: width, spacing: Self.columnSpacing) ?? 1
            ScrollViewReader { proxy in
                ScrollView {
                    shelvesStack(order: order, columns: columns, width: width)
                        // At least the page's height, so a click below the last row lands on the background too.
                        .frame(minHeight: max(0, page.size.height - page.safeAreaInsets.top - page.safeAreaInsets.bottom),
                               alignment: .top)
                        // A click between or below the covers clears the selection (under the cards: it never takes
                        // their clicks).
                        .background {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture {
                                    clearSelection()
                                    focused = true
                                }
                        }
                }
                // Fewer books than before end higher up than the page was, and a lazy stack could stay blank there. So what
                // a search finds is a page of its own, from its top; a shelf that closes leaves its name in sight.
                .id(state.libraryQuery)
                .onChange(of: settings.appleShelfCollapsed) { if settings.appleShelfCollapsed { proxy.scrollTo(Self.appleHeaderID) } }
                .focusable(interactions: .edit)   // takes keys, like a table (and a click focuses it: `click`)
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(keys: Self.arrowKeys) { press in
                    arrow(press, shelves: visible, columns: columns, proxy: proxy)
                }
                .onKeyPress(.return) { openSelected(order: order) }
                .onKeyPress(.escape) {
                    guard !state.librarySelection.isEmpty else { return .ignored }
                    clearSelection()
                    return .handled
                }
                // Edit › Select All chosen with the pointer, if the menu offers it here (⌘A comes through
                // `selectAllKey`).
                .onCommand(#selector(NSStandardKeyBindingResponding.selectAll(_:))) { selectAll(order) }
            }
        }
        .background(WindowReader { selectAllKey.window = $0 })
        .onChange(of: focused, initial: true) { selectAllKey.active = focused }
        .onAppear {
            // What shows now (not when this appeared): `AppState` has the rows and the view settings.
            selectAllKey.action = { selectAll(state.libraryView.shown(state.libraryRows).map(\.id)) }
            selectAllKey.start()
        }
        .onDisappear { selectAllKey.stop() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Books")
    }

    /// The shelves as one lazy stack of headers and rows (`LibraryShelves.rows`), so an arrow key can scroll to a row
    /// that hasn't been drawn yet; each card sits at the start of its column, as in a grid of `columns` equal columns.
    private func shelvesStack(order: [String], columns: Int, width: Double) -> some View {
        let columnWidth = max(0, (width - Double(columns - 1) * Self.columnSpacing) / Double(columns))
        let collapsed = shelves.isAppleBooksCollapsed(settings.appleShelfCollapsed)
        return LazyVStack(alignment: .leading, spacing: 0) {
            if !shelves.studio.isEmpty {
                Text(LibraryShelves.studioTitle)
                    .font(Self.headerFont)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, Self.headerSpacing)
                rows(shelves.studio, columns: columns, columnWidth: columnWidth, order: order)
            }
            if !shelves.appleBooks.isEmpty {
                Group {
                    if shelves.studio.isEmpty {
                        // Alone, the shelf doesn't collapse (it would leave nothing but its header).
                        shelfHeader(LibraryShelves.appleBooksTitle, count: shelves.appleBooks.count)
                    } else {
                        appleBooksHeader
                    }
                }
                .id(Self.appleHeaderID)
                .padding(.top, shelves.studio.isEmpty ? 0 : Self.shelfSpacing)
                .padding(.bottom, collapsed ? 0 : Self.headerSpacing)
                if !collapsed { rows(shelves.appleBooks, columns: columns, columnWidth: columnWidth, order: order) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { shelvesWidth = $0 }
        .padding(.horizontal, Self.margin)
        .padding(.top, 18)
        .padding(.bottom, 28)
    }

    /// One row of a shelf: its id (`rowID`, where an arrow key scrolls to) and its cards.
    private struct ShelfRow: Identifiable {
        var id: String
        var index: Int
        var cards: [LibraryRow]
    }

    private static let appleHeaderID = "apple books"
    private static func rowID(_ firstCard: String) -> String { "row:\(firstCard)" }

    private func rows(_ shelf: [LibraryRow], columns: Int, columnWidth: Double, order: [String]) -> some View {
        let width = CGFloat(settings.coverWidth)
        let rows = LibraryShelves.rows(shelf, columns: columns).enumerated().map { i, cards in
            ShelfRow(id: Self.rowID(cards[0].id), index: i, cards: cards)
        }
        return ForEach(rows) { row in
            HStack(alignment: .top, spacing: Self.columnSpacing) {
                ForEach(row.cards) { card($0, width: width, order: order).frame(width: columnWidth, alignment: .topLeading) }
            }
            .padding(.top, row.index == 0 ? 0 : Self.rowSpacing)
        }
    }

    private static let headerFont = Font.system(size: 16, weight: .semibold)

    // MARK: Shelves

    /// A shelf's name and how many books it holds, without the collapse chevron.
    private func shelfHeader(_ title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(Self.headerFont)
            Text("\(count)").font(.system(size: 16)).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count) book\(count == 1 ? "" : "s")")
        .accessibilityAddTraits(.isHeader)
    }

    private var appleBooksHeader: some View {
        let collapsed = settings.appleShelfCollapsed
        let count = shelves.appleBooks.count
        return Button(action: toggleAppleBooks) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(LibraryShelves.appleBooksTitle).font(Self.headerFont)
                Text("\(count)").font(.system(size: 16)).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsed ? "Show the books in Apple Books" : "Hide the books in Apple Books")
        .accessibilityLabel("\(LibraryShelves.appleBooksTitle), \(count) book\(count == 1 ? "" : "s")")
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isHeader)
    }

    /// Collapsing drops the shelf's cards from the selection (`AppState.libraryView`): the action bar must not reach a
    /// hidden card.
    private func toggleAppleBooks() {
        let collapse = !settings.appleShelfCollapsed
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { settings.appleShelfCollapsed = collapse }
    }

    // MARK: Cards

    private func card(_ row: LibraryRow, width: CGFloat, order: [String]) -> some View {
        let download = state.isRemote ? state.downloadBadges[row.id] : nil
        return CoverCard(row: row, image: state.covers[row.book?.id ?? row.id],
                         badges: CoverBadges.of(row, download: download, showsRenderState: !state.isOffline),
                         step: state.importSteps[row.id],
                         width: width, selected: state.librarySelection.contains(row.id))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { open(row) }
            .simultaneousGesture(TapGesture().onEnded {
                // Each click of a double-click ends a tap: the second (click count 2) leaves the selection alone.
                click(row.id, modifiers: ClickModifiers(flags: NSEvent.modifierFlags),
                      clickCount: LibraryGridSelection.clickCount(of: NSApp.currentEvent), order: order)
            })
            .contextMenu {
                let keys = LibraryGridSelection.menuKeys(clicked: row.id, selection: state.librarySelection, order: order)
                BookActionsMenu(bookIDs: keys)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { click(row.id, modifiers: [], order: order) }
            .accessibilityAction(named: "Open") { open(row) }
            .task(id: row.id) { await loadCover(row) }
    }

    private func click(_ key: String, modifiers: ClickModifiers, clickCount: Int = 1, order: [String]) {
        let result = LibraryGridSelection.click(key, modifiers: modifiers, clickCount: clickCount,
                                                current: state.librarySelection, anchor: anchor, order: order)
        state.librarySelection = result.selection
        anchor = result.anchor
        cursor = key
        focused = true   // the keys act on the covers from now on
    }

    private func clearSelection() {
        state.librarySelection = []
        anchor = nil
        cursor = nil
    }

    /// An arrow key (`LibraryGridSelection.arrow`) moves the selection (`LibraryGridSelection.move`) and scrolls the card
    /// it moved to into view.
    private func arrow(_ press: KeyPress, shelves: [[String]], columns: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let key = LibraryGridSelection.arrow(press.key, modifiers: press.modifiers),
              let moved = LibraryGridSelection.move(key.move, extending: key.extending, current: state.librarySelection,
                                                    anchor: anchor, cursor: cursor, shelves: shelves, columns: columns)
        else { return .ignored }
        state.librarySelection = moved.selection
        anchor = moved.anchor
        cursor = moved.cursor
        let rows = shelves.flatMap { LibraryShelves.rows($0, columns: columns) }
        if let card = moved.cursor, let row = rows.first(where: { $0.contains(card) }) {
            proxy.scrollTo(Self.rowID(row[0]))   // the least scrolling that shows the whole row
        }
        return .handled
    }

    private func selectAll(_ order: [String]) {
        let all = LibraryGridSelection.selectAll(order)
        state.librarySelection = all.selection
        anchor = all.anchor
        cursor = all.cursor
    }

    /// Return opens the selected book, as a double-click does, when exactly one card is selected.
    private func openSelected(order: [String]) -> KeyPress.Result {
        guard let key = LibraryGridSelection.single(state.librarySelection, order: order),
              let row = shelves.ordered.first(where: { $0.id == key }) else { return .ignored }
        open(row)
        return .handled
    }

    private func open(_ row: LibraryRow) {
        Task { await state.openItem(row.item) }
    }

    /// As the card appears: a listed book's cover from Apple Books, a book's from the Studio (or the offline store).
    private func loadCover(_ row: LibraryRow) async {
        if row.item.isListed {
            await state.loadLibraryCover(row.item)
        } else if let book = row.book, book.hasCover, state.covers[book.id] == nil {
            await state.loadCover(bookID: book.id)
        }
    }
}

/// ⌘A for the covers. AppKit offers ⌘A to Edit › Select All before any view sees the key, and the menu keeps it even
/// while that item is disabled; in a snapshot run's window, with the covers in focus, it was disabled (nothing in the
/// responder chain answered `selectAll:`, `onCommand` included). So while the covers have focus (`active`), a local
/// monitor, which sees events before the menu does, takes ⌘A when it is for their window and leaves every other key
/// and window alone.
@MainActor final class SelectAllKey {
    weak var window: NSWindow?
    var active = false
    var action: () -> Void = {}
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard LibraryGridSelection.isSelectAll(event) else { return event }
            let windowNumber = event.windowNumber
            let taken = MainActor.assumeIsolated { self?.take(windowNumber: windowNumber) ?? false }
            return taken ? nil : event
        }
    }

    private func take(windowNumber: Int) -> Bool {
        guard let window,
              LibraryGridSelection.takesSelectAll(coversFocused: active, ownWindow: window.windowNumber == windowNumber,
                                                  editingText: window.firstResponder is NSText)
        else { return false }
        action()
        return true
    }

    /// Removes the monitor and lets go of the action: it holds the grid, which holds this helper.
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        action = {}
    }
}

/// Hands over the window a view is in (nil once it leaves it).
struct WindowReader: NSViewRepresentable {
    var found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { ReaderView(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        let found: (NSWindow?) -> Void

        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found(window)
        }
    }
}

/// One book on a shelf: the cover at 2:3 with its badges in the corners (reading status top left, availability or
/// download top right, render state or import step bottom right), then the title (two lines) and the author. The
/// selection ring is the accent color, or neutral grey while the window isn't active (like the table's selection).
struct CoverCard: View {
    @Environment(\.appearsActive) private var appearsActive
    var row: LibraryRow
    var image: NSImage?
    var badges: CoverBadges
    /// Opening a listed book: "Preparing…", "Downloading from iCloud…", or why it failed.
    var step: ImportStep?
    var width: CGFloat
    var selected: Bool

    static let aspect: CGFloat = 2.0 / 3.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BookCover(title: row.title, image: image, width: width, aspect: Self.aspect)
                .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
                .overlay(alignment: .topLeading) { readingBadge }
                .overlay(alignment: .topTrailing) { availabilityBadge }
                .overlay(alignment: .bottomTrailing) { renderBadge }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(appearsActive ? Color.accentColor : Color.secondary, lineWidth: 3)
                            .padding(-5)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                if !row.author.isEmpty {
                    Text(row.author)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badges.accessibilityLabel)
        .accessibilityValue(step?.title ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var readingBadge: some View {
        if let reading = badges.reading {
            CoverBadge {
                Image(systemName: ReadingStatusChip.icon(reading))
                    .foregroundStyle(ReadingStatusChip.color(reading))
            }
            .help(reading.title)
        }
    }

    @ViewBuilder private var availabilityBadge: some View {
        if let availability = badges.availability {
            CoverBadge { Text(availability) }
        } else if let download = badges.download {
            CoverBadge {
                Image(systemName: DownloadBadgeChip.icon(download))
                    .foregroundStyle(DownloadBadgeChip.color(download))
            }
            .help(download.title)
        }
    }

    @ViewBuilder private var renderBadge: some View {
        if let step {
            CoverBadge {
                if case .failed = step {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.orange)
                } else {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text(step.title)
                    }
                }
            }
            .help(step.title)
        } else if let text = badges.render, let status = row.status {
            CoverBadge {
                HStack(spacing: 3) {
                    if let symbol = badges.renderSymbol {
                        Image(systemName: symbol).foregroundStyle(LibraryStatusChip.color(status))
                    }
                    Text(text).monospacedDigit()
                }
            }
            .help(status.title)
        }
    }
}

/// A small capsule on a cover: dark and translucent with light text, so it reads on any cover in light and dark mode.
private struct CoverBadge<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .foregroundStyle(.white)
            .background(Capsule().fill(.black.opacity(0.62)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
            .padding(6)
    }
}

extension LibraryGridSelection {
    /// The click count of the event being handled (2 for a double-click's second click). Only a mouse event has one
    /// (asking any other raises), so anything else counts as a single click.
    static func clickCount(of event: NSEvent?) -> Int {
        guard let event else { return 1 }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            return event.clickCount
        default:
            return 1
        }
    }
}

extension ClickModifiers {
    /// The keys held during a click (⌘ and ⇧; any other key is ignored).
    init(flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

extension LibraryGridSelection {
    /// ⌘A: a key-down of A with ⌘ and no other modifier (caps lock doesn't matter).
    static func isSelectAll(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "a" else { return false }
        return event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }

    /// Whether the covers take a ⌘A: only while they have focus, for their own window, and with no text being edited
    /// there (a text field's editor is first responder: the search field keeps ⌘A for its text).
    static func takesSelectAll(coversFocused: Bool, ownWindow: Bool, editingText: Bool) -> Bool {
        coversFocused && ownWindow && !editingText
    }

    /// An arrow key as the grid takes it: the move, and whether ⇧ extends the selection. Nil for any other key, and for
    /// an arrow with ⌘, ⌥ or ⌃ (those keep their own meanings).
    static func arrow(_ key: KeyEquivalent, modifiers: EventModifiers) -> (move: GridMove, extending: Bool)? {
        guard modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        let move: GridMove
        switch key {
        case .leftArrow: move = .left
        case .rightArrow: move = .right
        case .upArrow: move = .up
        case .downArrow: move = .down
        default: return nil
        }
        return (move, modifiers.contains(.shift))
    }
}
