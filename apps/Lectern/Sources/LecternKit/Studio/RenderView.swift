import AppKit
import SwiftUI

/// Render: choose the sections and the style, see what will happen, start; then the long job's
/// progress (approved mockup, screen 3). While a render runs the tab shows its progress; the
/// setup page stays one click away (another render queues behind it).
public struct RenderView: View {
    @Environment(AppState.self) private var state
    var book: Book

    public init(book: Book) {
        self.book = book
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let job = state.renderProgressJob(bookID: book.id) {
                RenderProgress(book: book, job: job) { state.setRenderPage(.setup, bookID: book.id) }
            } else {
                RenderSetup(book: book)
            }
        }
    }
}

// MARK: - Setup

private struct RenderSetup: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        VStack(spacing: 0) {
            if let job = state.renderJob(bookID: book.id) {
                LastRenderBanner(job: job) { state.setRenderPage(.progress(jobID: job.id), bookID: book.id) }
                Divider()
            }
            HStack(spacing: 0) {
                ChapterPicker(book: book)
                    .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                RenderStylePanel(book: book)
                    .frame(width: 350)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

/// "● Rendering Ch. 6 · 41% — Show Progress" / "✓ Last render finished 10:12 PM — Show Details"
private struct LastRenderBanner: View {
    var job: JobSummary
    var show: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).lineLimit(1)
            Spacer()
            Button(job.status.isActive ? "Show Progress" : "Show Details", action: show)
                .controlSize(.small)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(color.opacity(0.08))
    }

    private var icon: String {
        switch job.status {
        case .running, .queued, .waiting: return "waveform"
        case .paused: return "pause.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "xmark.circle"
        }
    }

    private var color: Color {
        switch job.status {
        case .done: return Tint.green
        case .failed: return Tint.red
        case .cancelled, .unknown: return .secondary
        default: return Tint.blue
        }
    }

    private var text: String {
        let chapters = job.chapters.isEmpty ? "" : " · \(job.chapters.count) chapter\(job.chapters.count == 1 ? "" : "s")"
        switch job.status {
        case .running:
            return (["Rendering \(job.current ?? job.displayTitle)", Format.percent(job.progress), Format.eta(job.etaS)])
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .queued: return "A render is queued\(chapters). A new one starts after it."
        case .waiting, .paused: return "Render \(Format.percent(job.progress)) · \(PauseText.describe(job))"
        case .done: return "Last render finished\(job.finishedAt.map { " " + Format.time($0) } ?? "")\(chapters)"
        case .failed: return "Last render failed: \(job.message ?? "see the details")"
        default: return "Last render cancelled at \(Format.percent(job.progress))"
        }
    }
}

// MARK: - Style and summary

private struct RenderStylePanel: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        @Bindable var state = state
        let choices = RenderPlan.takeChoices(state.takes(for: book.id))
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Style").font(.system(size: 15, weight: .semibold))
                    if choices.isEmpty {
                        // Unread takes aren't "no takes".
                        if state.takes[book.id] != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("No finished takes yet. Make one in Tune and compare a few, or set the style here.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("Go to Tune") { state.tab = .tune }.controlSize(.small)
                            }
                        }
                    } else {
                        Picker("Style", selection: fromTake(choices)) {
                            Text("From a take").tag(true)
                            Text("Custom").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(!state.styleIsKnown(book.id))
                    }
                    Group {
                        if case .take(let id) = state.bookStyle(book.id).source, let take = choices.first(where: { $0.id == id }) {
                            TakeStyleChooser(book: book, take: take, choices: choices)
                        } else {
                            StyleControls(settings: Binding(get: { state.bookStyle(book.id).settings },
                                                            set: { state.editBookSettings($0, bookID: book.id) }),
                                          voices: state.voices, palette: state.palette,
                                          advancedExpanded: $state.renderAdvancedExpanded)
                                .id(book.id)  // a half-typed direction stays with its book
                        }
                    }
                    .disabled(!state.styleIsKnown(book.id))
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            RenderSummary(book: book).padding(16)
        }
    }

    private func fromTake(_ choices: [Take]) -> Binding<Bool> {
        Binding(get: { if case .take = state.bookStyle(book.id).source { true } else { false } },
                set: { on in
                    if on, let take = choices.first {
                        state.setBookStyle(BookStyle(source: .take(id: take.id), settings: take.settings), bookID: book.id)
                    } else if !on {
                        state.chooseCustomStyle(book.id)
                    }
                })
    }
}

/// A take's settings, read-only, with the take picker (favorites first).
private struct TakeStyleChooser: View {
    @Environment(AppState.self) private var state
    var book: Book
    var take: Take
    var choices: [Take]
    @State private var detailsExpanded = false

    var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Take", selection: Binding(get: { take.id }, set: { id in
                    guard let chosen = choices.first(where: { $0.id == id }) else { return }
                    state.setBookStyle(BookStyle(source: .take(id: id), settings: chosen.settings), bookID: book.id)
                })) {
                    ForEach(choices) { t in
                        Text("\(t.favorite ? "★ " : "")\(t.displayName) · \(t.styleLine) · \(t.passage.title)").tag(t.id)
                    }
                }
                .labelsHidden()
                VStack(alignment: .leading, spacing: 7) {
                    setting("Voice", state.voiceName(take.settings.voice))
                    setting("Expressiveness", take.styleLine)
                    setting("Direction", take.settings.direction.isEmpty ? "None" : "“\(take.settings.direction)”")
                    DisclosureGroup(isExpanded: $detailsExpanded) {
                        VStack(alignment: .leading, spacing: 7) {
                            setting("Pauses", String(format: "paragraph %.2f s · sentence %.2f s",
                                                     take.settings.advanced.paragraphPauseS, take.settings.advanced.sentencePauseS))
                            setting("Chapter titles", take.settings.advanced.readTitles ? "Read aloud" : "Not read")
                            setting("Cue types", cueTypes(take.settings.advanced.allowedKinds))
                            setting("Tuned on", "\(take.passage.title) · \(take.passage.rangeText)")
                        }
                        .padding(.top, 5)
                    } label: {
                        Text("Details").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.05)))
                Button("Edit a Copy as Custom") {
                    state.setCustomStyle(take.settings, bookID: book.id)
                }
                .controlSize(.small)
                .help("Start from this take's settings and change them")
            }
    }

    private func setting(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).lineLimit(4)
        }
        .accessibilityElement(children: .combine)
    }

    private func cueTypes(_ kinds: [String]?) -> String {
        guard let kinds else { return "All the level allows" }
        let names = ["line": "tone lines", "point": "pauses", "span": "pace"]
        let list = kinds.compactMap { names[$0] }
        return list.isEmpty ? "None" : list.joined(separator: ", ").capitalizedFirst
    }
}

/// Chapters, words, audio, a rough time, the output folder, what gets replaced; Start.
private struct RenderSummary: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        let settings = state.bookStyle(book.id).settings
        let plan = RenderPlan(book: book, selection: state.renderSelection(for: book), settings: settings,
                              enrich: settings.usesLLM(palette: state.palette))
        let queue = state.liveQueue
        let placement = QueuePlacement.estimate(queue: queue, words: plan.words, extraS: plan.enrichS,
                                                now: state.now.timeIntervalSince1970)
        let queued = !queue.jobs.isEmpty
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                row("Chapters", plan.isEmpty ? "None chosen" : "\(plan.sections.count) of \(book.sections.count)")
                row("Audio", "≈ \(Format.duration(plan.audioS))")
                row("Time", "≈ \(Format.duration(plan.renderS(secondsPerWord: queue.secondsPerWord)))")
                    .help(plan.enrich ? "LLM ≈ \(Format.duration(plan.enrichS)) + Drama 3 ≈ \(Format.duration(plan.narrateS(secondsPerWord: queue.secondsPerWord))); pauses while you read in Zotero"
                                      : "Drama 3 ≈ \(Format.duration(plan.narrateS(secondsPerWord: queue.secondsPerWord))) (no cues)")
                row("Output", outputFolder(book: book, prefs: state.prefs))
            }
            .font(.system(size: 12))
            if !plan.replaced.isEmpty {
                Label(replacedText(plan.replaced, attention: plan.attention.filter { $0.rendered != nil }.count),
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Tint.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !plan.isEmpty {
                Label(placement.text(now: state.now), systemImage: queued ? "list.number" : "clock")
                    .font(.system(size: 11.5))
                    .foregroundStyle(placement.held ? AnyShapeStyle(Tint.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await state.startRender(book: book) }
            } label: {
                Text(startTitle(plan, queued: queued))
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tint.blue))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canStart(plan))
            .opacity(canStart(plan) ? 1 : 0.45)
            .help(queued ? "Joins the end of the render queue (reorder it on the Rendering page)" : "Sends exactly the selected sections")
            Group {
                if !state.styleIsKnown(book.id) {
                    UnknownStyleLine(bookID: book.id)
                } else {
                    Text(queued ? "Joins the queue; reorder it on the Rendering page." : "Runs in the background. Zotero always goes first.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }

    private func canStart(_ plan: RenderPlan) -> Bool {
        !plan.isEmpty && state.serviceUp && state.styleIsKnown(book.id)
    }

    /// "Render Now" when the queue is empty, "Add to Queue" otherwise.
    private func startTitle(_ plan: RenderPlan, queued: Bool) -> String {
        guard !plan.isEmpty else { return "Choose Chapters to Render" }
        return queued ? "Add to Queue" : "Render Now"
    }

    private func replacedText(_ sections: [BookSection], attention: Int) -> String {
        let names = sections.prefix(3).map { $0.number == "—" ? $0.title : "\($0.number) · \($0.title)" }
        let more = sections.count > 3 ? " and \(sections.count - 3) more" : ""
        let why = attention > 0 ? " (\(attention) need\(attention == 1 ? "s" : "") attention)" : ""
        return "Replaces \(sections.count) rendered chapter\(sections.count == 1 ? "" : "s")\(why): \(names.joined(separator: ", "))\(more)"
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).lineLimit(2).truncationMode(.middle)
        }
    }
}

/// Where the files go: the job's/book's folder, else "<output_dir>/<Author> – <Title>/".
func outputFolder(book: Book, prefs: StudioPrefs?, job: JobSummary? = nil) -> String {
    if let folder = job?.output?.folder ?? book.output.folder { return abbreviateHome(folder) + "/" }
    let base = prefs?.outputDir ?? "~/Audiobooks"
    return "\(base)/\(book.author) – \(book.title)/"
}

func abbreviateHome(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

// MARK: - Progress

private struct RenderProgress: View {
    @Environment(AppState.self) private var state
    var book: Book
    var job: JobSummary
    var newRender: () -> Void
    @State private var confirmCancel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(summaryLine)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.top, 14)
            if job.status == .paused || job.status == .waiting || job.status == .failed {
                Label(job.status == .failed ? (job.message ?? "The render failed.") : PauseText.describe(job),
                      systemImage: job.status == .failed ? "exclamationmark.triangle.fill" : "pause.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(job.pauseReason == .zotero || job.pauseReason == .user ? AnyShapeStyle(.secondary) : AnyShapeStyle(Tint.orange))
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
            }
            PhaseTiles(job: job, llmLoaded: state.status?.llm.loaded == true)
                .padding(.horizontal, 18)
                .padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ChapterGrid(book: book, job: job)
                    if !job.events.isEmpty { EventLog(events: job.events) }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            Divider()
            footer
        }
        .confirmationDialog("Cancel this render?", isPresented: $confirmCancel) {
            Button("Cancel Render", role: .destructive) { Task { await state.cancel(job) } }
            Button("Keep Rendering", role: .cancel) {}
        } message: {
            Text("Finished chapters stay on disk; a new render starts over.")
        }
    }

    private var summaryLine: String {
        var parts: [String] = []
        if let s = job.settings {
            parts.append(state.voiceName(s.voice))
            parts.append(ChapterStateText.style(s))
            if !s.direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("your direction") }
        }
        if let started = job.startedAt { parts.append("started \(Format.time(started))") }
        switch job.status {
        case .running, .waiting: parts.append("Mac kept awake")
        case .done: if let f = job.finishedAt { parts.append("finished \(Format.time(f))") }
        case .cancelled: parts.append("cancelled")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if job.status.isActive {
                if job.status == .paused {
                    Button("▶ Resume") { Task { await state.resume(job) } }
                } else {
                    Button("❚❚ Pause") { Task { await state.pause(job) } }
                }
                Button("Cancel") { confirmCancel = true }
                Button("Set Up Another…", action: newRender)
                    .help("Choose more sections; that render queues behind this one")
            } else {
                Button("New Render…", action: newRender)
            }
            Button("Rendering Page") { state.goRendering() }
                .help("Every render: the queue, GPU and history")
            Spacer()
            if state.controls.finderActions {
                Button {
                    revealOutput()
                } label: {
                    Label(outputFolder(book: book, prefs: state.prefs, job: job), systemImage: "arrow.right")
                        .labelStyle(ArrowFirstLabelStyle())
                }
                .buttonStyle(.link)
                .help("Show in Finder")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func revealOutput() {
        let path = (outputFolder(book: book, prefs: state.prefs, job: job) as NSString).expandingTildeInPath
        var url = URL(fileURLWithPath: path, isDirectory: true)
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        NSWorkspace.shared.open(url)
    }
}

private struct ArrowFirstLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title.lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11.5))
    }
}

/// ✓ Extract · ✓ Enrich · ● Narrate 41% · Package
private struct PhaseTiles: View {
    var job: JobSummary
    var llmLoaded: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(job.orderedPhases) { phase in tile(phase) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ phase: NamedPhase) -> some View {
        let current = job.phase?.rawValue == phase.name && job.status.isActive
        let done = phase.progress.isComplete && !current
        return VStack(alignment: .leading, spacing: 2) {
            Group {
                if done {
                    Text("✓ \(phase.title)").foregroundStyle(Tint.green)
                } else if current {
                    Text("● \(phase.title) \(Format.percent(phase.progress.fraction))").foregroundStyle(Tint.blue)
                } else {
                    Text(phase.title).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            Text(detail(phase, current: current, done: done))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if current {
                ProgressBar(fraction: phase.progress.fraction, height: 4).padding(.top, 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(current ? Tint.blue : .clear, lineWidth: 1))
    }

    private func detail(_ phase: NamedPhase, current: Bool, done: Bool) -> String {
        let p = phase.progress
        switch phase.name {
        case "extract": return done ? "text ready" : "reading the book"
        case "enrich":
            if done { return "\(p.total) windows · LLM \(llmLoaded ? "loaded" : "unloaded")" }
            return "\(p.done) of \(p.total) windows"
        case "narrate":
            if current { return job.status == .running ? Format.eta(job.etaS) : "\(p.done) of \(p.total) paragraphs" }
            return done ? "\(p.total) paragraphs" : "Drama 3 reads"
        case "package": return done ? ".m4b + chapter files ready" : ".m4b + chapter files"
        default: return "\(p.done) of \(p.total)"
        }
    }
}

/// Two columns of chapters: ✓ finished (play), ◐ running (%), ○ pending.
private struct ChapterGrid: View {
    @Environment(AppState.self) private var state
    var book: Book
    var job: JobSummary

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], alignment: .leading, spacing: 4) {
            ForEach(chapters) { chapter in row(chapter) }
        }
    }

    /// The job's chapters, or the book's included sections before the job reports any.
    private var chapters: [ChapterProgress] {
        if !job.chapters.isEmpty { return job.chapters }
        return book.includedSections.map {
            ChapterProgress(sectionId: $0.id, title: $0.label.isEmpty ? $0.title : "\($0.label). \($0.title)",
                            status: .pending, progress: 0, durationS: nil)
        }
    }

    private func row(_ c: ChapterProgress) -> some View {
        let playing = state.player.item == .chapter(bookID: book.id, sectionID: c.sectionId) && state.player.isPlaying
        return HStack(spacing: 7) {
            Group {
                switch c.status {
                case .done: Text("✓").foregroundStyle(Tint.green)
                case .running: Text("◐").foregroundStyle(Tint.blue)
                default: Text("○").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 16)
            Text(c.listTitle).lineLimit(1).foregroundStyle(c.status == .pending ? .tertiary : .primary)
            if c.failedUnits > 0 {
                Label("\(c.failedUnits)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Tint.orange)
                    .help((["\(c.failedUnits) paragraph\(c.failedUnits == 1 ? "" : "s") failed the speech check"]
                           + ChapterStateText.issueLines(c.issues)).joined(separator: "\n"))
            }
            Spacer(minLength: 6)
            switch c.status {
            case .done:
                Button {
                    Task { await state.toggleChapter(bookID: book.id, sectionID: c.sectionId, title: c.title) }
                } label: {
                    HStack(spacing: 4) {
                        Text(c.durationS.map(Format.clock) ?? "")
                        Image(systemName: playing ? "pause.fill" : "play.fill").imageScale(.small)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(playing ? "Pause" : "Play this chapter")
            case .running:
                Text(Format.percent(c.progress)).foregroundStyle(.secondary)
            default:
                Text("—").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.vertical, 3)
    }
}

/// "10:12 PM  Paused 7 min: you were reading in Zotero"
private struct EventLog: View {
    var events: [JobEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(events.suffix(20).enumerated()), id: \.offset) { _, e in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Format.time(e.at)).monospacedDigit().frame(width: 64, alignment: .leading)
                    Text(e.text)
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)))
    }
}

#Preview("Render · running") {
    RenderView(book: PreviewData.book)
        .environment(PreviewData.appState(tab: .render))
        .frame(width: 820, height: 560)
}

#Preview("Render · setup") {
    let state = PreviewData.appState(tab: .render)
    state.setRenderPage(.setup, bookID: PreviewData.bookID)
    if let take = PreviewData.takes.first(where: { $0.id == "t_0004" }) { state.useForWholeBook(take) }
    return RenderView(book: PreviewData.book).environment(state).frame(width: 1000, height: 640)
}

/// What stands where a book's style isn't known yet: reading, or a failed read and the way past it.
struct UnknownStyleLine: View {
    @Environment(AppState.self) private var state
    var bookID: String

    var body: some View {
        if state.styleReadFailed(bookID) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Couldn't read this book's last style.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use the default style") { state.useDefaultStyle(bookID) }
                    .controlSize(.small)
                    .disabled(state.prefs == nil)
            }
        } else {
            Text("Reading this book's style…")
        }
    }
}
