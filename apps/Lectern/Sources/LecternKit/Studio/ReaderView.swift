import AppKit
import SwiftUI

/// Read: the book like in Books, and its rendered chapters played from any sentence with the
/// text following the voice (reader round). One column: the chapter, as Lectern's text or the EPUB's own page, under a slim
/// toolbar; the contents come over it when asked for, or stay beside it. The window's player (`PlaybackBar`) plays it.
package struct ReaderView: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var appScheme
    var book: Book
    @State private var pointer = PointerIdle()
    /// The room for the text, under the toolbar.
    @State private var pageSize = CGSize(width: 1000, height: 556)
    @State private var isAppearanceOpen = false
    /// The toolbar has faded.
    @State private var isToolbarAway = false

    package init(book: Book) { self.book = book }

    package var body: some View {
        let place = state.readerPlace(bookID: book.id)
        let look = ReaderLook(place, appScheme: appScheme)
        let section = state.readerSection(of: book)
        let document = section.flatMap { state.readerDocument(bookID: book.id, sectionID: $0.id) }
        HStack(spacing: 0) {
            if state.readerShowsContents, state.readerKeepsContents {
                ReaderContents(book: book, current: section?.id, look: look)
                    .frame(width: 250)
                    .overlay(alignment: .trailing) { Rectangle().fill(look.hairline).frame(width: 1) }
            }
            VStack(spacing: 0) {
                ReaderToolbar(book: book, section: section, document: document, place: place, look: look, appScheme: appScheme,
                              pointer: pointer, pageSize: pageSize, isAppearanceOpen: $isAppearanceOpen, isAway: $isToolbarAway)
                ZStack(alignment: .bottom) {
                    if let section {
                        content(section: section, document: document, place: place, look: look)
                            .overlay(alignment: .top) { SoftEdge(page: look.background, isShown: isToolbarAway) }
                            .accessibilityHidden(state.readerShowsContents && !state.readerKeepsContents)   // they lie over it
                    }
                    // Over Pages, above the page numbers.
                    let inset: CGFloat = showsPages(place) ? PageGeometry.bottom : 16
                    if let section {
                        backToPlaying(section: section, look: look, inset: inset)
                        chapterEnded(section: section, look: look, inset: inset)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
                .overlay {   // the Aa menu, and the player's list of voices
                    MenuClickShield(isMenuOpen: isAppearanceOpen || state.choosingLiveVoice != nil) {
                        isAppearanceOpen = false
                        state.choosingLiveVoice = nil
                    }
                }
                .overlay { ReaderContentsDrawer(book: book, current: section?.id, look: look) }
            }
        }
        .background(look.background, ignoresSafeAreaEdges: ReaderLook.pageEdges)
        .background { largerWithoutShift }
        .onContinuousHover { _ in pointer.moved() }
        .environment(\.colorScheme, look.colorScheme)
        .task(id: section.map { "\(book.id)/\($0.id)" }) {
            guard let section else { return }
            await state.loadReader(bookID: book.id, sectionID: section.id)
        }
        .onChange(of: state.serviceAnswers) { _, answers in   // again: a chapter that couldn't be had
            if answers, let section, document == nil { Task { await state.loadReader(bookID: book.id, sectionID: section.id) } }
        }
        .onChange(of: state.chapterToReadAlong, initial: true) { _, sectionID in
            if let sectionID { state.readsAlong(true, bookID: book.id, sectionID: sectionID) }
        }
        .onChange(of: book.id) { state.closeReaderDrawer() }
        .onDisappear { state.closeReaderDrawer() }
    }

    /// ⌘= is ⌘+ on keyboards where + needs Shift; the Go menu's item only knows +.
    private var largerWithoutShift: some View {
        Button("Larger text") { state.changeReaderSize(1) }
            .keyboardShortcut("=", modifiers: .command)
            .opacity(0)
            .accessibilityHidden(true)
    }

    private func showsPages(_ place: ReaderPlace) -> Bool {
        place.showsPages(hasOriginalPages: ReaderLook.hasOriginalPages(book))
    }

    @ViewBuilder
    private func content(section: BookSection, document: ReaderDocument?, place: ReaderPlace, look: ReaderLook) -> some View {
        if document == nil, state.serviceIsAway {
            ServiceDownPage()   // the sidebar, which says so on the other pages, is away
        } else if place.view == .original && ReaderLook.hasOriginalPages(book) {
            ReaderOriginalView(book: book, section: section, document: document, look: look)
                .id("\(book.id)/\(section.id)")
        } else if let document, showsPages(place) {
            ReaderPagesView(book: book, section: section, document: document, look: look)
                .id(document.textID)
        } else if let document {
            ReaderTextView(book: book, section: section, document: document, look: look)
                .id(document.textID)
        } else if let problem = state.missingText(bookID: book.id, sectionID: section.id) {
            ReaderMissingText(problem: problem) { await state.askAgainForText(bookID: book.id, sectionID: section.id) }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Playback stopped at this chapter's end (going on is off): on with the next one, which plays. The card at the text's end,
    /// and the link under Pages, only open it.
    @ViewBuilder private func chapterEnded(section: BookSection, look: ReaderLook, inset: CGFloat) -> some View {
        if let next = state.nextOffered(over: section, in: book) {
            Button {
                Task { await state.playOffered(next.id, bookID: book.id) }
            } label: {
                Label("Play next: \(next.shortTitle)", systemImage: "play.circle.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(look.chrome).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                    .overlay(Capsule().strokeBorder(look.hairline))
                    .foregroundStyle(look.ink)
            }
            .buttonStyle(.plain)
            .padding(.bottom, inset)
            .help("Go on listening with the next chapter (⌘] only opens it)")
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// The voice reads another chapter, or somewhere you scrolled away from.
    @ViewBuilder private func backToPlaying(section: BookSection, look: ReaderLook, inset: CGFloat) -> some View {
        if state.offersBackToPlaying(over: section, in: book) {
            Button { Task { await state.returnToPlaying() } } label: {
                Label("Back to playing", systemImage: "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(look.chrome).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                    .overlay(Capsule().strokeBorder(look.hairline))
                    .foregroundStyle(look.ink)
            }
            .buttonStyle(.plain)
            .padding(.bottom, inset)
            .help("Go back to the sentence being read and follow the voice again")
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

#Preview("Read") {
    ReaderView(book: PreviewData.book)
        .environment(PreviewData.appState(tab: .read))
        .frame(width: 1040, height: 700)
}
