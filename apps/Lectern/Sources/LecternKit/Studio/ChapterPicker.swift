import AppKit
import SwiftUI

/// Render's "What to render" (spec 2026-12-08-render-page-simplified-design): the chapters still to do,
/// the ones that need attention, or a free choice; then the book's sections with their state (▶ plays a
/// rendered one, ⓘ says what went wrong), the ones left out on Chapters last. Ticking a box switches to
/// "Choose chapters". ⇧-click ticks a range; ↑↓ move, space toggles. Sections an unfinished render
/// includes can't be ticked.
struct ChapterPicker: View {
    @Environment(AppState.self) private var state
    var book: Book
    @State private var focusedRow: String?
    @FocusState private var listFocused: Bool

    var body: some View {
        let model = RenderScopeModel(book: book)
        let selection = state.renderSelection(for: book)
        let scope = model.scope(of: selection, choosing: state.renderChoosing.contains(book.id))
        VStack(alignment: .leading, spacing: 0) {
            whatToRender(model, scope: scope)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 12)
            Divider()
            listHeader(scope: scope, selection: selection)
            Divider()
            chapterList(model.list(search: state.chapterSearch), selection: selection)
        }
        .onChange(of: book.id) {
            state.chapterSearch = ""
            focusedRow = nil
        }
    }

    // MARK: What to render

    private func whatToRender(_ model: RenderScopeModel, scope: RenderScope) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What to render").font(.system(size: 15, weight: .semibold))
            if model.allDone {
                Text("Every chapter is rendered and passed its checks. Choose the ones to render again.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 4) {
                ForEach(model.options) { option in
                    ScopeRow(option: option, on: option.scope == scope) { pick(option) }
                }
            }
            .padding(.top, 2)
        }
    }

    private func pick(_ option: RenderScopeOption) {
        switch option.scope {
        case .toDo, .attention:
            state.changeRenderSelection(for: book) { $0.select(option.ids) }
            state.renderChoosing.remove(book.id)
        case .choose:
            state.renderChoosing.insert(book.id)
        }
    }

    // MARK: List

    private func listHeader(scope: RenderScope, selection: SectionSelection) -> some View {
        @Bindable var state = state
        return HStack(spacing: 8) {
            Text(scope == .choose ? "Tick the chapters to render · ⇧-click ticks a range" : "Chapters")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if scope == .choose, selection.count > 0 {
                Button("Clear") { state.changeRenderSelection(for: book) { $0.selectNone() } }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Untick every chapter")
            }
            if RenderScopeModel.showsSearch(sectionCount: book.sections.count) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                    TextField("Find a chapter", text: $state.chapterSearch)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 120)
                    if !state.chapterSearch.isEmpty {
                        Button { state.chapterSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Clear the search")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.06)))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
    }

    private func chapterList(_ list: (included: [BookSection], leftOut: [BookSection]), selection: SectionSelection) -> some View {
        let expanded = state.renderLeftOutExpanded || !state.chapterSearch.isEmpty
        let visibleIDs = list.included.map(\.id) + (expanded ? list.leftOut.map(\.id) : [])
        return ScrollViewReader { proxy in
            ScrollView {
                if list.included.isEmpty && list.leftOut.isEmpty {
                    Text("No chapter matches “\(state.chapterSearch)”.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list.included) { row($0, selection: selection) }
                    if !list.leftOut.isEmpty {
                        leftOutHeader(count: list.leftOut.count, expanded: expanded)
                        if expanded {
                            ForEach(list.leftOut) { row($0, selection: selection) }
                        }
                    }
                }
                .padding(.bottom, 4)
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

    private func row(_ section: BookSection, selection: SectionSelection) -> some View {
        ChapterRow(book: book, section: section, state: liveState(section),
                   selected: selection.contains(section.id), focused: listFocused && focusedRow == section.id) {
            focusedRow = section.id
            listFocused = true
        }
        .id(section.id)
    }

    private func leftOutHeader(count: Int, expanded: Bool) -> some View {
        Button {
            state.renderLeftOutExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
                Text("Left out on the Chapters tab").font(.system(size: 12, weight: .medium))
                Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
        .accessibilityLabel("Left out on the Chapters tab, \(count) sections, \(expanded ? "shown" : "hidden")")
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

/// One choice under "What to render": a radio button, its title, which chapters and how long.
private struct ScopeRow: View {
    var option: RenderScopeOption
    var on: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(on ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.title).font(.system(size: 13, weight: on ? .semibold : .regular))
                    if !option.detail.isEmpty {
                        Text(option.detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(on ? AnyShapeStyle(Tint.blue.opacity(0.09)) : AnyShapeStyle(Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.detail.isEmpty ? option.title : "\(option.title), \(option.detail)")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// One section: checkbox (or a lock: already in a render), number, title, length, state.
private struct ChapterRow: View {
    static let stateWidth: CGFloat = 206

    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection
    var state_: ChapterState
    var selected: Bool
    var focused: Bool
    var focus: () -> Void

    init(book: Book, section: BookSection, state: ChapterState, selected: Bool, focused: Bool, focus: @escaping () -> Void) {
        self.book = book
        self.section = section
        self.state_ = state
        self.selected = selected
        self.focused = focused
        self.focus = focus
    }

    var body: some View {
        let locked = state_.isLocked
        HStack(spacing: 10) {
            Button(action: click) {
                HStack(spacing: 10) {
                    Image(systemName: locked ? "lock.square" : (selected ? "checkmark.square.fill" : "square"))
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(locked ? .tertiary : .secondary))
                        .frame(width: 16)
                    Text(section.number)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(section.title).lineLimit(1)
                        if !section.include, let reason = section.reason {
                            Text(reason.capitalizedFirst)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The file's length once rendered (primary), else the estimate (secondary).
                    Text(Format.compact(section.rendered?.durationS ?? section.estimatedAudioS))
                        .monospacedDigit()
                        .foregroundStyle(section.rendered != nil ? .primary : .secondary)
                        .frame(width: 54, alignment: .trailing)
                        .help(section.rendered != nil ? "Length of the rendered file" : "Estimated length")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked)
            .help(locked ? "Already in a render (\(state_.title.lowercased())): it can't be added again" : "")
            .accessibilityLabel(accessibilityText)
            .accessibilityValue(locked ? "already in a render" : (selected ? "selected" : "not selected"))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityHint(locked ? "" : "Toggles this section")

            ChapterStateCell(book: book, section: section, state: state_)
                .frame(width: Self.stateWidth, alignment: .leading)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .frame(minHeight: 34)
        .background(selected ? Tint.blue.opacity(0.09) : .clear)
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Tint.blue.opacity(0.8), lineWidth: 1.5).padding(.horizontal, 6)
            }
        }
        .opacity(section.include || state_.isInProgress ? 1 : 0.6)
    }

    private func click() {
        focus()
        let flags = NSEvent.modifierFlags
        let kind: ClickKind = flags.contains(.shift) ? .shift : (flags.contains(.command) ? .command : .plain)
        state.renderChoosing.insert(book.id)   // ticking a box is choosing
        state.changeRenderSelection(for: book) { $0.click(section.id, kind) }
    }

    private var accessibilityText: String {
        var parts = [section.displayTitle, "\(Format.count(section.words)) words", state_.title]
        if let r = section.rendered { parts.append(Format.minutes(r.durationS)) }
        if let detail = ChapterStateText.detail(section, now: state.now) { parts.append(detail) }
        if !section.include { parts.append("not included on Chapters") }
        return parts.joined(separator: ", ")
    }
}

/// The state column: icon, words and a detail line; a play button for rendered chapters and an
/// explanation for the ones that need attention.
private struct ChapterStateCell: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection
    var state_: ChapterState
    @State private var showsIssues = false

    init(book: Book, section: BookSection, state: ChapterState) {
        self.book = book
        self.section = section
        self.state_ = state
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: Self.icon(state_))
                .font(.system(size: 11))
                .foregroundStyle(Self.color(state_))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(state_.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Self.color(state_))
                        .lineLimit(1)
                    if case .rendering(let p) = state_ {
                        ProgressBar(fraction: p, height: 3).frame(width: 36)
                    }
                }
                if let detail = ChapterStateText.detail(section, now: state.now) {
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .help(detail)
                }
            }
            Spacer(minLength: 2)
            if state_.needsAttention {
                Button { showsIssues = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless)
                    .help("What went wrong")
                    .accessibilityLabel("What went wrong with \(section.displayTitle)")
                    .popover(isPresented: $showsIssues, arrowEdge: .trailing) {
                        ChapterIssuesView(book: book, section: section)
                    }
            }
            if section.rendered != nil {
                Button {
                    if state.player.item == item { state.player.togglePlay() } else {
                        Task { await state.playChapter(bookID: book.id, sectionID: section.id, title: section.displayTitle) }
                    }
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                .help(playing ? "Pause" : "Play this chapter")
                .accessibilityLabel(playing ? "Pause \(section.displayTitle)" : "Play \(section.displayTitle)")
            }
        }
    }

    private var item: AudioPlayer.Item { .chapter(bookID: book.id, sectionID: section.id) }
    private var playing: Bool { state.player.item == item && state.player.isPlaying }

    static func icon(_ s: ChapterState) -> String {
        switch s {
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

    static func color(_ s: ChapterState) -> Color {
        switch s {
        case .rendering, .queued: return Tint.blue
        case .paused, .notRendered, .excluded: return .secondary
        case .failed: return Tint.red
        case .renderedWithIssues, .fileMissing: return Tint.orange
        case .rendered: return Tint.green
        }
    }
}

/// Why a chapter needs attention: its last render failed (and how), or which paragraphs failed
/// the speech check; what to do about it. Shown in a popover from the picker.
public struct ChapterIssuesView: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection

    public init(book: Book, section: BookSection) {
        self.book = book
        self.section = section
    }

    public var body: some View {
        let chapterState = ChapterState(section)
        VStack(alignment: .leading, spacing: 9) {
            Label("Needs attention", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Tint.orange)
            Text(section.shortTitle).font(.system(size: 13.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            switch chapterState {
            case .failed(let message):
                Text("Its last render stopped before this chapter was finished:")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Text(message ?? "No reason was given.")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true)
                if let r = section.rendered {
                    Text("The file from \(Format.when(r.finishedAt, now: state.now)) (\(Format.minutes(r.durationS))) is still there.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text("Select it and render it again.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .fileMissing(let message):
                Text("It was rendered, but its chapter file was deleted or moved:")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Text(message ?? "The chapter file is gone.")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.orange).fixedSize(horizontal: false, vertical: true)
                Text("Put the file back in the book's folder, or select the chapter and render it again.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            default:
                if let r = section.rendered {
                    let n = r.failedUnits
                    Text("\(n) paragraph\(n == 1 ? "" : "s") failed the speech check, even after a retry: Whisper heard words that differ from the text\(r.wer.map { " (chapter word error rate \(Int(($0 * 100).rounded()))%)" } ?? "").")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(ChapterStateText.issueLines(r.issues).enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("•").foregroundStyle(.secondary)
                                Text(line).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if r.issues.count < n {
                            Text("… and \(n - r.issues.count) more").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 12))
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.05)))
                    Text("Listen to those paragraphs. If they sound wrong, render the chapter again; its file is replaced.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                if section.rendered != nil {
                    Button {
                        Task { await state.playChapter(bookID: book.id, sectionID: section.id, title: section.displayTitle) }
                    } label: { Label("Play Chapter", systemImage: "play.fill") }
                }
                Spacer()
                if state.renderSelection(for: book).contains(section.id) {
                    Label("Selected to render again", systemImage: "checkmark").foregroundStyle(.secondary)
                } else {
                    Button("Select to Render Again") {
                        state.changeRenderSelection(for: book) { $0.add([section.id]) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
    }
}
