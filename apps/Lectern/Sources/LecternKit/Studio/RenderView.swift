import AppKit
import SwiftUI

/// Render: choose the chapters, hear how it will sound, press the button; then the long job's progress. While a render
/// runs the tab shows its progress; the setup page stays one click away (another render queues behind it).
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

/// How wide the right column is: a small window's chapters need the room more.
enum RenderColumns {
    static func side(in width: CGFloat) -> CGFloat { width < 900 ? 292 : 340 }
}

private struct RenderSetup: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            if let job = state.renderJob(bookID: book.id) {
                LastRenderBanner(job: job) { state.setRenderPage(.progress(jobID: job.id), bookID: book.id) }
                Divider()
            }
            GeometryReader { page in
                HStack(spacing: 0) {
                    ChapterPicker(book: book).frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    RenderStylePanel(book: book).frame(width: RenderColumns.side(in: page.size.width))
                }
            }
        }
        .sheet(item: $state.styleEdit) { edit in
            if let book = state.book(id: edit.bookID) {
                let style = state.styleState(book.id)
                StyleEditor(book: book, draft: StyleDraft(style: style.style, custom: style.custom, choosingVoice: edit.choosingVoice)) { draft, _ in
                    if let new = draft.result(takes: state.takes(for: book.id)) { state.setBookStyle(new, bookID: book.id) }
                }
            }
        }
        .onDisappear { state.styleEdit = nil }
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
                .buttonStyle(SecondaryActionStyle())
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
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

/// The right column: how it will sound, the details for who wants them, and at the bottom what the button will do.
private struct RenderStylePanel: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        @Bindable var state = state
        let style = state.styleState(book.id)
        let settings = style.style.settings
        let plan = RenderPlan(book: book, selection: state.renderSelection(for: book), settings: settings,
                              enrich: settings.usesLLM(palette: state.palette))
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("How it will sound").font(.system(size: 15, weight: .semibold))
                    if style.isKnown {
                        StyleCard(style: style) { state.styleEdit = StyleEdit(bookID: book.id) }
                    } else {
                        UnknownStyleLine(failure: style.failure) { state.useDefaultStyle(book.id) }.styleCardSurface()
                    }
                    DisclosureRow("Details", isOpen: $state.renderDetailsExpanded).padding(.top, 2)
                    if state.renderDetailsExpanded { RenderDetails(book: book, plan: plan, isKnown: style.isKnown) }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            RenderSummary(book: book, plan: plan, style: style) {
                state.styleEdit = StyleEdit(bookID: book.id, choosingVoice: true)
            }
        }
    }
}

/// Where the time goes, the rest of the style, and the folder.
private struct RenderDetails: View {
    @Environment(AppState.self) private var state
    var book: Book
    var plan: RenderPlan
    var isKnown: Bool

    var body: some View {
        let advanced = plan.settings.advanced
        VStack(alignment: .leading, spacing: 9) {
            if isKnown {
                if !plan.isEmpty {
                    if plan.enrich { row("Adding cues", "About \(Format.duration(plan.enrichS))") }
                    row("Reading aloud", "About \(Format.duration(plan.narrateS(secondsPerWord: state.liveQueue.secondsPerWord)))")
                }
                row("Pauses", StyleText.pauses(advanced))
                row("Chapter titles", advanced.readTitles ? "Read aloud" : "Not read")
                row("Cue types", StyleText.cueTypes(advanced, choices: state.palette?.cueTypeChoices ?? CueTypeChoice.timingDefaults))
            }
            row("Folder", outputFolder(book: book, prefs: state.prefs))
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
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
