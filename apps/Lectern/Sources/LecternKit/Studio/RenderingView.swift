import AppKit
import SwiftUI

/// Rendering: the Studio's control room for long jobs. What is rendering now (progress, phases,
/// chapters, audio, speed, time left, finish time), the GPU and memory, the queue (reorder,
/// pause, remove) and the renders that finished.
struct RenderingView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let queue = state.liveQueue
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(queue)
                HStack(alignment: .top, spacing: 16) {
                    NowRenderingCard(entry: queue.current, held: queue.held)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    SystemCard()
                        .frame(width: 300)
                }
                QueueCard(queue: queue)
                HistoryCard()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 1180, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .task {
            // While the page shows: the queue's order and estimates every few seconds.
            while !Task.isCancelled {
                await state.refreshQueue()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func header(_ queue: RenderQueue) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Rendering").font(.system(size: 22, weight: .semibold))
                Text(QueueText.summary(queue, now: state.now)).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if let control = queue.control { QueueControlButton(control: control) }
        }
        .accessibilityElement(children: .contain)
    }
}

/// "Pause Queue" / "Resume Queue" / "Resume All" (every render paused by you).
private struct QueueControlButton: View {
    @Environment(AppState.self) private var state
    var control: QueueControl

    var body: some View {
        switch control {
        case .pauseQueue:
            Button { Task { await state.setQueueHeld(true) } } label: { Label("Pause Queue", systemImage: "pause.fill") }
                .controlSize(.regular)
                .help("The render stops after its paragraph and nothing new starts until you resume (takes still run)")
        case .resumeQueue:
            Button { Task { await state.setQueueHeld(false) } } label: { Label("Resume Queue", systemImage: "play.fill") }
                .controlSize(.regular)
                .buttonStyle(.borderedProminent)
                .help("Go on with the render that stopped and the ones after it")
        case .resumeAll:
            Button { Task { await state.resumeAll() } } label: { Label("Resume All", systemImage: "play.fill") }
                .controlSize(.regular)
                .buttonStyle(.borderedProminent)
                .help("Resume every render you paused, in queue order; each picks up where it stopped")
        }
    }
}

/// A rounded card on the Rendering page with a small caps heading.
private struct RenderingCard<Content: View, Accessory: View>: View {
    var title: String
    var detail: String = ""
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.6).foregroundStyle(.secondary)
                if !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 8)
                accessory
            }
            .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
    }
}

extension RenderingCard where Accessory == EmptyView {
    init(title: String, detail: String = "", @ViewBuilder content: () -> Content) {
        self.init(title: title, detail: detail, accessory: { EmptyView() }, content: content)
    }
}

// MARK: - Now rendering

private struct NowRenderingCard: View {
    @Environment(AppState.self) private var state
    var entry: QueuedJob?
    var held: Bool
    @State private var confirmCancel = false

    var body: some View {
        if let entry {
            content(entry)
        } else {
            RenderingCard(title: "Now rendering") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Nothing is rendering").font(.system(size: 17, weight: .semibold))
                    Text("Choose chapters on a book's Render page, or pick books in the Library and add them to the render queue. Renders run one after another; Zotero always goes first.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Open Library") { state.goLibrary() }.padding(.top, 4)
                }
                .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
            }
        }
    }

    private func content(_ entry: QueuedJob) -> some View {
        let job = entry.job
        let book = state.book(id: job.bookId)
        return RenderingCard(title: heading(job), detail: job.startedAt.map { "started \(Format.when($0, now: state.now))" } ?? "") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    BookCover(title: job.displayTitle, image: job.bookId.flatMap { state.covers[$0] }, width: 58)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(job.displayTitle).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                        Text(subtitle(job)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        Text(currentLine(job)).font(.system(size: 12.5)).lineLimit(1).padding(.top, 3)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(Format.percent(job.progress)).font(.system(size: 30, weight: .light)).monospacedDigit()
                        Text(job.phase?.title ?? "Waiting").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                StyleStrip(job: job)
                ProgressBar(fraction: job.progress, color: barColor(job), height: 7)
                PhaseSteps(job: job)
                if let line = stateLine(job) {
                    Label(line, systemImage: stateIcon(job))
                        .font(.system(size: 12))
                        .foregroundStyle(stateColor(job))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(stateColor(job).opacity(0.1)))
                }
                stats(entry)
                Divider()
                RenderChapterList(job: job, book: book)
                actions(job, book: book)
            }
        }
        .confirmationDialog("Cancel the render of “\(job.displayTitle)”?", isPresented: $confirmCancel) {
            Button("Cancel Render", role: .destructive) { Task { await state.removeFromQueue(job) } }
            Button("Keep Rendering", role: .cancel) {}
        } message: {
            Text("Finished chapters stay on disk; the next render in the queue starts.")
        }
    }

    private func heading(_ job: JobSummary) -> String {
        if job.isPausedByUser { return "Paused" }
        if job.status == .running || job.status == .waiting || job.status == .paused { return "Now rendering" }
        if job.pauseReason == .held { return "Stopped" }
        return "Next up"
    }

    private func subtitle(_ job: JobSummary) -> String {
        if job.kind == .calibrate { return "Testing which cues Drama 3 follows on this Mac" }
        var parts: [String] = []
        if let author = job.author, !author.isEmpty { parts.append(author) }
        if !job.chapters.isEmpty { parts.append("\(job.chapters.count) chapter\(job.chapters.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func currentLine(_ job: JobSummary) -> String {
        if let current = job.current, !current.isEmpty {
            return job.phase == .narrate ? "Narrating \(current)" : current
        }
        switch job.phase {
        case .extract?: return "Reading the book"
        case .enrich?: return "Adding delivery cues (LLM)"
        case .package?: return "Packaging chapter files and the .m4b"
        default: return job.status == .queued ? "Starts when the render before it finishes" : (job.phase?.title ?? "")
        }
    }

    /// Paused for Zotero / waiting / paused by you / queue paused / failed.
    private func stateLine(_ job: JobSummary) -> String? {
        if job.pauseReason == .held {
            return "Queue paused: this render stopped after its paragraph. Resume the queue to go on."
        }
        if held && job.status == .queued {
            return "Queue paused: this render starts when you resume the queue."
        }
        switch job.status {
        case .paused where job.pauseReason == .user:
            return "Paused by you. Resume picks it up at the paragraph where it stopped."
        case .paused where job.pauseReason == .zotero: return "Paused: you're reading in Zotero. It picks up after a quiet minute."
        case .waiting: return PauseText.describe(job)
        case .paused: return PauseText.describe(job)
        case .failed: return job.message ?? "The render failed."
        default: return nil
        }
    }

    private func stateIcon(_ job: JobSummary) -> String {
        switch (job.status, job.pauseReason) {
        case (_, .zotero?): return "book.pages"
        case (.failed, _): return "exclamationmark.triangle.fill"
        case (_, .llmUnavailable?), (_, .memory?): return "exclamationmark.triangle.fill"
        case (.waiting, _): return "hourglass"
        default: return "pause.circle.fill"
        }
    }

    private func stateColor(_ job: JobSummary) -> Color {
        switch job.pauseReason {
        case .llmUnavailable?, .memory?: return Tint.orange
        default: return job.status == .failed ? Tint.red : Tint.blue
        }
    }

    private func barColor(_ job: JobSummary) -> Color {
        job.status == .running ? Tint.blue : .gray
    }

    /// Audio · Speed · Time left · Finishes
    private func stats(_ entry: QueuedJob) -> some View {
        let job = entry.job
        let now = state.now.timeIntervalSince1970
        let speed = RenderSpeed.realTime(audioDoneS: job.audioDoneS, stats: job.stats)
        let wpm = RenderSpeed.wordsPerMinute(job.stats)
        let left = RenderTiming.remainingS(job, now: now) ?? entry.estRemainingS
        let finish = RenderTiming.finishAt(job, queued: entry, now: now)
        let running = job.status == .running
        return HStack(alignment: .top, spacing: 10) {
            stat("Audio", audioText(job), detail: job.audioTotalS.map { "of ≈ \(Format.duration($0))" })
            stat("Speed", speed.map(RenderSpeed.text) ?? "Measuring…",
                 detail: wpm.map { "\(Format.count(Int($0))) words a minute" } ?? "after a minute of narration")
            stat("Time left", left.map { "≈ \(Format.duration($0))" } ?? "—", detail: running ? "at this speed" : "while it waits")
            stat("Finishes", finish.map { "≈ \(Format.clockTime($0, now: state.now))" } ?? "—",
                 detail: running ? "if nothing pauses it" : "once it runs again")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func audioText(_ job: JobSummary) -> String {
        guard let done = job.audioDoneS else { return "—" }
        return Format.duration(done)
    }

    private func stat(_ title: String, _ value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            if let detail { Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }

    private func actions(_ job: JobSummary, book: Book?) -> some View {
        HStack(spacing: 8) {
            if job.isPausedByUser {
                Button { Task { await state.resume(job) } } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
            } else if job.status == .paused {
                Button { Task { await state.resume(job) } } label: { Label("Resume", systemImage: "play.fill") }
            } else if job.status.isActive {
                Button { Task { await state.pause(job) } } label: { Label("Pause", systemImage: "pause.fill") }
                    .help("Pause this render; Resume picks it up at the paragraph where it stopped")
            }
            Button("Cancel…") { confirmCancel = true }
            Spacer()
            if let book {
                Button {
                    Task {
                        await state.open(bookID: book.id, tab: .render)
                        state.setRenderPage(.progress(jobID: job.id), bookID: book.id)
                    }
                } label: { Label("Open Book", systemImage: "book") }
                    .help("This render on the book's Render page")
            }
            if state.controls.finderActions, let folder = job.output?.folder ?? book?.output.folder {
                Button { Finder.reveal(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)) } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help(abbreviateHome(folder))
            }
        }
        .controlSize(.small)
    }
}

/// The running render's chapters in two columns: ✓ done (length, play, failed paragraphs),
/// ◐ running (%), ○ pending.
private struct RenderChapterList: View {
    @Environment(AppState.self) private var state
    var job: JobSummary
    var book: Book?

    var body: some View {
        let done = job.chapters.filter { $0.status == .done }
        let flagged = done.filter { $0.failedUnits > 0 }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Chapters").font(.system(size: 12.5, weight: .semibold))
                Text("\(done.count) of \(job.chapters.count) done" + (flagged > 0 ? " · \(flagged) with failed paragraphs" : ""))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if job.chapters.isEmpty {
                Text(job.kind == .calibrate ? "Calibration reads probe sentences, not chapters." : "The chapters appear once the text is ready.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], alignment: .leading, spacing: 2) {
                    ForEach(job.chapters) { row($0) }
                }
            }
        }
    }

    private func row(_ c: ChapterProgress) -> some View {
        let item = AudioPlayer.Item.chapter(bookID: job.bookId ?? "", sectionID: c.sectionId)
        let playing = state.player.item == item && state.player.isPlaying
        return HStack(spacing: 7) {
            Group {
                switch c.status {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.green)
                case .running: Image(systemName: "circle.lefthalf.filled").foregroundStyle(Tint.blue)
                default: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 11))
            .frame(width: 14)
            Text(c.listTitle).lineLimit(1).foregroundStyle(c.status == .pending ? .secondary : .primary)
            if c.failedUnits > 0 {
                Label("\(c.failedUnits)", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Tint.orange)
                    .help(([("\(c.failedUnits) paragraph\(c.failedUnits == 1 ? "" : "s") failed the speech check")] + ChapterStateText.issueLines(c.issues)).joined(separator: "\n"))
            }
            Spacer(minLength: 6)
            switch c.status {
            case .done:
                Button {
                    if let id = job.bookId { Task { await state.toggleChapter(bookID: id, sectionID: c.sectionId, title: c.title) } }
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
                ProgressBar(fraction: c.progress, height: 4).frame(width: 46)
                Text(Format.percent(c.progress)).foregroundStyle(Tint.blue).frame(width: 34, alignment: .trailing)
            default:
                Text("—").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - System

private struct SystemCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        RenderingCard(title: "System") {
            VStack(alignment: .leading, spacing: 14) {
                gpu
                Divider()
                memory
                Divider()
                models
            }
        }
    }

    private var gpu: some View {
        let history = state.gpu.history
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("GPU").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(state.gpu.current.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(size: 22, weight: .light)).monospacedDigit()
            }
            Sparkline(values: history.values, capacity: GPUMonitor.historyLength)
                .frame(height: 54)
                .accessibilityElement()
                .accessibilityLabel("GPU over the last 10 minutes")
                .accessibilityValue(history.average.map { "average \(Int($0.rounded()))%, peak \(Int((history.peak ?? 0).rounded()))%" } ?? "no samples yet")
            HStack {
                Text("10 min")
                Spacer()
                if let avg = history.average, let peak = history.peak {
                    Text("avg \(Int(avg.rounded()))% · peak \(Int(peak.rounded()))%")
                }
                Spacer()
                Text("now")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            if !state.gpu.isAvailable {
                Text("GPU utilization can't be read on this Mac.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var memory: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("Memory").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(Format.installedMemory(bytes: ProcessInfo.processInfo.physicalMemory)).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if let m = state.status?.memory {
                MemoryBar(memory: m)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        swatch(Tint.blue, "Drama 3", m.drama3Gb)
                        swatch(Tint.purple, "LLM", m.llmGb)
                    }
                    GridRow {
                        swatch(Tint.otherMemory, "Other", m.otherGb)
                        swatch(.primary.opacity(0.12), "Free", m.freeGb, outlined: true)
                    }
                }
                .font(.system(size: 11))
            } else {
                Text("Not known while the service is down.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
    }

    private func swatch(_ color: Color, _ title: String, _ gb: Double, outlined: Bool = false) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(outlined ? 0.25 : 0), lineWidth: 0.5))
                .frame(width: 8, height: 8)
            Text(title).foregroundStyle(.secondary)
            Text(gb > 0 ? Format.gb(gb) : "—").monospacedDigit()
        }
    }

    @ViewBuilder private var models: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Models").font(.system(size: 12.5, weight: .semibold))
            if let s = state.status, state.serviceUp {
                model(dot: s.models.loaded.isEmpty ? .gray : Tint.green, "Drama 3", drama3(s))
                model(dot: s.llm.loaded ? Tint.purple : .gray, "LLM", llm(s.llm))
                model(dot: s.zotero.active ? Tint.orange : Tint.green, "Zotero",
                      s.zotero.active ? "Reading now · the Studio waits" : "Idle · always goes first")
            } else {
                model(dot: Tint.red, "Service", state.connection.isReachable ? "Starting…" : "Not running")
            }
        }
    }

    private func drama3(_ s: StudioStatus) -> String {
        if s.isLoadingModel { return "Loading…" }
        guard !s.models.loaded.isEmpty else { return "Not loaded" }
        let busy = (s.models.busy ?? "").hasPrefix("synth:") ? " · reading" : " · idle"
        return "Loaded · \(Format.gb(s.residentGb))\(busy)"
    }

    private func llm(_ l: LLMInfo) -> String {
        if l.loaded { return "Loaded · adding cues" }
        return l.reachable ? "Not loaded · for cues only" : "LM Studio not running"
    }

    private func model(dot: Color, _ title: String, _ value: String) -> some View {
        HStack(spacing: 7) {
            StatusDot(color: dot, size: 7)
            Text(title).frame(width: 56, alignment: .leading)
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.system(size: 11.5))
        .accessibilityElement(children: .combine)
    }
}

/// A 0–100% line over a fixed window, newest at the right edge.
struct Sparkline: View {
    var values: [Double]
    var capacity: Int
    var color: Color = Tint.blue

    var body: some View {
        Canvas { ctx, size in
            var grid = Path()
            for f in [0.25, 0.5, 0.75] {
                grid.move(to: CGPoint(x: 0, y: size.height * f))
                grid.addLine(to: CGPoint(x: size.width, y: size.height * f))
            }
            ctx.stroke(grid, with: .color(.primary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
            guard values.count > 1 else { return }
            let step = size.width / CGFloat(max(1, capacity - 1))
            let offset = CGFloat(max(0, capacity - values.count)) * step
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: offset + CGFloat(i) * step, y: 1 + (size.height - 2) * (1 - CGFloat(values[i]) / 100))
            }
            var line = Path()
            line.move(to: point(0))
            for i in values.indices.dropFirst() { line.addLine(to: point(i)) }
            var area = line
            area.addLine(to: CGPoint(x: point(values.count - 1).x, y: size.height))
            area.addLine(to: CGPoint(x: offset, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.32), color.opacity(0.03)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Queue

private struct QueueCard: View {
    static let endTarget = "end of queue"
    @Environment(AppState.self) private var state
    var queue: RenderQueue
    @State private var removing: JobSummary?
    @State private var dropTarget: String?

    var body: some View {
        let upNext = queue.upNext
        RenderingCard(title: "Up next", detail: detail(upNext)) {
            if queue.held { QueueControlButton(control: .resumeQueue).controlSize(.small) }
        } content: {
            VStack(alignment: .leading, spacing: 6) {
                if queue.held {
                    Label("The queue is paused. Nothing new starts until you resume it; sample takes still run.",
                          systemImage: "pause.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Tint.orange)
                }
                if upNext.isEmpty {
                    Text("Nothing else is queued. Add chapters from a book's Render page, or select books in the Library and choose Add to Render Queue.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    columnHeader
                    ForEach(upNext) { entry in
                        QueueRow(entry: entry, queue: queue, remove: { removing = entry.job })
                            .overlay(alignment: .top) {
                                if dropTarget == entry.id { Rectangle().fill(Tint.blue).frame(height: 2).offset(y: -3) }
                            }
                            .draggable(entry.id) { dragPreview(entry) }
                            .queueDrop(state, id: entry.id, before: entry.id, showsLine: line(entry.id))
                    }
                    Text("Drag rows to change the order (drop here for last), or use the arrows. The render that is running always finishes first.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                        .overlay(alignment: .top) {
                            if dropTarget == Self.endTarget { Rectangle().fill(Tint.blue).frame(height: 2) }
                        }
                        .queueDrop(state, id: Self.endTarget, before: nil, showsLine: line(Self.endTarget))
                }
            }
        }
        .confirmationDialog("Remove “\(removing?.displayTitle ?? "")” from the queue?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove and Cancel Render", role: .destructive) {
                if let job = removing { Task { await state.removeFromQueue(job) } }
                removing = nil
            }
            Button("Keep It", role: .cancel) { removing = nil }
        } message: {
            Text("The render is cancelled. Chapters it already finished stay on disk.")
        }
    }

    /// Whether the insertion line shows at `id`, as a `queueDrop` sets it.
    private func line(_ id: String) -> Binding<Bool> {
        Binding(get: { dropTarget == id }, set: { dropTarget = $0 ? id : (dropTarget == id ? nil : dropTarget) })
    }

    private func detail(_ upNext: [QueuedJob]) -> String {
        guard !upNext.isEmpty else { return "" }
        let paused = upNext.filter { $0.job.isPausedByUser }.count
        let waiting = upNext.count - paused
        return [waiting > 0 ? "\(waiting) waiting" : nil, paused > 0 ? "\(paused) paused by you" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var columnHeader: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 12 + 26 + 28 + 20, height: 1)
            Text("Book").frame(maxWidth: .infinity, alignment: .leading)
            Text("Size").frame(width: QueueRow.sizeWidth, alignment: .leading)
            Text("Starts / finishes").frame(width: QueueRow.timeWidth, alignment: .leading)
            Color.clear.frame(width: QueueRow.actionsWidth, height: 1)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .accessibilityHidden(true)
    }

    private func dragPreview(_ entry: QueuedJob) -> some View {
        HStack(spacing: 8) {
            BookCover(title: entry.job.displayTitle, image: entry.job.bookId.flatMap { state.covers[$0] }, width: 22)
            Text(entry.job.displayTitle).font(.system(size: 12, weight: .semibold))
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

private struct QueueRow: View {
    static let sizeWidth: CGFloat = 190
    static let timeWidth: CGFloat = 176
    static let actionsWidth: CGFloat = 84
    private static let lineHeight: CGFloat = 34

    @Environment(AppState.self) private var state
    var entry: QueuedJob
    var queue: RenderQueue
    var remove: () -> Void

    var body: some View {
        let job = entry.job
        let ids = queue.jobs.map(\.id)
        let pinned = queue.pinnedIDs
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 12, height: Self.lineHeight)
                .help("Drag to change the order")
            Text("#\(entry.position)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.secondary).frame(width: 26, height: Self.lineHeight, alignment: .leading)
            BookCover(title: job.displayTitle, image: job.bookId.flatMap { state.covers[$0] }, width: 28)
            VStack(alignment: .leading, spacing: 2) {
                line(job, ids: ids, pinned: pinned)
                QueueSettings(job: job)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.045)))
        .contentShape(Rectangle())
        .contextMenu { menuItems(job, ids: ids, pinned: pinned) }
        .accessibilityElement(children: .contain)
    }

    /// The book, how much of it, when, and what can be done with it.
    private func line(_ job: JobSummary, ids: [String], pinned: Set<String>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(byline(job)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(sizeLine(job)).lineLimit(1)
                Text("≈ \(Format.duration(audioS(job))) of audio").foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            .frame(width: Self.sizeWidth, alignment: .leading)
            times(job)
                .frame(width: Self.timeWidth, alignment: .leading)
            HStack(spacing: 2) {
                Button { Task { await state.move(job.id, .up) } } label: { Image(systemName: "chevron.up") }
                    .disabled(!QueueOrder.canMoveUp(job.id, in: ids, pinned: pinned))
                    .help("Move Up")
                    .accessibilityLabel("Move \(job.displayTitle) up")
                Button { Task { await state.move(job.id, .down) } } label: { Image(systemName: "chevron.down") }
                    .disabled(!QueueOrder.canMoveDown(job.id, in: ids, pinned: pinned))
                    .help("Move Down")
                    .accessibilityLabel("Move \(job.displayTitle) down")
                Menu {
                    menuItems(job, ids: ids, pinned: pinned)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More for \(job.displayTitle)")
            }
            .buttonStyle(.borderless)
            .frame(width: Self.actionsWidth, alignment: .trailing)
        }
        .frame(minHeight: Self.lineHeight)
    }

    @ViewBuilder private func menuItems(_ job: JobSummary, ids: [String], pinned: Set<String>) -> some View {
        Button("Run Next") { Task { await state.move(job.id, .runNext) } }
            .disabled(!QueueOrder.canMoveUp(job.id, in: ids, pinned: pinned))
        Button("Move Up") { Task { await state.move(job.id, .up) } }
            .disabled(!QueueOrder.canMoveUp(job.id, in: ids, pinned: pinned))
        Button("Move Down") { Task { await state.move(job.id, .down) } }
            .disabled(!QueueOrder.canMoveDown(job.id, in: ids, pinned: pinned))
        Divider()
        if job.status == .paused {
            Button("Resume") { Task { await state.resume(job) } }
        } else {
            Button("Pause") { Task { await state.pause(job) } }
        }
        if let id = job.bookId {
            Button("Open Book") { Task { await state.open(bookID: id, tab: .render) } }
        }
        Divider()
        Button("Remove from Queue…", role: .destructive, action: remove)
    }

    private func byline(_ job: JobSummary) -> String {
        job.kind == .calibrate ? "Cue calibration" : job.author ?? ""
    }

    private func sections(_ job: JobSummary) -> [BookSection] {
        let ids = Set(job.chapters.map(\.sectionId))
        return state.book(id: job.bookId)?.sections.filter { ids.contains($0.id) } ?? []
    }

    private func words(_ job: JobSummary) -> Int {
        entry.words > 0 ? entry.words : sections(job).reduce(0) { $0 + $1.words }
    }

    private func sizeLine(_ job: JobSummary) -> String {
        let n = job.chapters.count
        var parts: [String] = []
        if n > 0 { parts.append("\(n) chapter\(n == 1 ? "" : "s")") }
        let w = words(job)
        if w > 0 { parts.append("\(Format.count(w)) words") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func audioS(_ job: JobSummary) -> Double {
        let est = sections(job).reduce(0) { $0 + $1.estimatedAudioS }
        return est > 0 ? est : Double(words(job)) * RenderEstimate.secondsPerWord
    }

    @ViewBuilder private func times(_ job: JobSummary) -> some View {
        if job.isPausedByUser {
            HStack(spacing: 6) {
                Label("Paused by you", systemImage: "pause.circle.fill").foregroundStyle(.secondary)
                Button("Resume") { Task { await state.resume(job) } }.controlSize(.mini)
            }
            .font(.system(size: 11.5))
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("Starts " + (entry.estStartAt.map { "≈ \(Format.clockTime($0, now: state.now))" } ?? "after the one before"))
                Text("Finishes " + (entry.estFinishAt.map { "≈ \(Format.clockTime($0, now: state.now))" } ?? "—"))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
        }
    }
}

/// How a waiting book will be read: one line, which opens into the whole strip.
private struct QueueSettings: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        let parts = StyleStripModel.parts(job, voiceName: state.voiceName, compact: true)
        if !StyleStripModel.parts(job, voiceName: state.voiceName, compact: false).isEmpty {
            let isOpen = state.openQueueSettings.contains(job.id)
            HStack(alignment: .top, spacing: 8) {
                Button { state.openQueueSettings.formSymmetricDifference([job.id]) } label: {
                    HStack(spacing: 6) {
                        DisclosureChevron(isOpen: isOpen)
                        Text(isOpen ? "" : StyleStripModel.line(parts)).font(.system(size: 12)).lineLimit(1)
                    }
                }
                .buttonStyle(DisclosureStyle(isWide: !isOpen))
                .help(isOpen ? "Hide settings" : "Show settings")
                .accessibilityLabel("\(isOpen ? "Hide" : "Show") settings for \(job.displayTitle)")
                .accessibilityValue(isOpen ? "" : StyleStripModel.line(parts))
                if isOpen { StyleStrip(job: job) }
            }
        }
    }
}

// MARK: - History

private struct HistoryCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let entries = RenderHistory.entries(Array(state.jobs.values), limit: 10)
        RenderingCard(title: "History", detail: entries.isEmpty ? "" : "last \(entries.count)") {
            if entries.isEmpty {
                Text("Finished, failed and cancelled renders appear here.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) {
                    ForEach(entries) { HistoryRow(job: $0) }
                }
            }
        }
    }
}

private struct HistoryRow: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(color).frame(width: 16)
            BookCover(title: job.displayTitle, image: job.bookId.flatMap { state.covers[$0] }, width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayTitle).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(facts).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
            if let note {
                Text(note.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(note.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 300, alignment: .trailing)
                    .help(note.help)
            }
            HStack(spacing: 4) {
                if let id = job.bookId {
                    Button("Report") {
                        Task {
                            await state.open(bookID: id, tab: .render)
                            state.setRenderPage(.progress(jobID: job.id), bookID: id)
                        }
                    }
                    .help("This render's chapters and log on the book's Render page")
                }
                if state.controls.finderActions, let folder = job.output?.folder {
                    Button { Finder.reveal(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)) } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                    .accessibilityLabel("Show \(job.displayTitle) in Finder")
                }
                if state.controls.finderActions, let m4b = job.output?.m4b, job.status == .done {
                    Button { ExportMenu.openInBooks(URL(fileURLWithPath: (m4b as NSString).expandingTildeInPath)) } label: {
                        Image(systemName: "book")
                    }
                    .help("Open in Books")
                    .accessibilityLabel("Open \(job.displayTitle) in Books")
                }
            }
            .controlSize(.small)
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.035)))
        .accessibilityElement(children: .contain)
    }

    private var facts: String {
        var parts: [String] = []
        let n = job.chapters.count
        if n > 0 { parts.append("\(n) chapter\(n == 1 ? "" : "s")") }
        let audio = RenderHistory.audioS(job)
        if audio > 0 { parts.append(Format.duration(audio)) }
        let when = Format.when(job.finishedAt ?? job.createdAt, now: state.now)
        switch job.status {
        case .done: parts.append("finished \(when)")
        case .failed: parts.append("failed \(when)")
        default: parts.append("cancelled \(when)")
        }
        return parts.joined(separator: " · ")
    }

    private var note: (text: String, color: Color, help: String)? {
        switch job.status {
        case .failed:
            let m = job.message ?? "see the report"
            return ("Failed: \(m)", Tint.red, m)
        case .cancelled:
            return ("Cancelled at \(Format.percent(job.progress))", .secondary, "Chapters it finished stay on disk")
        default:
            guard let text = RenderHistory.issueText(job) else {
                return RenderHistory.wasChecked(job) ? ("No problems", .secondary, "Every paragraph passed the speech check") : nil
            }
            let lines = job.chapters.filter { $0.failedUnits > 0 }.flatMap { c in
                ["\(c.listTitle):"] + ChapterStateText.issueLines(c.issues).map { "  \($0)" }
            }
            return (text, Tint.orange, lines.joined(separator: "\n"))
        }
    }

    private var icon: String {
        switch job.status {
        case .done: return job.failedUnits > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "xmark.circle"
        }
    }

    private var color: Color {
        switch job.status {
        case .done: return job.failedUnits > 0 ? Tint.orange : Tint.green
        case .failed: return Tint.red
        default: return .secondary
        }
    }
}

#Preview("Rendering") {
    RenderingView()
        .environment(PreviewData.appState())
        .frame(width: 1028, height: 900)
}
