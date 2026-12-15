import AppKit
import SwiftUI

/// The Library as covers, like the Books app: the "In the Studio" shelf, then the "In Apple Books" shelf, whose
/// header collapses it. A click selects, ⌘-click toggles, ⇧-click selects a range in display order (⌘⇧ adds it);
/// a double-click opens (a listed book is imported first); a right-click offers the table's actions
/// (`BookActionsMenu`). The selection is the table's, `AppState.librarySelection`; collapsing the shelf drops its
/// cards from it (`AppState.libraryView`). The decisions are `LibraryShelves`, `CoverBadges` and
/// `LibraryGridSelection`.
struct LibraryGrid: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var shelves: LibraryShelves
    @Binding var settings: LibraryViewSettings
    /// Where a ⇧-click range starts: the card clicked last without ⇧.
    @State private var anchor: String?

    static let columnSpacing: CGFloat = 24
    static let rowSpacing: CGFloat = 26

    init(shelves: LibraryShelves, settings: Binding<LibraryViewSettings>) {
        self.shelves = shelves
        self._settings = settings
    }

    var body: some View {
        // A collapsed shelf shows no cards, so it has no part in a ⇧-click range.
        let order = shelves.visible(appleBooksCollapsed: settings.appleShelfCollapsed).map(\.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if !shelves.studio.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(LibraryShelves.studioTitle)
                            .font(Self.headerFont)
                            .accessibilityAddTraits(.isHeader)
                        grid(shelves.studio, order: order)
                    }
                }
                if !shelves.appleBooks.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        if shelves.studio.isEmpty {
                            // Alone, the shelf doesn't collapse (it would leave nothing but its header).
                            shelfHeader(LibraryShelves.appleBooksTitle, count: shelves.appleBooks.count)
                        } else {
                            appleBooksHeader
                        }
                        if !shelves.isAppleBooksCollapsed(settings.appleShelfCollapsed) {
                            grid(shelves.appleBooks, order: order)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // A click between the covers clears the selection (under the cards: it never takes their clicks).
            .background {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { state.librarySelection = []; anchor = nil }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Books")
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

    private func grid(_ rows: [LibraryRow], order: [String]) -> some View {
        let width = CGFloat(settings.coverWidth)
        let columns = [GridItem(.adaptive(minimum: width), spacing: Self.columnSpacing, alignment: .topLeading)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(rows) { row in card(row, width: width, order: order) }
        }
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
