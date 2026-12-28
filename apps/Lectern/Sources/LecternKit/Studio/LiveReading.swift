import Foundation

// Live reading (live-reading round): a chapter that isn't rendered is read aloud on demand by
// Drama 3, like OpenReader reads a paper in Zotero. The app asks the service for *pieces* (whole
// sentences of one paragraph, `POST …/sections/{sid}/live`), plays them back to back and asks for
// the next ones while one plays. Everything here is pure so it can be tested; `AppState` runs it.

/// `POST /studio/books/{id}/sections/{sid}/live`: sentences of a paragraph (or the spoken title,
/// `sNN.title`) read now by Drama 3. `audio` is MP3 (sent as base64) ending with the pause a
/// render leaves after it; `sentences` are the piece's sentences in order, offsets in the
/// paragraph's text (as the section text's spans) and times in this audio.
public struct LivePiece: Decodable, Sendable, Equatable {
    public var key: String
    public var sectionId: String
    public var paragraphId: String
    public var startSentence: Int
    public var endSentence: Int
    /// The voice it was read with (the book's last render or take, else the Studio default).
    public var voice: String
    /// It came from the service's audio cache.
    public var cached: Bool
    public var format: String
    public var durationS: Double
    public var pauseAfterS: Double
    public var sentences: [TextTiming]
    public var audio: Data

    enum CodingKeys: String, CodingKey {
        case key, sectionId, paragraphId, startSentence, endSentence, voice, cached, format, durationS, pauseAfterS, sentences, audio
    }

    public init(key: String, sectionId: String, paragraphId: String, startSentence: Int, endSentence: Int, voice: String,
                cached: Bool = false, format: String = "mp3", durationS: Double, pauseAfterS: Double = 0,
                sentences: [TextTiming], audio: Data) {
        self.key = key
        self.sectionId = sectionId
        self.paragraphId = paragraphId
        self.startSentence = startSentence
        self.endSentence = endSentence
        self.voice = voice
        self.cached = cached
        self.format = format
        self.durationS = durationS
        self.pauseAfterS = pauseAfterS
        self.sentences = TextTiming.monotonic(sentences)
        self.audio = audio
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? { (try? c.decodeIfPresent(type, forKey: key)) ?? nil }
        paragraphId = try c.decode(String.self, forKey: .paragraphId)
        key = value(String.self, .key) ?? ""
        sectionId = value(String.self, .sectionId) ?? String(paragraphId.split(separator: ".").first ?? "")
        startSentence = max(0, value(Int.self, .startSentence) ?? 0)
        sentences = TextTiming.monotonic(c.lenientList(TextTiming.self, forKey: .sentences))
        endSentence = max(startSentence, value(Int.self, .endSentence) ?? startSentence + sentences.count)
        voice = value(String.self, .voice) ?? ""
        cached = value(Bool.self, .cached) ?? false
        format = value(String.self, .format) ?? "mp3"
        pauseAfterS = max(0, value(Double.self, .pauseAfterS) ?? 0)
        durationS = max(0, value(Double.self, .durationS) ?? (sentences.last?.t1 ?? 0) + pauseAfterS)
        audio = value(String.self, .audio).flatMap { Data(base64Encoded: $0) } ?? Data()
    }

    /// The file extension its audio plays from.
    public var fileExtension: String { ["mp3", "m4a", "aac", "wav"].contains(format) ? format : "mp3" }
}

/// The pieces a chapter is read live in: whole sentences of one paragraph, grouped up to `maxBytes`
/// (UTF-8) — a sentence longer than that is a piece of its own; the title and each heading are
/// one. The grouping depends on the text only, never on where you start, so a piece is the same
/// request (and the same cache entry on the service) every time.
public struct LivePlan: Equatable, Sendable {
    public struct Piece: Equatable, Hashable, Sendable {
        /// Its paragraph's index in the document's segments.
        public var segment: Int
        public var paragraphID: String
        /// Sentences [start, end) of the paragraph.
        public var start: Int
        public var end: Int

        public init(segment: Int, paragraphID: String, start: Int, end: Int) {
            self.segment = segment
            self.paragraphID = paragraphID
            self.start = start
            self.end = end
        }

        public func contains(_ ref: SentenceRef) -> Bool { ref.segment == segment && start <= ref.sentence && ref.sentence < end }
    }

    /// ~13 s of speech: a click waits for at most one piece (Drama 3 makes audio at ~0.6× real time).
    public static let maxBytes = 200

    public var pieces: [Piece]

    public init(segments: [TakeSegment], maxBytes: Int = LivePlan.maxBytes) {
        var pieces: [Piece] = []
        for (i, segment) in segments.enumerated() where !segment.sentences.isEmpty {
            let isText = (segment.kind ?? .text) == .text && !segment.paragraphId.hasSuffix(".title")
            guard isText else {
                pieces.append(Piece(segment: i, paragraphID: segment.paragraphId, start: 0, end: segment.sentences.count))
                continue
            }
            var start = 0, bytes = 0
            for (k, sentence) in segment.sentences.enumerated() {
                let size = sentence.text(in: segment.text).utf8.count
                if k > start, bytes + size > maxBytes {
                    pieces.append(Piece(segment: i, paragraphID: segment.paragraphId, start: start, end: k))
                    start = k
                    bytes = 0
                }
                bytes += size
            }
            pieces.append(Piece(segment: i, paragraphID: segment.paragraphId, start: start, end: segment.sentences.count))
        }
        self.pieces = pieces
    }

    public var isEmpty: Bool { pieces.isEmpty }

    /// The piece a sentence is read in.
    public func index(of ref: SentenceRef) -> Int? { pieces.firstIndex { $0.contains(ref) } }

    /// The first piece of a paragraph (segment), or of the first one after it that has any.
    public func firstIndex(atOrAfter segment: Int) -> Int? { pieces.firstIndex { $0.segment >= segment } }

    /// The pieces to have ready or on their way while `current` plays: to the end of the next
    /// paragraph (gapless across paragraphs), at least `minAhead` and at most `maxAhead` beyond it.
    public func window(from current: Int, minAhead: Int = 2, maxAhead: Int = 8) -> ClosedRange<Int> {
        guard pieces.indices.contains(current) else { return current...current }
        let here = pieces[current].segment
        let nextParagraph = pieces[(current + 1)...].first { $0.segment != here }?.segment
        var last = current
        if let nextParagraph {
            last = pieces.lastIndex { $0.segment == nextParagraph } ?? current
        } else {
            last = pieces.count - 1
        }
        last = min(max(last, current + minAhead), current + maxAhead, pieces.count - 1)
        return current...max(current, last)
    }
}

/// A piece the service read, ready to play: its sentences' times and the audio file.
public struct LiveAudio: Equatable, Sendable {
    public var sentences: [TextTiming]
    public var durationS: Double
    public var file: URL?

    public init(sentences: [TextTiming], durationS: Double, file: URL?) {
        self.sentences = sentences
        self.durationS = durationS
        self.file = file
    }
}

/// A chapter being read live: its plan, the piece playing (or waited for), what has come back and
/// what is on its way.
public struct LiveSession: Equatable, Sendable {
    /// The chapter as it was when the reading began, whose segments the plan indexes. The Read page may show another by
    /// now: the chapter's render, once that is done.
    public let document: ReaderDocument
    public let plan: LivePlan
    /// The voice asked for (nil: the book's voice, which the service chooses).
    public var requestedVoice: String?
    /// The voice the service read with (from its first answer).
    public var voice: String?
    /// The piece playing, or waited for.
    public var current: Int
    /// Where in `current` to start: its sentence you clicked (nil: its start).
    public var startSentence: Int?
    public var ready: [Int: LiveAudio] = [:]
    public var inFlight: Set<Int> = []
    /// Why the last piece couldn't be read (shown in the player; a click tries again).
    public var failure: String?
    /// Requests sent for the session's pieces (each piece at most once while it is wanted).
    public static let maxInFlight = 2

    public init(document: ReaderDocument, current: Int, startSentence: Int? = nil, voice: String? = nil) {
        self.document = document
        plan = LivePlan(segments: document.segments)
        self.current = current
        self.startSentence = startSentence
        self.requestedVoice = voice
    }

    public var bookID: String { document.bookID }
    public var sectionID: String { document.sectionID }

    /// The piece to play hasn't come back yet.
    public var isWaiting: Bool { ready[current] == nil }

    /// The piece to play is here or on its way.
    var isAskedFor: Bool { ready[current] != nil || inFlight.contains(current) }

    /// The last piece of the chapter.
    public func isLast(_ piece: Int) -> Bool { piece == plan.pieces.count - 1 }

    /// The pieces to ask for now, in reading order: those in the window that are neither here nor
    /// on their way, as many as `maxInFlight` allows.
    public func requests(maxInFlight: Int = LiveSession.maxInFlight) -> [Int] {
        guard plan.pieces.indices.contains(current), failure == nil else { return [] }
        let room = max(0, maxInFlight - inFlight.count)
        return Array(plan.window(from: current).filter { ready[$0] == nil && !inFlight.contains($0) }.prefix(room))
    }

    /// Jumps to a piece (a click elsewhere in the chapter): what is on its way and outside the new
    /// window is no longer wanted (the caller cancels those requests).
    public mutating func jump(to piece: Int, sentence: Int?) -> Set<Int> {
        current = piece
        startSentence = sentence
        failure = nil
        let window = plan.window(from: piece)
        let dropped = inFlight.filter { !window.contains($0) }
        inFlight.subtract(dropped)
        return dropped
    }

    /// Where in a piece's audio a sentence starts (0: its start).
    public func startTime(piece: Int, sentence: Int?) -> Double {
        guard let sentence, plan.pieces.indices.contains(piece), let audio = ready[piece] else { return 0 }
        let k = sentence - plan.pieces[piece].start
        return audio.sentences.indices.contains(k) ? max(0, audio.sentences[k].t0 - 0.05) : 0
    }

    /// What the text highlights at a time in a piece: its paragraph and sentence.
    public func cursor(piece: Int, time: Double) -> PlaybackCursor? {
        guard plan.pieces.indices.contains(piece) else { return nil }
        let p = plan.pieces[piece]
        let k = ready[piece].flatMap { TimingLookup.lastStarted($0.sentences, at: time) } ?? 0
        return PlaybackCursor(segment: p.segment, highlight: .sentence(min(p.start + k, p.end - 1)))
    }

    /// The sentence a piece starts at while it is waited for (the page shows where reading begins).
    public var waitingCursor: PlaybackCursor? {
        guard plan.pieces.indices.contains(current) else { return nil }
        let p = plan.pieces[current]
        return PlaybackCursor(segment: p.segment, highlight: .sentence(startSentence ?? p.start))
    }

    /// How far into the chapter the voice is, by piece (the player's bar).
    public var fraction: Double {
        plan.pieces.count > 1 ? Double(current) / Double(plan.pieces.count - 1) : 0
    }
}

/// The player's words while a chapter is read live.
public enum LiveStatus {
    /// Waiting for a piece: Drama 3 is being loaded (or the LLM unloaded to make room) when it
    /// isn't resident, else the sentence is being read.
    public static func waiting(drama3Loaded: Bool, llmLoaded: Bool) -> String {
        (!drama3Loaded || llmLoaded) ? "Loading the voice…" : "Reading ahead…"
    }

    /// One quiet line while a render is under way: listening goes first.
    public static let renderPauses = "Rendering pauses while you listen."

    /// A loaded TTS model is Drama 3.
    public static func drama3Loaded(_ status: StudioStatus?) -> Bool {
        status?.models.loaded.contains { $0.key.hasPrefix("drama3") } ?? false
    }

    /// A render is running or waiting for its turn on the GPU (listening pauses it).
    public static func renderActive(_ status: StudioStatus?) -> Bool {
        guard let job = status?.job else { return false }
        return job.kind == .render && (job.status == .running || job.status == .waiting)
    }
}

extension PlaybackCursor {
    /// A cursor on a sentence (live reading highlights sentences, never words).
    public init(segment: Int, highlight: TextHighlight) {
        self.segment = segment
        self.highlight = highlight
    }
}

extension BookSection {
    /// What the narrator reads first: "Chapter 3. Snow-Storms." (the service's `Section.spoken_title`:
    /// the label and the title without trailing punctuation, joined by ". ", ending with "."; "" with neither).
    public var spokenTitle: String {
        func clean(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = t.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) || ".:;,".unicodeScalars.contains(last) {
                t.unicodeScalars.removeLast()
            }
            return t
        }
        let parts = [label, title].map(clean).filter { !$0.isEmpty }
        return parts.isEmpty ? "" : parts.joined(separator: ". ") + "."
    }
}
