import Foundation

// Codable mirrors of the Studio API contract (plan: "API contract"). JSON is snake_case; the
// decoder uses `.convertFromSnakeCase`, so every property name is the camel-cased JSON key
// (`uptime_s` -> `uptimeS`). Enums decode unknown values to a fallback case instead of failing,
// so a newer service never blanks the panel.

// MARK: - JSON coding

public enum StudioJSON {
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder().decode(type, from: data)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder().encode(value)
    }
}

/// Decodes a JSON array element by element and drops the elements it can't read, so one odd
/// entry from a newer service never blanks the whole list.
struct LenientList<Element: Decodable>: Decodable {
    var items: [Element]

    init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var items: [Element] = []
        while !c.isAtEnd {
            if let item = try? c.decode(Element.self) {
                items.append(item)
            } else {
                _ = try c.decode(Skip.self)  // moves past the unreadable element
            }
        }
        self.items = items
    }

    private struct Skip: Decodable {
        init(from decoder: any Decoder) throws {}
    }
}

extension KeyedDecodingContainer {
    /// The readable elements of an optional array; `[]` when it is missing, null or not an array.
    func lenientList<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        ((try? decodeIfPresent(LenientList<T>.self, forKey: key)) ?? nil)?.items ?? []
    }
}

/// A String-backed enum that decodes unknown raw values to `fallback`.
public protocol LenientStringEnum: RawRepresentable, Codable, Sendable, Hashable where RawValue == String {
    static var fallback: Self { get }
}

extension LenientStringEnum {
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? Self.fallback
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

// MARK: - Status

/// Who is calling `/studio/status`, as the service sees them.
public enum CallerKind: String, LenientStringEnum, CaseIterable {
    case local, remote, unknown
    public static var fallback: CallerKind { .unknown }
}

public struct StudioStatus: Codable, Sendable, Equatable {
    public var service: ServiceInfo
    public var models: ModelsInfo
    public var memory: MemoryInfo
    public var llm: LLMInfo
    public var zotero: ZoteroInfo
    public var policy: PolicyInfo
    public var job: JobSummary?
    /// Absent from an older service.
    public var caller: CallerKind?
    /// GPU utilisation 0...100, sent only to remote callers (the app on the Studio reads IOKit itself).
    public var gpuPercent: Double?

    public init(service: ServiceInfo, models: ModelsInfo, memory: MemoryInfo, llm: LLMInfo,
                zotero: ZoteroInfo, policy: PolicyInfo, job: JobSummary?,
                caller: CallerKind? = nil, gpuPercent: Double? = nil) {
        self.caller = caller
        self.gpuPercent = gpuPercent
        self.service = service
        self.models = models
        self.memory = memory
        self.llm = llm
        self.zotero = zotero
        self.policy = policy
        self.job = job
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        service = try c.decode(ServiceInfo.self, forKey: .service)
        models = try c.decode(ModelsInfo.self, forKey: .models)
        memory = try c.decode(MemoryInfo.self, forKey: .memory)
        llm = try c.decode(LLMInfo.self, forKey: .llm)
        zotero = try c.decode(ZoteroInfo.self, forKey: .zotero)
        policy = try c.decode(PolicyInfo.self, forKey: .policy)
        // A job the app can't read must not hide the rest of the status.
        job = (try? c.decodeIfPresent(JobSummary.self, forKey: .job)) ?? nil
        caller = (try? c.decodeIfPresent(CallerKind.self, forKey: .caller)) ?? nil
        gpuPercent = (try? c.decodeIfPresent(Double.self, forKey: .gpuPercent)) ?? nil
    }

    /// Built from the pre-Studio `/admin/status` (service 0.1): no LLM, no jobs.
    public var isLegacy: Bool { service.version == ServiceInfo.legacyVersion }

    /// Resident GB of every loaded TTS model.
    public var residentGb: Double { models.loaded.reduce(0) { $0 + $1.residentGb } }

    /// "load:…" / "warmup:…" while a model is being loaded.
    public var isLoadingModel: Bool {
        guard let busy = models.busy else { return false }
        return busy.hasPrefix("load:") || busy.hasPrefix("warmup:")
    }
}

public struct ServiceInfo: Codable, Sendable, Equatable {
    public static let legacyVersion = "legacy"
    public var up: Bool
    public var uptimeS: Double
    public var version: String
    public init(up: Bool, uptimeS: Double, version: String) {
        self.up = up
        self.uptimeS = uptimeS
        self.version = version
    }
}

public struct ModelsInfo: Codable, Sendable, Equatable {
    public var loaded: [LoadedModel]
    public var busy: String?
    public init(loaded: [LoadedModel], busy: String?) {
        self.loaded = loaded
        self.busy = busy
    }
}

public struct LoadedModel: Codable, Sendable, Equatable, Identifiable {
    public var key: String
    public var residentGb: Double
    public var idleS: Double
    public var unloadsInS: Double?
    public var pinned: Bool
    public var id: String { key }
    public init(key: String, residentGb: Double, idleS: Double, unloadsInS: Double?, pinned: Bool) {
        self.key = key
        self.residentGb = residentGb
        self.idleS = idleS
        self.unloadsInS = unloadsInS
        self.pinned = pinned
    }
}

public struct MemoryInfo: Codable, Sendable, Equatable {
    public var totalGb: Double
    public var availableGb: Double
    public var pressure: String
    public var drama3Gb: Double
    public var llmGb: Double
    public init(totalGb: Double, availableGb: Double, pressure: String, drama3Gb: Double, llmGb: Double) {
        self.totalGb = totalGb
        self.availableGb = availableGb
        self.pressure = pressure
        self.drama3Gb = drama3Gb
        self.llmGb = llmGb
    }

    /// Free memory for the bar. psutil's "available" can count part of what MLX holds, so it is
    /// capped at what Drama 3 and the LLM leave; the segments then never exceed the total.
    public var freeGb: Double { max(0, min(availableGb, totalGb - drama3Gb - llmGb)) }

    /// Memory used by everything that is neither Drama 3 nor the LLM.
    public var otherGb: Double { max(0, totalGb - freeGb - drama3Gb - llmGb) }
}

public struct LLMInfo: Codable, Sendable, Equatable {
    public var model: String
    public var identifier: String
    public var loaded: Bool
    public var reachable: Bool
    public init(model: String, identifier: String, loaded: Bool, reachable: Bool) {
        self.model = model
        self.identifier = identifier
        self.loaded = loaded
        self.reachable = reachable
    }
}

public struct ZoteroInfo: Codable, Sendable, Equatable {
    public var active: Bool
    public var lastRequestSAgo: Double?
    public var queued: Int
    public init(active: Bool, lastRequestSAgo: Double?, queued: Int) {
        self.active = active
        self.lastRequestSAgo = lastRequestSAgo
        self.queued = queued
    }
}

public struct PolicyInfo: Codable, Sendable, Equatable {
    /// Seconds idle before Drama 3 is unloaded; 0 = never.
    public var idleUnloadS: Int
    public var pinned: Bool
    public init(idleUnloadS: Int, pinned: Bool) {
        self.idleUnloadS = idleUnloadS
        self.pinned = pinned
    }
}

// MARK: - Jobs

public enum JobKind: String, LenientStringEnum, CaseIterable {
    /// `align`: times the words of a rendered chapter for the Read page (reader round). `voices`: makes new voices.
    case take, render, calibrate, align, voices, unknown
    public static var fallback: JobKind { .unknown }

    /// What the panel and Home call a job of this kind.
    public var title: String {
        switch self {
        case .take: return "Sample take"
        case .calibrate: return "Cue calibration"
        case .align: return "Timing chapter for the reader"
        case .voices: return "New voices"
        case .render, .unknown: return "Audiobook"
        }
    }

    /// Home's short pill: "Take 41%", "Timing 41%", "Render 41%".
    public var shortTitle: String {
        switch self {
        case .take: return "Take"
        case .align: return "Timing"
        case .calibrate: return "Calibration"
        case .voices: return "Voices"
        case .render, .unknown: return "Render"
        }
    }
}

public enum JobStatus: String, LenientStringEnum, CaseIterable {
    case queued, waiting, running, paused, done, failed, cancelled, unknown
    public static var fallback: JobStatus { .unknown }

    /// Still on the queue or working (not finished in any way).
    public var isActive: Bool { [.queued, .waiting, .running, .paused].contains(self) }
}

public enum PauseReason: String, LenientStringEnum, CaseIterable {
    case zotero, take, user
    case llmUnavailable = "llm_unavailable"
    /// The whole queue is paused (`POST /studio/queue/hold`); the job waits as `queued`.
    case held
    case memory, unknown
    public static var fallback: PauseReason { .unknown }
}

public enum JobPhase: String, LenientStringEnum, CaseIterable {
    /// `align`: an align job's only phase (reader round); `voices`: that of a job making voices.
    case extract, enrich, narrate, package, align, voices, unknown
    public static var fallback: JobPhase { .unknown }

    public static let order: [String] = ["extract", "enrich", "narrate", "package"]
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum ChapterStatus: String, LenientStringEnum, CaseIterable {
    case pending, running, done, unknown
    public static var fallback: ChapterStatus { .unknown }
}

public struct PhaseProgress: Codable, Sendable, Equatable {
    public var done: Int
    public var total: Int
    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
    public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    public var isComplete: Bool { total > 0 && done >= total }
}

public struct NamedPhase: Sendable, Equatable, Identifiable {
    public var name: String
    public var progress: PhaseProgress
    public var id: String { name }
    public var title: String { name.prefix(1).uppercased() + name.dropFirst() }
}

public struct ChapterProgress: Codable, Sendable, Equatable, Identifiable {
    public var sectionId: String
    public var title: String
    public var status: ChapterStatus
    public var progress: Double
    public var durationS: Double?
    /// After the chapter is packaged (render queue round): its paragraphs, how many failed the
    /// speech check after the retry, the word-weighted error rate (nil if unchecked), up to 20 of
    /// the failures, and when it finished.
    public var units: Int?
    public var failedUnits: Int
    public var wer: Double?
    public var issues: [UnitIssue]
    public var finishedAt: Double?
    public var id: String { sectionId }

    public init(sectionId: String, title: String, status: ChapterStatus, progress: Double, durationS: Double?,
                units: Int? = nil, failedUnits: Int = 0, wer: Double? = nil, issues: [UnitIssue] = [], finishedAt: Double? = nil) {
        self.sectionId = sectionId
        self.title = title
        self.status = status
        self.progress = progress
        self.durationS = durationS
        self.units = units
        self.failedUnits = failedUnits
        self.wer = wer
        self.issues = issues
        self.finishedAt = finishedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sectionId = try c.decode(String.self, forKey: .sectionId)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        status = (try? c.decodeIfPresent(ChapterStatus.self, forKey: .status)) ?? .unknown
        progress = (try? c.decodeIfPresent(Double.self, forKey: .progress)) ?? 0
        durationS = (try? c.decodeIfPresent(Double.self, forKey: .durationS)) ?? nil
        units = (try? c.decodeIfPresent(Int.self, forKey: .units)) ?? nil
        failedUnits = ((try? c.decodeIfPresent(Int.self, forKey: .failedUnits)) ?? nil) ?? 0
        wer = (try? c.decodeIfPresent(Double.self, forKey: .wer)) ?? nil
        issues = c.lenientList(UnitIssue.self, forKey: .issues)
        finishedAt = (try? c.decodeIfPresent(Double.self, forKey: .finishedAt)) ?? nil
    }
}

/// A paragraph that failed the speech check (Whisper's word error rate above the threshold, after
/// the retry): its unit key ("s05.p004"), what went wrong when known, and its error rate.
public struct UnitIssue: Codable, Sendable, Equatable, Hashable {
    public var unit: String
    public var problem: String?
    public var wer: Double?

    public init(unit: String, problem: String? = nil, wer: Double? = nil) {
        self.unit = unit
        self.problem = problem
        self.wer = wer
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unit = (try? c.decodeIfPresent(String.self, forKey: .unit)) ?? ""
        problem = (try? c.decodeIfPresent(String.self, forKey: .problem)) ?? nil
        wer = (try? c.decodeIfPresent(Double.self, forKey: .wer)) ?? nil
    }
}

/// What narration has cost so far: seconds Drama 3 spent generating and the words it read.
public struct JobStats: Codable, Sendable, Equatable {
    public var narrateS: Double
    public var narrateWords: Int

    public init(narrateS: Double, narrateWords: Int) {
        self.narrateS = narrateS
        self.narrateWords = narrateWords
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        narrateS = ((try? c.decodeIfPresent(Double.self, forKey: .narrateS)) ?? nil) ?? 0
        narrateWords = ((try? c.decodeIfPresent(Int.self, forKey: .narrateWords)) ?? nil) ?? 0
    }
}

public struct JobEvent: Codable, Sendable, Equatable {
    public var at: Double
    public var text: String
    public init(at: Double, text: String) {
        self.at = at
        self.text = text
    }
}

public struct OutputInfo: Codable, Sendable, Equatable {
    public var folder: String?
    public var m4b: String?
    public init(folder: String? = nil, m4b: String? = nil) {
        self.folder = folder
        self.m4b = m4b
    }
}

public struct JobSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: JobKind
    public var bookId: String?
    public var bookTitle: String?
    public var author: String?
    public var status: JobStatus
    public var pauseReason: PauseReason?
    public var message: String?
    public var phase: JobPhase?
    public var phases: [String: PhaseProgress]
    public var progress: Double
    public var current: String?
    public var etaS: Double?
    public var audioDoneS: Double?
    public var audioTotalS: Double?
    public var createdAt: Double
    public var startedAt: Double?
    public var finishedAt: Double?
    public var settings: StyleSettings?
    public var takeId: String?
    public var output: OutputInfo?
    public var chapters: [ChapterProgress]
    public var events: [JobEvent]
    /// Order within the render queue (render queue round).
    public var queuePos: Double?
    /// When `etaS` was computed (the time left is `etaS` minus the time since).
    public var etaAt: Double?
    public var stats: JobStats?
    /// The take a render was started from (nil: from none, or an older service).
    public var fromTake: JobTake?
    /// What the job was not told of its style: `settings` has the defaults there.
    public var unsaid: Set<StyleField>

    public init(id: String, kind: JobKind, bookId: String?, bookTitle: String?, author: String?, status: JobStatus,
                pauseReason: PauseReason? = nil, message: String? = nil, phase: JobPhase?, phases: [String: PhaseProgress],
                progress: Double, current: String? = nil, etaS: Double? = nil, audioDoneS: Double? = nil,
                audioTotalS: Double? = nil, createdAt: Double, startedAt: Double? = nil, finishedAt: Double? = nil,
                settings: StyleSettings? = nil, takeId: String? = nil, output: OutputInfo? = nil,
                chapters: [ChapterProgress] = [], events: [JobEvent] = [], queuePos: Double? = nil, etaAt: Double? = nil,
                stats: JobStats? = nil, fromTake: JobTake? = nil, unsaid: Set<StyleField> = []) {
        self.id = id
        self.kind = kind
        self.bookId = bookId
        self.bookTitle = bookTitle
        self.author = author
        self.status = status
        self.pauseReason = pauseReason
        self.message = message
        self.phase = phase
        self.phases = phases
        self.progress = progress
        self.current = current
        self.etaS = etaS
        self.audioDoneS = audioDoneS
        self.audioTotalS = audioTotalS
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.settings = settings
        self.takeId = takeId
        self.output = output
        self.chapters = chapters
        self.events = events
        self.queuePos = queuePos
        self.etaAt = etaAt
        self.stats = stats
        self.fromTake = fromTake
        self.unsaid = unsaid
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(JobKind.self, forKey: .kind) ?? .unknown
        bookId = try c.decodeIfPresent(String.self, forKey: .bookId)
        bookTitle = try c.decodeIfPresent(String.self, forKey: .bookTitle)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        status = try c.decodeIfPresent(JobStatus.self, forKey: .status) ?? .unknown
        pauseReason = try c.decodeIfPresent(PauseReason.self, forKey: .pauseReason)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        phase = try c.decodeIfPresent(JobPhase.self, forKey: .phase)
        phases = try c.decodeIfPresent([String: PhaseProgress].self, forKey: .phases) ?? [:]
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        current = try c.decodeIfPresent(String.self, forKey: .current)
        etaS = try c.decodeIfPresent(Double.self, forKey: .etaS)
        audioDoneS = try c.decodeIfPresent(Double.self, forKey: .audioDoneS)
        audioTotalS = try c.decodeIfPresent(Double.self, forKey: .audioTotalS)
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0
        startedAt = try c.decodeIfPresent(Double.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Double.self, forKey: .finishedAt)
        settings = try? c.decodeIfPresent(StyleSettings.self, forKey: .settings)
        takeId = try c.decodeIfPresent(String.self, forKey: .takeId)
        output = try c.decodeIfPresent(OutputInfo.self, forKey: .output)
        chapters = c.lenientList(ChapterProgress.self, forKey: .chapters)
        events = c.lenientList(JobEvent.self, forKey: .events)
        queuePos = (try? c.decodeIfPresent(Double.self, forKey: .queuePos)) ?? nil
        etaAt = (try? c.decodeIfPresent(Double.self, forKey: .etaAt)) ?? nil
        stats = (try? c.decodeIfPresent(JobStats.self, forKey: .stats)) ?? nil
        fromTake = (try? c.decodeIfPresent(JobTake.self, forKey: .fromTake)) ?? nil
        unsaid = StyleField.unsaid(in: c, .settings, said: .unsaid)
    }

    /// Phases in pipeline order (extract, enrich, narrate, package), unknown names last.
    public var orderedPhases: [NamedPhase] {
        phases.map { NamedPhase(name: $0.key, progress: $0.value) }.sorted { a, b in
            let ia = JobPhase.order.firstIndex(of: a.name) ?? Int.max
            let ib = JobPhase.order.firstIndex(of: b.name) ?? Int.max
            return ia == ib ? a.name < b.name : ia < ib
        }
    }

    /// Paused or waiting because Zotero/OpenReader is being used. With a message it was a voice's sample, not Zotero.
    public var isHeldForZotero: Bool {
        (status == .paused || status == .waiting) && pauseReason == .zotero && message == nil
    }

    /// The last chapter whose audio is finished (for "Play ch. N").
    public var lastFinishedChapter: ChapterProgress? { chapters.last { $0.status == .done } }

    /// Paragraphs of finished chapters that failed the speech check after the retry.
    public var failedUnits: Int { chapters.reduce(0) { $0 + $1.failedUnits } }

    /// The book's title, or what the job is when it has no book (calibration reports `""`).
    public var displayTitle: String {
        if let title = bookTitle, !title.isEmpty { return title }
        return kind.title
    }
}

/// The take a render was started from, as it is called now: its name, or "Take 4". No name: it is gone.
public struct JobTake: Codable, Sendable, Equatable {
    public var id: String
    public var name: String?

    public init(id: String, name: String?) {
        self.id = id
        self.name = name
    }
}

// MARK: - Settings (a take's or render's style)

/// A part of a style that a job may leave out (an older client's, or the `lectern` command's).
public enum StyleField: String, Codable, Sendable, CaseIterable {
    case voice, expressiveness, paragraphPause, sentencePause, readTitles, cueTypes

    /// The parts a job's or a chapter's settings don't say. One of ours that was encoded says them itself: its settings
    /// were written out whole.
    static func unsaid<Key>(in job: KeyedDecodingContainer<Key>, _ settings: Key, said: Key) -> Set<StyleField> {
        (try? job.decodeIfPresent(Set<StyleField>.self, forKey: said))
            ?? (try? job.nestedContainer(keyedBy: StyleSettings.CodingKeys.self, forKey: settings)).map(unsaid) ?? []
    }

    /// The parts these settings don't say, where `StyleSettings` puts its default.
    static func unsaid(in style: KeyedDecodingContainer<StyleSettings.CodingKeys>) -> Set<StyleField> {
        let advanced = try? style.nestedContainer(keyedBy: AdvancedSettings.CodingKeys.self, forKey: .advanced)
        func says<T: Decodable>(_ key: AdvancedSettings.CodingKeys, _ type: T.Type) -> Bool {
            (try? advanced?.decodeIfPresent(type, forKey: key)) != nil
        }
        let said: [StyleField: Bool] = [
            .voice: (try? style.decodeIfPresent(String.self, forKey: .voice)) != nil,
            .expressiveness: (try? style.decodeIfPresent(Int.self, forKey: .expressiveness)) != nil,
            .paragraphPause: says(.paragraphPauseS, Double.self),
            .sentencePause: says(.sentencePauseS, Double.self),
            .readTitles: says(.readTitles, Bool.self),
            .cueTypes: says(.allowedKinds, [String].self) || (try? advanced?.decodeNil(forKey: .allowedKinds)) == true,   // null: all
        ]
        return Set(allCases.filter { said[$0] != true })
    }
}

public struct StyleSettings: Codable, Sendable, Equatable, Hashable {
    public var voice: String
    public var expressiveness: Int
    public var direction: String
    public var advanced: AdvancedSettings

    enum CodingKeys: String, CodingKey { case voice, expressiveness, direction, advanced }

    public init(voice: String, expressiveness: Int, direction: String, advanced: AdvancedSettings) {
        self.voice = voice
        self.expressiveness = expressiveness
        self.direction = direction
        self.advanced = advanced
    }

    /// The service's default voice (`server.default_voice`), used when a job reports `"voice": null`.
    public static let defaultVoice = "drama3-narrator"

    public static func defaults(voice: String = defaultVoice) -> StyleSettings {
        StyleSettings(voice: voice, expressiveness: 35, direction: "", advanced: AdvancedSettings())
    }

    /// Lenient: jobs may report partial settings (`{"voice": …}` for calibration, nulls for takes).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        voice = (try? c.decodeIfPresent(String.self, forKey: .voice)) ?? Self.defaultVoice
        expressiveness = (try? c.decodeIfPresent(Int.self, forKey: .expressiveness)) ?? 0
        direction = (try? c.decodeIfPresent(String.self, forKey: .direction)) ?? ""
        advanced = (try? c.decodeIfPresent(AdvancedSettings.self, forKey: .advanced)) ?? AdvancedSettings()
    }

    public var level: ExpressivenessLevel { ExpressivenessLevel(expressiveness: expressiveness) }
}

public struct AdvancedSettings: Codable, Sendable, Equatable, Hashable {
    public static let defaultSentencePauseS = 0.6
    /// The sentence pause the service accepts (seconds).
    public static let sentencePauseRange: ClosedRange<Double> = 0...2

    public var paragraphPauseS: Double
    /// The pause between sentences where Drama 3's chunks join (existing silence counts toward
    /// it; never shortened). Round 2; older services ignore it.
    public var sentencePauseS: Double
    public var readTitles: Bool
    /// nil = every kind the palette allows at this level; otherwise a subset of "line", "point", "span".
    public var allowedKinds: [String]?

    enum CodingKeys: String, CodingKey { case paragraphPauseS, sentencePauseS, readTitles, allowedKinds }

    public init(paragraphPauseS: Double = 0.75, sentencePauseS: Double = AdvancedSettings.defaultSentencePauseS,
                readTitles: Bool = true, allowedKinds: [String]? = nil) {
        self.paragraphPauseS = paragraphPauseS
        self.sentencePauseS = sentencePauseS
        self.readTitles = readTitles
        self.allowedKinds = allowedKinds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paragraphPauseS = (try? c.decodeIfPresent(Double.self, forKey: .paragraphPauseS)) ?? 0.75
        sentencePauseS = (try? c.decodeIfPresent(Double.self, forKey: .sentencePauseS)) ?? Self.defaultSentencePauseS
        readTitles = (try? c.decodeIfPresent(Bool.self, forKey: .readTitles)) ?? true
        allowedKinds = try? c.decodeIfPresent([String].self, forKey: .allowedKinds)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(paragraphPauseS, forKey: .paragraphPauseS)
        try c.encode(sentencePauseS, forKey: .sentencePauseS)
        try c.encode(readTitles, forKey: .readTitles)
        try c.encode(allowedKinds, forKey: .allowedKinds)  // explicit null: "all kinds"
    }
}

public enum ExpressivenessLevel: String, LenientStringEnum, CaseIterable, Comparable {
    case monotone, natural, lively, theatrical
    public static var fallback: ExpressivenessLevel { .monotone }

    /// Timing-first (spec 2026-12-08-timing-first-expressiveness): Monotone 0–20, Natural 21–60,
    /// Slightly lively 61–100. Theatrical is off the slider; palettes still name it for the tone cues
    /// that are never offered.
    public init(expressiveness: Int) {
        switch expressiveness {
        case ..<21: self = .monotone
        case 21...60: self = .natural
        default: self = .lively
        }
    }

    /// The levels the Expressiveness slider spans, left to right.
    public static let onSlider: [ExpressivenessLevel] = [.monotone, .natural, .lively]

    public var title: String {
        switch self {
        case .lively: return "Slightly lively"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (a: ExpressivenessLevel, b: ExpressivenessLevel) -> Bool { a.rank < b.rank }
}

// MARK: - Books

public enum BookStatus: String, LenientStringEnum, CaseIterable {
    case new, tuning, rendering, done, unknown
    public static var fallback: BookStatus { .unknown }
    public var title: String { self == .unknown ? "" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum SectionKind: String, LenientStringEnum, CaseIterable {
    case chapter, front, back, appendix, other
    public static var fallback: SectionKind { .other }
}

public struct Book: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var author: String
    /// As the file is tagged, which is often wrong: `textLanguage` is what its text is in.
    public var language: String
    /// The language its voice should speak: Chinese when most of its text is, else English.
    public var textLanguage: VoiceLanguage
    public var source: String
    public var addedAt: Double
    public var hasCover: Bool
    public var status: BookStatus
    public var wordsIncluded: Int
    public var estAudioS: Double
    public var sections: [BookSection]
    public var output: OutputInfo
    /// Newest of: added, a take, a job created or finished (render queue round).
    public var updatedAt: Double?

    public init(id: String, title: String, author: String, language: String = "en", textLanguage: VoiceLanguage = .english,
                source: String = "epub", addedAt: Double = 0, hasCover: Bool = false, status: BookStatus = .new, wordsIncluded: Int = 0,
                estAudioS: Double = 0, sections: [BookSection] = [], output: OutputInfo = OutputInfo(),
                updatedAt: Double? = nil) {
        self.id = id
        self.title = title
        self.author = author
        self.language = language
        self.textLanguage = textLanguage
        self.source = source
        self.addedAt = addedAt
        self.hasCover = hasCover
        self.status = status
        self.wordsIncluded = wordsIncluded
        self.estAudioS = estAudioS
        self.sections = sections
        self.output = output
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        let textLanguage = (try? c.decodeIfPresent(VoiceLanguage.self, forKey: .textLanguage)) ?? .unknown
        // a service from before the Voices page doesn't say it: the tag is all there is
        self.textLanguage = textLanguage != .unknown ? textLanguage : VoiceLanguage(tag: language)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "epub"
        addedAt = try c.decodeIfPresent(Double.self, forKey: .addedAt) ?? 0
        hasCover = try c.decodeIfPresent(Bool.self, forKey: .hasCover) ?? false
        status = try c.decodeIfPresent(BookStatus.self, forKey: .status) ?? .new
        wordsIncluded = try c.decodeIfPresent(Int.self, forKey: .wordsIncluded) ?? 0
        estAudioS = try c.decodeIfPresent(Double.self, forKey: .estAudioS) ?? 0
        sections = try c.decodeIfPresent([BookSection].self, forKey: .sections) ?? []
        output = try c.decodeIfPresent(OutputInfo.self, forKey: .output) ?? OutputInfo()
        updatedAt = (try? c.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? nil
    }

    public var includedSections: [BookSection] { sections.filter(\.include) }
}

// MARK: - Library: reading status, tags, Apple Books (spec 2026-12-08-apple-books-discovery)

/// A library item's reading status. None ("No status") is `nil`, not a case.
public enum ReadingStatus: String, LenientStringEnum, CaseIterable {
    case toRead = "to_read", reading, finished, abandoned, unknown
    public static var fallback: ReadingStatus { .unknown }
    /// The statuses a person can choose, in reading order.
    public static let choices: [ReadingStatus] = [.toRead, .reading, .finished, .abandoned]
    public var title: String {
        switch self {
        case .toRead: return "To read"
        case .reading: return "Reading"
        case .finished: return "Finished"
        case .abandoned: return "Abandoned"
        case .unknown: return ""
        }
    }
}

/// Whether a listed Apple Books book can be opened now.
public enum Availability: String, LenientStringEnum, CaseIterable {
    case available, inIcloud = "in_icloud", protected, unreadable, missing, unknown
    public static var fallback: Availability { .unknown }
    /// The note a row shows; nil when there is nothing to say.
    public var note: String? {
        switch self {
        case .inIcloud: return "In iCloud"
        case .protected: return "Protected"
        case .missing: return "No longer in Apple Books"
        case .unreadable: return "Can't be read"
        case .available, .unknown: return nil
        }
    }
}

/// One row of the library: a book in the Studio (`kind == "book"`) or a book listed from Apple Books
/// that hasn't been opened yet (`kind == "discovered"`, keyed by its entry id `d_…`).
public struct LibraryItem: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var key: String
    public var kind: String
    public var bookId: String?
    /// The entry's name in the Apple Books folder (listed items only).
    public var name: String?
    public var title: String
    public var author: String?
    public var hasCover: Bool
    public var coverUrl: String?
    public var status: ReadingStatus?
    public var tags: [String]
    public var autoDiscovered: Bool
    /// `opened` (Lectern imported it from Apple Books), `matched` (imported by hand, also in Apple Books), nil.
    public var link: String?
    public var availability: Availability?
    public var addedAt: Double?
    public var firstSeen: Double?
    public var lastOpenedAt: Double?
    /// When the Studio's record of status and tags last changed (nil: never, or an older Studio).
    public var updatedAt: Double?
    /// Set on an answer to a change that was not applied because the Studio's record is newer.
    public var stale: Bool
    public var renderStatus: BookStatus?

    public var id: String { key }
    /// Listed from Apple Books and not opened yet: opening it imports it first.
    public var isListed: Bool { kind == "discovered" }

    public init(key: String, kind: String = "book", bookId: String? = nil, name: String? = nil, title: String,
                author: String? = nil, hasCover: Bool = false, coverUrl: String? = nil, status: ReadingStatus? = nil,
                tags: [String] = [], autoDiscovered: Bool = false, link: String? = nil,
                availability: Availability? = nil, addedAt: Double? = nil, firstSeen: Double? = nil,
                lastOpenedAt: Double? = nil, updatedAt: Double? = nil, stale: Bool = false,
                renderStatus: BookStatus? = nil) {
        self.key = key
        self.kind = kind
        self.bookId = bookId ?? (kind == "book" ? key : nil)
        self.name = name
        self.title = title
        self.author = author
        self.hasCover = hasCover
        self.coverUrl = coverUrl
        self.status = status
        self.tags = tags
        self.autoDiscovered = autoDiscovered
        self.link = link
        self.availability = availability
        self.addedAt = addedAt
        self.firstSeen = firstSeen
        self.lastOpenedAt = lastOpenedAt
        self.updatedAt = updatedAt
        self.stale = stale
        self.renderStatus = renderStatus
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        kind = ((try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil) ?? "book"
        bookId = (try? c.decodeIfPresent(String.self, forKey: .bookId)) ?? nil
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        title = ((try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil) ?? "Untitled"
        author = (try? c.decodeIfPresent(String.self, forKey: .author)) ?? nil
        hasCover = ((try? c.decodeIfPresent(Bool.self, forKey: .hasCover)) ?? nil) ?? false
        coverUrl = (try? c.decodeIfPresent(String.self, forKey: .coverUrl)) ?? nil
        status = (try? c.decodeIfPresent(ReadingStatus.self, forKey: .status)) ?? nil
        tags = c.lenientList(String.self, forKey: .tags)
        autoDiscovered = ((try? c.decodeIfPresent(Bool.self, forKey: .autoDiscovered)) ?? nil) ?? (kind == "discovered")
        link = (try? c.decodeIfPresent(String.self, forKey: .link)) ?? nil
        availability = (try? c.decodeIfPresent(Availability.self, forKey: .availability)) ?? nil
        addedAt = (try? c.decodeIfPresent(Double.self, forKey: .addedAt)) ?? nil
        firstSeen = (try? c.decodeIfPresent(Double.self, forKey: .firstSeen)) ?? nil
        lastOpenedAt = (try? c.decodeIfPresent(Double.self, forKey: .lastOpenedAt)) ?? nil
        updatedAt = (try? c.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? nil
        stale = ((try? c.decodeIfPresent(Bool.self, forKey: .stale)) ?? nil) ?? false
        renderStatus = (try? c.decodeIfPresent(BookStatus.self, forKey: .renderStatus)) ?? nil
    }
}

/// Why the last scan of the Apple Books folder failed (`not_found`, `not_allowed`, `unreadable`).
public struct ScanError: Codable, Sendable, Equatable, Hashable {
    public var code: String
    public var message: String
    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// `GET /studio/library`: every library item plus the state of Apple Books discovery.
public struct LibraryInfo: Codable, Sendable, Equatable {
    public var scannedAt: Double?
    public var scanError: ScanError?
    public var discoverEnabled: Bool
    /// Listed Apple Books entries (not counting removed ones).
    public var entries: Int
    /// Entries removed from the library ("Show Again" brings them back).
    public var removed: Int
    public var tags: [String]
    public var items: [LibraryItem]

    public init(scannedAt: Double? = nil, scanError: ScanError? = nil, discoverEnabled: Bool = false, entries: Int = 0,
                removed: Int = 0, tags: [String] = [], items: [LibraryItem] = []) {
        self.scannedAt = scannedAt
        self.scanError = scanError
        self.discoverEnabled = discoverEnabled
        self.entries = entries
        self.removed = removed
        self.tags = tags
        self.items = items
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scannedAt = (try? c.decodeIfPresent(Double.self, forKey: .scannedAt)) ?? nil
        scanError = (try? c.decodeIfPresent(ScanError.self, forKey: .scanError)) ?? nil
        discoverEnabled = ((try? c.decodeIfPresent(Bool.self, forKey: .discoverEnabled)) ?? nil) ?? false
        entries = ((try? c.decodeIfPresent(Int.self, forKey: .entries)) ?? nil) ?? 0
        removed = ((try? c.decodeIfPresent(Int.self, forKey: .removed)) ?? nil) ?? 0
        tags = c.lenientList(String.self, forKey: .tags)
        items = c.lenientList(LibraryItem.self, forKey: .items)
    }
}

extension LibraryInfo {
    /// How often the Library page asks for the library again: every 5 s while a listed book is in iCloud (the service
    /// notices one coming down within seconds, by any route: Books itself included), else when its copy is a minute
    /// old, looked at every 30 s. An imported book whose Apple Books copy is in iCloud doesn't count: it is here.
    public static func refreshPace(_ info: LibraryInfo?) -> (maxAge: Double, every: Double) {
        guard let info, info.items.contains(where: { $0.isListed && $0.availability == .inIcloud })
        else { return (maxAge: 60, every: 30) }
        return (maxAge: 5, every: 5)
    }
}

/// The newest rendered chapter file of a section that still exists (round 2), with how it went
/// and the style it was read in (render queue round).
public struct RenderedChapter: Codable, Sendable, Equatable, Hashable {
    public var file: String
    public var durationS: Double
    public var finishedAt: Double
    public var jobId: String?
    /// Paragraphs that failed the speech check after the retry (0 = clean).
    public var failedUnits: Int
    public var wer: Double?
    public var issues: [UnitIssue]
    /// The style it was rendered with.
    public var settings: StyleSettings?
    /// The take whose style it used (nil: a custom style).
    public var fromTake: String?
    /// What its file doesn't say of its style: `settings` has the defaults there.
    public var unsaid: Set<StyleField> = []

    public init(file: String, durationS: Double, finishedAt: Double, jobId: String? = nil, failedUnits: Int = 0,
                wer: Double? = nil, issues: [UnitIssue] = [], settings: StyleSettings? = nil, fromTake: String? = nil) {
        self.file = file
        self.durationS = durationS
        self.finishedAt = finishedAt
        self.jobId = jobId
        self.failedUnits = failedUnits
        self.wer = wer
        self.issues = issues
        self.settings = settings
        self.fromTake = fromTake
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decode(String.self, forKey: .file)
        durationS = (try? c.decodeIfPresent(Double.self, forKey: .durationS)) ?? 0
        finishedAt = (try? c.decodeIfPresent(Double.self, forKey: .finishedAt)) ?? 0
        jobId = (try? c.decodeIfPresent(String.self, forKey: .jobId)) ?? nil
        failedUnits = ((try? c.decodeIfPresent(Int.self, forKey: .failedUnits)) ?? nil) ?? 0
        wer = (try? c.decodeIfPresent(Double.self, forKey: .wer)) ?? nil
        issues = c.lenientList(UnitIssue.self, forKey: .issues)
        settings = (try? c.decodeIfPresent(StyleSettings.self, forKey: .settings)) ?? nil
        fromTake = (try? c.decodeIfPresent(String.self, forKey: .fromTake)) ?? nil
        unsaid = StyleField.unsaid(in: c, .settings, said: .unsaid)
    }
}

public enum SectionRenderKind: String, LenientStringEnum, CaseIterable {
    /// Being narrated now.
    case rendering
    /// Waiting in the queue, or later in the running job.
    case queued
    case paused
    /// Its last render failed before this chapter was finished.
    case failed
    /// It was rendered, but its newest chapter file is gone (deleted or moved).
    case missing
    case unknown
    public static var fallback: SectionRenderKind { .unknown }
}

/// The newest unfinished render that includes a section (render queue round).
public struct SectionRenderState: Codable, Sendable, Equatable, Hashable {
    public var state: SectionRenderKind
    public var jobId: String?
    /// 0…1
    public var progress: Double
    /// The job's place in the queue (1 = running or next).
    public var position: Int?
    public var message: String?

    public init(state: SectionRenderKind, jobId: String?, progress: Double = 0, position: Int? = nil, message: String? = nil) {
        self.state = state
        self.jobId = jobId
        self.progress = progress
        self.position = position
        self.message = message
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(SectionRenderKind.self, forKey: .state)
        jobId = (try? c.decodeIfPresent(String.self, forKey: .jobId)) ?? nil
        progress = ((try? c.decodeIfPresent(Double.self, forKey: .progress)) ?? nil) ?? 0
        position = (try? c.decodeIfPresent(Int.self, forKey: .position)) ?? nil
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? nil
    }
}

public struct BookSection: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var index: Int
    public var label: String
    public var title: String
    public var kind: SectionKind
    public var include: Bool
    public var reason: String?
    public var words: Int
    public var estAudioS: Double
    /// Its newest chapter file, when one has been rendered and still exists.
    public var rendered: RenderedChapter?
    /// The newest unfinished render that includes it (nil: none).
    public var renderState: SectionRenderState?

    enum CodingKeys: String, CodingKey { case id, index, label, title, kind, include, reason, words, estAudioS, rendered, renderState }

    public init(id: String, index: Int, label: String, title: String, kind: SectionKind, include: Bool,
                reason: String? = nil, words: Int, estAudioS: Double, rendered: RenderedChapter? = nil,
                renderState: SectionRenderState? = nil) {
        self.id = id
        self.index = index
        self.label = label
        self.title = title
        self.kind = kind
        self.include = include
        self.reason = reason
        self.words = words
        self.estAudioS = estAudioS
        self.rendered = rendered
        self.renderState = renderState
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        index = try c.decode(Int.self, forKey: .index)
        label = try c.decode(String.self, forKey: .label)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decode(SectionKind.self, forKey: .kind)
        include = try c.decode(Bool.self, forKey: .include)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        words = try c.decode(Int.self, forKey: .words)
        estAudioS = try c.decode(Double.self, forKey: .estAudioS)
        rendered = (try? c.decodeIfPresent(RenderedChapter.self, forKey: .rendered)) ?? nil
        renderState = (try? c.decodeIfPresent(SectionRenderState.self, forKey: .renderState)) ?? nil
    }

    /// "1 · The Approach to the Valley", "Appendix A · Legislation", "Project Gutenberg header".
    public var displayTitle: String {
        let label = self.label.trimmingCharacters(in: .whitespaces)
        if label.isEmpty || label == title { return title }
        if kind == .chapter, label.lowercased().hasPrefix("chapter ") {
            return "\(label.dropFirst("chapter ".count)) · \(title)"
        }
        return "\(label) · \(title)"
    }

    /// "Ch. 3 · Snow-Storms" (used for passages and the player).
    public var shortTitle: String {
        let label = self.label.trimmingCharacters(in: .whitespaces)
        if kind == .chapter, label.lowercased().hasPrefix("chapter ") {
            return "Ch. \(label.dropFirst("chapter ".count)) · \(title)"
        }
        return displayTitle
    }
}

public enum ParagraphKind: String, LenientStringEnum, CaseIterable {
    case text, heading, subheading
    public static var fallback: ParagraphKind { .text }
}

/// A piece of a paragraph's text: Unicode scalar offsets [start, end) (Python `str` indices), sent
/// as `[start, end]`.
public struct TextSpan: Codable, Sendable, Equatable, Hashable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        start = try c.decode(Int.self)
        end = try c.decode(Int.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(start)
        try c.encode(end)
    }
}

public struct SectionParagraph: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: ParagraphKind
    public var text: String
    /// Its sentences (passage picker round): what a passage's sentence bounds index, the same
    /// spans a take's or a chapter's segments time. A heading is one sentence; from a service that
    /// doesn't send them, every paragraph is.
    public var sentences: [TextSpan]

    enum CodingKeys: String, CodingKey { case id, kind, text, sentences }

    public init(id: String, kind: ParagraphKind, text: String, sentences: [TextSpan]? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.sentences = sentences ?? Self.whole(text)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(ParagraphKind.self, forKey: .kind) ?? .text
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        let n = text.unicodeScalars.count
        let list = c.lenientList(TextSpan.self, forKey: .sentences).filter { 0 <= $0.start && $0.start < $0.end && $0.end <= n }
        sentences = list.isEmpty ? Self.whole(text) : list
    }

    /// One sentence covering the text (none for an empty paragraph).
    static func whole(_ text: String) -> [TextSpan] {
        let n = text.unicodeScalars.count
        return n > 0 ? [TextSpan(start: 0, end: n)] : []
    }

    /// The text of sentence `i` ("" outside the paragraph).
    public func sentenceText(_ i: Int) -> String {
        guard sentences.indices.contains(i) else { return "" }
        return ScalarOffsets.substring(text, sentences[i].start, sentences[i].end)
    }
}

public struct SectionText: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var paragraphs: [SectionParagraph]
    public init(id: String, title: String, paragraphs: [SectionParagraph]) {
        self.id = id
        self.title = title
        self.paragraphs = paragraphs
    }
}

// MARK: - Takes

public struct Passage: Codable, Sendable, Equatable, Hashable {
    public var sectionId: String
    /// Paragraph indices, end exclusive.
    public var start: Int
    public var end: Int
    /// The first paragraph's sentence the passage starts at (0: the paragraph's start) and the last
    /// paragraph's sentence it stops before (nil: the paragraph's end) — passage picker round.
    /// Indices into the section text's `sentences`; old passages have neither (whole paragraphs).
    public var startSentence: Int
    public var endSentence: Int?
    public var title: String
    public var words: Int

    enum CodingKeys: String, CodingKey { case sectionId, start, end, startSentence, endSentence, title, words }

    public init(sectionId: String, start: Int, end: Int, startSentence: Int = 0, endSentence: Int? = nil, title: String,
                words: Int) {
        self.sectionId = sectionId
        self.start = start
        self.end = end
        self.startSentence = startSentence
        self.endSentence = endSentence
        self.title = title
        self.words = words
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sectionId = try c.decode(String.self, forKey: .sectionId)
        start = try c.decode(Int.self, forKey: .start)
        end = try c.decode(Int.self, forKey: .end)
        startSentence = max(0, ((try? c.decodeIfPresent(Int.self, forKey: .startSentence)) ?? nil) ?? 0)
        endSentence = (try? c.decodeIfPresent(Int.self, forKey: .endSentence)) ?? nil
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        words = try c.decodeIfPresent(Int.self, forKey: .words) ?? 0
    }

    /// Whole paragraphs (no sentence bounds).
    public var isWholeParagraphs: Bool { startSentence == 0 && endSentence == nil }

    /// "Ch. 3 · A Ride on an Avalanche · ¶ 1 · 468 words"
    public var chipText: String { "\(title) · \(rangeText)" }

    /// "¶ 1 · 468 words", "¶ 2–5 · 468 words" (whole paragraphs); "¶ 3 · sentences 2–3 · 41 words"
    /// inside one paragraph; "¶ 3.2–5.1 · 212 words" across paragraphs, where "3.2" is paragraph 3
    /// from its sentence 2 and "5.1" paragraph 5 up to its sentence 1 (a whole end has no ".n").
    public var rangeText: String {
        let count = "\(Format.count(words)) words"
        let first = start + 1, last = max(first, end)
        if isWholeParagraphs {
            return "\(first == last ? "¶ \(first)" : "¶ \(first)–\(last)") · \(count)"
        }
        if first == last {
            guard let endSentence else { return "¶ \(first) · from sentence \(startSentence + 1) · \(count)" }
            let sentences = endSentence - startSentence <= 1 ? "sentence \(startSentence + 1)"
                                                            : "sentences \(startSentence + 1)–\(endSentence)"
            return "¶ \(first) · \(sentences) · \(count)"
        }
        let from = startSentence > 0 ? "\(first).\(startSentence + 1)" : "\(first)"
        let to = endSentence.map { "\(last).\($0)" } ?? "\(last)"
        return "¶ \(from)–\(to) · \(count)"
    }
}

public enum CueKind: String, LenientStringEnum, CaseIterable {
    case line, point, span, unknown
    public static var fallback: CueKind { .unknown }
}

/// A cue over the unchanged paragraph text. Offsets are Unicode scalar offsets (Python `str`
/// indices). line: start = end = sentence start; point: insertion offset; span: [start, end).
public struct CueMark: Codable, Sendable, Equatable, Hashable {
    public var kind: CueKind
    public var name: String
    public var start: Int
    public var end: Int
    public init(kind: CueKind, name: String, start: Int, end: Int) {
        self.kind = kind
        self.name = name
        self.start = start
        self.end = end
    }
}

/// A word or sentence of a take segment and when it is heard. `start`/`end` are Unicode scalar
/// offsets (Python `str` indices, end exclusive) into the segment's text, like `CueMark`;
/// `t0`/`t1` are seconds in the take audio, on the same clock as the segment's `startS`/`endS`.
public struct TextTiming: Codable, Sendable, Equatable, Hashable {
    public var start: Int
    public var end: Int
    public var t0: Double
    public var t1: Double

    public init(start: Int, end: Int, t0: Double, t1: Double) {
        self.start = start
        self.end = end
        self.t0 = t0
        self.t1 = t1
    }

    /// Start times that never go backwards (a stray aligner time is raised to the one before it)
    /// and `t1 ≥ t0`, so lookups can binary-search on `t0`. Text order is kept.
    public static func monotonic(_ timings: [TextTiming]) -> [TextTiming] {
        var out = timings
        var floor = -Double.infinity
        for i in out.indices {
            out[i].t0 = max(out[i].t0, floor)
            floor = out[i].t0
            if !(out[i].t1 >= out[i].t0) { out[i].t1 = out[i].t0 }
        }
        return out
    }
}

public struct TakeSegment: Codable, Sendable, Equatable {
    public var paragraphId: String
    public var startS: Double
    public var endS: Double
    public var text: String
    public var cues: [CueMark]
    /// Sent by the service (not in the plan's example): headings are read too.
    public var kind: ParagraphKind?
    /// Every word of `text` in order, timed by the forced aligner (round 2). Empty for takes that
    /// have no word timings (made before round 2 and not backfilled, or the aligner failed).
    public var words: [TextTiming]
    /// The paragraph's sentences (round 2); empty when unknown.
    public var sentences: [TextTiming]

    enum CodingKeys: String, CodingKey { case paragraphId, startS, endS, text, cues, kind, words, sentences }

    public init(paragraphId: String, startS: Double, endS: Double, text: String, cues: [CueMark], kind: ParagraphKind? = nil,
                words: [TextTiming] = [], sentences: [TextTiming] = []) {
        self.paragraphId = paragraphId
        self.startS = startS
        self.endS = endS
        self.text = text
        self.cues = cues
        self.kind = kind
        self.words = TextTiming.monotonic(words)
        self.sentences = TextTiming.monotonic(sentences)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paragraphId = try c.decode(String.self, forKey: .paragraphId)
        startS = try c.decode(Double.self, forKey: .startS)
        endS = try c.decode(Double.self, forKey: .endS)
        text = try c.decode(String.self, forKey: .text)
        cues = try c.decodeIfPresent([CueMark].self, forKey: .cues) ?? []
        kind = try? c.decodeIfPresent(ParagraphKind.self, forKey: .kind)
        words = TextTiming.monotonic(c.lenientList(TextTiming.self, forKey: .words))
        sentences = TextTiming.monotonic(c.lenientList(TextTiming.self, forKey: .sentences))
    }
}

public struct TakeChecks: Codable, Sendable, Equatable {
    public var fidelityOk: Bool
    public var cues: Int
    public var cuesPer1000: Double
    public var wer: Double?
    public var droppedEdits: Int
    public var failedUnits: Int
    public init(fidelityOk: Bool, cues: Int, cuesPer1000: Double, wer: Double?, droppedEdits: Int, failedUnits: Int) {
        self.fidelityOk = fidelityOk
        self.cues = cues
        self.cuesPer1000 = cuesPer1000
        self.wer = wer
        self.droppedEdits = droppedEdits
        self.failedUnits = failedUnits
    }
}

public struct Take: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var bookId: String
    public var number: Int
    public var createdAt: Double
    public var status: String
    public var favorite: Bool
    public var settings: StyleSettings
    public var passage: Passage
    public var durationS: Double?
    public var audioUrl: String?
    public var segments: [TakeSegment]
    public var checks: TakeChecks?
    /// A label you gave the take (round 2); nil = "Take N".
    public var name: String?

    public init(id: String, bookId: String, number: Int, createdAt: Double, status: String, favorite: Bool,
                settings: StyleSettings, passage: Passage, durationS: Double?, audioUrl: String?,
                segments: [TakeSegment], checks: TakeChecks?, name: String? = nil) {
        self.id = id
        self.bookId = bookId
        self.number = number
        self.createdAt = createdAt
        self.status = status
        self.favorite = favorite
        self.settings = settings
        self.passage = passage
        self.durationS = durationS
        self.audioUrl = audioUrl
        self.segments = segments
        self.checks = checks
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        bookId = try c.decodeIfPresent(String.self, forKey: .bookId) ?? ""
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? 0
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        settings = try c.decode(StyleSettings.self, forKey: .settings)
        passage = try c.decode(Passage.self, forKey: .passage)
        durationS = try c.decodeIfPresent(Double.self, forKey: .durationS)
        audioUrl = try c.decodeIfPresent(String.self, forKey: .audioUrl)
        segments = try c.decodeIfPresent([TakeSegment].self, forKey: .segments) ?? []
        // Unfinished takes report `"checks": {}`.
        checks = (try? c.decodeIfPresent(TakeChecks.self, forKey: .checks)) ?? nil
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
    }

    public var isPlayable: Bool { audioUrl != nil && status == "done" }

    /// The name you gave it, else "Take N".
    public var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Take \(number)" : trimmed
    }

    /// Whether you named it (the row then also shows "Take N").
    public var hasCustomName: Bool { displayName != "Take \(number)" }

    /// "Expr 55 · with direction"
    public var summary: String {
        var parts = ["Expr \(settings.expressiveness)"]
        if !settings.direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("with direction") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Reader

/// How finely a rendered chapter is timed (`GET …/sections/{sid}/reading`): every text unit has
/// word times, sentence times only, or only paragraph starts (each sentence's `t0`/`t1` are its
/// paragraph's start and end) until `POST …/align` has run.
public enum ReadingTiming: String, LenientStringEnum, CaseIterable {
    case words, sentences, paragraphs, unknown
    public static var fallback: ReadingTiming { .unknown }

    /// Worth asking the service to align (`.unknown` is a newer value: not ours to judge).
    public var canImprove: Bool { self == .paragraphs || self == .sentences }
}

/// The newest rendered file of a chapter: `file` is the local m4a path (the app plays it from
/// disk), `url` the service route for the same audio.
public struct ReadingAudio: Codable, Sendable, Equatable, Hashable {
    public var file: String
    public var url: String?
    public var durationS: Double
    /// The render that made it.
    public var jobId: String?

    public init(file: String, url: String? = nil, durationS: Double, jobId: String? = nil) {
        self.file = file
        self.url = url
        self.durationS = durationS
        self.jobId = jobId
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decode(String.self, forKey: .file)
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil
        durationS = ((try? c.decodeIfPresent(Double.self, forKey: .durationS)) ?? nil) ?? 0
        jobId = (try? c.decodeIfPresent(String.self, forKey: .jobId)) ?? nil
    }

    /// The same render of the chapter: the same job and the same length (a repackage keeps the job but changes the
    /// length and the timings).
    public func isSameRender(as other: ReadingAudio) -> Bool {
        jobId == other.jobId && durationS == other.durationS
    }
}

/// A chapter as the Read page plays it (reader round): the segments of its newest rendered file
/// (same shape as a take's, times on that file's clock), or `rendered: false` with no audio and
/// no segments (the page then shows the section's text).
public struct SectionReading: Codable, Sendable, Equatable {
    public var sectionId: String
    public var rendered: Bool
    public var audio: ReadingAudio?
    public var timing: ReadingTiming
    /// An align job for this chapter is queued or running.
    public var aligning: Bool
    public var segments: [TakeSegment]

    public init(sectionId: String, rendered: Bool, audio: ReadingAudio?, timing: ReadingTiming, aligning: Bool = false,
                segments: [TakeSegment]) {
        self.sectionId = sectionId
        self.rendered = rendered
        self.audio = audio
        self.timing = timing
        self.aligning = aligning
        self.segments = segments
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sectionId = ((try? c.decodeIfPresent(String.self, forKey: .sectionId)) ?? nil) ?? ""
        audio = (try? c.decodeIfPresent(ReadingAudio.self, forKey: .audio)) ?? nil
        rendered = ((try? c.decodeIfPresent(Bool.self, forKey: .rendered)) ?? nil) ?? (audio != nil)
        segments = c.lenientList(TakeSegment.self, forKey: .segments)
        // Missing: words when every segment has them, else paragraphs.
        timing = ((try? c.decodeIfPresent(ReadingTiming.self, forKey: .timing)) ?? nil)
            ?? (!segments.isEmpty && segments.allSatisfy { !$0.words.isEmpty } ? .words : .paragraphs)
        aligning = ((try? c.decodeIfPresent(Bool.self, forKey: .aligning)) ?? nil) ?? false
    }

    /// There is audio to play and text timed on it.
    public var isPlayable: Bool { rendered && audio != nil && !segments.isEmpty }

    /// Ask the service to time its words (rendered, coarser than words, no align job yet).
    public var needsAlignment: Bool { isPlayable && timing.canImprove && !aligning }
}

// MARK: - Palette

public struct PaletteEntry: Codable, Sendable, Equatable {
    public var name: String
    /// The lowest Expressiveness level that may use this cue.
    public var minLevel: ExpressivenessLevel
    public init(name: String, minLevel: ExpressivenessLevel = .monotone) {
        self.name = name
        self.minLevel = minLevel
    }

    /// Accepts `"pause"` or `{"name": "pause", "min_level": "monotone"}`.
    public init(from decoder: any Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.init(name: name)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name),
                  minLevel: try c.decodeIfPresent(ExpressivenessLevel.self, forKey: .minLevel) ?? .monotone)
    }
}

public struct PaletteLine: Codable, Sendable, Equatable {
    public var freeForm: Bool
    public var minLevel: ExpressivenessLevel
    public var examples: [String]
    public init(freeForm: Bool, minLevel: ExpressivenessLevel = .natural, examples: [String] = []) {
        self.freeForm = freeForm
        self.minLevel = minLevel
        self.examples = examples
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        freeForm = try c.decodeIfPresent(Bool.self, forKey: .freeForm) ?? false
        minLevel = try c.decodeIfPresent(ExpressivenessLevel.self, forKey: .minLevel) ?? .natural
        examples = try c.decodeIfPresent([String].self, forKey: .examples) ?? []
    }
}

public struct AllowedCues: Sendable, Equatable {
    public var point: [String]
    public var span: [String]
    public var line: Bool
}

public struct Palette: Codable, Sendable, Equatable {
    public var version: Int
    public var calibrated: Bool
    public var point: [PaletteEntry]
    public var span: [PaletteEntry]
    public var line: PaletteLine

    enum CodingKeys: String, CodingKey { case version, calibrated, point, span, line, pointLevels, spanLevels }

    public init(version: Int, calibrated: Bool, point: [PaletteEntry], span: [PaletteEntry], line: PaletteLine) {
        self.version = version
        self.calibrated = calibrated
        self.point = point
        self.span = span
        self.line = line
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        calibrated = try c.decodeIfPresent(Bool.self, forKey: .calibrated) ?? false
        point = try Self.entries(c, .point, levels: .pointLevels)
        span = try Self.entries(c, .span, levels: .spanLevels)
        line = try c.decodeIfPresent(PaletteLine.self, forKey: .line) ?? PaletteLine(freeForm: false)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(calibrated, forKey: .calibrated)
        try c.encode(point, forKey: .point)
        try c.encode(span, forKey: .span)
        try c.encode(line, forKey: .line)
    }

    /// The palette may come as a list (names or objects) or as a `{name: min_level}` map; levels may
    /// also come separately in `point_levels` / `span_levels` (what the service sends).
    private static func entries(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys,
                                levels levelsKey: CodingKeys) throws -> [PaletteEntry] {
        var entries: [PaletteEntry] = []
        if let list = try? c.decodeIfPresent([PaletteEntry].self, forKey: key) {
            entries = list
        } else if let map = try? c.decodeIfPresent([String: ExpressivenessLevel].self, forKey: key) {
            entries = map.map { PaletteEntry(name: $0.key, minLevel: $0.value) }
                .sorted { $0.minLevel == $1.minLevel ? $0.name < $1.name : $0.minLevel < $1.minLevel }
        }
        if let levels = (try? c.decodeIfPresent([String: ExpressivenessLevel].self, forKey: levelsKey)) ?? nil {
            for i in entries.indices { if let level = levels[entries[i].name] { entries[i].minLevel = level } }
        }
        return entries
    }

    public func allowed(at level: ExpressivenessLevel) -> AllowedCues {
        AllowedCues(point: point.filter { $0.minLevel <= level }.map(\.name),
                    span: span.filter { $0.minLevel <= level }.map(\.name),
                    line: line.freeForm && line.minLevel <= level)
    }

    /// Caption under the Expressiveness slider: the cues this position allows, what further right adds, and
    /// (when no position offers tone lines) that only the timing changes, e.g. "Pause. Further right adds long
    /// pause and slow. Timing only: the tone of voice is left alone."
    public func caption(for level: ExpressivenessLevel) -> String {
        let allowed = allowed(at: level)
        var yes = allowed.point + allowed.span
        if allowed.line { yes.append("tone-of-voice lines") }
        if yes.isEmpty { return "A flat read: no cues at all." }
        let top = self.allowed(at: ExpressivenessLevel.onSlider.last ?? level)
        var later = (top.point + top.span).filter { !yes.contains($0) }
        if top.line && !allowed.line { later.append("tone-of-voice lines") }
        var text = Self.list(yes, conjunction: "and").capitalizedFirst + "."
        if !later.isEmpty { text += " Further right adds " + Self.list(later, conjunction: "and") + "." }
        if !top.line { text += " Timing only: the tone of voice is left alone." }
        return text
    }

    /// The cue-type switches worth showing under Details: only kinds some slider position can use, named
    /// for what they hold (timing-first: "Pauses" and "Pace"; no "Tone lines" when no position offers them).
    public var cueTypeChoices: [CueTypeChoice] {
        let top = allowed(at: ExpressivenessLevel.onSlider.last ?? .lively)
        var out: [CueTypeChoice] = []
        if top.line {
            out.append(CueTypeChoice(kind: "line", title: "Tone lines", help: "A style for a whole sentence, e.g. “with quiet wonder”"))
        }
        if !top.point.isEmpty {
            let pausesOnly = top.point.allSatisfy { $0.contains("pause") }
            out.append(CueTypeChoice(kind: "point", title: pausesOnly ? "Pauses" : "Pauses and vocal events",
                                     help: Self.list(top.point, conjunction: "and").capitalizedFirst))
        }
        if !top.span.isEmpty {
            let paceOnly = top.span.allSatisfy { ["slow", "fast"].contains($0) }
            out.append(CueTypeChoice(kind: "span", title: paceOnly ? "Pace" : "Emphasis and pace",
                                     help: Self.list(top.span, conjunction: "and").capitalizedFirst))
        }
        return out
    }

    static func list(_ items: [String], conjunction: String) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " \(conjunction) " + items.last!
        }
    }
}

/// One pill under Details → Cue types: a kind of cue the LLM may use ("line", "point" or "span").
public struct CueTypeChoice: Equatable, Sendable, Identifiable {
    public var kind: String
    public var title: String
    public var help: String
    public var id: String { kind }
    public init(kind: String, title: String, help: String) {
        self.kind = kind
        self.title = title
        self.help = help
    }
    /// Before the palette has loaded: the timing-first kinds.
    public static let timingDefaults = [CueTypeChoice(kind: "point", title: "Pauses", help: "Pause and long pause"),
                                        CueTypeChoice(kind: "span", title: "Pace", help: "Slow")]
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Studio settings, voices, wrappers

public struct StudioPrefs: Codable, Sendable, Equatable {
    public static let defaultAppleBooksDir = "~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents"
    /// Settings only the Studio itself changes (the service refuses them from another Mac with `local_only`): from there
    /// the app never sends them, and their rows only show them. Its folders, and whether other Macs may browse them.
    public static let localOnlyKeys = ["output_dir", "apple_books_dir", "remote_browse"]

    public var batchHoldoffS: Double
    public var enrichHoldoffS: Double
    public var outputDir: String
    public var asrCheck: Bool
    public var llmModel: String
    public var defaultVoice: String
    /// The voice of Chinese books ("": none was chosen, and they get `defaultVoice`; nil: a service from before it, which
    /// has one default for every language and refuses this one).
    public var defaultVoiceChinese: String?
    /// List the books in Apple Books' iCloud folder (read only; a listed book is imported when opened).
    public var discoverAppleBooks: Bool
    public var appleBooksDir: String
    public var discoverIntervalS: Double
    /// Browse on Studio: other Macs with the remote key may list and download the audiobooks folder (changed only on
    /// the Studio).
    public var remoteBrowse: Bool
    public init(batchHoldoffS: Double, enrichHoldoffS: Double, outputDir: String, asrCheck: Bool,
                llmModel: String, defaultVoice: String, discoverAppleBooks: Bool = true,
                appleBooksDir: String = StudioPrefs.defaultAppleBooksDir, discoverIntervalS: Double = 300,
                remoteBrowse: Bool = false, defaultVoiceChinese: String? = nil) {
        self.batchHoldoffS = batchHoldoffS
        self.enrichHoldoffS = enrichHoldoffS
        self.outputDir = outputDir
        self.asrCheck = asrCheck
        self.llmModel = llmModel
        self.defaultVoice = defaultVoice
        self.discoverAppleBooks = discoverAppleBooks
        self.appleBooksDir = appleBooksDir
        self.discoverIntervalS = discoverIntervalS
        self.remoteBrowse = remoteBrowse
        self.defaultVoiceChinese = defaultVoiceChinese
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        batchHoldoffS = try c.decode(Double.self, forKey: .batchHoldoffS)
        enrichHoldoffS = try c.decode(Double.self, forKey: .enrichHoldoffS)
        outputDir = try c.decode(String.self, forKey: .outputDir)
        asrCheck = try c.decode(Bool.self, forKey: .asrCheck)
        llmModel = try c.decode(String.self, forKey: .llmModel)
        defaultVoice = try c.decode(String.self, forKey: .defaultVoice)
        // a service from before Apple Books discovery has none of these
        discoverAppleBooks = ((try? c.decodeIfPresent(Bool.self, forKey: .discoverAppleBooks)) ?? nil) ?? true
        appleBooksDir = ((try? c.decodeIfPresent(String.self, forKey: .appleBooksDir)) ?? nil) ?? Self.defaultAppleBooksDir
        discoverIntervalS = ((try? c.decodeIfPresent(Double.self, forKey: .discoverIntervalS)) ?? nil) ?? 300
        // a service from before Browse on Studio has no switch: off
        remoteBrowse = ((try? c.decodeIfPresent(Bool.self, forKey: .remoteBrowse)) ?? nil) ?? false
        defaultVoiceChinese = (try? c.decodeIfPresent(String.self, forKey: .defaultVoiceChinese)) ?? nil
    }
}

// MARK: - Browse on Studio

/// What a Browse entry is; anything else a newer service sends reads as `unknown`.
public enum StudioFileKind: String, LenientStringEnum, CaseIterable {
    case folder, file, unknown
    public static var fallback: StudioFileKind { .unknown }
}

/// One entry of a Browse listing (`GET /studio/files`): a folder or a file in the Studio's audiobooks folder.
public struct StudioFile: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var name: String
    public var kind: StudioFileKind
    /// Bytes; nil for a folder.
    public var size: Int64?
    /// Last change, epoch seconds.
    public var mtime: Double?
    /// Names are unique within a folder.
    public var id: String { name }

    public init(name: String, kind: StudioFileKind, size: Int64? = nil, mtime: Double? = nil) {
        self.name = name
        self.kind = kind
        self.size = size
        self.mtime = mtime
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = ((try? c.decodeIfPresent(StudioFileKind.self, forKey: .kind)) ?? nil) ?? .unknown
        size = (try? c.decodeIfPresent(Int64.self, forKey: .size)) ?? nil
        mtime = (try? c.decodeIfPresent(Double.self, forKey: .mtime)) ?? nil
    }
}

/// A folder of the Studio's audiobooks folder as Browse lists it: its path relative to that folder ("" is the top)
/// and its entries (folders first).
public struct StudioFolder: Codable, Sendable, Equatable {
    public var path: String
    public var entries: [StudioFile]

    public init(path: String, entries: [StudioFile]) {
        self.path = path
        self.entries = entries
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = ((try? c.decodeIfPresent(String.self, forKey: .path)) ?? nil) ?? ""
        entries = c.lenientList(StudioFile.self, forKey: .entries)
    }
}

public struct Voice: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var model: String
    public init(id: String, name: String, model: String) {
        self.id = id
        self.name = name
        self.model = model
    }
}

public struct VoicesResponse: Codable, Sendable { public var voices: [Voice] }
public struct BooksResponse: Codable, Sendable { public var books: [Book] }
public struct TakesResponse: Codable, Sendable { public var takes: [Take] }
public struct JobsResponse: Codable, Sendable { public var jobs: [JobSummary] }
public struct PassagesResponse: Codable, Sendable { public var passages: [Passage] }

// MARK: - Render queue

/// An unfinished render (or calibration) in the queue: the job, its place, and the service's
/// estimates. The JSON is the job summary with these fields added.
public struct QueuedJob: Decodable, Sendable, Equatable, Identifiable {
    public var job: JobSummary
    /// 1 = running or next.
    public var position: Int
    public var words: Int
    public var estRemainingS: Double?
    public var estStartAt: Double?
    public var estFinishAt: Double?
    public var id: String { job.id }

    enum CodingKeys: String, CodingKey { case position, words, estRemainingS, estStartAt, estFinishAt }

    public init(job: JobSummary, position: Int, words: Int, estRemainingS: Double? = nil, estStartAt: Double? = nil,
                estFinishAt: Double? = nil) {
        self.job = job
        self.position = position
        self.words = words
        self.estRemainingS = estRemainingS
        self.estStartAt = estStartAt
        self.estFinishAt = estFinishAt
    }

    public init(from decoder: any Decoder) throws {
        job = try JobSummary(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = ((try? c.decodeIfPresent(Int.self, forKey: .position)) ?? nil) ?? 0
        words = ((try? c.decodeIfPresent(Int.self, forKey: .words)) ?? nil) ?? 0
        estRemainingS = (try? c.decodeIfPresent(Double.self, forKey: .estRemainingS)) ?? nil
        estStartAt = (try? c.decodeIfPresent(Double.self, forKey: .estStartAt)) ?? nil
        estFinishAt = (try? c.decodeIfPresent(Double.self, forKey: .estFinishAt)) ?? nil
    }
}

/// `GET /studio/queue`: unfinished render/calibrate jobs in the order they will run (the running
/// one first); `held` = the whole queue is paused.
public struct RenderQueue: Decodable, Sendable, Equatable {
    public var held: Bool
    /// Measured narration seconds per word (nil until measured).
    public var secondsPerWord: Double?
    /// The same for books in one language; a Chinese character counts as a word (empty: an older service).
    public var secondsPerWordIn: [VoiceLanguage: Double]
    /// When the last job is expected to finish (nil: empty or not estimated).
    public var estFinishAt: Double?
    public var jobs: [QueuedJob]

    enum CodingKeys: String, CodingKey { case held, secondsPerWord, secondsPerWordIn, estFinishAt, jobs }

    public init(held: Bool = false, secondsPerWord: Double? = nil, secondsPerWordIn: [VoiceLanguage: Double] = [:], estFinishAt: Double? = nil,
                jobs: [QueuedJob] = []) {
        self.held = held
        self.secondsPerWord = secondsPerWord
        self.secondsPerWordIn = secondsPerWordIn
        self.estFinishAt = estFinishAt
        self.jobs = jobs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        held = ((try? c.decodeIfPresent(Bool.self, forKey: .held)) ?? nil) ?? false
        secondsPerWord = (try? c.decodeIfPresent(Double.self, forKey: .secondsPerWord)) ?? nil
        let speeds = (try? c.decodeIfPresent([String: Double?].self, forKey: .secondsPerWordIn)) ?? nil
        secondsPerWordIn = (speeds ?? [:]).reduce(into: [:]) { known, speed in
            if let language = VoiceLanguage(rawValue: speed.key), let seconds = speed.value { known[language] = seconds }
        }
        estFinishAt = (try? c.decodeIfPresent(Double.self, forKey: .estFinishAt)) ?? nil
        let listed = c.lenientList(QueuedJob.self, forKey: .jobs)
        // Run order: by position when the service gives one (stable for the rest).
        jobs = listed.enumerated().sorted { a, b in
            let pa = a.element.position > 0 ? a.element.position : Int.max
            let pb = b.element.position > 0 ? b.element.position : Int.max
            return pa == pb ? a.offset < b.offset : pa < pb
        }.map(\.element)
    }

    public var isEmpty: Bool { jobs.isEmpty }
}

// MARK: - Legacy service (0.1) status

/// `/admin/status` of the service before the Studio existed. Only what the panel needs.
public struct LegacyAdminStatus: Codable, Sendable {
    public struct Loaded: Codable, Sendable {
        public var residentGb: Double
        public var idleS: Double?
        public var unloadsInS: Double?
        public var pinned: Bool?
    }
    public struct Memory: Codable, Sendable {
        public var systemTotalGb: Double?
        public var systemAvailableGb: Double?
        public var pressure: String?
    }
    public struct Policy: Codable, Sendable {
        public var idleUnloadS: Int?
        public var pinned: Bool?
    }
    public var workerAlive: Bool?
    public var busy: String?
    public var queueDepth: Int?
    public var loadedModels: [String: Loaded]?
    public var memory: Memory?
    public var policy: [String: Policy]?
    public var uptimeS: Double?
}

extension StudioStatus {
    public init(legacy s: LegacyAdminStatus) {
        let loaded = (s.loadedModels ?? [:]).sorted { $0.key < $1.key }.map {
            LoadedModel(key: $0.key, residentGb: $0.value.residentGb, idleS: $0.value.idleS ?? 0,
                        unloadsInS: $0.value.unloadsInS, pinned: $0.value.pinned ?? false)
        }
        let policy = s.policy?["drama3-bf16"] ?? s.policy?.sorted { $0.key < $1.key }.first?.value
        let drama3 = loaded.reduce(0) { $0 + $1.residentGb }
        self.init(
            service: ServiceInfo(up: s.workerAlive ?? true, uptimeS: s.uptimeS ?? 0, version: ServiceInfo.legacyVersion),
            models: ModelsInfo(loaded: loaded, busy: s.busy),
            memory: MemoryInfo(totalGb: s.memory?.systemTotalGb ?? 0, availableGb: s.memory?.systemAvailableGb ?? 0,
                               pressure: s.memory?.pressure ?? "normal", drama3Gb: drama3, llmGb: 0),
            llm: LLMInfo(model: "", identifier: "atts-enricher", loaded: false, reachable: false),
            zotero: ZoteroInfo(active: s.busy?.hasPrefix("synth:") ?? false, lastRequestSAgo: nil, queued: s.queueDepth ?? 0),
            policy: PolicyInfo(idleUnloadS: policy?.idleUnloadS ?? 0, pinned: policy?.pinned ?? false),
            job: nil)
    }
}
