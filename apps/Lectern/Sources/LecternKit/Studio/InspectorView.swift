import SwiftUI

/// Tune's right column, two tabs: Style (voice, expressiveness, direction, details; Generate
/// pinned at the bottom) and Takes (the library, with "Render the book with …" at the bottom).
public struct InspectorView: View {
    @Environment(AppState.self) private var state
    var book: Book

    public init(book: Book) {
        self.book = book
    }

    public var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 0) {
            ChoiceBar("Inspector", selection: $state.inspectorTab, items: [
                ChoiceItem(value: .style, title: "Style", symbol: "slider.horizontal.3"),
                ChoiceItem(value: .takes, title: takesTitle, symbol: "waveform"),
            ])
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
            .padding(.bottom, 12)
            switch state.inspectorTab {
            case .style:
                ScrollView {
                    // A half-typed number arrives as the controls go: of a book that went too, it is nobody's style.
                    StyleControls(settings: Binding(get: { state.tuneDraft(book.id) },
                                                    set: { if state.tuneDraftIsKnown(book.id) { state.setTuneDraft($0, bookID: book.id) } }),
                                  language: book.textLanguage, palette: state.palette,
                                  detailsExpanded: $state.tuneDetailsExpanded,
                                  makeVoices: { state.goVoices(making: book.textLanguage) })
                        .id(book.id)  // what is half typed stays with its book
                        .disabled(!state.tuneDraftIsKnown(book.id))
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                }
                Divider()
                generate.padding(14)
            case .takes:
                TakesLibraryView(book: book)
                    .background {
                        // ⌘↩ generates on this tab too (the Generate button lives on Style).
                        Button("Generate Take") {
                            TypedNumber.take()
                            Task { await state.generateTake() }
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(runningJob != nil || !canGenerate)
                        .opacity(0)
                        .accessibilityHidden(true)
                    }
                if let take = useTake {
                    Divider()
                    Button { state.useForWholeBook(take) } label: {
                        Text("Render the book with \(take.displayName) →")
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .foregroundStyle(Tint.blue)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Tint.blue, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open Render with \(take.displayName)'s style")
                    .padding(14)
                }
            }
        }
    }

    private var takesTitle: String {
        let n = state.takes(for: book.id).count
        return n == 0 ? "Takes" : "Takes (\(n))"
    }

    /// The selected take, else the favorite.
    private var useTake: Take? {
        let takes = state.takes(for: book.id).filter(\.isPlayable)
        return takes.first { $0.id == state.selectedTakeID } ?? takes.first(where: \.favorite) ?? takes.first
    }

    private var canGenerate: Bool {
        state.passages[book.id] != nil && state.serviceUp && state.tuneDraftIsKnown(book.id) && !voiceIsGone
    }

    private var voiceIsGone: Bool { StyleText.missingVoice(state.tuneDraft(book.id).voice, in: state.voices) != nil }

    private var runningJob: JobSummary? { state.activeTakeJob(bookID: book.id) }

    @ViewBuilder private var generate: some View {
        VStack(spacing: 5) {
            Button {
                TypedNumber.take()
                Task { await state.generateTake() }
            } label: {
                Group {
                    if let job = runningJob {
                        HStack(spacing: 6) {
                            if !job.isPausedByUser { ProgressView().controlSize(.small).tint(.white) }
                            Text(progressLabel(job))
                        }
                    } else {
                        Text("Generate Take \(state.nextTakeNumber)")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryActionStyle())
            .disabled(runningJob != nil || !canGenerate)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Generate a take of the passage above the text (⌘↩)")

            if let job = runningJob {
                ProgressBar(fraction: job.progress, height: 4)
                Text(job.status == .running ? (job.current ?? job.phase?.title ?? "") : PauseText.describe(job))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(.center)
                if job.isPausedByUser {   // nothing else shows it, or would get it going
                    HStack(spacing: 8) {
                        Button("Resume") { Task { await state.resume(job) } }.accessibilityLabel("Resume the take")
                        Button("Cancel") { Task { await state.cancel(job) } }.accessibilityLabel("Cancel the take")
                    }
                    .buttonStyle(SecondaryActionStyle())
                    .padding(.top, 3)
                }
            } else {
                Group {
                    if state.tuneDraftIsKnown(book.id) {
                        Text(estimateText)
                    } else {
                        UnknownStyleLine(failure: state.styleFailure(book.id)) { state.useDefaultTuneDraft(book.id) }
                    }
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
        }
    }

    private func progressLabel(_ job: JobSummary) -> String {
        let n = state.takeNumber(for: job)
        switch job.status {
        case .queued: return "Take \(n) queued"
        case .paused where job.isPausedByUser: return "Take \(n) paused"
        case .waiting, .paused: return "Take \(n) waiting"
        default: return "Take \(n): \(job.phase?.title ?? "Working")… \(Format.percent(job.progress))"
        }
    }

    private var estimateText: String {
        guard let passage = state.passages[book.id] else { return "Choose a passage first" }
        if voiceIsGone { return "Choose a voice first" }
        let cues = state.tuneDraft(book.id).usesLLM(palette: state.palette)
        let e = RenderEstimate(words: passage.words, language: book.textLanguage, enrich: cues)
        return "Ready in about \(Format.duration(e.renderS.rounded()))"
    }
}

/// Voice, expressiveness, direction, and the details: in Tune's inspector and in the style editor. Give it an `.id` of its
/// book: what is half typed stays with it.
struct StyleControls: View {
    @Binding var settings: StyleSettings
    /// Of the book's text.
    var language: VoiceLanguage
    var palette: Palette?
    /// Kept by the caller, so it stays open while you work.
    @Binding var detailsExpanded: Bool
    /// As `VoiceField`'s.
    var makeVoices: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VoiceField(voice: $settings.voice, language: language, makeVoices: makeVoices)
            ExpressivenessControl(value: $settings.expressiveness, info: palette?.caption(for: settings.level) ?? Self.timing)
            VStack(alignment: .leading, spacing: 6) {
                InspectorLabel("Your direction")
                DirectionField(text: $settings.direction)
            }
            VStack(alignment: .leading, spacing: 8) {
                DisclosureRow("Details", isOpen: $detailsExpanded)
                if detailsExpanded { details }
            }
        }
    }

    /// Until the palette has loaded.
    private static let timing = "Pauses and pace only: the tone of voice is left alone."

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            pause("Paragraph pause", $settings.advanced.paragraphPauseS, in: 0.2...3, info: "The silence between paragraphs.")
            pause("Sentence pause", $settings.advanced.sentencePauseS, in: AdvancedSettings.sentencePauseRange,
                  info: "The least silence between two sentences. A longer one is never cut.")
            SwitchRow(title: "Read chapter titles", isOn: $settings.advanced.readTitles)
            VStack(alignment: .leading, spacing: 6) {
                Text("Cue types").font(.system(size: 13))
                FlowLayout(spacing: 6) {
                    ForEach(palette?.cueTypeChoices ?? CueTypeChoice.timingDefaults) { choice in
                        TogglePill(title: choice.title, isOn: Binding(get: { settings.advanced.allows(choice.kind) },
                                                                      set: { settings.advanced.allow(choice.kind, $0) }),
                                   help: choice.help)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Cue types")
        }
    }

    private func pause(_ title: String, _ value: Binding<Double>, in range: ClosedRange<Double>, info: String) -> some View {
        HStack(spacing: 2) {
            Text(title).font(.system(size: 13)).lineLimit(1)
            InfoButton(text: info, about: title)
            Spacer(minLength: 4)
            StepField(title, value: value, in: range, step: 0.05, format: .seconds)
        }
    }
}

/// Something is in the way: a symbol and a sentence.
struct WarningLine: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Tint.orange).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }
}

/// What a control of the style is for, over it.
struct InspectorLabel: View {
    var title: String
    init(_ title: String) { self.title = title }

    var body: some View { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }
}
