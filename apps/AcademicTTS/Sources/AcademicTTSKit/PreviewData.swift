import Foundation

/// Realistic data for SwiftUI previews, `--demo` and `--snapshot`: *The Yosemite* by John Muir,
/// 41% narrated with chapters 1–5 rendered; six takes of two passages (named, favorites, word and
/// sentence timings, an old take without timings, a failed one); two more books.
public enum PreviewData {
    public static let bookID = "b_ab12cd34"
    public static let started = 1_796_391_660.0  // 9:41 PM in the mockups

    private static let wordsPerSecond = 1 / 0.387

    private static func section(_ index: Int, _ label: String, _ title: String, _ kind: SectionKind,
                                _ words: Int, include: Bool = true, reason: String? = nil) -> BookSection {
        BookSection(id: String(format: "s%02d", index), index: index, label: label, title: title, kind: kind,
                    include: include, reason: reason, words: words, estAudioS: (Double(words) / wordsPerSecond).rounded())
    }

    public static let sections: [BookSection] = {
        let chapters: [(String, Int)] = [
            ("The Approach to the Valley", 10_936), ("Winter Storms and Spring Floods", 2_181), ("Snow-Storms", 1_878),
            ("Snow Banners", 3_949), ("The Trees of the Valley", 1_150), ("The Forest Trees in General", 3_420),
            ("The Big Trees", 4_210), ("Flowering Plants", 3_890), ("The Birds of the Valley", 2_766),
            ("The Water-Ouzel", 3_612), ("The Wild Sheep", 2_988), ("How Best to Spend One's Yosemite Time", 4_105),
            ("Early History of the Valley", 3_240), ("The Glaciers", 4_410), ("The Upper Tuolumne", 2_961),
            ("Hetch Hetchy Valley", 3_065),
        ]
        var list = [section(2, "", "Project Gutenberg header", .front, 318, include: false, reason: "front matter")]
        var finished = started
        for (i, (title, words)) in chapters.enumerated() {
            var s = section(3 + i, "Chapter \(i + 1)", title, .chapter, words)
            if i < renderedDurations.count {
                // Chapters 1–5 are finished by the running render.
                finished += renderedDurations[i] * 0.6
                s.rendered = RenderedChapter(file: "\(outputFolder)/\(String(format: "%02d", i + 1)) – \(title).m4a",
                                             durationS: renderedDurations[i], finishedAt: finished)
            }
            list.append(s)
        }
        list.append(section(19, "Appendix A", "Legislation", .appendix, 1_823))
        list.append(section(20, "Appendix B", "Table of Distances", .appendix, 147, include: false, reason: "table"))
        list.append(section(21, "Appendix C", "Transportation Rates", .appendix, 616, include: false, reason: "table"))
        list.append(section(22, "", "Project Gutenberg License", .back, 2_913, include: false, reason: "back matter"))
        return list
    }()

    static let renderedDurations: [Double] = [4_262, 861, 729, 1_540, 451]
    static let outputFolder = "/Users/scottyang/Audiobooks/John Muir – The Yosemite"

    public static let book = Book(
        id: bookID, title: "The Yosemite", author: "John Muir", language: "en", source: "epub",
        addedAt: started - 6_000, hasCover: false, status: .rendering,
        wordsIncluded: sections.filter(\.include).reduce(0) { $0 + $1.words },
        estAudioS: sections.filter(\.include).reduce(0) { $0 + $1.estAudioS },
        sections: sections, output: OutputInfo(folder: outputFolder, m4b: nil))

    public static let secondBook = Book(
        id: "b_9f31e0c2", title: "My First Summer in the Sierra", author: "John Muir", source: "pdf",
        addedAt: started - 90_000, hasCover: false, status: .new, wordsIncluded: 58_120, estAudioS: 22_492)

    public static let thirdBook = Book(
        id: "b_5e77a910", title: "Travels in Alaska", author: "John Muir", source: "epub",
        addedAt: started - 860_000, hasCover: false, status: .done, wordsIncluded: 79_802, estAudioS: 30_891,
        output: OutputInfo(folder: "/Users/scottyang/Audiobooks/John Muir – Travels in Alaska",
                           m4b: "/Users/scottyang/Audiobooks/John Muir – Travels in Alaska/John Muir – Travels in Alaska.m4b"))

    public static let settings = StyleSettings(
        voice: "drama3-narrator", expressiveness: 55,
        direction: "Calm and unhurried, like a ranger telling a story by the fire. Let the excitement build during the avalanche, then settle.",
        advanced: AdvancedSettings(sentencePauseS: 0.8))

    public static let renderJob: JobSummary = {
        let included = sections.filter(\.include)
        let durations = renderedDurations
        let chapters = included.enumerated().map { i, s -> ChapterProgress in
            let title = s.label.isEmpty ? s.title : "\(s.label). \(s.title)"
            if i < durations.count { return ChapterProgress(sectionId: s.id, title: title, status: .done, progress: 1, durationS: durations[i]) }
            if i == durations.count { return ChapterProgress(sectionId: s.id, title: title, status: .running, progress: 0.22, durationS: nil) }
            return ChapterProgress(sectionId: s.id, title: title, status: .pending, progress: 0, durationS: nil)
        }
        return JobSummary(
            id: "j_20261204_0941_ab12", kind: .render, bookId: bookID, bookTitle: "The Yosemite", author: "John Muir",
            status: .running, phase: .narrate,
            phases: ["extract": PhaseProgress(done: 1, total: 1), "enrich": PhaseProgress(done: 61, total: 61),
                     "narrate": PhaseProgress(done: 412, total: 1_004), "package": PhaseProgress(done: 0, total: 18)],
            progress: 0.41, current: "Ch. 6 · The Forest Trees in General", etaS: 8_100,
            audioDoneS: 9_600, audioTotalS: 23_400, createdAt: started, startedAt: started + 2,
            settings: StyleSettings(voice: "drama3-narrator", expressiveness: 35, direction: settings.direction, advanced: AdvancedSettings()),
            output: OutputInfo(folder: outputFolder, m4b: nil),
            chapters: chapters,
            events: [JobEvent(at: started + 2, text: "Started: 17 sections, Expressiveness 35"),
                     JobEvent(at: started + 1_860, text: "Paused 7 min: you were reading in Zotero"),
                     JobEvent(at: started + 2_280, text: "Resumed after 1 min of quiet")])
    }()

    public static let zoteroPausedJob: JobSummary = {
        var job = renderJob
        job.status = .paused
        job.pauseReason = .zotero
        job.message = "Waiting for 60 s without Zotero requests"
        return job
    }()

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

    public static let palette = Palette(
        version: 1, calibrated: true,
        point: [PaletteEntry(name: "pause"), PaletteEntry(name: "long pause", minLevel: .natural),
                PaletteEntry(name: "sighs", minLevel: .theatrical), PaletteEntry(name: "laughs softly", minLevel: .theatrical)],
        span: [PaletteEntry(name: "emphasis", minLevel: .natural), PaletteEntry(name: "slow", minLevel: .lively),
               PaletteEntry(name: "whisper", minLevel: .theatrical)],
        line: PaletteLine(freeForm: true, minLevel: .natural,
                          examples: ["with quiet wonder", "calm and warm", "with rising excitement", "solemnly", "gently amused"]))

    public static let voices = [
        Voice(id: "drama3-narrator", name: "Drama 3 · Narrator (BF16)", model: "drama3-bf16"),
        Voice(id: "drama3-2008", name: "Drama 3 · Voice 2008 (female)", model: "drama3-bf16"),
        Voice(id: "drama3-2009", name: "Drama 3 · Voice 2009 (male)", model: "drama3-bf16"),
        Voice(id: "drama3-2005", name: "Drama 3 · Voice 2005 (male, lighter)", model: "drama3-bf16"),
        Voice(id: "drama3-narrator-int8", name: "Drama 3 · Narrator (8-bit, faster)", model: "drama3-int8"),
    ]

    public static let prefs = StudioPrefs(batchHoldoffS: 60, enrichHoldoffS: 300, outputDir: "~/Audiobooks",
                                          asrCheck: true, llmModel: "qwen3.8-27b-mlx", defaultVoice: "drama3-narrator")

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

    public static let sectionText = SectionText(
        id: "s05", title: "Snow-Storms",
        paragraphs: [SectionParagraph(id: "s05.p000", kind: .heading, text: "Chapter 3. Snow-Storms"),
                     SectionParagraph(id: "s05.p001", kind: .subheading, text: "A Ride On An Avalanche")]
            + avalanche.enumerated().map { SectionParagraph(id: String(format: "s05.p%03d", $0.offset + 2), kind: .text, text: $0.element) })

    /// The sample take finished a few minutes before "now".
    public static let takeJob = JobSummary(
        id: "j_20261204_0937_t6", kind: .take, bookId: bookID, bookTitle: "The Yosemite", author: "John Muir", status: .done,
        phase: .package, phases: ["enrich": PhaseProgress(done: 1, total: 1), "narrate": PhaseProgress(done: 2, total: 2)],
        progress: 1, createdAt: started - 240, startedAt: started - 238, finishedAt: started - 150, settings: fireside, takeId: "t_0006")

    /// "Now" in the demo: 20 minutes after the render started (relative times like "Today 9:37 PM").
    public static let now = Date(timeIntervalSince1970: started + 1_200)

    /// An AppState filled with the data above (no network).
    @MainActor
    public static func appState(status: StudioStatus? = PreviewData.status, connection: ConnectionState = .live,
                                tab: StudioTab = .tune) -> AppState {
        let state = AppState(client: APIClient(baseURL: URL(string: "http://127.0.0.1:9")!), preview: true)
        state.status = status
        state.connection = connection
        state.books = [book, secondBook, thirdBook]
        state.libraryLoaded = true
        state.selectedBookID = bookID
        state.showsHome = false  // previews show the book; the window opens on Home
        state.tab = tab
        state.takes[bookID] = takes
        state.selectedTakeID = "t_0004"
        state.passages[bookID] = passage
        state.comparison.set(takes[2], as: .a)  // Take 4 "Warm, slower"
        state.comparison.set(takes[3], as: .b)  // Take 3
        state.draft = settings
        state.renderDraft = settings
        state.renderFromTake = "t_0004"
        state.palette = palette
        state.voices = voices
        state.prefs = prefs
        state.jobs[renderJob.id] = status?.job ?? renderJob
        state.jobs[takeJob.id] = takeJob
        state.sectionTexts["\(bookID)/s05"] = sectionText
        state.selectedSectionID = "s05"
        state.fixedNow = now
        return state
    }
}
