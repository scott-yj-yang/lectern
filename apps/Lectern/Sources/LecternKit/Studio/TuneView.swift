import SwiftUI

/// Tune: try a short passage, adjust, compare takes (approved mockup, screen 1). The text shows
/// a take of the passage chosen above it; the inspector holds the style and the takes library.
struct TuneView: View {
    @Environment(AppState.self) private var state
    var book: Book
    @State private var choosing = false

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            header
            Divider()
            content
            PlayerBar(take: shownTake?.isPlayable == true ? shownTake : nil)
        }
        .inspector(isPresented: .constant(true)) {
            InspectorView(book: book)
                .inspectorColumnWidth(min: 290, ideal: 320, max: 400)
        }
        .sheet(isPresented: $choosing) {
            PassageChooser(book: book) { passage in
                state.passages[book.id] = passage
                choosing = false
            } cancel: {
                choosing = false
            }
        }
    }

    private var shownTake: Take? { state.shownTake(bookID: book.id) }

    private var header: some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Group {
                    if let p = state.passages[book.id] {
                        Text("\(Text(p.title).fontWeight(.semibold)) · \(p.rangeText)")
                    } else {
                        Text("No passage chosen").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12))
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.08)))
                .help(state.passages[book.id].map { "\($0.chipText): the passage the next take reads" } ?? "Choose a passage to make takes of")

                Button("Choose…") { choosing = true }
                Button("Surprise me") { Task { await state.surpriseMe() } }
                    .help("Pick a random passage from the included chapters")
                Spacer()
                Picker("Show", selection: $state.textMode) {
                    ForEach(TextMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("With cues: the book's text with the LLM's cues · Plain text: the book only · Changes: exactly what Drama 3 reads")
            }
            .controlSize(.small)
            if let take = shownTake {
                TakeIdentity(take: take)
                CheckBadges(take: take, calibrated: state.palette?.calibrated)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var content: some View {
        if let take = shownTake, !take.segments.isEmpty {
            EnrichedTextView(take: take, mode: state.textMode, player: state.player) { start in
                if state.player.takeID == take.id {
                    state.player.seek(to: start)
                    state.player.play()
                } else {
                    Task { await state.play(take: take, at: start) }
                }
            }
        } else {
            let job = state.activeTakeJob(bookID: book.id)
            let others = state.takes(for: book.id).count
            ContentUnavailableView {
                Label(job != nil ? "Generating a take…" : (others == 0 ? "No takes yet" : "No takes of this passage yet"),
                      systemImage: "text.badge.plus")
            } description: {
                Text(job != nil
                     ? "The LLM is adding cues, then Drama 3 reads. Zotero always goes first, so this pauses while you read there."
                     : "Set the voice and expressiveness on the right, then Generate. The LLM adds cues; the book's words never change.")
            } actions: {
                if job == nil {
                    Button("Generate Take \(state.nextTakeNumber)") { Task { await state.generateTake() } }
                        .disabled(state.passages[book.id] == nil || !state.serviceUp)
                    if others > 0 {
                        Button("Show All Takes") {
                            state.inspectorTab = .takes
                            state.takesFilter = .all
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// "A  Warm, slower  Take 4 · Lively 55 · Narrator · 1:11 · Today 9:31 PM ★"
private struct TakeIdentity: View {
    @Environment(AppState.self) private var state
    var take: Take

    var body: some View {
        HStack(spacing: 6) {
            if let side = state.comparison.side(of: take.id) { ABBadge(side: side, size: 16) }
            Text(take.displayName).fontWeight(.semibold).lineLimit(1)
            Text(details).foregroundStyle(.secondary).lineLimit(1)
            if take.favorite {
                Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Tint.orange).accessibilityLabel("Favorite")
            }
        }
        .font(.system(size: 12.5))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Showing \(take.displayName), \(details)")
    }

    private var details: String {
        var parts: [String] = []
        if take.hasCustomName { parts.append("Take \(take.number)") }
        parts.append(take.styleLine)
        parts.append(state.voiceName(take.settings.voice))
        if let d = take.durationS { parts.append(Format.clock(d)) }
        parts.append(Format.when(take.createdAt, now: state.now))
        if take.status != "done" { parts.append(take.status) }
        return parts.joined(separator: " · ")
    }
}

/// "✓ Words identical to the book" · "6 cues · 13 per 1,000 words" · "Only cues that passed testing on this Mac"
struct CheckBadges: View {
    var take: Take
    var calibrated: Bool?

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 6) {
            if let c = take.checks {
                if c.fidelityOk {
                    badge("✓ Words identical to the book", color: Tint.green)
                } else {
                    badge("✗ Text differs from the book", color: Tint.red)
                }
                badge("\(c.cues) cue\(c.cues == 1 ? "" : "s") · \(Format.count(Int(c.cuesPer1000.rounded()))) per 1,000 words")
                if let wer = c.wer {
                    badge("Speech check: \(Int((wer * 100).rounded()))% word errors", color: wer > 0.12 ? Tint.orange : nil)
                        .help("Whisper transcript vs. the book text; paragraphs above 12% are regenerated once")
                }
                if c.droppedEdits > 0 {
                    badge("\(c.droppedEdits) suggested cue\(c.droppedEdits == 1 ? "" : "s") dropped")
                        .help("The LLM suggested cues that didn't match the text exactly or weren't allowed; they were left out")
                }
                if c.failedUnits > 0 {
                    badge("\(c.failedUnits) paragraph\(c.failedUnits == 1 ? "" : "s") failed", color: Tint.orange)
                }
            }
            if let calibrated {
                badge(calibrated ? "Only cues that passed testing on this Mac" : "Cues not yet calibrated",
                      color: calibrated ? nil : Tint.orange)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .foregroundStyle(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            .background(Capsule().fill(color.map { $0.opacity(0.15) } ?? .primary.opacity(0.07)))
            .fixedSize()
    }
}

/// Choose…: a section, then a paragraph range.
struct PassageChooser: View {
    @Environment(AppState.self) private var state
    var book: Book
    var choose: (Passage) -> Void
    var cancel: () -> Void

    @State private var sectionID: String?
    @State private var selection = Set<Int>()

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                List(book.includedSections, selection: $sectionID) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.displayTitle).lineLimit(1)
                        Text("\(Format.count(s.words)) words").font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(s.id)
                }
                .frame(minWidth: 220, idealWidth: 250)

                Group {
                    if let text = currentText {
                        List(selection: $selection) {
                            ForEach(Array(text.paragraphs.enumerated()), id: \.offset) { i, p in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("¶ \(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                                    Text(p.text)
                                        .font(p.kind == .text ? .system(size: 12.5, design: .serif) : .system(size: 12.5, weight: .semibold))
                                        .lineLimit(3)
                                }
                                .tag(i)
                            }
                        }
                    } else if sectionID != nil {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text("Choose a chapter").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 380)
            }
            Divider()
            HStack {
                Text(summary).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Use Passage") { if let p = passage { choose(p) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(passage == nil)
            }
            .padding(12)
        }
        .frame(width: 760, height: 480)
        .task(id: sectionID) {
            selection = []
            if let sectionID { await state.loadSection(bookID: book.id, sectionID: sectionID) }
        }
        .onAppear {
            sectionID = state.passages[book.id]?.sectionId ?? book.includedSections.first?.id
        }
    }

    private var currentText: SectionText? {
        sectionID.flatMap { state.sectionText(bookID: book.id, sectionID: $0) }
    }

    /// Contiguous range from the first to the last selected paragraph (end exclusive).
    private var passage: Passage? {
        guard let text = currentText, let lo = selection.min(), let hi = selection.max(),
              let section = book.sections.first(where: { $0.id == text.id }) else { return nil }
        let paragraphs = Array(text.paragraphs[lo...hi])
        let words = paragraphs.filter { $0.kind == .text }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let sub = text.paragraphs[...lo].last { $0.kind == .subheading }?.text
        let title = sub.map { section.shortTitle.components(separatedBy: " · ").first! + " · " + $0 } ?? section.shortTitle
        return Passage(sectionId: text.id, start: lo, end: hi + 1, title: title, words: words)
    }

    private var summary: String {
        guard let p = passage else { return "Select one or more paragraphs (⇧-click for a range)." }
        let e = RenderEstimate(words: p.words)
        return "\(p.end - p.start) paragraph\(p.end - p.start == 1 ? "" : "s") · \(Format.count(p.words)) words · ≈ \(Format.duration(e.audioS)) of audio"
    }
}

#Preview("Tune") {
    TuneView(book: PreviewData.book)
        .environment(PreviewData.appState())
        .frame(width: 1040, height: 640)
}
