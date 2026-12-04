import Foundation

/// Realistic data for SwiftUI previews and for the app before the Studio API exists:
/// *The Yosemite* by John Muir, 41% narrated, three takes of Ch. 3.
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
        for (i, (title, words)) in chapters.enumerated() {
            list.append(section(3 + i, "Chapter \(i + 1)", title, .chapter, words))
        }
        list.append(section(19, "Appendix A", "Legislation", .appendix, 1_823))
        list.append(section(20, "Appendix B", "Table of Distances", .appendix, 147, include: false, reason: "table"))
        list.append(section(21, "Appendix C", "Transportation Rates", .appendix, 616, include: false, reason: "table"))
        list.append(section(22, "", "Project Gutenberg License", .back, 2_913, include: false, reason: "back matter"))
        return list
    }()

    public static let book = Book(
        id: bookID, title: "The Yosemite", author: "John Muir", language: "en", source: "epub",
        addedAt: started - 6_000, hasCover: false, status: .rendering,
        wordsIncluded: sections.filter(\.include).reduce(0) { $0 + $1.words },
        estAudioS: sections.filter(\.include).reduce(0) { $0 + $1.estAudioS },
        sections: sections, output: OutputInfo(folder: "/Users/scottyang/Audiobooks/John Muir – The Yosemite", m4b: nil))

    public static let secondBook = Book(
        id: "b_9f31e0c2", title: "My First Summer in the Sierra", author: "John Muir", source: "epub",
        addedAt: started - 90_000, hasCover: false, status: .new, wordsIncluded: 58_120, estAudioS: 22_492)

    public static let settings = StyleSettings(
        voice: "drama3-narrator", expressiveness: 55,
        direction: "Calm and unhurried, like a ranger telling a story by the fire. Let the excitement build during the avalanche, then settle.",
        advanced: AdvancedSettings())

    public static let renderJob: JobSummary = {
        let included = sections.filter(\.include)
        let durations: [Double] = [4_262, 861, 729, 1_540, 451]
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
            output: OutputInfo(folder: "/Users/scottyang/Audiobooks/John Muir – The Yosemite", m4b: nil),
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

    public static let passage = Passage(sectionId: "s05", start: 1, end: 5, title: "Ch. 3 · A Ride on an Avalanche", words: 468)

    // Muir, *The Yosemite* (1912), ch. 3 — public domain.
    static let avalanche: [String] = [
        "Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. In all my mountaineering I have enjoyed only one avalanche ride, and the start was so sudden and the end came so soon I had but little time to think of the danger that attends this sort of travel, though at such times one thinks fast.",
        "But I was not to get summit views of any sort that day, for deep trampling near the cañon head, where the snow was strained, started an avalanche, and I was swished down to the foot of the cañon as if by enchantment.",
        "The wallowing ascent had taken nearly all day, the descent only about a minute. When the avalanche started I threw myself on my back and spread my arms to try to keep from sinking.",
        "When the avalanche swedged and came to rest I found myself on top of the crumpled pile without bruise or scar. This was a fine experience.",
    ]

    static func offset(of phrase: String, in text: String) -> Int {
        guard let r = text.range(of: phrase) else { return 0 }
        return text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.lowerBound)
    }

    static func segments(expressive: Bool, scale: Double) -> [TakeSegment] {
        let lengths: [Double] = [58.0, 46.0, 38.0, 31.0].map { $0 * scale }
        var t = 0.0
        return avalanche.enumerated().map { i, text in
            var cues: [CueMark] = []
            if expressive {
                switch i {
                case 0:
                    cues = [CueMark(kind: .line, name: "with quiet wonder", start: 0, end: 0),
                            CueMark(kind: .point, name: "pause", start: offset(of: "though", in: text), end: offset(of: "though", in: text))]
                case 1:
                    let s = offset(of: "as if by enchantment", in: text)
                    cues = [CueMark(kind: .line, name: "quickening", start: 0, end: 0),
                            CueMark(kind: .span, name: "emphasis", start: s, end: s + 20)]
                case 2:
                    let p = offset(of: "the descent", in: text)
                    cues = [CueMark(kind: .point, name: "pause", start: p, end: p)]
                default:
                    let p = offset(of: "This was", in: text)
                    cues = [CueMark(kind: .point, name: "laughs softly", start: p, end: p)]
                }
            }
            let seg = TakeSegment(paragraphId: String(format: "s05.p%03d", i + 1), startS: t, endS: t + lengths[i], text: text, cues: cues)
            t += lengths[i] + 0.75
            return seg
        }
    }

    public static let takes: [Take] = [
        Take(id: "t_0003", bookId: bookID, number: 3, createdAt: started - 600, status: "done", favorite: true,
             settings: settings, passage: passage, durationS: 178, audioUrl: "/studio/takes/t_0003/audio",
             segments: segments(expressive: true, scale: 1.0),
             checks: TakeChecks(fidelityOk: true, cues: 6, cuesPer1000: 13, wer: 0.04, droppedEdits: 1, failedUnits: 0)),
        Take(id: "t_0002", bookId: bookID, number: 2, createdAt: started - 1_200, status: "done", favorite: false,
             settings: StyleSettings(voice: "drama3-narrator", expressiveness: 80, direction: "", advanced: AdvancedSettings()),
             passage: passage, durationS: 186, audioUrl: "/studio/takes/t_0002/audio",
             segments: segments(expressive: true, scale: 1.045),
             checks: TakeChecks(fidelityOk: true, cues: 9, cuesPer1000: 19.2, wer: 0.06, droppedEdits: 0, failedUnits: 0)),
        Take(id: "t_0001", bookId: bookID, number: 1, createdAt: started - 1_800, status: "done", favorite: false,
             settings: StyleSettings(voice: "drama3-narrator", expressiveness: 20, direction: "", advanced: AdvancedSettings()),
             passage: passage, durationS: 171, audioUrl: "/studio/takes/t_0001/audio",
             segments: segments(expressive: false, scale: 0.96),
             checks: TakeChecks(fidelityOk: true, cues: 0, cuesPer1000: 0, wer: 0.03, droppedEdits: 0, failedUnits: 0)),
    ]

    public static let sectionText = SectionText(
        id: "s05", title: "Snow-Storms",
        paragraphs: [SectionParagraph(id: "s05.p000", kind: .heading, text: "Chapter 3. Snow-Storms"),
                     SectionParagraph(id: "s05.p001", kind: .subheading, text: "A Ride On An Avalanche")]
            + avalanche.enumerated().map { SectionParagraph(id: String(format: "s05.p%03d", $0.offset + 2), kind: .text, text: $0.element) })

    /// An AppState filled with the data above (no network).
    @MainActor
    public static func appState(status: StudioStatus? = PreviewData.status, connection: ConnectionState = .live,
                                tab: StudioTab = .tune) -> AppState {
        let state = AppState(client: APIClient(baseURL: URL(string: "http://127.0.0.1:9")!), preview: true)
        state.status = status
        state.connection = connection
        state.books = [book, secondBook]
        state.selectedBookID = bookID
        state.tab = tab
        state.takes[bookID] = takes
        state.selectedTakeID = "t_0003"
        state.abPartnerID = "t_0002"
        state.passages[bookID] = passage
        state.draft = settings
        state.renderDraft = settings
        state.palette = palette
        state.voices = voices
        state.prefs = prefs
        state.jobs[renderJob.id] = status?.job ?? renderJob
        state.sectionTexts["\(bookID)/s05"] = sectionText
        state.selectedSectionID = "s05"
        return state
    }
}
