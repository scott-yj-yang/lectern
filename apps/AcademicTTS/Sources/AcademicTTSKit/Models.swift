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

public struct StudioStatus: Codable, Sendable, Equatable {
    public var service: ServiceInfo
    public var models: ModelsInfo
    public var memory: MemoryInfo
    public var llm: LLMInfo
    public var zotero: ZoteroInfo
    public var policy: PolicyInfo
    public var job: JobSummary?

    public init(service: ServiceInfo, models: ModelsInfo, memory: MemoryInfo, llm: LLMInfo,
                zotero: ZoteroInfo, policy: PolicyInfo, job: JobSummary?) {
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
    case take, render, calibrate, unknown
    public static var fallback: JobKind { .unknown }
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
    case memory, unknown
    public static var fallback: PauseReason { .unknown }
}

public enum JobPhase: String, LenientStringEnum, CaseIterable {
    case extract, enrich, narrate, package, unknown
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
    public var id: String { sectionId }
    public init(sectionId: String, title: String, status: ChapterStatus, progress: Double, durationS: Double?) {
        self.sectionId = sectionId
        self.title = title
        self.status = status
        self.progress = progress
        self.durationS = durationS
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

    public init(id: String, kind: JobKind, bookId: String?, bookTitle: String?, author: String?, status: JobStatus,
                pauseReason: PauseReason? = nil, message: String? = nil, phase: JobPhase?, phases: [String: PhaseProgress],
                progress: Double, current: String? = nil, etaS: Double? = nil, audioDoneS: Double? = nil,
                audioTotalS: Double? = nil, createdAt: Double, startedAt: Double? = nil, finishedAt: Double? = nil,
                settings: StyleSettings? = nil, takeId: String? = nil, output: OutputInfo? = nil,
                chapters: [ChapterProgress] = [], events: [JobEvent] = []) {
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
        chapters = try c.decodeIfPresent([ChapterProgress].self, forKey: .chapters) ?? []
        events = try c.decodeIfPresent([JobEvent].self, forKey: .events) ?? []
    }

    /// Phases in pipeline order (extract, enrich, narrate, package), unknown names last.
    public var orderedPhases: [NamedPhase] {
        phases.map { NamedPhase(name: $0.key, progress: $0.value) }.sorted { a, b in
            let ia = JobPhase.order.firstIndex(of: a.name) ?? Int.max
            let ib = JobPhase.order.firstIndex(of: b.name) ?? Int.max
            return ia == ib ? a.name < b.name : ia < ib
        }
    }

    /// Paused or waiting because Zotero/OpenReader is being used.
    public var isHeldForZotero: Bool {
        (status == .paused || status == .waiting) && pauseReason == .zotero
    }

    /// The last chapter whose audio is finished (for "Play ch. N").
    public var lastFinishedChapter: ChapterProgress? { chapters.last { $0.status == .done } }

    /// The book's title, or what the job is when it has no book (calibration reports `""`).
    public var displayTitle: String {
        if let title = bookTitle, !title.isEmpty { return title }
        switch kind {
        case .calibrate: return "Cue calibration"
        case .take: return "Sample take"
        default: return "Audiobook"
        }
    }
}

// MARK: - Settings (a take's or render's style)

public struct StyleSettings: Codable, Sendable, Equatable, Hashable {
    public var voice: String
    public var expressiveness: Int
    public var direction: String
    public var advanced: AdvancedSettings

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

    /// Spec §8: Monotone 0–15, Natural 16–40, Lively 41–70, Theatrical 71–100.
    public init(expressiveness: Int) {
        switch expressiveness {
        case ..<16: self = .monotone
        case 16...40: self = .natural
        case 41...70: self = .lively
        default: self = .theatrical
        }
    }

    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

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
    public var language: String
    public var source: String
    public var addedAt: Double
    public var hasCover: Bool
    public var status: BookStatus
    public var wordsIncluded: Int
    public var estAudioS: Double
    public var sections: [BookSection]
    public var output: OutputInfo

    public init(id: String, title: String, author: String, language: String = "en", source: String = "epub",
                addedAt: Double = 0, hasCover: Bool = false, status: BookStatus = .new, wordsIncluded: Int = 0,
                estAudioS: Double = 0, sections: [BookSection] = [], output: OutputInfo = OutputInfo()) {
        self.id = id
        self.title = title
        self.author = author
        self.language = language
        self.source = source
        self.addedAt = addedAt
        self.hasCover = hasCover
        self.status = status
        self.wordsIncluded = wordsIncluded
        self.estAudioS = estAudioS
        self.sections = sections
        self.output = output
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "epub"
        addedAt = try c.decodeIfPresent(Double.self, forKey: .addedAt) ?? 0
        hasCover = try c.decodeIfPresent(Bool.self, forKey: .hasCover) ?? false
        status = try c.decodeIfPresent(BookStatus.self, forKey: .status) ?? .new
        wordsIncluded = try c.decodeIfPresent(Int.self, forKey: .wordsIncluded) ?? 0
        estAudioS = try c.decodeIfPresent(Double.self, forKey: .estAudioS) ?? 0
        sections = try c.decodeIfPresent([BookSection].self, forKey: .sections) ?? []
        output = try c.decodeIfPresent(OutputInfo.self, forKey: .output) ?? OutputInfo()
    }

    public var includedSections: [BookSection] { sections.filter(\.include) }
}

/// The newest rendered chapter file of a section that still exists (round 2).
public struct RenderedChapter: Codable, Sendable, Equatable, Hashable {
    public var file: String
    public var durationS: Double
    public var finishedAt: Double

    public init(file: String, durationS: Double, finishedAt: Double) {
        self.file = file
        self.durationS = durationS
        self.finishedAt = finishedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decode(String.self, forKey: .file)
        durationS = (try? c.decodeIfPresent(Double.self, forKey: .durationS)) ?? 0
        finishedAt = (try? c.decodeIfPresent(Double.self, forKey: .finishedAt)) ?? 0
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

    enum CodingKeys: String, CodingKey { case id, index, label, title, kind, include, reason, words, estAudioS, rendered }

    public init(id: String, index: Int, label: String, title: String, kind: SectionKind, include: Bool,
                reason: String? = nil, words: Int, estAudioS: Double, rendered: RenderedChapter? = nil) {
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

public struct SectionParagraph: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: ParagraphKind
    public var text: String
    public init(id: String, kind: ParagraphKind, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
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
    public var title: String
    public var words: Int
    public init(sectionId: String, start: Int, end: Int, title: String, words: Int) {
        self.sectionId = sectionId
        self.start = start
        self.end = end
        self.title = title
        self.words = words
    }

    /// "Ch. 3 · A Ride on an Avalanche · ¶ 1 · 468 words"
    public var chipText: String { "\(title) · \(rangeText)" }

    /// "¶ 1 · 468 words", "¶ 2–5 · 468 words"
    public var rangeText: String {
        let paras = end - start <= 1 ? "¶ \(start + 1)" : "¶ \(start + 1)–\(end)"
        return "\(paras) · \(Format.count(words)) words"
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

    /// Caption under the Expressiveness slider, e.g. "Pause, long pause, emphasis and tone-of-voice
    /// lines. No sighs, laughs softly, slow or whisper."
    public func caption(for level: ExpressivenessLevel) -> String {
        let allowed = allowed(at: level)
        var yes = allowed.point + allowed.span
        if allowed.line { yes.append("tone-of-voice lines") }
        var no = (point + span).map(\.name).filter { !yes.contains($0) }
        if line.freeForm && !allowed.line { no.append("tone-of-voice lines") }
        if yes.isEmpty { return "A flat read: no cues at all." }
        var text = Self.list(yes, conjunction: "and").capitalizedFirst + "."
        if !no.isEmpty { text += " No " + Self.list(no, conjunction: "or") + "." }
        return text
    }

    static func list(_ items: [String], conjunction: String) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " \(conjunction) " + items.last!
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Studio settings, voices, wrappers

public struct StudioPrefs: Codable, Sendable, Equatable {
    public var batchHoldoffS: Double
    public var enrichHoldoffS: Double
    public var outputDir: String
    public var asrCheck: Bool
    public var llmModel: String
    public var defaultVoice: String
    public init(batchHoldoffS: Double, enrichHoldoffS: Double, outputDir: String, asrCheck: Bool,
                llmModel: String, defaultVoice: String) {
        self.batchHoldoffS = batchHoldoffS
        self.enrichHoldoffS = enrichHoldoffS
        self.outputDir = outputDir
        self.asrCheck = asrCheck
        self.llmModel = llmModel
        self.defaultVoice = defaultVoice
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
