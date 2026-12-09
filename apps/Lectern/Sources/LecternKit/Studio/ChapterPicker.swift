import AppKit
import SwiftUI

/// Render's chapter picker: every section with its state (rendered, rendering, queued, paused,
/// needs attention, not rendered, excluded), filter chips with counts, search, collapsible
/// Front matter / Chapters / Back matter groups, quick selections, a "3-7, 10" range, and the
/// keyboard (↑↓ move, space toggles). Sections an unfinished render includes can't be selected.
struct ChapterPicker: View {
    @Environment(AppState.self) private var state
    var book: Book
    @State private var rangeText = ""
    @State private var rangeNote: String?
    @State private var focusedRow: String?
    @FocusState private var listFocused: Bool

    var body: some View {
        @Bindable var state = state
        let model = ChapterPickerModel(book: book)
        let selection = state.renderSelection(for: book)
        let groups = model.groups(filter: state.chapterFilter, search: state.chapterSearch)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sections to render").font(.system(size: 15, weight: .semibold))
                        Text("Click to select · ⇧-click a range · ⌘-click one · ↑↓ move, space toggles")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    searchField
                }
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(ChapterFilter.allCases) { filter in
                        FilterChip(title: filter.rawValue, count: model.count(filter), selected: state.chapterFilter == filter,
                                   tint: filter == .attention && model.count(.attention) > 0 ? Tint.orange : Tint.blue) {
                            state.chapterFilter = filter
                        }
                    }
                }
                quickSelections(model, selection: selection)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)
            columnHeader
            Divider()
            list(groups: groups, model: model, selection: selection)
            Divider()
            footer(selection)
        }
        .onChange(of: book.id) {
            // Another book: its own chapters, so start from all of them.
            state.chapterFilter = .all
            state.chapterSearch = ""
            rangeText = ""
            rangeNote = nil
            focusedRow = nil
        }
        .onChange(of: rangeText) { rangeNote = nil }
    }

    // MARK: Controls

    private var searchField: some View {
        @Bindable var state = state
        return HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
            TextField("Title or number", text: $state.chapterSearch)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .frame(width: 130)
            if !state.chapterSearch.isEmpty {
                Button { state.chapterSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.06)))
    }

    private func quickSelections(_ model: ChapterPickerModel, selection: SectionSelection) -> some View {
        let toDo = model.toDoIDs
        let attention = model.attentionIDs
        return HStack(spacing: 6) {
            Text("Select").font(.system(size: 11.5)).foregroundStyle(.secondary)
            Button("To Do (\(toDo.count))") { change { $0.select(toDo) } }
                .disabled(toDo.isEmpty)
                .help("Included sections with no chapter file that no render includes yet")
            Button("Needs Attention (\(attention.count))") { change { $0.select(attention) } }
                .disabled(attention.isEmpty)
                .help("Chapters whose last render failed or had paragraphs fail the speech check")
            Button("All") { change { $0.selectAll() } }.help("Every section that isn't already in a render")
            Button("None") { change { $0.selectNone() } }
            Button("Invert") { change { $0.invert() } }
            Spacer(minLength: 8)
            TextField("3-7, 10", text: $rangeText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 86)
                .onSubmit { applyRange() }
                .help("Chapter numbers as shown: ranges and single numbers or letters, e.g. 3-7, 10, A")
                .accessibilityLabel("Select chapters by number")
            Button("Select", action: applyRange).disabled(rangeText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .controlSize(.small)
        .overlay(alignment: .bottomTrailing) {
            if let rangeNote {
                Text(rangeNote).font(.system(size: 10.5)).foregroundStyle(Tint.orange).offset(y: 15)
            }
        }
    }

    private func applyRange() {
        let result = ChapterRange.parse(rangeText, in: book.sections)
        let locked = ChapterPickerModel(book: book).lockedIDs
        let skipped = result.ids.filter(locked.contains).count
        var notes: [String] = []
        if !result.unmatched.isEmpty { notes.append("No section \(result.unmatched.joined(separator: ", "))") }
        if skipped > 0 { notes.append("\(skipped) already in a render") }
        rangeNote = notes.isEmpty ? nil : notes.joined(separator: " · ")
        guard !result.ids.isEmpty else { return }
        change { $0.select(result.ids) }
        state.chapterFilter = .all
        state.chapterSearch = ""
    }

    private func change(_ edit: @escaping (inout SectionSelection) -> Void) {
        state.changeRenderSelection(for: book, edit)
    }

    private var columnHeader: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 16, height: 1)
            Text("#").frame(width: 24, alignment: .trailing)
            Text("Section").frame(maxWidth: .infinity, alignment: .leading)
            Text("Words").frame(width: 54, alignment: .trailing)
            Text("Length").frame(width: 54, alignment: .trailing)
            Text("State").frame(width: ChapterRow.stateWidth, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 5)
        .accessibilityHidden(true)
    }

    // MARK: List

    private func list(groups: [ChapterGroup], model: ChapterPickerModel, selection: SectionSelection) -> some View {
        let visibleIDs = groups.filter { !state.collapsedGroups.contains($0.kind) }.flatMap { $0.sections.map(\.id) }
        return ScrollViewReader { proxy in
            ScrollView {
                if groups.isEmpty {
                    Text(state.chapterSearch.isEmpty ? "No sections are “\(state.chapterFilter.rawValue)”."
                                                     : "No section matches “\(state.chapterSearch)”.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups) { group in
                        Section {
                            if !state.collapsedGroups.contains(group.kind) {
                                ForEach(group.sections) { section in
                                    ChapterRow(book: book, section: section, state: liveState(section),
                                               selected: selection.contains(section.id), focused: listFocused && focusedRow == section.id) {
                                        focusedRow = section.id
                                        listFocused = true
                                    }
                                    .id(section.id)
                                }
                            }
                        } header: {
                            groupHeader(group, selection: selection, locked: model.lockedIDs)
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
                change { $0.toggle(id) }
                return .handled
            }
            .accessibilityLabel("Sections")
        }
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

    private func groupHeader(_ group: ChapterGroup, selection: SectionSelection, locked: Set<String>) -> some View {
        let collapsed = state.collapsedGroups.contains(group.kind)
        let selectable = group.sections.map(\.id).filter { !locked.contains($0) }
        let chosen = selectable.filter(selection.contains).count
        let all = !selectable.isEmpty && chosen == selectable.count
        return HStack(spacing: 6) {
            Button {
                if collapsed { state.collapsedGroups.remove(group.kind) } else { state.collapsedGroups.insert(group.kind) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 10)
                    Text(group.kind.rawValue).font(.system(size: 12, weight: .semibold))
                    Text("\(group.sections.count)\(chosen > 0 ? " · \(chosen) selected" : "")")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.kind.rawValue), \(group.sections.count) sections, \(collapsed ? "collapsed" : "expanded")")
            Spacer()
            if !selectable.isEmpty {
                Button(all ? "Deselect All" : "Select All") {
                    change { sel in
                        if all { sel.select(sel.ordered.filter { !selectable.contains($0) }) } else { sel.add(selectable) }
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .font(.system(size: 11))
                .help("\(all ? "Clear" : "Select") every \(group.kind.rawValue.lowercased()) section shown")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 5)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    private func footer(_ selection: SectionSelection) -> some View {
        let chosen = book.sections.filter { selection.contains($0.id) }
        let words = chosen.reduce(0) { $0 + $1.words }
        let audio = chosen.reduce(0) { $0 + $1.estimatedAudioS }
        let locked = selection.locked.count
        return HStack {
            Text("\(chosen.count) of \(book.sections.count) selected · \(Format.count(words)) words")
            if locked > 0 { Text("· \(locked) already in a render").foregroundStyle(.tertiary) }
            Spacer()
            Text("≈ \(Format.duration(audio)) of audio")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }
}

/// "To Do 4" — a filter chip.
private struct FilterChip: View {
    var title: String
    var count: Int
    var selected: Bool
    var tint: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(tint == Tint.orange ? Tint.orange : .secondary))
            }
            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(Capsule().fill(selected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.07))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// One section: checkbox (or why it can't be chosen), number, title, words, length, state.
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
                        if !section.include {
                            Text("Not included on Chapters\(section.reason.map { " · \($0)" } ?? "")")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Format.count(section.words))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 54, alignment: .trailing)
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
