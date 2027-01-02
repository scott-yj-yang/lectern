import Foundation

// The Studio's voices (`GET /studio/voices`): each with its samples, the new ones to choose from, and what the app does
// with them. A voice's own words for its pitch are lower, middle and higher, never a gender.

public enum VoiceLanguage: String, LenientStringEnum, CaseIterable {
    case english, chinese, unknown
    public static var fallback: VoiceLanguage { .unknown }

    public var title: String {
        switch self {
        case .english: return "English"
        case .chinese: return "Mandarin"
        case .unknown: return "Another language"
        }
    }

    /// Of a book tagged like this ("zh-Hant"): Chinese or, for every other language, English.
    init(tag: String) {
        let code = tag.lowercased().prefix { $0.isLetter }
        self = ["zh", "zho", "chi", "cmn", "yue"].contains(code) ? .chinese : .english
    }
}

public enum VoiceBand: String, LenientStringEnum, CaseIterable {
    case lower, middle, higher, unknown
    public static var fallback: VoiceBand { .unknown }

    public var title: String {
        switch self {
        case .lower: return "Lower"
        case .middle: return "Middle"
        case .higher: return "Higher"
        case .unknown: return "Not measured yet"
        }
    }
}

/// How a voice was made: it came with Lectern, is one of Drama 3's own, was described to Qwen, or was put into the Studio's
/// list of voices by hand.
public enum VoiceOrigin: String, LenientStringEnum, CaseIterable {
    case builtin, drama, qwen, hand, unknown
    public static var fallback: VoiceOrigin { .unknown }
}

/// What keeps a voice from being removed: a render that isn't finished, or failed and can be resumed, or being a default.
/// `unsure` is the app's own: a default until now that may still be Zotero's, which only the list read again tells.
public enum VoiceUse: String, LenientStringEnum, CaseIterable {
    case render, `default`, unsure, unknown
    public static var fallback: VoiceUse { .unknown }
}

public enum VoiceSampleState: String, LenientStringEnum, CaseIterable {
    case ready, missing
    public static var fallback: VoiceSampleState { .missing }
}

public struct StudioVoice: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// The language of the speech it was made from.
    public var language: VoiceLanguage
    public var band: VoiceBand
    /// Its pitch; nil until the Studio has measured it.
    public var f0Hz: Double?
    public var made: VoiceOrigin
    public var description: String?
    public var defaultFor: [VoiceLanguage]
    public var removable: Bool
    public var usedBy: [VoiceUse]
    /// The titles of the books whose renders and takes need it. Empty from a service that doesn't say.
    public var usedByBooks: [String] = []
    /// As read: whether it is the service's own default, which Zotero gets. nil: it is a language's, which hides that.
    private(set) var isServiceDefault: Bool?
    /// By language (`VoiceLanguage`'s raw value).
    public var samples: [String: VoiceSampleState]
    /// The short sentences in its own language, where its sample is the whole recording it was made from (in the other
    /// languages a sample is these sentences). nil: a service that can't make them.
    public var shortSample: VoiceSampleState?

    /// It plays at once; otherwise the Studio has to make it first.
    public func hasSample(in language: VoiceLanguage) -> Bool { samples[language.rawValue] == .ready }

    public init(id: String, name: String, language: VoiceLanguage, band: VoiceBand, f0Hz: Double? = nil, made: VoiceOrigin = .builtin,
                description: String? = nil, defaultFor: [VoiceLanguage] = [], removable: Bool = false, usedBy: [VoiceUse] = [],
                samples: [String: VoiceSampleState] = [:], shortSample: VoiceSampleState? = nil) {
        self.id = id
        self.name = name
        self.language = language
        self.band = band
        self.f0Hz = f0Hz
        self.made = made
        self.description = description
        self.defaultFor = defaultFor
        self.removable = removable
        self.usedBy = usedBy
        self.samples = samples
        self.shortSample = shortSample
        isServiceDefault = defaultFor.isEmpty ? usedBy.contains(.default) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, language, band, f0Hz, made, description, defaultFor, removable, usedBy, usedByBooks, samples, shortSample
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.readable(String.self, forKey: .name)?.nilIfEmpty ?? id
        language = c.readable(VoiceLanguage.self, forKey: .language) ?? .unknown
        band = c.readable(VoiceBand.self, forKey: .band) ?? .unknown
        f0Hz = c.readable(Double.self, forKey: .f0Hz)
        made = c.readable(VoiceOrigin.self, forKey: .made) ?? .unknown
        description = c.readable(String.self, forKey: .description)?.nilIfEmpty
        defaultFor = c.lenientList(VoiceLanguage.self, forKey: .defaultFor)
        removable = c.readable(Bool.self, forKey: .removable) ?? false
        usedBy = c.lenientList(VoiceUse.self, forKey: .usedBy)
        usedByBooks = c.readable([String].self, forKey: .usedByBooks) ?? []
        samples = c.readable([String: VoiceSampleState].self, forKey: .samples) ?? [:]
        shortSample = c.readable(VoiceSampleState.self, forKey: .shortSample)
        isServiceDefault = defaultFor.isEmpty ? usedBy.contains(.default) : nil
    }
}

/// A new voice, to keep or discard.
public struct VoiceCandidate: Decodable, Sendable, Equatable, Identifiable {
    public enum Status: String, LenientStringEnum, CaseIterable {
        case candidate, rejected
        case revoiceFailed = "revoice_failed"
        case kept, discarded, unknown
        public static var fallback: Status { .unknown }
    }

    /// Words, or Chinese characters, a minute.
    public enum PaceUnit: String, LenientStringEnum, CaseIterable {
        case wpm, cpm, unknown
        public static var fallback: PaceUnit { .unknown }
    }

    public var id: String
    public var language: VoiceLanguage
    public var method: VoiceOrigin
    public var seed: Int?
    public var description: String?
    public var band: VoiceBand
    public var f0Hz: Double?
    public var pace: Double?
    public var paceUnit: PaceUnit
    public var seconds: Double?
    public var status: Status
    /// Why it isn't usable, in the service's words ("said a word wrong").
    public var reason: String?
    public var madeAt: Double

    /// Until it has a name: "Voice 2031", as the voices that came with Lectern are called.
    public var title: String { seed.map { "Voice \($0)" } ?? "New voice" }

    public init(id: String, language: VoiceLanguage, method: VoiceOrigin, seed: Int? = nil, description: String? = nil,
                band: VoiceBand = .unknown, f0Hz: Double? = nil, pace: Double? = nil, paceUnit: PaceUnit = .unknown,
                seconds: Double? = nil, status: Status = .candidate, reason: String? = nil, madeAt: Double = 0) {
        self.id = id
        self.language = language
        self.method = method
        self.seed = seed
        self.description = description
        self.band = band
        self.f0Hz = f0Hz
        self.pace = pace
        self.paceUnit = paceUnit
        self.seconds = seconds
        self.status = status
        self.reason = reason
        self.madeAt = madeAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, language, method, seed, description, band, f0Hz, pace, paceUnit, seconds, status, reason, madeAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        language = c.readable(VoiceLanguage.self, forKey: .language) ?? .unknown
        method = c.readable(VoiceOrigin.self, forKey: .method) ?? .unknown
        seed = c.readable(Int.self, forKey: .seed)
        description = c.readable(String.self, forKey: .description)?.nilIfEmpty
        band = c.readable(VoiceBand.self, forKey: .band) ?? .unknown
        f0Hz = c.readable(Double.self, forKey: .f0Hz)
        pace = c.readable(Double.self, forKey: .pace)
        paceUnit = c.readable(PaceUnit.self, forKey: .paceUnit) ?? .unknown
        seconds = c.readable(Double.self, forKey: .seconds)
        status = c.readable(Status.self, forKey: .status) ?? .unknown
        reason = c.readable(String.self, forKey: .reason)?.nilIfEmpty
        madeAt = c.readable(Double.self, forKey: .madeAt) ?? 0
    }
}

public struct VoiceLibrary: Decodable, Sendable, Equatable {
    /// The voice a book gets by its language ("": none).
    public struct Defaults: Decodable, Sendable, Equatable {
        public var english: String
        public var chinese: String

        public init(english: String = "", chinese: String = "") {
            self.english = english
            self.chinese = chinese
        }

        private enum CodingKeys: String, CodingKey { case english, chinese }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            english = c.readable(String.self, forKey: .english) ?? ""
            chinese = c.readable(String.self, forKey: .chinese) ?? ""
        }
    }

    /// Which ways of making a voice have their models on the Studio.
    public struct Methods: Decodable, Sendable, Equatable {
        public var drama: Bool
        public var qwen: Bool

        public init(drama: Bool = false, qwen: Bool = false) {
            self.drama = drama
            self.qwen = qwen
        }

        private enum CodingKeys: String, CodingKey { case drama, qwen }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            drama = c.readable(Bool.self, forKey: .drama) ?? false
            qwen = c.readable(Bool.self, forKey: .qwen) ?? false
        }
    }

    public var voices: [StudioVoice]
    public var candidates: [VoiceCandidate]
    public var defaults: Defaults
    /// The languages samples and new voices can be had in.
    public var languages: [VoiceLanguage]
    public var canDesign: Methods

    public init(voices: [StudioVoice] = [], candidates: [VoiceCandidate] = [], defaults: Defaults = Defaults(),
                languages: [VoiceLanguage] = [], canDesign: Methods = Methods()) {
        self.voices = voices
        self.candidates = candidates
        self.defaults = defaults
        self.languages = languages
        self.canDesign = canDesign
    }

    private enum CodingKeys: String, CodingKey { case voices, candidates, defaults, languages, canDesign }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        voices = c.lenientList(StudioVoice.self, forKey: .voices)
        candidates = c.lenientList(VoiceCandidate.self, forKey: .candidates)
        defaults = c.readable(Defaults.self, forKey: .defaults) ?? Defaults()
        languages = c.lenientList(VoiceLanguage.self, forKey: .languages)
        canDesign = c.readable(Methods.self, forKey: .canDesign) ?? Methods()
    }

    /// Says whose default each voice is by these settings, until the list is read again. As the Studio does (`default_voice_for`),
    /// it has the default voice in place of a Mandarin one that is gone; when that is gone too, what the Studio said stays.
    mutating func follow(_ prefs: StudioPrefs) {
        let ids = voices.map(\.id), english = prefs.defaultVoice(for: .english), chinese = prefs.defaultVoice(for: .chinese)
        if ids.contains(english) { defaults.english = english }
        defaults.chinese = ids.contains(chinese) ? chinese : defaults.english
        for i in voices.indices {
            let id = voices[i].id, was = voices[i].defaultFor
            voices[i].defaultFor = [(VoiceLanguage.english, defaults.english), (.chinese, defaults.chinese)].filter { $0.1 == id }.map(\.0)
            guard voices[i].defaultFor.isEmpty != was.isEmpty else { continue }
            voices[i].usedBy.removeAll { $0 == .default || $0 == .unsure }
            if was.isEmpty || voices[i].isServiceDefault == true {
                voices[i].usedBy.append(.default)
            } else if voices[i].isServiceDefault == nil {
                voices[i].usedBy.append(.unsure)
            }
        }
    }

    /// A voice's name as the voice menus show it, or what a candidate is called; nil when neither is listed.
    public func name(of id: String) -> String? {
        guard voices.contains(where: { $0.id == id }) else { return candidates.first { $0.id == id }?.title }
        return StyleText.voice(id, in: voices.map { Voice(id: $0.id, name: $0.name, model: "") })
    }
}

extension KeyedDecodingContainer {
    /// nil when it is missing, null or something else than expected.
    fileprivate func readable<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

/// `POST /studio/voices/make`: 1 to 12 new voices, from Drama 3's own or from what each should sound like (Qwen).
public struct NewVoices: Encodable, Sendable, Equatable {
    public var language: VoiceLanguage
    public var method: VoiceOrigin
    public var count: Int
    public var descriptions: [String]?

    public init(language: VoiceLanguage, method: VoiceOrigin, count: Int, descriptions: [String]? = nil) {
        self.language = language
        self.method = method
        self.count = count
        self.descriptions = descriptions
    }
}

// MARK: - Groups

public struct VoiceGroup: Sendable, Equatable, Identifiable {
    public var language: VoiceLanguage
    public var band: VoiceBand
    public var voices: [StudioVoice]
    public var title: String { band.title }
    public var id: String { "\(language.rawValue)-\(band.rawValue)" }
}

/// New voices of one language and pitch.
struct CandidateGroup: Equatable, Identifiable {
    var language: VoiceLanguage
    var band: VoiceBand
    var candidates: [VoiceCandidate]
    var title: String { band.title }
    /// Unlike a `VoiceGroup`'s: the page lists both.
    var id: String { "new-\(language.rawValue)-\(band.rawValue)" }
}

public enum VoiceGroups {
    /// By language, `first` before the others, then from lower to higher; within a group in the Studio's order.
    /// `filter`: that language alone.
    public static func make(_ voices: [StudioVoice], language filter: VoiceLanguage? = nil,
                            first: VoiceLanguage = .english) -> [VoiceGroup] {
        sorted(voices.filter { filter == nil || $0.language == filter }, first: first) { ($0.language, $0.band) }
            .map { VoiceGroup(language: $0, band: $1, voices: $2) }
    }

    /// New voices as the voices, in the order they come within a group.
    static func make(_ candidates: [VoiceCandidate], first: VoiceLanguage = .english) -> [CandidateGroup] {
        sorted(candidates, first: first) { ($0.language, $0.band) }.map { CandidateGroup(language: $0, band: $1, candidates: $2) }
    }

    /// The first so many of them, in the order they stand.
    static func first(_ count: Int, of groups: [CandidateGroup]) -> [CandidateGroup] {
        var left = count
        return groups.compactMap { group in
            var part = group
            part.candidates = Array(group.candidates.prefix(left))
            left -= part.candidates.count
            return part.candidates.isEmpty ? nil : part
        }
    }

    private static func sorted<Item>(_ items: [Item], first: VoiceLanguage, by sound: (Item) -> (VoiceLanguage, VoiceBand))
        -> [(VoiceLanguage, VoiceBand, [Item])] {
        ([first] + VoiceLanguage.allCases.filter { $0 != first }).flatMap { language in
            VoiceBand.allCases.compactMap { band in
                let own = items.filter { sound($0) == (language, band) }
                return own.isEmpty ? nil : (language, band, own)
            }
        }
    }
}

// MARK: - The list

extension AppState {
    /// Said by the Voices page over a service from before it.
    public static let voicesNeedUpdate = "This Lectern service can't list voices yet. Update Lectern on the Mac it runs on, then restart the service."

    /// Reads the voices and candidates. What goes wrong stands in `voiceLibraryProblem`, never in an alert: the page isn't
    /// always open. The voices already read stay.
    public func loadVoiceLibrary() async {
        guard !isPreview, !isOffline else { return }
        voiceReads.asked += 1
        let read = voiceReads.asked, known = savedChanges.count
        let answer: Result<VoiceLibrary, any Error>
        do { answer = .success(try await fromService { try await $0.voiceLibrary() }) } catch { answer = .failure(error) }
        if case .failure(is CancellationError) = answer { return }
        guard read > voiceReads.shown else { return }   // a later one has answered already
        voiceReads.shown = read
        switch answer {
        case .success(var fresh):
            // A default saved since it was asked for may be missing from it.
            if savedChanges.dropFirst(known).contains(where: \.isDefaultVoice), let prefs { fresh.follow(prefs) }
            if fresh != voiceLibrary { voiceLibrary = fresh }
            voiceLibraryProblem = nil
            await followLibrary(fresh)
        case .failure(APIClientError.http(404, _)):
            voiceLibrary = nil
            voiceLibraryProblem = Self.voicesNeedUpdate
        case .failure(let error):
            voiceLibraryProblem = message(error)
            if case APIClientError.unreachable? = error as? APIClientError { report(error) }
        }
    }

    /// The voice menus and the settings were read when this app connected. Another Mac may have kept, renamed or removed a
    /// voice since, or made one the default: what differs is read again.
    private func followLibrary(_ library: VoiceLibrary) async {
        if !voices.isEmpty, library.voices.map({ [$0.id, $0.name] }) != voices.map({ [$0.id, $0.name] }) { await loadVoiceMenus() }
        let defaults = library.defaults
        guard let prefs, [(VoiceLanguage.english, defaults.english), (.chinese, defaults.chinese)].contains(where: { language, voice in
            !voice.isEmpty && voice != prefs.defaultVoice(for: language)
        }) else { return }
        await refreshPrefs()
    }

    /// A job that makes voices moved on. Each voice it counts is stored, so it is listed at once.
    func voicesJobChanged(_ job: JobSummary, from previous: JobSummary?) {
        if job.status != .failed { undismiss([job.id]) }
        if job.status == .failed, previous?.status.isActive == true {
            alert = "Making voices stopped with an error\(VoiceText.made(job)). You can resume it on the Voices page."
        }
        guard !isPreview, voiceRefreshTask == nil,
              previous?.status != job.status || previous?.phases["voices"]?.done != job.phases["voices"]?.done else { return }
        voiceRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(400))   // job events come in bursts
            guard !Task.isCancelled else { return }          // `adopt` moved on to another service
            voiceRefreshTask = nil
            await loadVoiceLibrary()
        }
    }
}

// MARK: - Listening

/// One of a voice's samples.
struct VoiceSample: Sendable {
    var voice: StudioVoice
    var language: VoiceLanguage
    /// Its `shortSample`.
    var short: Bool

    /// `short`: the short sentences, whatever the language. In the languages it wasn't made from every sample is these.
    init(_ voice: StudioVoice, _ language: VoiceLanguage, short: Bool = false) {
        self.voice = voice
        self.language = language
        self.short = short && voice.language == language
    }

    var item: AudioPlayer.Item { .sample(id: voice.id, language: language, short: short) }
}

extension AudioPlayer.Item {
    /// A voice's row stands for both of its samples in its own language.
    fileprivate var asInItsRow: AudioPlayer.Item {
        if case .sample(let id, let language, _) = self { .sample(id: id, language: language) } else { self }
    }
}

extension AppState {
    /// Plays a voice's sample. One the Studio hasn't made is asked for first: the player shows it loading, and it plays when
    /// it is ready unless something else was started, or the player stopped, since.
    public func playSample(voice: StudioVoice, language: VoiceLanguage) async { await play(VoiceSample(voice, language)) }

    private func play(_ sample: VoiceSample, comparing: [AudioPlayer.Item] = []) async {
        await listen(to: sample.item, title: sample.voice.name, seconds: 9, comparing: comparing) { try await self.sampleFile(sample, $0) }
    }

    /// Compare: plays one voice's sample, then the other's once that has come to its end, unless something else was asked for
    /// since. They say the same words where the service can have them do so (`VoiceCompare`). Both are there before the first
    /// one starts, so there is no wait between them.
    public func compareVoices(_ first: StudioVoice, _ second: StudioVoice, language: VoiceLanguage) async {
        let short = VoiceCompare.sameWords([first, second].map(asListed), in: language)
        let one = VoiceSample(first, language, short: short), other = VoiceSample(second, language, short: short)
        await listen(to: one.item, title: first.name, seconds: 9, comparing: [one.item, other.item]) { request in
            guard request == self.playbackRequest else { throw CancellationError() }   // stopped before this began
            self.sampleToFollow = (one.item, other)
            if !self.isListed(other) { try await self.makeSample(other) }
            guard request == self.playbackRequest else { throw CancellationError() }
            return try await self.sampleFile(one, request)
        }
    }

    /// The sample `item` came to its end.
    func playSampleToFollow(_ item: AudioPlayer.Item) {
        guard let next = sampleToFollow, next.after == item, pendingPlayback == nil else { return }
        let compared = comparedSamples
        Task { await play(next.sample, comparing: compared) }
    }

    /// Stopped, or something else is asked for. A pause ends nothing.
    func endComparison() {
        sampleToFollow = nil
        if !comparedSamples.isEmpty { comparedSamples = [] }
    }

    /// Play both is at it with these two: one of them loads or plays. Paused, it can be started again.
    func isComparing(_ voices: [StudioVoice], language: VoiceLanguage) -> Bool {
        guard !comparedSamples.isEmpty, comparedSamples.map(\.asInItsRow) == voices.map({ VoiceSample($0, language).item }) else { return false }
        if let pending = pendingPlayback { return comparedSamples.contains(pending.item) }
        return player.isPlaying && player.item.map(comparedSamples.contains) == true
    }

    private func sampleFile(_ sample: VoiceSample, _ request: Int) async throws -> URL {
        let read = { (client: APIClient) in
            try await client.sampleAudio(voiceID: sample.voice.id, language: sample.language, short: sample.short)
        }
        if isListed(sample) {
            do { return try await fromService(read) } catch APIClientError.http(404, _) {}   // no longer there: made again
        }
        try await makeSample(sample)
        guard request == playbackRequest else { throw CancellationError() }
        return try await fromService(read)
    }

    /// As listed now: made since the row was drawn, it isn't asked for again.
    private func isListed(_ sample: VoiceSample) -> Bool {
        let voice = asListed(sample.voice)
        return sample.short ? voice.shortSample == .ready : voice.hasSample(in: sample.language)
    }

    private func asListed(_ voice: StudioVoice) -> StudioVoice { voiceLibrary?.voices.first { $0.id == voice.id } ?? voice }

    private func makeSample(_ sample: VoiceSample) async throws {
        try await fromService { try await $0.makeSample(voiceID: sample.voice.id, language: sample.language, short: sample.short) }
        guard let i = voiceLibrary?.voices.firstIndex(where: { $0.id == sample.voice.id }) else { return }
        if sample.short {
            voiceLibrary?.voices[i].shortSample = .ready
        } else {
            voiceLibrary?.voices[i].samples[sample.language.rawValue] = .ready
        }
    }

    /// What a sample's own ▶ shows: also while Compare plays the short one of it.
    func sampleState(_ item: AudioPlayer.Item) -> PlayButton.State {
        if let pending = pendingPlayback { return pending.item.asInItsRow == item ? .loading : .paused }
        return player.item?.asInItsRow == item && player.isPlaying ? .playing : .paused
    }

    /// Plays a new voice, to decide whether to keep it.
    public func playCandidate(_ candidate: VoiceCandidate) async {
        await listen(to: Self.item(candidate), title: candidate.title, seconds: candidate.seconds ?? 0) { _ in
            try await self.fromService { try await $0.candidateAudio(id: candidate.id) }
        }
    }

    /// A voice row's play / pause; while its sample loads, a click drops it.
    public func toggleSample(voice: StudioVoice, language: VoiceLanguage) async {
        if !toggleListening(.sample(id: voice.id, language: language)) { await playSample(voice: voice, language: language) }
    }

    public func toggleCandidate(_ candidate: VoiceCandidate) async {
        if !toggleListening(Self.item(candidate)) { await playCandidate(candidate) }
    }

    static func item(_ candidate: VoiceCandidate) -> AudioPlayer.Item { .sample(id: candidate.id, language: candidate.language) }

    /// False when `item` is neither loading nor loaded, or was in a comparison that is over: its row plays its own again.
    private func toggleListening(_ item: AudioPlayer.Item) -> Bool {
        let isAtItsEnd = !player.isPlaying && player.duration > 0 && player.currentTime >= player.duration
        if pendingPlayback?.item.asInItsRow == item {
            supersedePlayback()
        } else if let loaded = player.item, loaded.asInItsRow == item, loaded == item || !isAtItsEnd {
            toggleLoadedPlayback()
        } else {
            return false
        }
        return true
    }

    /// Always downloaded, also from another Mac: it is a few seconds long. `seconds`: how long a preview says it is.
    private func listen(to item: AudioPlayer.Item, title: String, seconds: Double, comparing: [AudioPlayer.Item] = [],
                        _ file: @escaping (_ request: Int) async throws -> URL) async {
        let request = newPlaybackRequest()
        if !comparing.isEmpty { comparedSamples = comparing }
        defer { finishPlayback(request) }
        if isPreview {
            player.showPreview(item: item, title: title, duration: seconds, at: 0, playing: true)
            return
        }
        awaitPlayback(item, title: title, bookID: nil, marksReading: false, request: request)
        let fetch = Task { try await file(request) }
        sampleRequest = fetch
        do {
            let file = try await fetch.value
            defer { if player.source != .file(file) { AudioFiles.drop(file) } }   // something else was asked for meanwhile
            try await load(.file(file), item: item, title: title, waveform: true, marksReading: false, request: request)
        } catch {
            if request == playbackRequest { report(error) }
        }
    }

    /// The voice or candidate `id` is gone: so is its sample, loading or loaded.
    private func stopListening(to id: String) {
        if sampleToFollow?.sample.voice.id == id { sampleToFollow = nil }
        if case .sample(let playing, _, _)? = pendingPlayback?.item, playing == id { supersedePlayback() }
        if case .sample(let playing, _, _)? = player.item, playing == id { unloadPlayer() }
    }
}

// MARK: - Changes

extension AppState {
    /// Keeps a new voice under a name; it can read at once. nil when the Studio refused (an alert says why), or when the
    /// app has gone to another Studio since.
    @discardableResult
    public func keepCandidate(_ candidate: VoiceCandidate, name: String) async -> StudioVoice? {
        let voice = await changeVoices { try await $0.keepCandidate(id: candidate.id, name: name) }
        if let voice { voicesPage.kept = voice.id }
        return voice
    }

    @discardableResult
    public func discardCandidate(_ candidate: VoiceCandidate) async -> Bool {
        let done = DiscardedVoices(candidates: [candidate], isAll: false)
        return await changeVoices(gone: candidate.id, apply: { voicesPage.discarded.append(done) }) {
            try await $0.discardCandidate(id: candidate.id)
        } != nil
    }

    /// Discards several, then reads the list once. It stops at the first the Studio refuses (an alert says why).
    func discardCandidates(_ candidates: [VoiceCandidate]) async {
        let generation = connectionGeneration
        var done: [VoiceCandidate] = []
        do {
            for candidate in candidates {
                try await fromService { try await $0.discardCandidate(id: candidate.id) }
                done.append(candidate)
                stopListening(to: candidate.id)
            }
        } catch {
            report(error)
        }
        if !done.isEmpty, generation == connectionGeneration { voicesPage.discarded.append(DiscardedVoices(candidates: done, isAll: true)) }
        await loadVoiceLibrary()
    }

    @discardableResult
    public func renameVoice(_ voice: StudioVoice, to name: String) async -> Bool {
        await changeVoices { try await $0.renameVoice(id: voice.id, name: name) } != nil
    }

    /// The Studio refuses while an unfinished render uses it or it is a default (`usedBy`).
    @discardableResult
    public func removeVoice(_ voice: StudioVoice) async -> Bool {
        await changeVoices(gone: voice.id) { try await $0.removeVoice(id: voice.id) } != nil
    }

    /// The voice of books in this language that have none of their own: the same setting as in Settings › Voice and quality.
    /// The answer to the save says so at once, there and in the list, which is read again after it.
    public func setDefaultVoice(_ voice: StudioVoice, language: VoiceLanguage) async {
        let change = language == .chinese ? PrefChange.defaultVoiceChinese(voice.id) : .defaultVoice(voice.id), known = savedChanges.count
        await changeVoices(apply: { takeSaved(change, $0, knowing: known) }) { try await $0.patchPrefs(change) }
    }

    /// Starts making new voices; they come in as candidates. False when the Studio refused (an alert says why).
    @discardableResult
    public func makeVoices(_ new: NewVoices) async -> Bool {
        do {
            merge(try await fromService { try await $0.makeVoices(new) })
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Sends a change, then reads the page's list and the voice menus' again. `gone`: whose sample stops. `apply` puts the
    /// answer into the state: before those reads, which can take long enough for a newer answer or another Studio to come.
    /// nil when it failed (an alert says why), or when the app has gone to another Studio since.
    @discardableResult
    private func changeVoices<T>(gone: String? = nil, apply: (T) -> Void = { _ in }, _ change: (APIClient) async throws -> T) async -> T? {
        do {
            let answer = try await fromService(change)
            let generation = connectionGeneration
            apply(answer)
            if let gone { stopListening(to: gone) }
            let menus = menuReads.asked
            await loadVoiceLibrary()
            guard generation == connectionGeneration else { return nil }
            if menus == menuReads.asked { await loadVoiceMenus() }   // that list couldn't be read, or tells no difference
            return generation == connectionGeneration ? answer : nil
        } catch {
            report(error)
            return nil
        }
    }
}
