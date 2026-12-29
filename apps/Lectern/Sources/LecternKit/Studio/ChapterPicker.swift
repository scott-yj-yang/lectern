import AppKit
import SwiftUI

/// Render's "What to render": the chapters still to do, the ones that need attention, or a free choice; then the book's
/// chapters with their state, the ones left out on Chapters last. A click anywhere on a row ticks it and switches to
/// "Choose chapters"; ⇧-click ticks a range; ↑↓ move, space ticks. Chapters an unfinished render has can't be ticked.
struct ChapterPicker: View {
    static let inset: CGFloat = 18

    @Environment(AppState.self) private var state
    var book: Book
    @State private var focusedRow: String?
    @FocusState private var listFocused: Bool

    var body: some View {
        let model = RenderScopeModel(book: book)
        let selection = state.renderSelection(for: book)
        let scope = model.scope(of: selection, choosing: state.renderChoosing.contains(book.id))
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("What to render").font(.system(size: 15, weight: .semibold))
                if let note = model.note {
                    Text(note).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScopeCards(options: model.options(ticked: scope == .choose ? selection : nil), scope: scope, pick: pick)
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.top, 16)
            .padding(.bottom, 14)
            if RenderScopeModel.showsSearch(sectionCount: book.sections.count) {
                search(canClear: scope == .choose && selection.count > 0)
                    .padding(.horizontal, Self.inset)
                    .padding(.bottom, 10)
            }
            Divider()
            chapterList(model.list(search: chapterSearch), selection: selection)
        }
        .onChange(of: book.id) { focusedRow = nil }
    }

    /// The book's own: another one, which may have no field to clear it with, isn't searched.
    private var chapterSearch: String { state.chapterSearches[book.id, default: ""] }

    private func pick(_ option: RenderScopeOption) {
        switch option.scope {
        case .toDo:
            state.renderSelections[book.id] = nil       // what the book still has to do, also once that changes
            state.renderChoosing.remove(book.id)
        case .attention:
            state.changeRenderSelection(for: book) { $0.select(option.ids) }
            state.renderChoosing.remove(book.id)
        case .choose:
            state.renderChoosing.insert(book.id)
        }
    }

    /// In a long book only.
    private func search(canClear: Bool) -> some View {
        let id = book.id
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12)).accessibilityHidden(true)
                TextField("Find a chapter", text: Binding { state.chapterSearches[id, default: ""] } set: { state.chapterSearches[id] = $0 })
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !chapterSearch.isEmpty {
                    Button { state.chapterSearches[id] = nil } label: { Label("Clear the search", systemImage: "xmark.circle.fill") }
                        .buttonStyle(IconActionStyle(size: 28))
                }
            }
            .padding(.leading, 9)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)))
            if canClear {
                Button("Untick All") { state.changeRenderSelection(for: book) { $0.selectNone() } }
                    .buttonStyle(SecondaryActionStyle())
            }
        }
    }

    // MARK: List

    private func chapterList(_ list: (included: [BookSection], leftOut: [BookSection]), selection: SectionSelection) -> some View {
        @Bindable var state = state
        let expanded = state.renderLeftOutExpanded || !chapterSearch.isEmpty
        let visibleIDs = list.included.map(\.id) + (expanded ? list.leftOut.map(\.id) : [])
        return ScrollViewReader { proxy in
            ScrollView {
                if list.included.isEmpty && list.leftOut.isEmpty {
                    Text("No chapter matches “\(chapterSearch)”.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list.included) { row($0, selection: selection, shown: visibleIDs) }
                    if !list.leftOut.isEmpty {
                        DisclosureRow("Left out on the Chapters tab", count: list.leftOut.count,
                                      isOpen: Binding(get: { expanded }, set: { state.renderLeftOutExpanded = $0 }))
                            .padding(.horizontal, Self.inset)
                            .padding(.vertical, 4)
                        if expanded {
                            ForEach(list.leftOut) { row($0, selection: selection, shown: visibleIDs) }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { moveFocus(1, in: visibleIDs, proxy: proxy) }
            .onKeyPress(.upArrow) { moveFocus(-1, in: visibleIDs, proxy: proxy) }
            .onKeyPress(.space) {
                guard let id = focusedRow, visibleIDs.contains(id) else { return .ignored }
                state.renderChoosing.insert(book.id)
                state.changeRenderSelection(for: book) { $0.toggle(id) }
                return .handled
            }
            .accessibilityLabel("Chapters")
        }
    }

    private func row(_ section: BookSection, selection: SectionSelection, shown: [String]) -> some View {
        ChapterRow(book: book, section: section, shown: shown, chapterState: liveState(section),
                   isTicked: selection.contains(section.id), isFocused: listFocused && focusedRow == section.id) {
            focusedRow = section.id
            listFocused = true
        }
        .id(section.id)
    }

    private func moveFocus(_ step: Int, in ids: [String], proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let next = ChapterPickerModel.move(from: focusedRow, by: step, in: ids) else { return .ignored }
        focusedRow = next
        proxy.scrollTo(next)
        return .handled
    }

    /// The section's state with the running render's live progress (the book is re-read less often).
    private func liveState(_ section: BookSection) -> ChapterState {
        let base = ChapterState(section)
        guard case .rendering = base, let jobID = section.renderState?.jobId,
              let chapter = state.jobs[jobID]?.chapters.first(where: { $0.sectionId == section.id }) else { return base }
        return .rendering(progress: chapter.progress)
    }
}

/// The choices, side by side; under 640 pt three of them take two rows.
private struct ScopeCards: View {
    static let oneRow: CGFloat = 640

    var options: [RenderScopeOption]
    var scope: RenderScope
    var pick: (RenderScopeOption) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(options[...]).frame(minWidth: options.count > 2 ? Self.oneRow - 2 * ChapterPicker.inset : nil)
            VStack(spacing: 10) {
                row(options.prefix(2))
                row(options.dropFirst(2))
            }
        }
        .choiceCards("What to render")
    }

    private func row(_ options: ArraySlice<RenderScopeOption>) -> some View {
        HStack(spacing: 10) {
            ForEach(options) { option in
                ChoiceCard(title: option.title, detail: option.detail, isSelected: option.scope == scope) { pick(option) }
                    .help(option.help ?? "Tick chapters in the list. ⇧-click ticks a range.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One chapter: the tick (a lock when a render has it already), number, title, length, state. The whole row is the tick's
/// button; ⓘ and ▶ stand on it.
private struct ChapterRow: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection
    /// The rows of the list as it is now, which a ⇧-click ranges over.
    var shown: [String]
    var chapterState: ChapterState
    var isTicked: Bool
    var isFocused: Bool
    var focus: () -> Void

    @State private var isHovered = false
    @State private var showsInfo = false
    @FocusState private var hasFocusInside: Bool

    var body: some View {
        let showsActions = isHovered || isFocused || hasFocusInside || showsInfo || isPlaying
        HStack(spacing: 0) {
            words
            Group {
                if section.rendered != nil { play(isShown: showsActions) } else { Color.clear }
            }
            .frame(width: 28, height: 28)
            Group {
                if section.rendered != nil || chapterState.needsAttention {
                    info(isShown: showsActions || chapterState.needsAttention)
                } else {
                    Color.clear
                }
            }
            .frame(width: 28, height: 28)
        }
        .padding(.leading, ChapterPicker.inset)
        .padding(.trailing, 10)
        .frame(height: 34)
        .background {
            Button(action: click) { Color.clear }
                .buttonStyle(RowStyle(isTicked: isTicked, isFocused: isFocused))
                .focused($hasFocusInside)
                .disabled(chapterState.isLocked)
                .help("\(section.displayTitle)\n\(summary)")   // the title may be cut off
                .accessibilityLabel("\(section.displayTitle). \(summary)")
                .accessibilityValue(chapterState.isLocked ? "In a render" : isTicked ? "Ticked" : "Not ticked")
                .accessibilityAddTraits(.isToggle)
                .padding(.horizontal, 8)
                .padding(.vertical, 1)
        }
        .onHover { isHovered = $0 }
    }

    /// Drawn over the row's button, which takes the clicks and speaks for them.
    private var words: some View {
        let isLocked = chapterState.isLocked
        return HStack(spacing: 8) {
            Group {
                if isLocked {
                    Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 16))
                        .foregroundStyle(isTicked ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.secondary))
                }
            }
            .frame(width: 18)
            Text(section.number).monospacedDigit().foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
            Text(section.title).lineLimit(1)
                .foregroundStyle(isLocked || !section.include ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(Format.compact(section.rendered?.durationS ?? section.estimatedAudioS))
                .monospacedDigit().foregroundStyle(.secondary)
                .fixedSize()
            HStack(spacing: 5) {
                Image(systemName: chapterState.symbol).font(.system(size: 11)).foregroundStyle(chapterState.color).frame(width: 15)
                Text(ChapterStateText.word(chapterState, reason: section.reason)).font(.system(size: 12)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(chapterState.needsAttention ? .primary : .secondary)
            }
            .frame(width: 108, alignment: .leading)
            .padding(.leading, 4)
        }
        .font(.system(size: 13))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // Out of sight only their symbols go: VoiceOver and the keyboard still find the buttons. A faded label has no name for
    // VoiceOver, so the name stands on the button.

    private func info(isShown: Bool) -> some View {
        Button { showsInfo = true } label: { Image(systemName: "info.circle").opacity(isShown ? 1 : 0) }
            .buttonStyle(IconActionStyle(size: 28))
            .accessibilityLabel("\(chapterState.needsAttention ? "What went wrong with" : "About") \(section.displayTitle)")
            .focused($hasFocusInside)
            .help(chapterState.needsAttention ? "What went wrong" : "How it was rendered")
            .popover(isPresented: $showsInfo, arrowEdge: .trailing) { ChapterInfoView(book: book, section: section) }
    }

    private func play(isShown: Bool) -> some View {
        Button {
            Task { await state.toggleChapter(bookID: book.id, sectionID: section.id, title: section.displayTitle) }
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill").opacity(isShown ? 1 : 0)
        }
        .buttonStyle(IconActionStyle(size: 28))
        .accessibilityLabel("\(isPlaying ? "Pause" : "Play") \(section.displayTitle)")
        .focused($hasFocusInside)
        .help(isPlaying ? "Pause" : "Play this chapter")
    }

    private var isPlaying: Bool {
        state.player.item == .chapter(bookID: book.id, sectionID: section.id) && state.player.isPlaying
    }

    private var summary: String { ChapterStateText.summary(section, state: chapterState, now: state.now) }

    private func click() {
        focus()
        let flags = NSEvent.modifierFlags
        let kind: ClickKind = flags.contains(.shift) ? .shift : (flags.contains(.command) ? .command : .plain)
        state.renderChoosing.insert(book.id)   // ticking a box is choosing
        state.changeRenderSelection(for: book) { $0.click(section.id, kind, among: shown) }
    }

    private struct RowStyle: ButtonStyle {
        var isTicked: Bool
        var isFocused: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            ActionBody(configuration: configuration, shape: shape) { look in
                shape.fill(Tint.blue.opacity(isTicked ? 0.10 : 0))
                    .overlay { shape.fill(.primary.opacity(look == .pressed ? 0.12 : look == .hover ? 0.06 : 0)) }
                    .overlay { if isFocused { FocusRing(shape: shape.inset(by: 2)) } }
            }
        }
    }
}

extension ChapterState {
    var symbol: String {
        switch self {
        case .rendering: return "waveform"
        case .queued: return "clock"
        case .paused: return "pause.circle.fill"
        case .failed: return "exclamationmark.octagon.fill"
        case .renderedWithIssues, .fileMissing: return "exclamationmark.triangle.fill"
        case .rendered: return "checkmark.circle.fill"
        case .notRendered: return "circle"
        case .excluded: return "minus.circle"
        }
    }

    var color: Color {
        switch self {
        case .rendering, .queued: return Tint.blue
        case .paused, .notRendered, .excluded: return .secondary
        case .failed: return Tint.red
        case .renderedWithIssues, .fileMissing: return Tint.orange
        case .rendered: return Tint.green
        }
    }
}
