import Foundation

// The pure parts of the Voices page and the voice menus: their words, what is listed where, names, ticks, estimates.

/// What the page keeps while you are elsewhere in the Studio.
public struct VoicesPageState: Equatable, Sendable {
    /// The language samples are played in: as chosen for the open book, else what the page started with (`start`).
    public var language: VoiceLanguage {
        get { chosenLanguage ?? startLanguage }
        set { chosenLanguage = newValue }
    }
    private var chosenLanguage: VoiceLanguage?
    private var startLanguage = VoiceLanguage.english
    /// The book that was open when the page was; nil: the page hasn't been open.
    private var startedWith: String??
    package var ticks = VoiceTicks()
    /// What is typed in Find a voice; gone with the page.
    package var query = ""
    /// Jobs that broke off and that you are done with (`DismissedJobs`).
    var dismissedJobs: Set<String> = []
    public var sheet: VoiceSheet?
    /// The voice just kept: the page goes to it and marks it for a moment.
    package var kept: String?
    /// Just discarded, each with its Undo.
    var discarded: [DiscardedVoices] = []

    public init() {}

    /// The page opens, with this book open (or none), whose text is in `language`. What you chose holds for the same book.
    mutating func start(with book: String?, in language: VoiceLanguage) {
        if let startedWith, startedWith != book { chosenLanguage = nil }
        startedWith = .some(book)
        startLanguage = language
    }
}

public enum VoiceSheet: Identifiable, Equatable, Sendable {
    /// New voices…, opened for this language.
    case new(VoiceLanguage)
    case keep(VoiceCandidate)
    case rename(StudioVoice)

    public var id: String {
        switch self {
        case .new: "new"
        case .keep(let candidate): "keep:\(candidate.id)"
        case .rename(let voice): "rename:\(voice.id)"
        }
    }
}

extension AppState {
    private static let samplesKey = "voices.samplesIn"

    /// Samples in the open book's language: a voice for it is what one comes for. With no book open, in the one chosen last.
    func startVoicesPage() {
        let last = libraryDefaults?.string(forKey: Self.samplesKey).flatMap(VoiceLanguage.init(rawValue:)) ?? .english
        voicesPage.start(with: selectedBookID, in: selectedBookID == nil ? last : textLanguage(selectedBookID))
    }

    func chooseSamples(in language: VoiceLanguage) {
        voicesPage.language = language
        libraryDefaults?.set(language.rawValue, forKey: Self.samplesKey)
    }
}

// MARK: - Words

enum VoiceText {
    static func pitch(_ band: VoiceBand) -> String {
        band == .unknown ? "pitch not measured yet" : "\(band.title.lowercased()) pitch"
    }

    /// "Mandarin, lower pitch"
    static func sound(_ language: VoiceLanguage, _ band: VoiceBand) -> String { "\(language.title), \(pitch(band))" }

    /// "Mandarin, lower pitch, made with Drama 3"
    static func line(_ voice: StudioVoice) -> String {
        [sound(voice.language, voice.band), made(voice)].compactMap { $0 }.joined(separator: ", ")
    }

    private static func made(_ voice: StudioVoice) -> String? {
        switch voice.made {
        case .builtin: voice.removable ? "added by hand" : "comes with Lectern"
        case .hand: "added by hand"
        case .drama: "made with Drama 3"
        case .qwen: voice.description.map { "made from “\($0)”" } ?? "made from a description"
        case .unknown: nil
        }
    }

    /// "Mandarin, higher pitch, 262 characters a minute"
    static func line(_ candidate: VoiceCandidate) -> String {
        [sound(candidate.language, candidate.band), pace(candidate), candidate.description.map { "from “\($0)”" }]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private static func pace(_ candidate: VoiceCandidate) -> String? {
        guard let pace = candidate.pace else { return nil }
        switch candidate.paceUnit {
        case .wpm: return "\(Int(pace.rounded())) words a minute"
        case .cpm: return "\(Int(pace.rounded())) characters a minute"
        case .unknown: return nil
        }
    }

    /// What the job that makes voices is at: "Voice 3 of 12". `isBehind`: another one goes first.
    static func progress(_ job: JobSummary, isBehind: Bool = false) -> String {
        switch job.status {
        case .running: job.current ?? ""
        case .queued: isBehind ? "After the voices above" : "Starts in a moment"
        case .failed: "Stopped with an error" + made(job)
        default: PauseText.describe(job)
        }
    }

    /// ", 4 of 12 made"
    static func made(_ job: JobSummary) -> String { job.phases["voices"].map { ", \($0.done) of \($0.total) made" } ?? "" }

    /// What made a job break off, and what to do: the service says it as its program does ("RuntimeError: …").
    static func whatWentWrong(_ message: String?) -> String {
        let message = message ?? "", lowercased = message.lowercased()
        if lowercased.contains("no space left") { return "The Studio's disk is full. Free some space there, then press Resume." }
        if lowercased.contains("memory") { return "The Studio ran out of memory. Close other big apps there, then press Resume." }
        if !message.isEmpty, message.prefixMatch(of: /[A-Za-z_.]+:/) == nil { return message }
        return "The Studio couldn't make the next voice. Press Resume to try again. If it stops again, restart the service first."
    }

    /// Why Remove is off; empty when it isn't.
    static func reasonsToStay(_ voice: StudioVoice) -> [String] {
        guard voice.removable else {
            return [voice.made == .builtin ? "It comes with Lectern" : "It was added by hand, to config/voices.toml: take it out there"]
        }
        return voice.usedBy.map { use in
            switch use {
            case .render: neededBy(voice.usedByBooks)
            case .default:
                // The service's own default is no language's.
                voice.defaultFor.isEmpty ? "It is the voice Zotero uses by default"
                    : "It is the default for " + voice.defaultFor.map(\.title).joined(separator: " and ")
            case .unsure: "It was a default until just now, and the voices haven't been read again since"
            case .unknown: "The Studio still uses it"
            }
        }
    }

    /// The books by name, each once; from a service that doesn't say, none.
    private static func neededBy(_ books: [String]) -> String {
        let names = books.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .map { "“\($0.count > 40 ? $0.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : $0)”" }
        guard !names.isEmpty else { return "An unfinished render or take, or a failed render, uses it" }
        let shown = names.count > 3 ? names.prefix(2) + ["\(names.count - 2) more books"] : names[...]
        return "\(shown.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) \(names.count == 1 ? "needs" : "need") it: "
            + "a render or take isn't finished, or a render failed"
    }

    /// Asked before a voice is removed. Which voice Zotero reads with is set in OpenReader, so nothing here can tell.
    static let removal = "What it has read stays. Its recording is set aside on the Studio, not deleted. "
        + "If Zotero reads with this voice, choose another one there first."

    /// Said of a voice whose sample isn't made yet, and which another model reads than the one in use.
    static let anotherModel = "To make this sample, the Studio loads another model first. If Zotero asks for speech in those seconds, it waits. "
        + "Once made, the sample is kept."

    /// Said of a voice made from speech in another language than the book's text. That it sounds accented isn't known.
    static func languageNote(voice: VoiceLanguage, book: VoiceLanguage) -> String? {
        guard voice != book, voice != .unknown, book != .unknown else { return nil }
        return "This voice was made from \(voice.title) speech. \(book == .chinese ? "Chinese" : book.title) may sound accented."
    }
}

// MARK: - Names

enum VoiceNames {
    static let limit = 60

    /// Trees, stones, water and weather: they say nothing of a voice.
    static let all = [
        "Alder", "Basalt", "Cedar", "Delta", "Ember", "Flint", "Grove", "Heath", "Inlet", "Juniper", "Kelp", "Larch", "Meadow", "Nettle",
        "Orchard", "Pebble", "Quartz", "Reed", "Sorrel", "Thicket", "Upland", "Vale", "Willow", "Yarrow", "Birch", "Cove", "Drift", "Fjord",
        "Glade", "Harbor", "Lichen", "Marsh", "Prairie", "Ridge", "Slate", "Tundra",
    ]

    /// A name no voice has; the same one each time it is asked, and another for the next seed.
    static func suggestion(for candidate: VoiceCandidate, taken: [String]) -> String {
        let start = candidate.seed ?? candidate.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        let turned = all.indices.map { all[(start % all.count + all.count + $0) % all.count] }
        return turned.first { !isTaken($0, taken) }
            ?? (2...).lazy.map { "\(turned[0]) \($0)" }.first { !isTaken($0, taken) } ?? turned[0]
    }

    /// What is wrong with a name, in words; nil also for an empty one, which needs none.
    static func problem(_ name: String, taken: [String]) -> String? {
        let name = trimmed(name)
        if name.unicodeScalars.count > limit { return "A name can be at most \(limit) characters long." }
        if !name.isEmpty, let other = taken.first(where: { isSame($0, name) }) { return "Another voice is called \(other)." }
        return nil
    }

    static func isUsable(_ name: String, taken: [String]) -> Bool { !trimmed(name).isEmpty && problem(name, taken: taken) == nil }

    static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func isTaken(_ name: String, _ taken: [String]) -> Bool { taken.contains { isSame($0, name) } }
    private static func isSame(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}

// MARK: - New voices

/// The voices to keep or discard: the last batch, those from before, and what wasn't usable.
struct NewVoiceList: Equatable {
    /// Of the last batch, as they came: one that comes in moves none of the others.
    var fresh: [VoiceCandidate]
    /// The newest first. No news: they stand under your voices.
    var earlier: [VoiceCandidate]
    /// Of the last batch. The command line said itself what it couldn't use.
    var rejected: [VoiceCandidate]
    private var noneUsable: Bool

    /// `jobs`: those that make voices. The last batch is what came since the first of the unfinished ones was asked for, or
    /// since the newest; voices made with the command line have no job. `keeping`: just discarded, they keep their places.
    init(_ listed: [VoiceCandidate], jobs: [JobSummary], keeping discarded: [VoiceCandidate] = []) {
        let held = Set(discarded.map(\.id))
        let candidates = held.isEmpty ? listed : listed.filter { !held.contains($0.id) } + discarded
        let asked = jobs.filter(\.status.isActive).map(\.createdAt).min() ?? jobs.map(\.createdAt).max()
        let began = asked?.rounded(.down)   // `madeAt` is in whole seconds
        let sorted = candidates.sorted { ($0.madeAt, $0.id) < ($1.madeAt, $1.id) }
        let batch = began.map { began in sorted.filter { $0.madeAt >= began } }
        let isRejected = { (c: VoiceCandidate) in c.status == .rejected || c.status == .revoiceFailed }
        fresh = (batch ?? []).filter { $0.status == .candidate }
        earlier = sorted.filter { $0.status == .candidate && (began == nil || $0.madeAt < began!) }.reversed()
        rejected = (batch ?? []).filter(isRejected)
        noneUsable = batch.map { !$0.isEmpty && $0.allSatisfy(isRejected) } ?? false
    }

    /// The last batch leaves nothing to decide on, and nothing to say.
    var isEmpty: Bool { fresh.isEmpty && !noneUsable }

    /// A few from before stand open while there is no new batch.
    var opensEarlier: Bool { fresh.isEmpty && earlier.count <= 6 }

    /// Those of `fresh` and `earlier` with this in their name or in the line under it.
    func matching(_ query: String) -> [VoiceCandidate] {
        (fresh + earlier).filter { VoiceSearch.has(query, in: [$0.title, VoiceText.line($0)] + $0.language.otherNames) }
    }

    /// "3 weren't usable"
    var rejectedTitle: String {
        if noneUsable { return rejected.count == 1 ? "The last one wasn't usable" : "None of the last \(rejected.count) were usable" }
        return rejected.count == 1 ? "1 wasn't usable" : "\(rejected.count) weren't usable"
    }
}

extension AppState {
    /// How many new voices of the last batch wait for you to keep or discard them (the sidebar's badge).
    var newVoicesWaiting: Int {
        NewVoiceList(voiceLibrary?.candidates ?? [], jobs: jobs.values.filter { $0.kind == .voices }).fresh.count
    }
}

extension AppState {
    /// A sample that isn't made yet, of a voice that another model reads than the default voice's (the 8-bit narrator's).
    func sampleLoadsAnotherModel(_ voice: StudioVoice, in language: VoiceLanguage) -> Bool {
        guard !voice.hasSample(in: language), let model = voices.first(where: { $0.id == voice.id })?.model,
              let usual = voices.first(where: { $0.id == prefs?.defaultVoice })?.model else { return false }
        return model != usual && status?.models.loaded.contains { $0.key == model } != true
    }
}

enum VoiceEstimate {
    /// Two takes further apart than this weren't made one after the other.
    private static let longest = 120.0

    static func seconds(_ count: Int, method: VoiceOrigin, candidates: [VoiceCandidate]) -> Double {
        Double(count) * (measured(method, candidates) ?? usual(method))
    }

    /// "About 2 min"
    static func text(_ count: Int, method: VoiceOrigin, candidates: [VoiceCandidate]) -> String {
        "About \(Format.duration(max(60, seconds(count, method: method, candidates: candidates))))"
    }

    /// The usual time from one take of this method to the next, once there are a few to go by.
    private static func measured(_ method: VoiceOrigin, _ candidates: [VoiceCandidate]) -> Double? {
        let times = candidates.filter { $0.method == method }.map(\.madeAt).sorted()
        let gaps = zip(times.dropFirst(), times).map(-).filter { $0 > 0 && $0 <= longest }.sorted()
        return gaps.count >= 3 ? gaps[gaps.count / 2] : nil
    }

    /// Before any were made: Drama 3 reads at 0.58 of real time and Qwen at 0.28 (`results/BENCHMARKS.md`), the passage is
    /// about 20 s long, and Drama 3 reads it again in a voice of Qwen's. A guess on top: 3 s to check a take.
    private static func usual(_ method: VoiceOrigin) -> Double { method == .qwen ? 24 : 15 }
}

// MARK: - The list

/// The voices ticked to be compared, at most two.
package struct VoiceTicks: Equatable, Sendable {
    private var ids: [String] = []

    /// A third takes the place of the one ticked first. `among`: the voices there are; one that was removed keeps no place.
    package mutating func toggle(_ id: String, among voices: [StudioVoice]? = nil) {
        if let voices { ids.removeAll { id in !voices.contains { $0.id == id } } }
        ids = contains(id) ? ids.filter { $0 != id } : (ids + [id]).suffix(2)
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Those still there, in the order they were ticked.
    func voices(in voices: [StudioVoice]) -> [StudioVoice] { ids.compactMap { id in voices.first { $0.id == id } } }
}

/// Play both: two voices saying the same words. A voice's sample in its own language is the recording it was made from, a
/// whole passage; in the other languages it is two short sentences.
enum VoiceCompare {
    /// Whether the service has these voices say the short sentences in this language, their own included.
    static func sameWords(_ voices: [StudioVoice], in language: VoiceLanguage) -> Bool {
        voices.allSatisfy { $0.language != language || $0.shortSample != nil }
    }

    /// What to know of the two when it doesn't.
    static func note(_ voices: [StudioVoice], in language: VoiceLanguage, name: (StudioVoice) -> String) -> String? {
        let own = voices.filter { $0.language == language }
        guard !sameWords(voices, in: language), let first = own.first else { return nil }
        return own.count == voices.count ? "Each plays the recording it was made from."
            : "Different words: \(name(first)) plays the recording it was made from."
    }
}

extension VoiceLanguage {
    /// What else one may look for it by: the page itself says 中文, and Chinese.
    var otherNames: [String] { self == .chinese ? ["Chinese", "中文"] : [] }
}

/// Find a voice: looks through the voices and the new ones.
enum VoiceSearch {
    /// More voices than this, or as many made earlier, get the field.
    static let above = 12

    static func has(_ query: String, in texts: [String]) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || texts.contains { MenuFieldModel.has(query, $0) }
    }
}

extension VoiceLibrary {
    /// Those with this in their name or in the line under it, or that speak it.
    func voices(matching query: String) -> [StudioVoice] {
        voices.filter { VoiceSearch.has(query, in: [name(of: $0.id) ?? $0.name, VoiceText.line($0)] + $0.language.otherNames) }
    }

    /// Every voice's name as it is shown, except this one's.
    func names(except id: String? = nil) -> [String] { voices.filter { $0.id != id }.map { name(of: $0.id) ?? $0.name } }
}

extension StudioPrefs {
    /// The voice of a book that has none of its own.
    func defaultVoice(for language: VoiceLanguage) -> String {
        language == .chinese ? defaultVoiceChinese?.nilIfEmpty ?? defaultVoice : defaultVoice
    }
}
