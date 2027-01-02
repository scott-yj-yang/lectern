import Foundation

/// Realistic data for SwiftUI previews, `--demo` and `--snapshot`: *The Yosemite* by John Muir,
/// 41% through a render of chapters 1–12 (chapters in every state: rendered, failed paragraphs,
/// rendering, queued, paused, failed, not rendered, excluded); two more renders queued and one
/// paused; finished, failed and cancelled renders; eight books in every library state; six takes
/// of two passages; a GPU history.
public enum PreviewData {
    public static let bookID = "b_ab12cd34"
    public static let started = 1_796_391_660.0  // the reference time of the demo
    /// "Now" in the demo: 20 minutes after `started` (relative times like "Today 9:37 PM").
    public static let nowEpoch = started + 1_200

    private static let wordsPerSecond = 1 / 0.387

    private static func section(_ index: Int, _ label: String, _ title: String, _ kind: SectionKind,
                                _ words: Int, include: Bool = true, reason: String? = nil) -> BookSection {
        BookSection(id: String(format: "s%02d", index), index: index, label: label, title: title, kind: kind,
                    include: include, reason: reason, words: words, estAudioS: (Double(words) / wordsPerSecond).rounded())
    }

    // MARK: - Jobs (ids)

    static let runningID = "j_20261204_0341_ab12"
    static let sierraJobID = "j_20261204_0402_9f31"
    static let mountainsJobID = "j_20261204_0410_c4d2"
    static let pausedJobID = "j_20261204_0415_ab12"
    static let failedJobID = "j_20261203_0410_ab12"

    /// The running render started about 2¼ hours before "now".
    static let renderStarted = started - 7_000

    static let renderedDurations: [Double] = [4_262, 861, 729, 1_540, 451]
    static let outputFolder = "/Users/scottyang/Audiobooks/John Muir – The Yosemite"

    static let chapterTitles: [(String, Int)] = [
        ("The Approach to the Valley", 10_936), ("Winter Storms and Spring Floods", 2_181), ("Snow-Storms", 1_878),
        ("Snow Banners", 3_949), ("The Trees of the Valley", 1_150), ("The Forest Trees in General", 3_420),
        ("The Big Trees", 4_210), ("Flowering Plants", 3_890), ("The Birds of the Valley", 2_766),
        ("The Water-Ouzel", 3_612), ("The Wild Sheep", 2_988), ("How Best to Spend One's Yosemite Time", 4_105),
        ("Early History of the Valley", 3_240), ("The Glaciers", 4_410), ("The Upper Tuolumne", 2_961),
        ("Hetch Hetchy Valley", 3_065),
    ]

    static let chapterThreeIssues = [
        UnitIssue(unit: "s05.p004", problem: "words missing at the end", wer: 0.31),
        UnitIssue(unit: "s05.p011", problem: "repeated a phrase", wer: 0.18),
    ]

    /// When chapters 1–5 of the running render finished (after ~20 min of enrichment).
    static let chapterFinished: [Double] = {
        var t = renderStarted + 1_200
        return renderedDurations.map { d in
            t += d * 0.588
            return t.rounded()
        }
    }()

    public static let sections: [BookSection] = {
        var list = [section(2, "", "Project Gutenberg header", .front, 318, include: false, reason: "front matter")]
        for (i, (title, words)) in chapterTitles.enumerated() {
            var s = section(3 + i, "Chapter \(i + 1)", title, .chapter, words)
            switch i {
            case 0..<5:
                // Finished by the running render; chapter 3 with two paragraphs that failed the check.
                s.rendered = RenderedChapter(
                    file: "\(outputFolder)/\(String(format: "%02d", i + 1)) – \(title).m4a", durationS: renderedDurations[i],
                    finishedAt: chapterFinished[i], jobId: runningID, failedUnits: i == 2 ? 2 : 0, wer: i == 2 ? 0.041 : 0.02,
                    issues: i == 2 ? chapterThreeIssues : [], settings: runningSettings, fromTake: nil)
            case 5:
                s.renderState = SectionRenderState(state: .rendering, jobId: runningID, progress: 0.22, position: 1)
            case 6..<12:
                s.renderState = SectionRenderState(state: .queued, jobId: runningID, position: 1)
            case 12:
                s.renderState = SectionRenderState(state: .failed, jobId: failedJobID, progress: 0.35,
                                                   message: "Drama 3 ran out of memory while reading ¶ 14")
            case 13:
                s.renderState = SectionRenderState(state: .paused, jobId: pausedJobID, position: 4, message: "Paused by you")
            default:
                break
            }
            list.append(s)
        }
        var appendixA = section(19, "Appendix A", "Legislation", .appendix, 1_823)
        appendixA.renderState = SectionRenderState(state: .paused, jobId: pausedJobID, position: 4, message: "Paused by you")
        list.append(appendixA)
        list.append(section(20, "Appendix B", "Table of Distances", .appendix, 147, include: false, reason: "table"))
        list.append(section(21, "Appendix C", "Transportation Rates", .appendix, 616, include: false, reason: "table"))
        list.append(section(22, "", "Project Gutenberg License", .back, 2_913, include: false, reason: "back matter"))
        return list
    }()

    public static let book = Book(
        id: bookID, title: "The Yosemite", author: "John Muir", language: "en", source: "epub",
        addedAt: started - 96_000, hasCover: false, status: .rendering,
        wordsIncluded: sections.filter(\.include).reduce(0) { $0 + $1.words },
        estAudioS: sections.filter(\.include).reduce(0) { $0 + $1.estAudioS },
        sections: sections, output: OutputInfo(folder: outputFolder, m4b: nil), updatedAt: chapterFinished[4])

    /// A book's chapters: `rendered` of them finished `finished` ago, the rest in `state`.
    private static func chapters(_ titles: [String], words: Int, rendered: Int = 0, finished: Double = 0,
                                 failed: [Int: Int] = [:], state: SectionRenderState? = nil, folder: String = "") -> [BookSection] {
        var list = [section(1, "", "Title page", .front, 40, include: false, reason: "front matter")]
        for (i, title) in titles.enumerated() {
            var s = section(2 + i, "Chapter \(i + 1)", title, .chapter, words + (i * 397) % 1_400)
            if i < rendered {
                let n = failed[i] ?? 0
                s.rendered = RenderedChapter(file: "\(folder)/\(String(format: "%02d", i + 1)) – \(title).m4a",
                                             durationS: Double(s.words) * 0.387, finishedAt: finished + Double(i) * 900,
                                             failedUnits: n, issues: n > 0 ? [UnitIssue(unit: String(format: "s%02d.p%03d", 2 + i, 7),
                                                                                       problem: "words missing at the end", wer: 0.27)] : [])
            } else {
                s.renderState = state
            }
            list.append(s)
        }
        return list
    }

    static let sierraChapters = ["Through the Foothills with a Flock of Sheep", "In Camp on the North Fork of the Merced",
                                 "A Bread Famine", "To the High Mountains", "The Yosemite", "The Mono Trail",
                                 "Bloody Cañon and Mono Lake", "The Tuolumne Camp", "Back to the Lowlands"]

    public static let secondBook: Book = {
        let sections = chapters(sierraChapters, words: 6_200,
                                state: SectionRenderState(state: .queued, jobId: sierraJobID, position: 2))
        return Book(id: "b_9f31e0c2", title: "My First Summer in the Sierra", author: "John Muir", source: "pdf",
                    addedAt: started - 90_000, status: .tuning, wordsIncluded: sections.filter(\.include).reduce(0) { $0 + $1.words },
                    estAudioS: 22_492, sections: sections, updatedAt: started + 1_020)
    }()

    public static let thirdBook: Book = {
        let folder = "/Users/scottyang/Audiobooks/John Muir – Travels in Alaska"
        let sections = chapters(["Puget Sound and British Columbia", "Wrangell Island and Alaska Summers", "The Stickeen River",
                                 "The Coast Ranges", "Glenora Peak", "Wrangell Village", "Alaska Indians", "The Thlinket Tribes",
                                 "Glacier Bay", "The Taku Fjord"],
                                words: 7_600, rendered: 10, finished: started - 345_600, folder: folder)
        return Book(id: "b_5e77a910", title: "Travels in Alaska", author: "John Muir", source: "epub",
                    addedAt: started - 860_000, status: .done, wordsIncluded: 79_802, estAudioS: 30_891, sections: sections,
                    output: OutputInfo(folder: folder, m4b: "\(folder)/John Muir – Travels in Alaska.m4b"),
                    updatedAt: started - 345_600 + 9_000)
    }()

    static let mountainsBook: Book = {
        let sections = chapters(["The Sierra Nevada", "The Glaciers", "The Snow", "A Near View of the High Sierra",
                                 "The Passes", "The Glacier Lakes", "The Glacier Meadows", "The Forests", "The Douglas Squirrel",
                                 "A Wind-Storm in the Forests", "The River Floods", "Sierra Thunder-Storms"],
                                words: 5_350, state: SectionRenderState(state: .queued, jobId: mountainsJobID, position: 3))
        return Book(id: "b_c4d2a8e1", title: "The Mountains of California", author: "John Muir", source: "epub",
                    addedAt: started - 4_000, status: .new, wordsIncluded: sections.filter(\.include).reduce(0) { $0 + $1.words },
                    estAudioS: 24_820, sections: sections, updatedAt: started + 600)
    }()

    static let stickeenBook: Book = {
        let folder = "/Users/scottyang/Audiobooks/John Muir – Stickeen"
        let sections = chapters(["The Glacier", "The Storm", "The Crevasse"], words: 2_400, rendered: 3,
                                finished: started - 170_000, failed: [1: 3], folder: folder)
        return Book(id: "b_77e0f412", title: "Stickeen", author: "John Muir", source: "epub", addedAt: started - 200_000,
                    status: .done, wordsIncluded: 7_600, estAudioS: 2_941, sections: sections,
                    output: OutputInfo(folder: folder, m4b: "\(folder)/John Muir – Stickeen.m4b"), updatedAt: started - 168_000)
    }()

    static let boyhoodBook: Book = {
        let folder = "/Users/scottyang/Audiobooks/John Muir – The Story of My Boyhood and Youth"
        let sections = chapters(["A Boyhood in Scotland", "Beginnings of Life in America", "Life on a Wisconsin Farm",
                                 "Young Hunters", "The Ploughboy", "Knowledge and Inventions", "The World and the University"],
                                words: 6_800, rendered: 3, finished: started - 520_000, folder: folder)
        return Book(id: "b_3a19b07c", title: "The Story of My Boyhood and Youth", author: "John Muir", source: "epub",
                    addedAt: started - 600_000, status: .rendering, wordsIncluded: 49_000, estAudioS: 18_963, sections: sections,
                    output: OutputInfo(folder: folder, m4b: nil), updatedAt: started - 517_000)
    }()

    static let walkBook = Book(id: "b_d81c5e93", title: "A Thousand-Mile Walk to the Gulf", author: "John Muir", source: "epub",
                               addedAt: started - 260_000, status: .tuning, wordsIncluded: 42_310, estAudioS: 16_374,
                               sections: chapters(["Kentucky Forests and Caves", "Crossing the Cumberland Mountains",
                                                   "Through River Country", "Camping Among the Tombs", "Through Florida Swamps"],
                                                  words: 8_100),
                               updatedAt: started - 250_000)

    static let steepBook = Book(id: "b_51f0e2a7", title: "Steep Trails", author: "John Muir", source: "pdf",
                                addedAt: started - 30_000, status: .new, wordsIncluded: 88_430, estAudioS: 34_222,
                                sections: chapters(["Wild Wool", "A Geologist's Winter Walk", "Summer Days at Mount Shasta",
                                                    "Shasta Rambles", "Mount Shasta", "The City of the Saints"], words: 7_900),
                                updatedAt: started - 30_000)

    /// Every book of the demo library, newest first.
    public static let books: [Book] = [book, secondBook, mountainsBook, thirdBook, stickeenBook, walkBook, boyhoodBook, steepBook]

    public static let settings = StyleSettings(
        voice: "drama3-narrator", expressiveness: 55,
        direction: "Calm and unhurried, like a ranger telling a story by the fire. Let the excitement build during the avalanche, then settle.",
        advanced: AdvancedSettings(sentencePauseS: 0.8))

    /// The running render's style.
    static let runningSettings = StyleSettings(voice: "drama3-narrator", expressiveness: 35, direction: settings.direction,
                                               advanced: AdvancedSettings())

    public static let renderJob: JobSummary = {
        let rendering = sections.filter { $0.kind == .chapter }.prefix(12)
        let chapters = rendering.enumerated().map { i, s -> ChapterProgress in
            let title = "\(s.label). \(s.title)"
            if i < renderedDurations.count {
                return ChapterProgress(sectionId: s.id, title: title, status: .done, progress: 1, durationS: renderedDurations[i],
                                       units: 20 + s.words / 120, failedUnits: i == 2 ? 2 : 0, wer: i == 2 ? 0.041 : 0.02,
                                       issues: i == 2 ? chapterThreeIssues : [], finishedAt: chapterFinished[i])
            }
            if i == renderedDurations.count { return ChapterProgress(sectionId: s.id, title: title, status: .running, progress: 0.22, durationS: nil) }
            return ChapterProgress(sectionId: s.id, title: title, status: .pending, progress: 0, durationS: nil)
        }
        return JobSummary(
            id: runningID, kind: .render, bookId: bookID, bookTitle: "The Yosemite", author: "John Muir",
            status: .running, phase: .narrate,
            phases: ["extract": PhaseProgress(done: 1, total: 1), "enrich": PhaseProgress(done: 61, total: 61),
                     "narrate": PhaseProgress(done: 412, total: 1_004), "package": PhaseProgress(done: 5, total: 12)],
            progress: 0.41, current: "Ch. 6 · The Forest Trees in General", etaS: 8_100,
            audioDoneS: 9_600, audioTotalS: 23_400, createdAt: renderStarted, startedAt: renderStarted + 2,
            settings: runningSettings, output: OutputInfo(folder: outputFolder, m4b: nil),
            chapters: chapters,
            events: [JobEvent(at: renderStarted + 2, text: "Started: 12 chapters, Expressiveness 35"),
                     JobEvent(at: renderStarted + 3_400, text: "Paused 7 min: you were reading in Zotero"),
                     JobEvent(at: renderStarted + 3_820, text: "Resumed after 1 min of quiet")],
            queuePos: 1, etaAt: nowEpoch - 60, stats: JobStats(narrateS: 5_647, narrateWords: 24_806))
    }()

    public static let zoteroPausedJob: JobSummary = {
        var job = renderJob
        job.status = .paused
        job.pauseReason = .zotero
        job.message = nil   // the service sends one only for a voice's sample
        return job
    }()

    private static func queuedJob(_ id: String, book: Book, status: JobStatus = .queued, reason: PauseReason? = nil,
                                  created: Double, position: Double, settings: StyleSettings, fromTake: JobTake? = nil) -> JobSummary {
        let chosen = book.sections.filter { $0.renderState?.jobId == id }
        return JobSummary(id: id, kind: .render, bookId: book.id, bookTitle: book.title, author: book.author, status: status,
                          pauseReason: reason, message: reason == .user ? "Paused by you" : nil, phase: .extract, phases: [:],
                          progress: 0, current: "", createdAt: created, settings: settings,
                          chapters: chosen.map { ChapterProgress(sectionId: $0.id, title: "\($0.label). \($0.title)", status: .pending,
                                                                 progress: 0, durationS: nil) },
                          queuePos: position, fromTake: fromTake)
    }

    /// Each book its own way: from a take with a long direction, plain, and with a Chinese direction.
    static let sierraJob = queuedJob(
        sierraJobID, book: secondBook, created: started + 1_020, position: 2,
        settings: StyleSettings(voice: "drama3-2008", expressiveness: 75, direction: "Bright and curious, like a young shepherd "
                                + "writing home after his first week in the mountains. Take your time over the names of the flowers, "
                                + "and let the bears be funny.", advanced: AdvancedSettings(paragraphPauseS: 1, sentencePauseS: 0.8)),
        fromTake: JobTake(id: "t_9f31e0c2_002", name: "Bright, by the campfire"))
    static let mountainsJob = queuedJob(mountainsJobID, book: mountainsBook, created: started + 1_080, position: 3,
                                        settings: StyleSettings(voice: "drama3-2009", expressiveness: 0, direction: "", advanced: AdvancedSettings()))
    static let pausedJob = queuedJob(
        pausedJobID, book: book, status: .paused, reason: .user, created: started + 1_140, position: 4,
        settings: StyleSettings(voice: "drama3-narrator", expressiveness: 35,
                                direction: "平静、不慌不忙地读，像护林人在火边讲故事。读到雪崩的时候慢慢激动起来，然后安静下来，像雪落进山谷一样，把每一处停顿都留给听的人。",
                                advanced: AdvancedSettings(readTitles: false, allowedKinds: ["point"])),
        fromTake: JobTake(id: "t_0003", name: "Take 3"))

    /// Seconds of narration a word took in the running render.
    static let secondsPerWord = 5_647.0 / 24_806

    /// The running render, two books after it, and a re-render of two Yosemite chapters you paused.
    public static let queue: RenderQueue = {
        func words(_ job: JobSummary) -> Int {
            let ids = Set(job.chapters.map(\.sectionId))
            return books.first { $0.id == job.bookId }?.sections.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.words } ?? 0
        }
        let runningLeft = 8_040.0
        var t = nowEpoch + runningLeft
        var entries = [QueuedJob(job: renderJob, position: 1, words: 38_512, estRemainingS: runningLeft,
                                 estStartAt: renderStarted + 2, estFinishAt: t)]
        for (i, job) in [sierraJob, mountainsJob].enumerated() {
            let w = words(job)
            let left = (Double(w) * secondsPerWord + Double(w) / 3_600 * 60).rounded()
            entries.append(QueuedJob(job: job, position: i + 2, words: w, estRemainingS: left, estStartAt: t, estFinishAt: t + left))
            t += left
        }
        entries.append(QueuedJob(job: pausedJob, position: 4, words: words(pausedJob)))
        return RenderQueue(held: false, secondsPerWord: secondsPerWord, estFinishAt: t, jobs: entries)
    }()

    // MARK: - History

    static let failedJob = JobSummary(
        id: failedJobID, kind: .render, bookId: bookID, bookTitle: "The Yosemite", author: "John Muir", status: .failed,
        message: "Drama 3 ran out of memory while reading ¶ 14", phase: .narrate,
        phases: ["extract": PhaseProgress(done: 1, total: 1), "enrich": PhaseProgress(done: 4, total: 4),
                 "narrate": PhaseProgress(done: 31, total: 88), "package": PhaseProgress(done: 0, total: 1)],
        progress: 0.35, createdAt: started - 90_000, startedAt: started - 89_990, finishedAt: started - 88_200, settings: settings,
        output: OutputInfo(folder: outputFolder, m4b: nil),
        chapters: [ChapterProgress(sectionId: "s15", title: "Chapter 13. Early History of the Valley", status: .running,
                                   progress: 0.35, durationS: nil)])

    static let alaskaJob: JobSummary = {
        let chapters = thirdBook.includedSections.map {
            ChapterProgress(sectionId: $0.id, title: "\($0.label). \($0.title)", status: .done, progress: 1,
                            durationS: $0.rendered?.durationS, units: 60, failedUnits: 0, wer: 0.019, finishedAt: $0.rendered?.finishedAt)
        }
        return JobSummary(id: "j_20261130_2210_5e77", kind: .render, bookId: thirdBook.id, bookTitle: thirdBook.title,
                          author: "John Muir", status: .done, phase: .package, phases: [:], progress: 1,
                          audioDoneS: chapters.compactMap(\.durationS).reduce(0, +), createdAt: started - 346_000,
                          startedAt: started - 345_990, finishedAt: started - 345_600 + 9_000, settings: settings,
                          output: thirdBook.output, chapters: chapters, stats: JobStats(narrateS: 17_930, narrateWords: 79_802))
    }()

    static let stickeenJob: JobSummary = {
        let chapters = stickeenBook.includedSections.map {
            ChapterProgress(sectionId: $0.id, title: "\($0.label). \($0.title)", status: .done, progress: 1,
                            durationS: $0.rendered?.durationS, units: 24, failedUnits: $0.rendered?.failedUnits ?? 0,
                            issues: $0.rendered?.issues ?? [], finishedAt: $0.rendered?.finishedAt)
        }
        return JobSummary(id: "j_20261202_1300_77e0", kind: .render, bookId: stickeenBook.id, bookTitle: stickeenBook.title,
                          author: "John Muir", status: .done, phase: .package, phases: [:], progress: 1,
                          createdAt: started - 172_000, startedAt: started - 171_990, finishedAt: started - 168_000,
                          settings: settings, output: stickeenBook.output, chapters: chapters)
    }()

    static let cancelledJob = JobSummary(
        id: "j_20261201_0900_9f31", kind: .render, bookId: secondBook.id, bookTitle: secondBook.title, author: "John Muir",
        status: .cancelled, phase: .enrich, phases: [:], progress: 0.12, createdAt: started - 260_000,
        startedAt: started - 259_990, finishedAt: started - 258_000, settings: settings,
        chapters: secondBook.includedSections.map { ChapterProgress(sectionId: $0.id, title: $0.title, status: .pending, progress: 0, durationS: nil) })

    /// Every job the demo knows (the running and queued renders, history, a take).
    static var allJobs: [JobSummary] {
        [renderJob, sierraJob, mountainsJob, pausedJob, failedJob, alaskaJob, stickeenJob, cancelledJob, takeJob]
    }

    /// Ten minutes of GPU samples (every 2 s): busy while Drama 3 narrates, a dip while chapter 5
    /// was packaged.
    public static let gpuHistory: [Double] = (0..<GPUMonitor.historyLength).map { i in
        let x = Double(i)
        if (196..<214).contains(i) { return 9 + 4 * sin(x / 2) }
        let wobble = 5 * sin(x / 6.5) + 3 * sin(x / 1.7 + 1) + 2 * cos(x / 11)
        return min(99, max(60, 87 + wobble))
    }

    public static let status = StudioStatus(
        service: ServiceInfo(up: true, uptimeS: 812, version: "0.2.0"),
        models: ModelsInfo(loaded: [LoadedModel(key: "drama3-bf16", residentGb: 72.7, idleS: 120, unloadsInS: 1_680, pinned: false)],
                           busy: "synth:drama3-narrator"),
        memory: MemoryInfo(totalGb: 137.4, availableGb: 41, pressure: "normal", drama3Gb: 72.7, llmGb: 0),
        llm: LLMInfo(model: "qwen3.8-27b-mlx", identifier: "atts-enricher", loaded: false, reachable: true),
        zotero: ZoteroInfo(active: false, lastRequestSAgo: 840, queued: 0),
        policy: PolicyInfo(idleUnloadS: 1_800, pinned: false),
        job: renderJob)

    public static let idleStatus = StudioStatus(
        service: ServiceInfo(up: true, uptimeS: 45, version: "0.2.0"),
        models: ModelsInfo(loaded: [], busy: nil),
        memory: MemoryInfo(totalGb: 137.4, availableGb: 112.3, pressure: "normal", drama3Gb: 0, llmGb: 0),
        llm: LLMInfo(model: "qwen3.8-27b-mlx", identifier: "atts-enricher", loaded: false, reachable: false),
        zotero: ZoteroInfo(active: false, lastRequestSAgo: nil, queued: 0),
        policy: PolicyInfo(idleUnloadS: 1_800, pinned: false),
        job: nil)

    /// Mirrors config/cues.toml: timing-first, so tone cues sit at theatrical, off the slider.
    public static let palette = Palette(
        version: 2, calibrated: true,
        point: [PaletteEntry(name: "pause"), PaletteEntry(name: "long pause", minLevel: .natural),
                PaletteEntry(name: "sighs", minLevel: .theatrical), PaletteEntry(name: "laughs softly", minLevel: .theatrical)],
        span: [PaletteEntry(name: "emphasis", minLevel: .theatrical), PaletteEntry(name: "slow", minLevel: .lively),
               PaletteEntry(name: "whisper", minLevel: .theatrical)],
        line: PaletteLine(freeForm: true, minLevel: .theatrical,
                          examples: ["with quiet wonder", "calm and warm", "with rising excitement", "solemnly", "gently amused"]))

    public static let voices = [
        Voice(id: "drama3-narrator", name: "Drama 3 · Narrator (BF16)", model: "drama3-bf16"),
        Voice(id: "drama3-2008", name: "Drama 3 · Voice 2008 (female)", model: "drama3-bf16"),
        Voice(id: "drama3-2009", name: "Drama 3 · Voice 2009 (male)", model: "drama3-bf16"),
        Voice(id: "drama3-2005", name: "Drama 3 · Voice 2005 (male, lighter)", model: "drama3-bf16"),
        Voice(id: "drama3-narrator-int8", name: "Drama 3 · Narrator (8-bit, faster)", model: "drama3-int8"),
    ]

    public static let prefs = StudioPrefs(batchHoldoffS: 60, enrichHoldoffS: 300, outputDir: "~/Audiobooks",
                                          asrCheck: true, llmModel: "qwen3.8-27b-mlx", defaultVoice: "drama3-narrator",
                                          defaultVoiceChinese: "drama3-chinese-linden")

    // MARK: - Passages and takes

    public static let passage = Passage(sectionId: "s05", start: 2, end: 6, title: "Ch. 3 · A Ride on an Avalanche", words: 166)
    public static let bigTreesPassage = Passage(sectionId: "s09", start: 6, end: 8, title: "Ch. 7 · The Big Trees", words: 169)

    // Muir, *The Yosemite* (1912), ch. 3 and ch. 7 — public domain.
    static let avalanche: [String] = [
        "Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. In all my mountaineering I have enjoyed only one avalanche ride, and the start was so sudden and the end came so soon I had but little time to think of the danger that attends this sort of travel, though at such times one thinks fast.",
        "But I was not to get summit views of any sort that day, for deep trampling near the cañon head, where the snow was strained, started an avalanche, and I was swished down to the foot of the cañon as if by enchantment.",
        "The wallowing ascent had taken nearly all day, the descent only about a minute. When the avalanche started I threw myself on my back and spread my arms to try to keep from sinking.",
        "When the avalanche swedged and came to rest I found myself on top of the crumpled pile without bruise or scar. This was a fine experience.",
    ]

    static let bigTrees: [String] = [
        "It is generally believed that the sequoia was once far more widely distributed over the Sierra; but after long and careful study I have come to the conclusion that it never was, at least since the close of the glacial period, because a diligent search along the margins of the groves, and in the gaps between fails to reveal a single trace of its previous existence beyond its present bounds. Notwithstanding, I feel confident that if every sequoia in the Range were to die today, numerous monuments of their existence would remain, of so imperishable a nature as to be available for the student more than ten thousand years hence.",
        "In the first place, no species of coniferous tree in the Range keeps its members so well together as the sequoia; a mile is, perhaps, the greatest distance of any straggler from the main body, and all of those stragglers that have come under my observation are young, instead of old monumental trees, relics of a more extended growth.",
    ]

    static func offset(of phrase: String, in text: String) -> Int {
        guard let r = text.range(of: phrase) else { return 0 }
        return text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.lowerBound)
    }

    private static func point(_ name: String, before phrase: String, in text: String) -> CueMark {
        let o = offset(of: phrase, in: text)
        return CueMark(kind: .point, name: name, start: o, end: o)
    }

    private static func span(_ name: String, over phrase: String, in text: String) -> CueMark {
        let o = offset(of: phrase, in: text)
        return CueMark(kind: .span, name: name, start: o, end: o + phrase.unicodeScalars.count)
    }

    private static func line(_ name: String) -> CueMark { CueMark(kind: .line, name: name, start: 0, end: 0) }

    /// Expressive cues per paragraph, like the LLM adds them.
    static let avalancheCues: [[CueMark]] = [
        [line("with quiet wonder"), point("pause", before: "though at such times", in: avalanche[0])],
        [line("quickening"), span("emphasis", over: "as if by enchantment", in: avalanche[1])],
        [point("pause", before: "the descent", in: avalanche[2])],
        [point("laughs softly", before: "This was", in: avalanche[3])],
    ]

    static let bigTreesCues: [[CueMark]] = [
        [line("with quiet conviction"), point("long pause", before: "Notwithstanding", in: bigTrees[0]),
         span("slow", over: "ten thousand years hence", in: bigTrees[0])],
        [line("matter-of-fact"), span("emphasis", over: "relics of a more extended growth", in: bigTrees[1])],
    ]

    enum Timed { case words, sentences, none }

    /// Demo word and sentence timings: each word gets time by its length, with room after
    /// punctuation (the service times words with a forced aligner).
    static func timings(_ text: String, from start: Double, to end: Double) -> (words: [TextTiming], sentences: [TextTiming]) {
        let scalars = Array(text.unicodeScalars)
        var ranges: [(Int, Int)] = []
        var i = 0
        while i < scalars.count {
            while i < scalars.count, scalars[i].properties.isWhitespace { i += 1 }
            let s = i
            while i < scalars.count, !scalars[i].properties.isWhitespace { i += 1 }
            if i > s { ranges.append((s, i)) }
        }
        func rest(_ r: (Int, Int)) -> Double {
            switch scalars[r.1 - 1] {
            case ".", "!", "?": return 7
            case ",", ";", ":": return 3
            default: return 1
            }
        }
        let weights = ranges.map { Double($0.1 - $0.0) + rest($0) }
        let unit = (end - start) / max(1, weights.reduce(0, +))
        var t = start
        var words: [TextTiming] = []
        for (r, w) in zip(ranges, weights) {
            words.append(TextTiming(start: r.0, end: r.1, t0: t, t1: t + Double(r.1 - r.0 + 1) * unit))
            t += w * unit
        }
        var sentences: [TextTiming] = []
        var first = 0
        for (k, r) in ranges.enumerated() where rest(r) == 7 || k == ranges.count - 1 {
            sentences.append(TextTiming(start: ranges[first].0, end: r.1, t0: words[first].t0, t1: words[k].t1))
            first = k + 1
        }
        return (words, sentences)
    }

    /// A take's paragraphs at ~2.6 words a second (× `scale`), 0.75 s apart.
    static func segments(_ texts: [String], firstParagraph: Int, section: String, scale: Double,
                         cues: [[CueMark]]?, timed: Timed) -> [TakeSegment] {
        var t = 0.0
        return texts.enumerated().map { i, text in
            let length = Double(text.split(whereSeparator: \.isWhitespace).count) / 2.6 * scale
            let (words, sentences) = timings(text, from: t + 0.12, to: t + length - 0.1)
            let seg = TakeSegment(paragraphId: String(format: "\(section).p%03d", firstParagraph + i), startS: t, endS: t + length,
                                  text: text, cues: cues?[i] ?? [], kind: .text,
                                  words: timed == .words ? words : [], sentences: timed == .none ? [] : sentences)
            t += length + 0.75
            return seg
        }
    }

    private static func take(_ number: Int, name: String? = nil, favorite: Bool = false, status: String = "done",
                             passage: Passage, settings: StyleSettings, created: Double, scale: Double,
                             cues: [[CueMark]]?, timed: Timed, checks: TakeChecks?) -> Take {
        let id = String(format: "t_%04d", number)
        let avalanchePassage = passage.sectionId == "s05"
        let segs = status == "done"
            ? segments(avalanchePassage ? avalanche : bigTrees, firstParagraph: passage.start, section: passage.sectionId,
                       scale: scale, cues: cues, timed: timed)
            : []
        return Take(id: id, bookId: bookID, number: number, createdAt: created, status: status, favorite: favorite,
                    settings: settings, passage: passage, durationS: segs.last?.endS, audioUrl: status == "done" ? "/studio/takes/\(id)/audio" : nil,
                    segments: segs, checks: checks, name: name)
    }

    static let fireside = StyleSettings(
        voice: "drama3-narrator", expressiveness: 62,
        direction: "Warm and unhurried, like a ranger by the campfire who loves these trees.",
        advanced: AdvancedSettings(paragraphPauseS: 0.9, sentencePauseS: 0.7))

    /// Newest first (the order the Studio shows them in).
    public static let takes: [Take] = [
        take(6, name: "Fireside", favorite: true, passage: bigTreesPassage, settings: fireside, created: started - 240, scale: 1.05,
             cues: bigTreesCues, timed: .words,
             checks: TakeChecks(fidelityOk: true, cues: 5, cuesPer1000: 29.6, wer: 0.02, droppedEdits: 0, failedUnits: 0)),
        take(5, passage: bigTreesPassage,
             settings: StyleSettings(voice: "drama3-2009", expressiveness: 30, direction: "", advanced: AdvancedSettings()),
             created: started - 1_500, scale: 0.97, cues: [[], [point("pause", before: "a mile is", in: bigTrees[1])]], timed: .sentences,
             checks: TakeChecks(fidelityOk: true, cues: 1, cuesPer1000: 5.9, wer: 0.05, droppedEdits: 0, failedUnits: 0)),
        take(4, name: "Warm, slower", favorite: true, passage: passage, settings: settings, created: started - 600, scale: 1.08,
             cues: avalancheCues, timed: .words,
             checks: TakeChecks(fidelityOk: true, cues: 6, cuesPer1000: 36.1, wer: 0.04, droppedEdits: 1, failedUnits: 0)),
        take(3, passage: passage,
             settings: StyleSettings(voice: "drama3-narrator", expressiveness: 80, direction: "Breathless during the slide, then a smile.",
                                     advanced: AdvancedSettings()),
             created: started - 1_140, scale: 1.12, cues: avalancheCues, timed: .words,
             checks: TakeChecks(fidelityOk: true, cues: 9, cuesPer1000: 54.2, wer: 0.06, droppedEdits: 0, failedUnits: 0)),
        take(2, passage: passage,
             settings: StyleSettings(voice: "drama3-narrator", expressiveness: 20, direction: "", advanced: AdvancedSettings()),
             created: started - 88_200, scale: 0.96, cues: [[], [], [point("pause", before: "the descent", in: avalanche[2])], []],
             timed: .none, checks: TakeChecks(fidelityOk: true, cues: 1, cuesPer1000: 6.0, wer: 0.03, droppedEdits: 0, failedUnits: 0)),
        take(1, status: "failed", passage: passage,
             settings: StyleSettings(voice: "drama3-2008", expressiveness: 0, direction: "", advanced: AdvancedSettings()),
             created: started - 90_000, scale: 1, cues: nil, timed: .none, checks: nil),
    ]

    /// The sample take finished a few minutes before "now".
    public static let takeJob = JobSummary(
        id: "j_20261204_0937_t6", kind: .take, bookId: bookID, bookTitle: "The Yosemite", author: "John Muir", status: .done,
        phase: .package, phases: ["enrich": PhaseProgress(done: 1, total: 1), "narrate": PhaseProgress(done: 2, total: 2)],
        progress: 1, createdAt: started - 240, startedAt: started - 238, finishedAt: started - 150, settings: fireside, takeId: "t_0006")

    /// "Now" in the demo (relative times like "Today 9:37 PM").
    public static let now = Date(timeIntervalSince1970: nowEpoch)

    // MARK: Library: reading status, tags, Apple Books (demo)

    public static let waldenKey = "d_3f9a1c2b7e"
    static let beagleKey = "d_8b20d4e6f1"
    static let maineKey = "d_c71e5a9034"
    public static let originKey = "d_5d0b7e21ac"

    /// The demo library: statuses and tags on the books, two of them from Apple Books (one opened there, one
    /// imported by hand and also there), and five books listed from Apple Books (one in iCloud, one protected): enough
    /// to fill a row of the Library's second shelf. A listed book shows the generated cover (the demo has no images).
    public static let libraryInfo: LibraryInfo = {
        func item(_ book: Book, _ status: ReadingStatus?, _ tags: [String], link: String? = nil, opened: Double? = nil) -> LibraryItem {
            var item = LibraryItem(book: book)
            item.status = status
            item.tags = tags
            item.link = link
            item.autoDiscovered = link == "opened"
            item.availability = link == nil ? nil : .available
            item.lastOpenedAt = opened
            return item
        }
        func listed(_ key: String, _ title: String, _ author: String, _ availability: Availability, _ status: ReadingStatus?,
                    _ tags: [String], seen: Double) -> LibraryItem {
            LibraryItem(key: key, kind: "discovered", name: "\(title).epub", title: title, author: author, status: status,
                        tags: tags, autoDiscovered: true, availability: availability, firstSeen: seen)
        }
        let items = [
            item(book, .reading, ["Sierra Nevada", "Book club"], link: "matched", opened: started - 600),
            item(secondBook, .toRead, ["Sierra Nevada"], link: "opened", opened: started - 40_000),
            item(thirdBook, .finished, ["Travel"], opened: started - 700_000),
            item(mountainsBook, nil, ["Sierra Nevada"]),
            item(stickeenBook, .finished, ["Short"], opened: started - 180_000),
            item(walkBook, .toRead, ["Travel"], link: "opened"),
            item(boyhoodBook, nil, []),
            item(steepBook, .abandoned, []),
            listed(waldenKey, "Walden", "Henry David Thoreau", .available, .toRead, ["Book club"], seen: started - 3_000),
            listed(beagleKey, "The Voyage of the Beagle", "Charles Darwin", .inIcloud, nil, ["Travel"], seen: started - 2_000),
            listed(maineKey, "The Maine Woods", "Henry David Thoreau", .protected, nil, [], seen: started - 1_000),
            listed(originKey, "On the Origin of Species", "Charles Darwin", .available, nil, [], seen: started - 500),
            listed("d_a4417c0be2", "Nature", "Ralph Waldo Emerson", .available, nil, [], seen: started - 400),
        ]
        return LibraryInfo(scannedAt: started - 120, scanError: nil, discoverEnabled: true, entries: 7, removed: 1,
                           tags: ["Book club", "Short", "Sierra Nevada", "Travel"], items: items)
    }()

    // MARK: - Browse on Studio

    /// Browse on Studio in the demo: *Travels in Alaska*'s folder on the Studio (a finished book), its ten chapter files
    /// and the m4b.
    public static let studioFolder = studioFolder(at: BrowseModel.startPath(for: thirdBook))

    /// The demo's audiobooks folder on the Studio, ordered as the Studio lists it: at the top, a folder per book that
    /// has one; in a book's folder, its rendered chapters and its m4b; any other folder is empty.
    public static func studioFolder(at path: String) -> StudioFolder {
        let byName = { (a: StudioFile, b: StudioFile) in a.name.lowercased() < b.name.lowercased() }
        let foldered = books.filter { !BrowseModel.startPath(for: $0).isEmpty }
        if path.isEmpty {
            let folders = foldered.map { StudioFile(name: BrowseModel.startPath(for: $0), kind: .folder, mtime: $0.updatedAt) }
            return StudioFolder(path: "", entries: folders.sorted(by: byName))
        }
        guard let book = foldered.first(where: { BrowseModel.startPath(for: $0) == path }) else {
            return StudioFolder(path: path, entries: [])
        }
        let rendered = book.sections.compactMap(\.rendered)
        var files = rendered.map {
            StudioFile(name: ($0.file as NSString).lastPathComponent, kind: .file, size: aacBytes($0.durationS), mtime: $0.finishedAt)
        }
        if let m4b = book.output.m4b {
            let seconds = rendered.reduce(0) { $0 + $1.durationS }
            files.append(StudioFile(name: (m4b as NSString).lastPathComponent, kind: .file, size: aacBytes(seconds) + 61_440,
                                    mtime: book.updatedAt))
        }
        return StudioFolder(path: path, entries: files.sorted(by: byName))
    }

    /// The size of `seconds` of the Studio's audio: AAC at 64 kbit/s, plus about 2 % for the container.
    private static func aacBytes(_ seconds: Double) -> Int64 { Int64((seconds * 8_000 * 1.02).rounded()) }

    /// An AppState filled with the data above (no network).
    @MainActor
    public static func appState(status: StudioStatus? = PreviewData.status, connection: ConnectionState = .live,
                                tab: StudioTab = .tune, remote: Bool = false) -> AppState {
        // Never this Mac's real api.token or remote.key: paths in the temp folder that hold no key (or, remote, the demo
        // key). One fixed path each, so runs don't pile up files.
        let demoDir = FileManager.default.temporaryDirectory
        var client = APIClient(baseURL: URL(string: "http://127.0.0.1:9")!, tokenURL: demoDir.appendingPathComponent("lectern-demo-no-key/api.token"))
        var keyStore = RemoteKeyStore(url: demoDir.appendingPathComponent("lectern-demo-no-key/remote.key"))
        var status = status
        if remote {
            // A saved key in the demo folder; the same store is the app's, so Settings
            // shows "Saved: paste a new one to replace it".
            keyStore = RemoteKeyStore(url: demoDir.appendingPathComponent("lectern-demo-remote/remote.key"))
            try? keyStore.save("demo-remote-key")
            client = APIClient(baseURL: URL(string: "https://mac-studio.example.ts.net")!, token: .remoteKey(keyStore))
            status?.caller = .remote
        }
        let state = AppState(client: client, preview: true, gpuHistory: status?.job != nil ? gpuHistory : [],
                             remoteKeyStore: keyStore)
        state.status = status
        state.connection = connection
        state.books = books
        state.libraryLoaded = true
        state.selectedBookID = bookID
        state.showsHome = false  // previews show the book; the window opens on Home
        state.tab = tab
        state.takes[bookID] = takes
        for book in books where book.id != bookID { state.takes[book.id] = [] }
        state.jobsLoaded = true
        state.selectedTakeID = "t_0004"
        state.passages[bookID] = passage
        state.comparison.set(takes[2], as: .a)  // Take 4 "Warm, slower"
        state.comparison.set(takes[3], as: .b)  // Take 3
        state.setTuneDraft(settings, bookID: bookID)
        state.setBookStyle(BookStyle(source: .custom, settings: settings), bookID: bookID)
        state.palette = palette
        state.voices = offeredVoices
        state.voiceLibrary = voiceLibrary
        state.prefs = prefs
        state.libraryInfo = libraryInfo
        if status?.job != nil {
            for job in allJobs { state.jobs[job.id] = job }
            state.jobs[renderJob.id] = status?.job ?? renderJob
            state.queue = queue
        } else {
            for job in allJobs where !job.status.isActive { state.jobs[job.id] = job }
            state.queue = RenderQueue()
        }
        for (id, text) in demoTexts { state.sectionTexts["\(bookID)/\(id)"] = text }
        state.selectedSectionID = "s05"
        state.readerPlaces[bookID] = ReaderPlace(sectionID: "s05")
        state.fixedNow = now
        if remote {
            demoDownloads(on: state)
            state.prefs?.remoteBrowse = true   // the demo Studio lets other Macs browse: the book menu offers it
        }
        return state
    }

    /// Render for a book whose takes couldn't be read: its style stays unknown until you choose.
    @MainActor
    public static func unreadStyleState() -> AppState {
        let state = appState(tab: .render)
        state.selectedBookID = walkBook.id
        state.takes[walkBook.id] = nil
        state.jobs = state.jobs.filter { $0.value.bookId != walkBook.id }
        state.failedReads[.takes(walkBook.id)] = "The takes could not be read."
        state.queue = RenderQueue()
        return state
    }

    /// What the demo's other Mac has stored: The Yosemite partly (chapter 1 stored, chapter 2 coming in at 40 %, chapter 3
    /// re-rendered on the Studio since), Steep Trails whole, and Travels in Alaska with an update waiting. Set directly:
    /// the demo never reads (or writes) this Mac's Offline folder.
    @MainActor
    static func demoDownloads(on state: AppState) {
        state.downloadBadges = [
            bookID: .partly(downloaded: 2, rendered: 5),
            steepBook.id: .downloaded,
            thirdBook.id: .updateAvailable(2),
        ]
        state.chapterDownloads = [
            "\(bookID)/s03": .downloaded(bytes: 18_400_000),
            "\(bookID)/s04": .downloading(0.4),
            "\(bookID)/s05": .updateAvailable(bytes: 12_100_000),
        ]
        state.downloadsTotalBytes = 1_240_000_000
    }
}
