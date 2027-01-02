import SwiftUI

/// Tune: try a short passage, adjust, compare takes (approved mockup, screen 1). The text shows
/// a take of the passage chosen above it; the inspector holds the style and the takes library.
package struct TuneView: View {
    @Environment(AppState.self) private var state
    var book: Book

    package init(book: Book) { self.book = book }

    package var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .inspector(isPresented: .constant(true)) {
            InspectorView(book: book)
                .inspectorColumnWidth(min: 290, ideal: 320, max: 400)
        }
        .sheet(isPresented: $state.choosingPassage) {
            PassagePicker(book: book) { passage in
                state.passages[book.id] = passage
                state.choosingPassage = false
            } cancel: {
                state.choosingPassage = false
            }
        }
    }

    private var shownTake: Take? { state.shownTake(bookID: book.id) }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    passageChip
                    passageButtons
                    Spacer()
                    textModePicker
                }
                VStack(alignment: .leading, spacing: 8) {   // a small window: the passage's name has its own line
                    passageChip
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        passageButtons
                        textModePicker
                    }
                }
            }
            if let take = shownTake {
                HStack(spacing: 10) {
                    if take.isPlayable { TakePlayButton(take: take) }
                    TakeIdentity(take: take)
                }
                CheckBadges(take: take, calibrated: state.palette?.calibrated)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var passageChip: some View {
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
    }

    private var passageButtons: some View {
        Group {
            Button("Choose…") { state.choosingPassage = true }
                .help("Pick the sentences to tune from any chapter, or search the book")
            Button("Surprise me") { Task { await state.surpriseMe() } }
                .help("Pick a random passage from the included chapters")
        }
        .buttonStyle(SecondaryActionStyle())
    }

    private var textModePicker: some View {
        @Bindable var state = state
        return ChoiceBar("Show", selection: $state.textMode, items: TextMode.allCases.map { ChoiceItem(value: $0, title: $0.rawValue) },
                         size: .compact)
        .help("With cues: the book's text with the LLM's cues · Plain text: the book only · Changes: exactly what Drama 3 reads")
    }

    @ViewBuilder private var content: some View {
        if let take = shownTake, !take.segments.isEmpty {
            EnrichedTextView(take: take, mode: state.textMode, player: state.player) { start in
                Task { await state.playTake(take, from: start) }
            }
        } else {
            let job = state.activeTakeJob(bookID: book.id)
            let others = state.takes(for: book.id).count
            ContentUnavailableView {
                Label(job?.isPausedByUser == true ? "The take is paused" : job != nil ? "Generating a take…" : (others == 0 ? "No takes yet" : "No takes of this passage yet"),
                      systemImage: "text.badge.plus")
            } description: {
                Text(job?.isPausedByUser == true ? "Resume it on the right, or cancel it to make another." : job != nil
                     ? "The LLM is adding cues, then Drama 3 reads. Zotero always goes first, so this pauses while you read there."
                     : "Set the voice and expressiveness on the right, then Generate. The LLM adds cues; the book's words never change.")
            } actions: {
                if job == nil {
                    Button("Generate Take \(state.nextTakeNumber)") {
                        TypedNumber.take()
                        Task { await state.generateTake() }
                    }
                    .disabled(state.passages[book.id] == nil || !state.serviceUp || !state.tuneDraftIsKnown(book.id)
                              || StyleText.missingVoice(state.tuneDraft(book.id).voice, in: state.voices) != nil)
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

/// Plays or pauses the take shown, whatever else is playing.
private struct TakePlayButton: View {
    @Environment(AppState.self) private var state
    var take: Take

    var body: some View {
        let playing = state.player.takeID == take.id && state.player.isPlaying
        Button { Task { await state.toggleTake(take) } } label: {
            Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill")
                .frame(minWidth: 52)   // the width stays when the word changes
        }
        .buttonStyle(SecondaryActionStyle())
        .help(playing ? "Pause this take" : "Play this take")
    }
}

/// "A  Warm, slower · Take 4 · Lively 55 · Narrator · 1:11 · Today 9:31 PM ★", on up to three lines where one has no room for it.
struct TakeIdentity: View {
    @Environment(AppState.self) private var state
    var take: Take

    var body: some View {
        let voice = state.voiceName(take.settings.voice)
        let line = Self.line(take, voice: voice, now: state.now)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let side = state.comparison.side(of: take.id) { ABBadge(side: side, size: 16) }
            Text("\(Text(take.displayName).fontWeight(.semibold))\(Text(line.dropFirst(take.displayName.count)).foregroundStyle(.secondary))")
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(line)
            if take.favorite {
                Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Tint.orange).accessibilityLabel("Favorite")
            }
        }
        .font(.system(size: 12.5))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Showing \(line)")
    }

    static func line(_ take: Take, voice: String, now: Date) -> String {
        var parts = [take.displayName]
        if take.hasCustomName { parts.append("Take \(take.number)") }
        parts += [StyleText.level(take.settings), voice]
        if let d = take.durationS { parts.append(Format.clock(d)) }
        parts.append(Format.when(take.createdAt, now: now))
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

#Preview("Tune") {
    TuneView(book: PreviewData.book)
        .environment(PreviewData.appState())
        .frame(width: 1040, height: 640)
}
