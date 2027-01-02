import SwiftUI

/// The running (or last active) audiobook job: cover, title, phase steps, progress, chapter,
/// time left, Pause/Resume, Play last finished chapter, Open Studio.
struct AudiobookCard: View {
    @Environment(AppState.self) private var state
    var openStudio: () -> Void

    var body: some View {
        content.task { await state.refreshQueue() }  // the queue line is fresh when the panel opens
    }

    private var content: some View {
        Card {
            if let job = state.currentJob {
                JobContent(job: job, openStudio: openStudio)
            } else {
                CardLabel(title: "Audiobook")
                Text(emptyText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Studio", action: openStudio)
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .padding(.top, 9)
            }
        }
    }

    private var emptyText: String {
        if state.status?.isLegacy == true {
            return "The running service predates the Audiobook Studio. Restart it after updating Lectern to use the Studio."
        }
        return "No audiobook in progress. Import a book in the Studio, tune a sample, then render it."
    }
}

private struct JobContent: View {
    @Environment(AppState.self) private var state
    var job: JobSummary
    var openStudio: () -> Void

    private var queue: RenderQueue { state.liveQueue }
    private var control: JobControl? { .of(job, queue: queue) }
    /// A take or a chapter's timing has no chapters to play.
    private var isShort: Bool { job.kind == .take || job.kind == .align }

    var body: some View {
        let control = control
        CardLabel(title: job.kind.title, detail: startedText)
        HStack(spacing: 10) {
            if job.kind == .voices {
                VoiceMark(width: 34)
            } else {
                BookCover(title: job.displayTitle, image: job.bookId.flatMap { state.covers[$0] }, width: 34)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(job.displayTitle)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        PhaseSteps(job: job).padding(.top, 10).padding(.bottom, 7)
        ProgressBar(fraction: job.progress, color: barColor, height: 6)
        HStack {
            Text(JobText.stands(job, held: queue.held) ?? job.current.flatMap { $0.isEmpty ? nil : $0 } ?? statusLine).lineLimit(1)
            Spacer()
            Text(Format.percent(job.progress)).monospacedDigit()
        }
        .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 5)
        HStack(alignment: .top) {
            Text(secondLine(control)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if job.status == .running { Text(Format.eta(job.etaS)).lineLimit(1) }
        }
        .font(.system(size: 11.5)).foregroundStyle(job.status == .running ? AnyShapeStyle(.secondary) : AnyShapeStyle(pauseColor))
        .padding(.top, 2)
        queueLine
        HStack(spacing: 7) {
            // Nothing renders until you resume it: then that is what the card is for.
            let isStopped = control.map { $0.act != .pause } ?? false
            if let control {
                // Three buttons leave no room for "Resume queue"; the line above says it.
                Button("\(control.symbol) \(control.act == .resumeQueue && !isShort ? "Resume" : control.title)") { Task { await control.perform(state) } }
                    .buttonStyle(PanelButtonStyle(prominent: isStopped))
                    .help(control.spoken)
                    .accessibilityLabel(control.spoken)
            }
            if job.kind != .voices, !isShort { playButton }
            Button("Open Studio", action: openStudio).buttonStyle(PanelButtonStyle(prominent: !isStopped))
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.top, 9)
    }

    /// "Then 2 more · all done ≈ 9:40 PM"
    @ViewBuilder private var queueLine: some View {
        let queue = queue
        let isSaid = JobText.stands(job, held: queue.held) != nil && queue.jobs.count < 2   // "Queue paused", once
        if !isSaid, let line = QueueText.panelLine(queue, after: job.id, now: state.now) {
            HStack(spacing: 5) {
                Image(systemName: "list.number").font(.system(size: 10))
                Text(line).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.top, 5)
            .help("The render queue (Rendering in the Studio)")
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var playButton: some View {
        if let bookID = job.bookId, let chapter = job.lastFinishedChapter {
            let isThis = state.player.item == .chapter(bookID: bookID, sectionID: chapter.sectionId)
            Button(isThis && state.player.isPlaying ? "❚❚ \(chapter.shortLabel)" : "▶ Play \(chapter.shortLabel)") {
                Task { await state.toggleChapter(bookID: bookID, sectionID: chapter.sectionId, title: chapter.title) }
            }
            .help("Play the last finished chapter")
        } else {
            Button("▶ Play") {}.disabled(true).help("No chapter is finished yet")
        }
    }

    /// "GPU 93% · started 9:41 PM"
    private var startedText: String {
        var parts: [String] = []
        if job.status.isActive, let gpu = state.gpu.current { parts.append("GPU \(Int(gpu.rounded()))%") }
        if let started = job.startedAt { parts.append("started \(Format.time(started))") } else if job.status == .queued { parts.append("queued") }
        return parts.joined(separator: " · ")
    }

    private var subtitle: String {
        var parts: [String] = []
        if job.kind == .voices { return "You hear each one before you keep it" }
        if job.kind == .calibrate { return "Testing which cues Drama 3 follows on this Mac" }
        if let author = job.author, !author.isEmpty { parts.append(author) }
        if let s = job.settings {
            if !job.unsaid.contains(.voice) { parts.append(state.voiceName(s.voice)) }   // an old render may not say it
            parts.append(StyleText.level(s))
        }
        return parts.joined(separator: " · ")
    }

    private var statusLine: String {
        switch job.status {
        case .queued: return "Queued"
        case .waiting: return "Waiting"
        case .done: return "Finished"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        default: return job.phase?.title ?? ""
        }
    }

    private func secondLine(_ control: JobControl?) -> String {
        if job.isPausedByUser { return "Resume goes on where it stopped." }
        if control?.act == .resumeQueue, !isShort { return "Nothing renders until you resume the queue." }
        if let after = JobText.after(control) { return after }
        switch job.status {
        case .paused, .waiting:
            return PauseText.describe(job)
        case .failed:
            return job.message ?? "The job failed; see the log."
        case .done:
            if let total = job.audioTotalS { return "\(Format.duration(total)) of audio" }
            return "Finished"
        default:
            if let done = job.audioDoneS, let total = job.audioTotalS, total > 0 {
                return "\(Format.duration(done)) of \(Format.duration(total)) narrated"
            }
            if job.status == .queued { return QueueText.starts(job, after: nil, held: false) ?? "" }
            return job.current == nil ? (job.phase.map { "\($0.title)…" } ?? "") : ""
        }
    }

    private var barColor: Color {
        if job.pauseReason == .held { return .gray }
        switch job.status {
        case .paused, .waiting: return job.pauseReason == .llmUnavailable || job.pauseReason == .memory ? Tint.orange : .gray
        case .failed: return Tint.red
        case .done: return Tint.green
        default: return Tint.blue
        }
    }

    private var pauseColor: Color {
        job.pauseReason == .llmUnavailable || job.pauseReason == .memory || job.status == .failed ? Tint.orange : .secondary
    }
}

/// Plain-English reason a job is paused or waiting.
enum PauseText {
    static func describe(_ job: JobSummary) -> String {
        switch job.pauseReason {
        case .zotero?:
            if let message = job.message { return message }   // it was a voice's sample, not Zotero
            return job.status == .waiting ? "Waiting for a quiet minute in Zotero" : "Paused: you're reading in Zotero"
        case .take?: return job.message ?? "Paused for a sample take"
        case .user?: return job.message ?? "Paused by you"   // or what a restart of the service broke off
        case .held?: return "Queue paused: stopped after its paragraph"
        case .llmUnavailable?: return job.message ?? "Paused: the LLM (LM Studio) isn't available"
        case .memory?: return job.message ?? "Paused: not enough free memory for the LLM"
        default:
            if let message = job.message { return message }
            return job.status == .waiting ? "Waiting" : job.status == .queued ? "Queued" : "Paused"
        }
    }
}

/// "✓ Extract — ✓ Enrich — ● Narrate — Package"
struct PhaseSteps: View {
    var job: JobSummary

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(job.orderedPhases.enumerated()), id: \.element.id) { i, phase in
                if i > 0 { Rectangle().fill(.primary.opacity(0.15)).frame(height: 1).frame(minWidth: 6) }
                step(phase)
            }
        }
        .font(.system(size: 11))
    }

    @ViewBuilder private func step(_ phase: NamedPhase) -> some View {
        let current = job.phase?.rawValue == phase.name && job.status.isActive
        if phase.progress.isComplete && !current {
            Text("✓ \(phase.title)").foregroundStyle(Color(hex: 0x248A3D)).fixedSize()
        } else if current {
            Text("● \(phase.title)").fontWeight(.semibold).foregroundStyle(Tint.blue).fixedSize()
        } else {
            Text(phase.title).foregroundStyle(.secondary).fixedSize()
        }
    }
}

struct ProgressBar: View {
    var fraction: Double
    var color: Color = Tint.blue
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.1))
                Capsule().fill(color).frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(Format.percent(fraction))
    }
}

extension ChapterProgress {
    /// "Chapter 5. The Trees of the Valley" → "ch. 5"; other titles → "last chapter".
    var shortLabel: String {
        let words = title.split(separator: " ")
        if words.count >= 2, words[0].lowercased() == "chapter" {
            return "ch. \(words[1].trimmingCharacters(in: .punctuationCharacters))"
        }
        return "last chapter"
    }

    /// "Chapter 5. The Trees of the Valley" → "5 · The Trees of the Valley".
    var listTitle: String {
        let words = title.split(separator: " ", maxSplits: 2)
        if words.count == 3, words[0].lowercased() == "chapter" {
            return "\(words[1].trimmingCharacters(in: .punctuationCharacters)) · \(words[2])"
        }
        return title.replacingOccurrences(of: ". ", with: " · ", options: [], range: title.range(of: ". "))
    }
}

#Preview {
    AudiobookCard(openStudio: {}).environment(PreviewData.appState()).padding().frame(width: 348)
}
