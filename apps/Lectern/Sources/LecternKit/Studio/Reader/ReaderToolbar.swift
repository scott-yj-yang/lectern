import AppKit
import SwiftUI

/// The one row over the text: contents, ‹ the chapter ›, Text or Original, Aa and ⋯, on the page's own colour. *Play this
/// chapter* (something else plays) and *Tune this passage* (sentences are selected) come into it when they apply. While the
/// voice reads and nothing needs it, it fades (`ReaderChrome`); its place stays, so the text doesn't move, and the text softens
/// out under it (`SoftEdge`).
struct ReaderToolbar: View {
    static let height: CGFloat = 44

    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    var book: Book
    var section: BookSection?
    var document: ReaderDocument?
    var place: ReaderPlace
    var look: ReaderLook
    /// The app's own, light or dark, whatever the page's theme: the Aa menu is the window's.
    var appScheme: ColorScheme
    /// The pointer over the whole page.
    var pointer: PointerIdle
    /// The room for the text under the toolbar, and so for the Aa menu.
    var pageSize: CGSize
    /// The Aa menu is open.
    @Binding var isAppearanceOpen: Bool
    /// It has faded.
    @Binding var isAway: Bool

    @State private var isPointerInside = false
    @State private var isMenuOpen = false
    @State private var press = PopoverPress()
    @FocusState private var hasFocus: Bool

    var body: some View {
        let playable = PlaybackBarModel.offersPage(document, nowPlaying: state.nowPlaying, isOffline: state.isOffline) ? document : nil
        // Only where the selection shows.
        let selected = showsOriginal || place.layout == .pages ? nil : document.flatMap { state.readerSelectedSentences(in: $0) }
        let shows = ReaderChrome.showsToolbar(
            playing: state.player.isPlaying, idle: pointer.isIdle, pointerInside: isPointerInside, popoverOpen: isAppearanceOpen || isMenuOpen,
            drawerOpen: state.readerShowsContents && !state.readerKeepsContents, focusInside: hasFocus, reduceMotion: reduceMotion,
            voiceOver: voiceOver, offersAction: playable != nil || selected != nil, fades: state.readerFadesToolbar)
        HStack(spacing: 8) {
            contentsButton
            middle(playable: playable, selected: selected).frame(maxWidth: .infinity, alignment: .leading)
            if ReaderLook.hasOriginalPages(book) { viewSwitch }
            HStack(spacing: 2) {
                appearanceButton
                optionsMenu
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .foregroundStyle(look.ink)
        .background(look.background, ignoresSafeAreaEdges: ReaderLook.pageEdges)
        .overlay(alignment: .bottom) { Rectangle().fill(look.hairline).frame(height: 1) }
        .focused($hasFocus)
        .onHover { isPointerInside = $0 }
        .opacity(shows ? 1 : 0.001)   // at 0 it is gone for the keyboard and for Voice Control too
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: shows)
        .onChange(of: shows, initial: true) { isAway = !shows }
        .task(id: pointer.isIdle) { await pointer.rests() }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in isMenuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            isMenuOpen = false
            pointer.moved()   // in the menu
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reading")
    }

    private var showsOriginal: Bool { place.view == .original && ReaderLook.hasOriginalPages(book) }

    private var contentsButton: some View {
        Button("Contents", systemImage: "list.bullet") { state.toggleReaderContents() }
            .buttonStyle(IconActionStyle())
            .help(state.readerShowsContents ? "Hide the contents (⌘T)" : "Show the contents (⌘T)")
            .accessibilityValue(state.readerShowsContents ? "Shown" : "Hidden")
    }

    /// The chapter, and what applies to it now. A button keeps its words: the count goes first, then the title, then *Play this
    /// chapter*. Where even *Tune this passage* has no room, a click on a sentence and the text's own menu still do both.
    private func middle(playable: ReaderDocument?, selected: Int?) -> some View {
        ViewThatFits(in: .horizontal) {
            if playable != nil || selected != nil {
                HStack(spacing: 10) { chapter(); actions(playable, selected, counts: true) }
                HStack(spacing: 10) { chapter(); actions(playable, selected, counts: false) }
                HStack(spacing: 10) { chapter(showsTitle: false); actions(playable, selected, counts: false) }
                if playable != nil, selected != nil { HStack(spacing: 10) { chapter(showsTitle: false); actions(nil, selected, counts: false) } }
            }
            chapter(leastTitle: 0)
        }
    }

    private func chapter(showsTitle: Bool = true, leastTitle: CGFloat = 110) -> some View {
        HStack(spacing: 0) {
            arrow("Previous chapter", "chevron.left", "⌘[", -1)
            if showsTitle {
                Text(section?.shortTitle ?? "")
                    .font(.system(size: 12.5))
                    .foregroundStyle(look.secondaryInk)
                    .lineLimit(1)
                    .help(section?.displayTitle ?? "")
                    .frame(minWidth: leastTitle, idealWidth: leastTitle, maxWidth: 260)   // › stays where it is, whatever the title
            }
            arrow("Next chapter", "chevron.right", "⌘]", 1)
        }
    }

    private func arrow(_ title: String, _ symbol: String, _ keys: String, _ offset: Int) -> some View {
        let next = section.flatMap { ReaderNavigation.neighbor(of: $0.id, in: book, offset: offset) }
        return Button(title, systemImage: symbol) {
            if let next { Task { await state.openReaderSection(next.id, bookID: book.id) } }
        }
        .buttonStyle(IconActionStyle(size: 28))
        .disabled(next == nil)
        .help("\(title) (\(keys))")
    }

    private func actions(_ playable: ReaderDocument?, _ selected: Int?, counts: Bool) -> some View {
        HStack(spacing: 8) {
            if let playable {
                Button("Play this chapter", systemImage: "play.fill") { Task { await state.playPage(playable) } }
                    .buttonStyle(SecondaryActionStyle())
                    .help("Play this chapter from the paragraph you are reading")
            }
            if let selected {
                if counts {
                    Text("\(selected) sentence\(selected == 1 ? "" : "s")")
                        .font(.system(size: 12))
                        .foregroundStyle(look.secondaryInk)
                }
                Button("Tune this passage") { Task { await state.tuneReaderSelection(bookID: book.id) } }
                    .buttonStyle(SecondaryActionStyle())
                    .help("Make the selected sentences the passage on Tune, to try takes of them")
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private var viewSwitch: some View {
        ChoiceBar("View", selection: Binding(get: { place.view }, set: { view in state.changeReaderPlace(bookID: book.id) { $0.view = view } }),
                  items: [ChoiceItem(value: .text, title: "Text", help: "The words the narrator reads"),
                          ChoiceItem(value: .original, title: "Original", help: "The book's own pages")], size: .compact)
            .foregroundStyle(look.strongInk, look.quietInk)   // else the other one is in half the ink
    }

    private var appearanceButton: some View {
        Button("Appearance", systemImage: "textformat") { isAppearanceOpen = press.opens() }
            .buttonStyle(IconActionStyle { press.begin(isOpen: isAppearanceOpen, at: ProcessInfo.processInfo.systemUptime) })
            .help("Theme, font, size, turning pages and the highlight")
            .popover(isPresented: $isAppearanceOpen, arrowEdge: .bottom) {
                ReaderAppearancePopover(book: book, document: document, maxHeight: pageSize.height, pageSize: pageSize)
                    .environment(\.colorScheme, appScheme)
            }
            .onChange(of: isAppearanceOpen) {
                guard !isAppearanceOpen else { return state.closeReaderDrawer() }
                press.closed(at: ProcessInfo.processInfo.systemUptime)
                pointer.moved()   // in the menu
            }
    }

    private var optionsMenu: some View {
        Menu {
            Toggle("Continue to next chapter", isOn: Binding(get: { state.readerContinues }, set: { state.setReaderContinues($0) }))
            Divider()
            Toggle("Keep contents open", isOn: Binding(get: { state.readerKeepsContents }, set: { state.setReaderKeepsContents($0) }))
            Toggle("Keep library open", isOn: Binding(get: { state.readerKeepsLibrary }, set: { state.setReaderKeepsLibrary($0) }))
            if !reduceMotion, !voiceOver {   // else it never does
                Toggle("Fade the toolbar while playing", isOn: Binding(get: { state.readerFadesToolbar }, set: { state.setReaderFadesToolbar($0) }))
            }
        } label: {
            Label("Reading options", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(IconActionStyle())
        .fixedSize()
        .help("Reading options")
    }
}

/// The top of the text while the toolbar over it is away: no line is cut through at an edge nobody sees, it goes out softly.
/// Only colour over the text, so nothing moves.
struct SoftEdge: View {
    /// The line that scrolling by screen goes on at, with its highlight, is under it (`ScreenAdvance.margin`).
    static let height: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var page: Color
    var isShown: Bool

    var body: some View {
        // All page at the very edge, so nothing shows there where the text begins.
        LinearGradient(stops: [(1, 0), (1, 0.15), (0.75, 0.45), (0.25, 0.8), (0, 1)].map { .init(color: page.opacity($0.0), location: $0.1) },
                       startPoint: .top, endPoint: .bottom)
            .frame(height: Self.height)
            .opacity(isShown ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isShown)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
