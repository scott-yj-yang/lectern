import SwiftUI

/// Tune's right column, two tabs: Style (voice, expressiveness, direction, advanced; Generate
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
            Picker("Inspector", selection: $state.inspectorTab) {
                Text("Style").tag(InspectorTab.style)
                Text(takesTitle).tag(InspectorTab.takes)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            switch state.inspectorTab {
            case .style:
                ScrollView {
                    StyleControls(settings: $state.draft, voices: state.voices, palette: state.palette,
                                  advancedExpanded: $state.tuneAdvancedExpanded)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                }
                Divider()
                generate.padding(14)
            case .takes:
                TakesLibraryView(book: book)
                    .background {
                        // ⌘↩ generates on this tab too (the Generate button lives on Style).
                        Button("Generate Take") { Task { await state.generateTake() } }
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(runningJob != nil || state.passages[book.id] == nil || !state.serviceUp)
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

    private var runningJob: JobSummary? { state.activeTakeJob(bookID: book.id) }

    @ViewBuilder private var generate: some View {
        VStack(spacing: 5) {
            Button { Task { await state.generateTake() } } label: {
                Group {
                    if let job = runningJob {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).tint(.white)
                            Text(progressLabel(job))
                        }
                    } else {
                        Text("Generate Take \(state.nextTakeNumber)")
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .foregroundStyle(.white)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tint.blue))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(runningJob != nil || state.passages[book.id] == nil || !state.serviceUp)
            .opacity(runningJob == nil && (state.passages[book.id] == nil || !state.serviceUp) ? 0.45 : 1)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Generate a take of the passage above the text (⌘↩)")

            if let job = runningJob {
                ProgressBar(fraction: job.progress, height: 4)
                Text(job.status == .running ? (job.current ?? job.phase?.title ?? "") : PauseText.describe(job))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(.center)
            } else {
                Text(estimateText).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func progressLabel(_ job: JobSummary) -> String {
        let n = state.takeNumber(for: job)
        switch job.status {
        case .queued: return "Take \(n) queued"
        case .waiting, .paused: return "Take \(n) waiting"
        default: return "Take \(n): \(job.phase?.title ?? "Working")… \(Format.percent(job.progress))"
        }
    }

    private var estimateText: String {
        guard let passage = state.passages[book.id] else { return "Choose a passage first" }
        let cues = state.palette.map { p -> Bool in
            let a = p.allowed(at: state.draft.level)
            return a.line || !a.point.isEmpty || !a.span.isEmpty
        } ?? (state.draft.level != .monotone)
        let e = RenderEstimate(words: passage.words, enrich: cues)
        return "≈ \(Format.duration(e.renderS.rounded())) · " + (cues ? "LLM adds cues, then Drama 3 reads" : "Drama 3 reads (no cues at this level)")
    }
}

/// Voice, Expressiveness (with level ticks and the palette caption), Direction and Advanced.
/// Shared by Tune's inspector and the Render setup.
struct StyleControls: View {
    @Binding var settings: StyleSettings
    var voices: [Voice]
    var palette: Palette?
    var showsAdvanced = true
    /// Whether "Advanced" is open (kept by the caller, so it stays open while you work).
    @Binding var advancedExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 5) {
                InspectorLabel("Voice")
                Picker("Voice", selection: $settings.voice) {
                    ForEach(voiceChoices) { v in Text(v.name).tag(v.id) }
                }
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 3) {
                InspectorLabel("Expressiveness", value: "\(settings.expressiveness)")
                Slider(value: Binding(get: { Double(settings.expressiveness) },
                                      set: { settings.expressiveness = Int($0.rounded()) }), in: 0...100)
                    .accessibilityValue("\(settings.expressiveness), \(settings.level.title)")
                HStack {
                    ForEach(ExpressivenessLevel.allCases, id: \.self) { level in
                        Text(level.title)
                            .fontWeight(level == settings.level ? .semibold : .regular)
                            .foregroundStyle(level == settings.level ? .primary : .tertiary)
                        if level != .theatrical { Spacer(minLength: 0) }
                    }
                }
                .font(.system(size: 10.5))
                Text(caption).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
            }
            VStack(alignment: .leading, spacing: 5) {
                InspectorLabel("Your direction")
                TextEditor(text: $settings.direction)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(5)
                    .frame(minHeight: 70, maxHeight: 110)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
                    .overlay(alignment: .topLeading) {
                        if settings.direction.isEmpty {
                            Text("e.g. Calm and unhurried, like a ranger telling a story by the fire.")
                                .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .allowsHitTesting(false)
                        }
                    }
                Text("Plain English; the LLM follows it along with the slider.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if showsAdvanced { advanced }
        }
    }

    private var voiceChoices: [Voice] {
        if voices.contains(where: { $0.id == settings.voice }) { return voices }
        return voices + [Voice(id: settings.voice, name: settings.voice, model: "")]
    }

    private var caption: String {
        if let palette { return palette.caption(for: settings.level) }
        switch settings.level {
        case .monotone: return "A flat, even read: at most short pauses."
        case .natural: return "Pauses, emphasis and mild emotion. No laughs, sighs or whispers."
        case .lively: return "More variety: pace changes, stronger emphasis and tone."
        case .theatrical: return "Everything that passed testing, including sighs, laughs and whispers."
        }
    }

    private var advanced: some View {
        DisclosureGroup(isExpanded: $advancedExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Paragraph pause")
                    Spacer()
                    Stepper(value: $settings.advanced.paragraphPauseS, in: 0.2...3, step: 0.05) {
                        Text(String(format: "%.2f s", settings.advanced.paragraphPauseS)).monospacedDigit()
                    }
                    .accessibilityValue(String(format: "%.2f seconds", settings.advanced.paragraphPauseS))
                }
                .help("Silence between paragraphs")
                HStack {
                    Text("Sentence pause")
                    Spacer()
                    Stepper(value: $settings.advanced.sentencePauseS, in: AdvancedSettings.sentencePauseRange, step: 0.05) {
                        Text(String(format: "%.2f s", settings.advanced.sentencePauseS)).monospacedDigit()
                    }
                    .accessibilityValue(String(format: "%.2f seconds", settings.advanced.sentencePauseS))
                }
                .help("The pause between sentences where Drama 3's chunks join. Silence already there counts toward it; it is never shortened.")
                Toggle("Read chapter titles", isOn: $settings.advanced.readTitles)
                Text("Cue types").foregroundStyle(.secondary).padding(.top, 2)
                kindToggle("Tone lines", "line", help: "A style for a whole sentence, e.g. “with quiet wonder”")
                kindToggle("Pauses and vocal events", "point", help: "e.g. pause, long pause, sighs")
                kindToggle("Emphasis and pace", "span", help: "e.g. emphasis, slow, whisper over a phrase")
            }
            .font(.system(size: 12))
            .padding(.top, 6)
        } label: {
            Text("Advanced: pauses, chapter titles, cue types").font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func kindToggle(_ title: String, _ kind: String, help: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { settings.advanced.allowedKinds?.contains(kind) ?? true },
            set: { on in
                var kinds = Set(settings.advanced.allowedKinds ?? ["line", "point", "span"])
                if on { kinds.insert(kind) } else { kinds.remove(kind) }
                settings.advanced.allowedKinds = kinds.count == 3 ? nil : ["line", "point", "span"].filter(kinds.contains)
            }))
            .help(help)
    }
}

struct InspectorLabel: View {
    var title: String
    var value: String?
    init(_ title: String, value: String? = nil) {
        self.title = title
        self.value = value
    }
    var body: some View {
        HStack {
            Text(title).fontWeight(.semibold).foregroundStyle(.secondary)
            Spacer()
            if let value { Text(value).fontWeight(.medium).monospacedDigit() }
        }
        .font(.system(size: 11))
    }
}
