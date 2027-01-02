import SwiftUI

/// The contents over the page: they slide in from the left, and go once you choose a chapter, click the page or press esc.
/// (The toolbar's button and ⌘T open and close them.) Meanwhile they have the keyboard: ↑ ↓ and Return choose a chapter.
struct ReaderContentsDrawer: View {
    static let width: CGFloat = 300

    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var book: Book
    var current: String?
    var look: ReaderLook

    @State private var place = Place()
    @FocusState private var hasKeys: Bool

    /// The window it is in.
    private final class Place { weak var window: NSWindow? }

    private var isOpen: Bool { state.readerShowsContents && !state.readerKeepsContents }

    var body: some View {
        ZStack(alignment: .leading) {
            if isOpen {
                // All of the page beside it: a click there only closes.
                Button { state.closeReaderDrawer() } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close contents")
                ReaderContents(book: book, current: current, look: look, drawer: $hasKeys)
                    .frame(width: Self.width)
                    .overlay(alignment: .trailing) { Rectangle().fill(look.hairline).frame(width: 1) }
                    .compositingGroup()
                    .shadow(color: .black.opacity(look.theme.isDark ? 0.5 : 0.22), radius: 14, x: 3)
                    .accessibilityAction(.escape) { state.closeReaderDrawer() }
                    .transition(.move(edge: .leading))
                    .onDisappear { PageFocus.giveBack(in: place.window) }   // once they are gone: until then the focus is theirs
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .clipped()   // where it slides out, and its shadow
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isOpen)
        .onChange(of: isOpen) { if isOpen { hasKeys = true } }   // opened again while they slid out: they don't appear anew
        .background(WindowReader { [place] in place.window = $0 }.frame(width: 0, height: 0))   // as large as the page it took its clicks
    }
}

/// The book's sections in order; rendered ones carry a waveform and their length. In the drawer, or beside the text.
struct ReaderContents: View {
    @Environment(AppState.self) private var state
    var book: Book
    var current: String?
    var look: ReaderLook
    /// In the drawer, whether they have the keyboard. It goes, as VoiceOver does, to the chapter you are in when they show.
    var drawer: FocusState<Bool>.Binding?
    /// The chapter the keys are at.
    @State private var marked: String?
    @FocusState private var hasOwnKeys: Bool
    private var keys: FocusState<Bool>.Binding { drawer ?? $hasOwnKeys }
    @AccessibilityFocusState private var spoken: String?

    var body: some View {
        let rows = ReaderChapterRow.rows(for: book, stored: state.playableOffline(in: book)), hasKeys = keys.wrappedValue
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    // The book's title is the window's; the list is its contents.
                    Text("Contents")
                        .font(.system(size: 11, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(look.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(rows) { row in
                        ReaderContentsRow(row: row, isCurrent: row.id == current, isMarked: hasKeys && row.id == (marked ?? current), look: look) { open(row.id) }
                            .id(row.id)
                            .accessibilityFocused($spoken, equals: row.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .center) }
                if let drawer { (drawer.wrappedValue, spoken) = (true, current) }
            }
            .focusable()
            .focusEffectDisabled()   // the row shows it
            .focused(keys)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard let next = Self.next(from: marked ?? current, by: press.key == .upArrow ? -1 : 1, in: rows.map(\.id)) else { return .handled }
                marked = next
                proxy.scrollTo(next)
                return .handled
            }
            .onKeyPress(.return) {
                guard let chapter = marked ?? current else { return .ignored }
                open(chapter)
                return .handled
            }
            .onChange(of: hasKeys) { if !hasKeys { marked = nil } }
        }
        .background(look.chrome, ignoresSafeAreaEdges: ReaderLook.pageEdges)
    }

    /// The chapter ↑ or ↓ goes to; nil: there is none further.
    static func next(from chapter: String?, by step: Int, in chapters: [String]) -> String? {
        guard let chapter, let i = chapters.firstIndex(of: chapter) else { return chapters.first }
        return chapters.indices.contains(i + step) ? chapters[i + step] : nil
    }

    private func open(_ sectionID: String) {
        state.closeReaderDrawer()
        Task { await state.openReaderSection(sectionID, bookID: book.id) }
    }
}

struct ReaderContentsRow: View {
    var row: ReaderChapterRow
    var isCurrent: Bool
    /// The keys are at it.
    var isMarked = false
    var look: ReaderLook
    var open: () -> Void
    @State private var hovered = false

    /// How much of the ink lies under a row, and whether its small text takes the ink too: the secondary one is too faint on it.
    static func look(isCurrent: Bool, hovered: Bool) -> (fill: Double, detailIsInk: Bool) {
        (isCurrent ? 0.09 : hovered ? 0.045 : 0, isCurrent || hovered)
    }

    var body: some View {
        let drawn = Self.look(isCurrent: isCurrent, hovered: hovered), secondary = drawn.detailIsInk ? look.ink : look.secondaryInk
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "waveform")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(look.accent)
                    .opacity(row.isRendered ? 1 : 0)
                    .frame(width: 12)
                Text(row.title)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(row.isExcluded ? secondary : look.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let detail = row.detail {
                    Text(detail)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(look.ink.opacity(drawn.fill))
                .strokeBorder(isMarked ? look.accent : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(row.help)
        .accessibilityLabel("\(row.title)\(row.isRendered ? ", rendered" : row.isMissing ? ", isn't downloaded" : "")\(row.detail.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
