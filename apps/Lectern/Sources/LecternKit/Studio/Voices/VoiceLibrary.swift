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

/// How a voice was made: it came with Lectern, is one of Drama 3's own, or was described to Qwen.
public enum VoiceOrigin: String, LenientStringEnum, CaseIterable {
    case builtin, drama, qwen, unknown
    public static var fallback: VoiceOrigin { .unknown }
}

/// What keeps a voice from being removed: an unfinished render, or being a default.
public enum VoiceUse: String, LenientStringEnum, CaseIterable {
    case render, `default`, unknown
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
    /// By language (`VoiceLanguage`'s raw value).
    public var samples: [String: VoiceSampleState]

    /// It plays at once; otherwise the Studio has to make it first.
    public func hasSample(in language: VoiceLanguage) -> Bool { samples[language.rawValue] == .ready }

    public init(id: String, name: String, language: VoiceLanguage, band: VoiceBand, f0Hz: Double? = nil, made: VoiceOrigin = .builtin,
                description: String? = nil, defaultFor: [VoiceLanguage] = [], removable: Bool = false, usedBy: [VoiceUse] = [],
                samples: [String: VoiceSampleState] = [:]) {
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, language, band, f0Hz, made, description, defaultFor, removable, usedBy, samples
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
        samples = c.readable([String: VoiceSampleState].self, forKey: .samples) ?? [:]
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

public enum VoiceGroups {
    /// By language, `first` before the others, then from lower to higher; within a group in the Studio's order.
    /// `filter`: that language alone.
    public static func make(_ voices: [StudioVoice], language filter: VoiceLanguage? = nil,
                            first: VoiceLanguage = .english) -> [VoiceGroup] {
        let languages = [first] + VoiceLanguage.allCases.filter { $0 != first }
        return languages.filter { filter == nil || $0 == filter }.flatMap { language in
            VoiceBand.allCases.compactMap { band in
                let own = voices.filter { $0.language == language && $0.band == band }
                return own.isEmpty ? nil : VoiceGroup(language: language, band: band, voices: own)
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
        let read = voiceReads.asked
        let answer: Result<VoiceLibrary, any Error>
        do { answer = .success(try await fromService { try await $0.voiceLibrary() }) } catch { answer = .failure(error) }
        if case .failure(is CancellationError) = answer { return }
        guard read > voiceReads.shown else { return }   // a later one has answered already
        voiceReads.shown = read
        switch answer {
        case .success(let fresh):
            if fresh != voiceLibrary { voiceLibrary = fresh }
            voiceLibraryProblem = nil
        case .failure(APIClientError.http(404, _)):
            voiceLibrary = nil
            voiceLibraryProblem = Self.voicesNeedUpdate
        case .failure(let error):
            voiceLibraryProblem = message(error)
            if case APIClientError.unreachable? = error as? APIClientError { report(error) }
        }
    }

    /// A job that makes voices moved on. Each voice it counts is stored, so it is listed at once.
    func voicesJobChanged(_ job: JobSummary, from previous: JobSummary?) {
        if job.status == .failed, previous?.status.isActive == true { alert = job.message ?? "The new voices couldn't be made." }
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

extension AppState {
    /// Plays a voice's sample. One the Studio hasn't made is asked for first: the player shows it loading, and it plays when
    /// it is ready unless something else was started, or the player stopped, since.
    public func playSample(voice: StudioVoice, language: VoiceLanguage) async {
        await listen(to: .sample(id: voice.id, language: language), title: voice.name, seconds: 9) { request in
            try await self.sampleFile(voice, language, request)
        }
    }

    /// Compare: plays one voice's sample, then the other's once that has come to its end, unless something else was asked for
    /// since. Both are there before the first one starts, so there is no wait between them.
    public func compareVoices(_ first: StudioVoice, _ second: StudioVoice, language: VoiceLanguage) async {
        let item = AudioPlayer.Item.sample(id: first.id, language: language)
        await listen(to: item, title: first.name, seconds: 9) { request in
            self.sampleToFollow = (item, second, language)
            if !self.isListed(second, withSampleIn: language) { try await self.makeSample(second, language) }
            guard request == self.playbackRequest else { throw CancellationError() }
            return try await self.sampleFile(first, language, request)
        }
    }

    /// The sample `item` came to its end.
    func playSampleToFollow(_ item: AudioPlayer.Item) {
        guard let next = sampleToFollow, next.after == item, pendingPlayback == nil else { return }
        Task { await playSample(voice: next.voice, language: next.language) }
    }

    private func sampleFile(_ voice: StudioVoice, _ language: VoiceLanguage, _ request: Int) async throws -> URL {
        if isListed(voice, withSampleIn: language) {
            do {
                return try await fromService { try await $0.sampleAudio(voiceID: voice.id, language: language) }
            } catch APIClientError.http(404, _) {}   // no longer there: made again
        }
        try await makeSample(voice, language)
        guard request == playbackRequest else { throw CancellationError() }
        return try await fromService { try await $0.sampleAudio(voiceID: voice.id, language: language) }
    }

    /// As listed now: made since the row was drawn, it isn't asked for again.
    private func isListed(_ voice: StudioVoice, withSampleIn language: VoiceLanguage) -> Bool {
        (voiceLibrary?.voices.first { $0.id == voice.id } ?? voice).hasSample(in: language)
    }

    private func makeSample(_ voice: StudioVoice, _ language: VoiceLanguage) async throws {
        try await fromService { try await $0.makeSample(voiceID: voice.id, language: language) }
        if let i = voiceLibrary?.voices.firstIndex(where: { $0.id == voice.id }) {
            voiceLibrary?.voices[i].samples[language.rawValue] = .ready
        }
    }

    /// What a sample's own ▶ shows.
    func sampleState(_ item: AudioPlayer.Item) -> PlayButton.State {
        if let pending = pendingPlayback { return pending.item == item ? .loading : .paused }
        return player.item == item && player.isPlaying ? .playing : .paused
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

    /// False when `item` is neither loading nor loaded.
    private func toggleListening(_ item: AudioPlayer.Item) -> Bool {
        if pendingPlayback?.item == item {
            supersedePlayback()
        } else if player.item == item {
            toggleLoadedPlayback()
        } else {
            return false
        }
        return true
    }

    /// Always downloaded, also from another Mac: it is a few seconds long. `seconds`: how long a preview says it is.
    private func listen(to item: AudioPlayer.Item, title: String, seconds: Double, _ file: (_ request: Int) async throws -> URL) async {
        let request = newPlaybackRequest()
        defer { finishPlayback(request) }
        if isPreview {
            player.showPreview(item: item, title: title, duration: seconds, at: 0, playing: true)
            return
        }
        awaitPlayback(item, title: title, bookID: nil, marksReading: false, request: request)
        do {
            try await load(.file(file(request)), item: item, title: title, waveform: true, marksReading: false, request: request)
        } catch {
            if request == playbackRequest { report(error) }
        }
    }

    /// The voice or candidate `id` is gone: so is its sample, loading or loaded.
    private func stopListening(to id: String) {
        if case .sample(let playing, _)? = pendingPlayback?.item, playing == id { supersedePlayback() }
        if case .sample(let playing, _)? = player.item, playing == id { unloadPlayer() }
    }
}

// MARK: - Changes

extension AppState {
    /// Keeps a new voice under a name; it can read at once. nil when the Studio refused (an alert says why), or when the
    /// app has gone to another Studio since.
    @discardableResult
    public func keepCandidate(_ candidate: VoiceCandidate, name: String) async -> StudioVoice? {
        await changeVoices { try await $0.keepCandidate(id: candidate.id, name: name) }
    }

    @discardableResult
    public func discardCandidate(_ candidate: VoiceCandidate) async -> Bool {
        await changeVoices(gone: candidate.id) { try await $0.discardCandidate(id: candidate.id) } != nil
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

    /// The voice of books in this language that have none of their own.
    public func setDefaultVoice(_ voice: StudioVoice, language: VoiceLanguage) async {
        await changeVoices(apply: { prefs = $0 }) { try await $0.setDefaultVoice(id: voice.id, language: language) }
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
            await loadVoiceLibrary()
            guard generation == connectionGeneration else { return nil }
            if let menus = try? await fromService({ try await $0.voices() }) { voices = menus }
            return generation == connectionGeneration ? answer : nil
        } catch {
            report(error)
            return nil
        }
    }
}
