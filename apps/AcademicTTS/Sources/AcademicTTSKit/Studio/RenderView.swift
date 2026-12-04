import AppKit
import SwiftUI

/// Render: the long job with live progress (approved mockup, screen 3). Without a render yet it
/// shows the settings to use (prefilled by "Use Take N for the whole book →") and the estimate.
struct RenderView: View {
    @Environment(AppState.self) private var state
    var book: Book
    @State private var setupAgain = false

    var body: some View {
        VStack(spacing: 0) {
            if let job = state.renderJob(bookID: book.id), !(setupAgain && !job.status.isActive) {
                RenderProgress(book: book, job: job) { setupAgain = true }
            } else {
                RenderSetup(book: book) { setupAgain = false }
            }
            if state.player.item != nil, state.player.takeID == nil {
                PlayerBar(take: nil)
            }
        }
    }
}

// MARK: - Setup

private struct RenderSetup: View {
    @Environment(AppState.self) private var state
    var book: Book
    var started: () -> Void

    var body: some View {
        @Bindable var state = state
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Render the whole book").font(.system(size: 18, weight: .semibold))
                    Text(source).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 28) {
                    StyleControls(settings: $state.renderDraft, voices: state.voices, palette: state.palette,
                                  advancedExpanded: $state.renderAdvancedExpanded)
                        .frame(width: 320)
                        .onChange(of: state.renderDraft) { _, new in
                            // Edited by hand: no longer exactly the take's settings.
                            if let id = state.renderFromTake, state.takes(for: book.id).first(where: { $0.id == id })?.settings != new {
                                state.renderFromTake = nil
                            }
                        }
                    VStack(alignment: .leading, spacing: 12) {
                        estimateCard
                        Button {
                            Task {
                                await state.startRender()
                                started()
                            }
                        } label: {
                            Text("Start rendering \(included.count) section\(included.count == 1 ? "" : "s")")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .foregroundStyle(.white)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tint.blue))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(included.isEmpty || !state.serviceUp)
                        .opacity(included.isEmpty || !state.serviceUp ? 0.45 : 1)
                        Text("Runs in the background and survives restarts. Zotero always goes first: the render pauses while you read and resumes after a quiet minute. The Mac is kept awake while it runs.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 360)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var included: [BookSection] { book.includedSections }
    private var words: Int { included.reduce(0) { $0 + $1.words } }

    private var source: String {
        if let id = state.renderFromTake, let take = state.takes(for: book.id).first(where: { $0.id == id }) {
            return "Using Take \(take.number)'s settings (\(take.summary)). Change anything below before starting."
        }
        return "Tune a short passage first, then use “Use Take N for the whole book →”; or set the style here."
    }

    private var estimateCard: some View {
        let cues = state.palette.map { p -> Bool in
            let a = p.allowed(at: state.renderDraft.level)
            return a.line || !a.point.isEmpty || !a.span.isEmpty
        } ?? (state.renderDraft.level != .monotone)
        let e = RenderEstimate(words: words, enrich: cues)
        return VStack(alignment: .leading, spacing: 6) {
            row("Sections", "\(included.count) of \(book.sections.count) · \(Format.count(words)) words")
            row("Audio", "≈ \(Format.duration(e.audioS))")
            if cues { row("Enrich (LLM)", "≈ \(Format.duration(e.enrichS))") }
            row("Narrate (Drama 3)", "≈ \(Format.duration(e.narrateS))")
            Divider()
            row("Total", "≈ \(Format.duration(e.renderS))").fontWeight(.semibold)
            row("Output", outputFolder(book: book, prefs: state.prefs))
        }
        .font(.system(size: 12))
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.05)))
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).lineLimit(2)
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
            parts.append("Expressive \(s.expressiveness)")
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
            } else {
                Button("New Render…", action: newRender)
            }
            Spacer()
            Button {
                revealOutput()
            } label: {
                Label(outputFolder(book: book, prefs: state.prefs, job: job), systemImage: "arrow.right")
                    .labelStyle(ArrowFirstLabelStyle())
            }
            .buttonStyle(.link)
            .help("Show in Finder")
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
            Spacer(minLength: 6)
            switch c.status {
            case .done:
                Button {
                    if state.player.item == .chapter(bookID: book.id, sectionID: c.sectionId) {
                        state.player.togglePlay()
                    } else {
                        Task { await state.playChapter(bookID: book.id, chapter: c) }
                    }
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
    state.jobs = [:]
    state.status?.job = nil
    state.renderFromTake = "t_0003"
    return RenderView(book: PreviewData.book).environment(state).frame(width: 820, height: 560)
}
