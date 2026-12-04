import AppKit
import SwiftUI

/// Render: choose the sections and the style, see what will happen, start; then the long job's
/// progress (approved mockup, screen 3). While a render runs the tab shows its progress; the
/// setup page stays one click away (another render queues behind it).
struct RenderView: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        VStack(spacing: 0) {
            if let job = progressJob {
                RenderProgress(book: book, job: job) { state.renderPage = .setup }
            } else {
                RenderSetup(book: book)
            }
            if state.player.item != nil, state.player.takeID == nil {
                PlayerBar(take: nil)
            }
        }
    }

    /// The job whose progress the tab shows, if it shows one.
    private var progressJob: JobSummary? {
        guard let job = state.renderJob(bookID: book.id) else { return nil }
        switch state.renderPage {
        case .automatic: return job.status.isActive ? job : nil
        case .setup: return nil
        case .progress: return job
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
                LastRenderBanner(job: job) { state.renderPage = .progress }
                Divider()
            }
            HStack(spacing: 0) {
                SectionPicker(book: book)
                    .frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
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

/// Every section with a checkbox: click toggles, ⇧-click a range, ⌘-click one; bulk buttons.
private struct SectionPicker: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        let selection = state.renderSelection(for: book)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sections to render").font(.system(size: 15, weight: .semibold))
                    Text("Click to select · ⇧-click selects a range (or clears one) · ⌘-click one")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    bulk("All", help: "Every section, front and back matter too") { $0.selectAll() }
                    bulk("None", help: "Clear the selection") { $0.selectNone() }
                    bulk("Chapters Only", help: "What the Chapters tab includes") { $0.selectIncluded(in: book) }
                    bulk("Invert", help: "Swap selected and unselected") { $0.invert() }
                    bulk("Not Yet Rendered", help: "Included sections without a rendered chapter") { $0.selectNotRendered(in: book) }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)
            columnHeader
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(book.sections) { section in
                        SectionRow(book: book, section: section, selected: selection.contains(section.id))
                    }
                }
                .padding(.vertical, 4)
            }
            Divider()
            footer(selection)
        }
    }

    private func bulk(_ title: String, help: String, _ change: @escaping (inout SectionSelection) -> Void) -> some View {
        Button(title) { state.changeRenderSelection(for: book, change) }
            .help(help)
    }

    private var columnHeader: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 16, height: 1)
            Text("#").frame(width: 24, alignment: .trailing)
            Text("Section").frame(maxWidth: .infinity, alignment: .leading)
            Text("Words").frame(width: 62, alignment: .trailing)
            Text("Length").frame(width: 66, alignment: .trailing)
            Text("Rendered").frame(width: SectionRow.badgeWidth, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.bottom, 5)
        .accessibilityHidden(true)
    }

    private func footer(_ selection: SectionSelection) -> some View {
        let chosen = book.sections.filter { selection.contains($0.id) }
        let words = chosen.reduce(0) { $0 + $1.words }
        let audio = chosen.reduce(0) { $0 + $1.estimatedAudioS }
        return HStack {
            Text("\(chosen.count) of \(book.sections.count) selected · \(Format.count(words)) words")
            Spacer()
            Text("≈ \(Format.duration(audio)) of audio")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }
}

private struct SectionRow: View {
    static let badgeWidth: CGFloat = 132

    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection
    var selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button(action: click) {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.secondary))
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
                        .frame(width: 62, alignment: .trailing)
                    Text(Format.compact(section.estimatedAudioS))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 66, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityText)
            .accessibilityValue(selected ? "selected" : "not selected")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityHint("Toggles this section")

            // Always there (an empty column would collapse and shift the numbers).
            ZStack(alignment: .leading) {
                Color.clear
                badge
            }
            .frame(width: Self.badgeWidth, height: 20)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 18)
        .padding(.vertical, 5)
        .background(selected ? Tint.blue.opacity(0.09) : .clear)
        .opacity(section.include ? 1 : 0.6)
    }

    @ViewBuilder private var badge: some View {
        if let rendered = section.rendered {
            HStack(spacing: 5) {
                Text("Rendered \(Format.minutes(rendered.durationS))")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Tint.green)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Tint.green.opacity(0.14)))
                    .fixedSize()
                    .help("Rendered \(Format.when(rendered.finishedAt, now: state.now)) · rendering it again replaces the file")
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

    private func click() {
        let flags = NSEvent.modifierFlags
        let kind: ClickKind = flags.contains(.shift) ? .shift : (flags.contains(.command) ? .command : .plain)
        state.changeRenderSelection(for: book) { $0.click(section.id, kind) }
    }

    private var accessibilityText: String {
        var parts = [section.displayTitle, "\(Format.count(section.words)) words", "about \(Format.duration(section.estimatedAudioS))"]
        if let r = section.rendered { parts.append("rendered, \(Format.minutes(r.durationS))") }
        if !section.include { parts.append("not included on Chapters") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Style and summary

private struct RenderStylePanel: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Style").font(.system(size: 15, weight: .semibold))
                    Picker("Style", selection: $state.renderStyle) {
                        ForEach(RenderStyleChoice.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    switch state.renderStyle {
                    case .fromTake: TakeStyleChooser(book: book)
                    case .custom:
                        StyleControls(settings: $state.renderDraft, voices: state.voices, palette: state.palette,
                                      advancedExpanded: $state.renderAdvancedExpanded)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            RenderSummary(book: book).padding(16)
        }
    }
}

/// A take's settings, read-only, with the take picker (favorites first).
private struct TakeStyleChooser: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        let choices = RenderPlan.takeChoices(state.takes(for: book.id))
        if let take = state.renderTake(bookID: book.id) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Take", selection: Binding(get: { take.id }, set: { state.renderFromTake = $0 })) {
                    ForEach(choices) { t in
                        Text("\(t.favorite ? "★ " : "")\(t.displayName) · \(t.styleLine) · \(t.passage.title)").tag(t.id)
                    }
                }
                .labelsHidden()
                VStack(alignment: .leading, spacing: 7) {
                    setting("Voice", state.voiceName(take.settings.voice))
                    setting("Expressiveness", take.styleLine)
                    setting("Direction", take.settings.direction.isEmpty ? "None" : "“\(take.settings.direction)”")
                    setting("Pauses", String(format: "paragraph %.2f s · sentence %.2f s",
                                             take.settings.advanced.paragraphPauseS, take.settings.advanced.sentencePauseS))
                    setting("Chapter titles", take.settings.advanced.readTitles ? "Read aloud" : "Not read")
                    setting("Cue types", cueTypes(take.settings.advanced.allowedKinds))
                    setting("Tuned on", "\(take.passage.title) · \(take.passage.rangeText)")
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.05)))
                Button("Edit a Copy as Custom") {
                    state.renderDraft = take.settings
                    state.renderStyle = .custom
                }
                .controlSize(.small)
                .help("Start from this take's settings and change them")
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("No finished takes yet. Make one in Tune and compare a few, or choose Custom.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Go to Tune") { state.tab = .tune }.controlSize(.small)
            }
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
        let names = ["line": "tone lines", "point": "pauses and vocal events", "span": "emphasis and pace"]
        let list = kinds.compactMap { names[$0] }
        return list.isEmpty ? "None" : list.joined(separator: ", ").capitalizedFirst
    }
}

/// Chapters, words, audio, a rough time, the output folder, what gets replaced; Start.
private struct RenderSummary: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        let settings = state.renderSettings(bookID: book.id)
        let plan = RenderPlan(book: book, selection: state.renderSelection(for: book), settings: settings ?? .defaults(),
                              enrich: cuesAllowed(settings))
        let queued = state.renderJob(bookID: book.id)?.status.isActive == true
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                row("Chapters", plan.isEmpty ? "None selected" : "\(plan.sections.count) of \(book.sections.count)")
                row("Words", Format.count(plan.words))
                row("Audio", "≈ \(Format.duration(plan.audioS))")
                row("Time", "≈ \(Format.duration(plan.renderS))")
                    .help(plan.enrich ? "LLM ≈ \(Format.duration(plan.enrichS)) + Drama 3 ≈ \(Format.duration(plan.narrateS)); pauses while you read in Zotero"
                                      : "Drama 3 ≈ \(Format.duration(plan.narrateS)) (no cues at this level)")
                row("Output", outputFolder(book: book, prefs: state.prefs))
            }
            .font(.system(size: 12))
            if !plan.replaced.isEmpty {
                Label(replacedText(plan.replaced), systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Tint.orange)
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
            .disabled(!canStart(plan, settings))
            .opacity(canStart(plan, settings) ? 1 : 0.45)
            .help(queued ? "Starts after the render that is running now" : "Sends exactly the selected sections")
            Text(queued ? "Queued behind the current render. Zotero always goes first."
                        : "Runs in the background and survives restarts. Zotero always goes first: the render pauses while you read and resumes after a quiet minute.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cuesAllowed(_ settings: StyleSettings?) -> Bool {
        guard let settings else { return false }
        return state.palette.map { p -> Bool in
            let a = p.allowed(at: settings.level)
            return a.line || !a.point.isEmpty || !a.span.isEmpty
        } ?? (settings.level != .monotone)
    }

    private func canStart(_ plan: RenderPlan, _ settings: StyleSettings?) -> Bool {
        !plan.isEmpty && settings != nil && state.serviceUp
    }

    private func startTitle(_ plan: RenderPlan, queued: Bool) -> String {
        let n = plan.sections.count
        guard n > 0 else { return "Select Sections to Render" }
        return "\(queued ? "Queue" : "Render") \(n) Chapter\(n == 1 ? "" : "s")"
    }

    private func replacedText(_ sections: [BookSection]) -> String {
        let names = sections.prefix(3).map { $0.number == "—" ? $0.title : "\($0.number) · \($0.title)" }
        let more = sections.count > 3 ? " and \(sections.count - 3) more" : ""
        return "Replaces \(sections.count) rendered chapter\(sections.count == 1 ? "" : "s"): \(names.joined(separator: ", "))\(more)"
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
                Button("Set Up Another…", action: newRender)
                    .help("Choose more sections; that render queues behind this one")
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
    state.renderPage = .setup
    state.renderStyle = .fromTake
    return RenderView(book: PreviewData.book).environment(state).frame(width: 1000, height: 640)
}
