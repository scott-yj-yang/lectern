import Foundation

// The Read page (reader round): read a book like in Books, and play its rendered chapters from
// any sentence with the text following the voice. Everything here is pure so it can be tested;
// `ReaderView` and `AppState` only call it.

/// The Read page's two views of a chapter: the text Lectern extracted (what the narrator read,
/// exact sync), or the EPUB's own page (its styles and images, synced on the paragraphs read).
public enum ReaderViewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case text = "Text", original = "Original"
    public var id: String { rawValue }
}

/// The sizes A− / A+ step through (points of the body text).
public enum ReaderTextSize {
    public static let steps: [Double] = [13, 14, 15, 16, 17, 18, 20, 22, 24, 27, 30]
    public static let standard = 17.0

    public static func larger(than size: Double) -> Double { steps.first { $0 > size + 0.01 } ?? steps[steps.count - 1] }
    public static func smaller(than size: Double) -> Double { steps.last { $0 < size - 0.01 } ?? steps[0] }
    public static func canGrow(_ size: Double) -> Bool { size < steps[steps.count - 1] - 0.01 }
    public static func canShrink(_ size: Double) -> Bool { size > steps[0] + 0.01 }
    public static func clamped(_ size: Double) -> Double {
        size.isFinite ? min(steps[steps.count - 1], max(steps[0], size)) : standard
    }
}

/// What the Read page remembers for a book: the chapter, how it looked (the paragraph you were
/// at is kept apart, see `ReaderMemory.paragraph`, because it changes as you scroll).
public struct ReaderPlace: Codable, Equatable, Sendable {
    public var sectionID: String?
    public var view: ReaderViewMode
    /// nil: light or dark with the app.
    public var theme: ReaderTheme?
    public var textSize: Double
    /// The voice chapters that aren't rendered are read live with (nil: the book's own, which the
    /// service picks: its last render or take, else the Studio default).
    public var liveVoice: String?
    /// nil: the usual serif (`ReaderFont.standard`), and the book's own fonts in the Original view.
    public var font: ReaderFont?
    public var chineseFont: ChineseFont
    public var spacing: ReaderSpacing
    public var width: ReaderWidth
    public var highlight: HighlightStyle
    public var tint: HighlightTint
    /// Scrolling or pages (the Text view; the Original view scrolls).
    public var advance: AdvanceMode
    public var columns: ReaderColumns

    public init(sectionID: String? = nil, view: ReaderViewMode = .text, theme: ReaderTheme? = nil,
                textSize: Double = ReaderTextSize.standard, liveVoice: String? = nil,
                font: ReaderFont? = nil,
                chineseFont: ChineseFont = .automatic,
                spacing: ReaderSpacing = .normal,
                width: ReaderWidth = .normal,
                highlight: HighlightStyle = .marker,
                tint: HighlightTint = .yellow,
                advance: AdvanceMode = .scrollWithVoice,
                columns: ReaderColumns = .two) {
        self.sectionID = sectionID
        self.view = view
        self.theme = theme
        self.textSize = textSize
        self.liveVoice = liveVoice
        self.font = font
        self.chineseFont = chineseFont
        self.spacing = spacing
        self.width = width
        self.highlight = highlight
        self.tint = tint
        self.advance = advance
        self.columns = columns
    }

    /// What places stored before the choice of `advance` have.
    private enum OldKeys: String, CodingKey { case layout }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sectionID = (try? c.decodeIfPresent(String.self, forKey: .sectionID)) ?? nil
        view = ((try? c.decodeIfPresent(ReaderViewMode.self, forKey: .view)) ?? nil) ?? .text
        theme = (try? c.decodeIfPresent(ReaderTheme.self, forKey: .theme)) ?? nil
        textSize = ReaderTextSize.clamped(((try? c.decodeIfPresent(Double.self, forKey: .textSize)) ?? nil) ?? ReaderTextSize.standard)
        liveVoice = (try? c.decodeIfPresent(String.self, forKey: .liveVoice)) ?? nil
        font = (try? c.decodeIfPresent(ReaderFont.self, forKey: .font)) ?? nil
        chineseFont = ((try? c.decodeIfPresent(ChineseFont.self, forKey: .chineseFont)) ?? nil) ?? .automatic
        spacing = ((try? c.decodeIfPresent(ReaderSpacing.self, forKey: .spacing)) ?? nil) ?? .normal
        width = ((try? c.decodeIfPresent(ReaderWidth.self, forKey: .width)) ?? nil) ?? .normal
        highlight = ((try? c.decodeIfPresent(HighlightStyle.self, forKey: .highlight)) ?? nil) ?? .marker
        tint = ((try? c.decodeIfPresent(HighlightTint.self, forKey: .tint)) ?? nil) ?? .yellow
        let layout = (try? decoder.container(keyedBy: OldKeys.self).decodeIfPresent(ReaderLayout.self, forKey: .layout)) ?? nil
        advance = ((try? c.decodeIfPresent(AdvanceMode.self, forKey: .advance)) ?? nil) ?? AdvanceMode(layout ?? .scroll)
        columns = ((try? c.decodeIfPresent(ReaderColumns.self, forKey: .columns)) ?? nil) ?? .two
    }

    /// How the page looks, without the chapter and the voice, which are one book's.
    var look: ReaderPlace {
        var look = self
        (look.sectionID, look.liveVoice) = (nil, nil)
        return look
    }

    /// The place of `other` in what the Aa menu shows of this one: its chapter, its voice, and Text or Original stay.
    func dressing(_ other: ReaderPlace) -> ReaderPlace {
        var place = self
        (place.sectionID, place.liveVoice, place.view) = (other.sectionID, other.liveVoice, other.view)
        return place
    }

    /// Nothing in the Aa menu is changed.
    var hasUsualLook: Bool { self == ReaderPlace().dressing(self) }
}

/// The Read page's memory in UserDefaults: per book its place (one JSON value) and the paragraph
/// at the top of the page; the look used last is what a book opened for the first time starts with.
public final class ReaderMemory {
    public static let placePrefix = "reader.place."
    public static let paragraphPrefix = "reader.paragraph."
    public static let lookKey = "reader.look"
    public static let continueKey = "reader.continue"
    public static let rateKey = "reader.rate"
    static let keepContentsKey = "reader.keepContents"
    static let keepLibraryKey = "reader.keepLibrary"
    static let fadeToolbarKey = "reader.fadeToolbar"

    /// nil: kept in memory only (previews, `--demo`, tests).
    private let defaults: UserDefaults?
    private var volatile: [String: Any] = [:]
    /// The last place to the line, and the paragraph stored with it. Not stored itself: it changes with every scroll, and a
    /// book opens at a paragraph's start.
    private var spot: (bookID: String, spot: ReaderSpot, paragraphID: String)?

    public init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    private func value(_ key: String) -> Any? { defaults.map { $0.object(forKey: key) } ?? volatile[key] }

    private func set(_ value: Any?, _ key: String) {
        if let defaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        } else {
            volatile[key] = value
        }
    }

    public func place(bookID: String) -> ReaderPlace { storedPlace(bookID: bookID) ?? lookOfNewBooks }

    /// nil: the book was never opened.
    func storedPlace(bookID: String) -> ReaderPlace? {
        (value(Self.placePrefix + bookID) as? Data).flatMap { try? JSONDecoder().decode(ReaderPlace.self, from: $0) }
    }

    /// What a book opened for the first time starts with.
    var lookOfNewBooks: ReaderPlace {
        (value(Self.lookKey) as? Data).flatMap { try? JSONDecoder().decode(ReaderPlace.self, from: $0) }?.look ?? ReaderPlace()
    }

    public func save(_ place: ReaderPlace, bookID: String) {
        guard let data = try? JSONEncoder().encode(place) else { return }
        set(data, Self.placePrefix + bookID)
        if let lookData = try? JSONEncoder().encode(place.look) { set(lookData, Self.lookKey) }
    }

    private var storedBookIDs: [String] {
        let stored = defaults.map { Array($0.dictionaryRepresentation().keys) } ?? Array(volatile.keys)
        return stored.filter { $0.hasPrefix(Self.placePrefix) }.map { String($0.dropFirst(Self.placePrefix.count)) }
    }

    /// Every book you have opened looks like this one, and so will new ones. Each keeps its own place (`dressing`). Returns the
    /// looks they had.
    @discardableResult
    func useLook(_ look: ReaderPlace) -> ReaderLooksBefore {
        var before = ReaderLooksBefore(given: look.look, places: [:], ofNewBooks: lookOfNewBooks)
        for bookID in storedBookIDs {
            let place = place(bookID: bookID)
            before.places[bookID] = place
            save(look.dressing(place), bookID: bookID)
        }
        setLookOfNewBooks(look.look)   // the last one saved wrote its own Text or Original
        return before
    }

    /// The looks from before `useLook`. A book keeps the chapter it is at by now, and another look it was given since.
    func takeBack(_ before: ReaderLooksBefore) {
        let ofNewBooks = lookOfNewBooks
        for bookID in storedBookIDs {
            let place = place(bookID: bookID)
            guard place.looksLike(before.given) else { continue }
            save((before.places[bookID] ?? before.ofNewBooks).dressing(place), bookID: bookID)
        }
        setLookOfNewBooks(ofNewBooks.looksLike(before.given) ? before.ofNewBooks : ofNewBooks)
    }

    private func setLookOfNewBooks(_ look: ReaderPlace) {
        if let data = try? JSONEncoder().encode(look) { set(data, Self.lookKey) }
    }

    /// The paragraph (`sNN.pNNN`) at the top of the page when you last read the book.
    public func paragraph(bookID: String) -> String? {
        value(Self.paragraphPrefix + bookID) as? String
    }

    public func saveParagraph(_ paragraphID: String, bookID: String) {
        // The page went to another paragraph since: the line isn't your place any more.
        if let spot, spot.bookID == bookID, spot.paragraphID != paragraphID { self.spot = nil }
        guard paragraph(bookID: bookID) != paragraphID else { return }
        set(paragraphID, Self.paragraphPrefix + bookID)
    }

    /// Your place to the line, so Scroll and Pages open where the other one was. `reading`: the paragraph you are reading
    /// there, when that isn't the one the line is in. Without it, the place you are at already changes nothing: Pages opened
    /// there, and the paragraph you were reading stays.
    public func saveSpot(_ spot: ReaderSpot, reading paragraphID: String? = nil, bookID: String) {
        if paragraphID == nil, let now = self.spot, now.bookID == bookID, now.spot == spot { return }
        let paragraphID = paragraphID ?? spot.paragraphID
        self.spot = (bookID, spot, paragraphID)
        saveParagraph(paragraphID, bookID: bookID)
    }

    /// Where to open this chapter: the line you were at, else the start of the remembered paragraph; nil: neither is in it.
    public func opening(bookID: String, sectionID: String) -> ReaderSpot? {
        func isHere(_ id: String?) -> Bool { ReaderNavigation.openingParagraph(remembered: id, sectionID: sectionID) != nil }
        if let spot, spot.bookID == bookID, isHere(spot.spot.paragraphID) { return spot.spot }
        return paragraph(bookID: bookID).flatMap { isHere($0) ? ReaderSpot(paragraphID: $0) : nil }
    }

    /// At a chapter's end, go on into the next one (on unless you turned it off).
    public var continuesToNextChapter: Bool {
        get { (value(Self.continueKey) as? Bool) ?? true }
        set { set(newValue, Self.continueKey) }
    }

    /// The contents stay beside the text (off: they come over it when asked for).
    var keepsContentsOpen: Bool {
        get { (value(Self.keepContentsKey) as? Bool) ?? false }
        set { set(newValue, Self.keepContentsKey) }
    }

    /// The library's sidebar stays while you read.
    var keepsLibraryOpen: Bool {
        get { (value(Self.keepLibraryKey) as? Bool) ?? false }
        set { set(newValue, Self.keepLibraryKey) }
    }

    /// The toolbar goes while something plays and the pointer rests.
    var fadesToolbar: Bool {
        get { (value(Self.fadeToolbarKey) as? Bool) ?? true }
        set { set(newValue, Self.fadeToolbarKey) }
    }

    /// The playback speed, for every kind of audio (1 when the stored one isn't offered).
    public var rate: Float {
        get {
            let stored = (value(Self.rateKey) as? Double).map(Float.init)
            return stored.flatMap { AudioPlayer.rates.contains($0) ? $0 : nil } ?? 1
        }
        set { set(Double(newValue), Self.rateKey) }
    }

    /// The book was deleted.
    public func forget(bookID: String) {
        set(nil, Self.placePrefix + bookID)
        set(nil, Self.paragraphPrefix + bookID)
        if spot?.bookID == bookID { spot = nil }
    }
}

/// A chapter as the Read page shows it: its newest rendered file's segments (times on that
/// file), or, when it has none, the section's text, read live by Drama 3 (live-reading round).
public struct ReaderDocument: Equatable, Sendable {
    public var bookID: String
    public var sectionID: String
    /// Every paragraph in reading order; the spoken title (`sNN.title`) first when a render read
    /// it, or when the chapter is read live and has one.
    public var segments: [TakeSegment]
    public var audio: ReadingAudio?
    public var timing: ReadingTiming
    public var aligning: Bool
    /// Nothing rendered: read live, piece by piece (`LivePlan`), sentence by sentence.
    public var isLive: Bool
    /// Rendered, but its text can't be timed on the file (the narrated paragraphs are gone): the finished file plays, which
    /// is this long, and a place in the text is found in it only roughly (`untimedStart`).
    var untimedLength: Double?

    public init(bookID: String, reading: SectionReading) {
        self.bookID = bookID
        sectionID = reading.sectionId
        segments = reading.segments
        audio = reading.isPlayable ? reading.audio : nil
        timing = reading.timing
        aligning = reading.aligning
        isLive = false
    }

    /// A chapter that isn't rendered: its text, read live, its spoken `title` first ("": none), as
    /// a render reads it. Its sentences can be selected like a rendered chapter's. `untimed`: how long its file is, when it
    /// is rendered after all (`untimedLength`).
    public init(bookID: String, text: SectionText, title: String, untimed: Double? = nil) {
        self.bookID = bookID
        sectionID = text.id
        let n = title.unicodeScalars.count
        let heading = TakeSegment(paragraphId: "\(text.id).title", startS: 0, endS: 0, text: title, cues: [], kind: .heading,
                                  sentences: [TextTiming(start: 0, end: n, t0: 0, t1: 0)])
        segments = (n > 0 ? [heading] : []) + text.segments
        audio = nil
        timing = .paragraphs
        aligning = false
        isLive = untimed == nil
        untimedLength = untimed
    }

    /// A rendered chapter whose file plays although its text couldn't be had.
    init(withoutText sectionID: String, bookID: String) {
        self.init(bookID: bookID, reading: SectionReading(sectionId: sectionID, rendered: false, audio: nil, timing: .paragraphs, segments: []))
    }

    public var isPlayable: Bool { (audio != nil || isLive || untimedLength != nil) && !segments.isEmpty }

    /// Played from its rendered file (times on it).
    var isRendered: Bool { audio != nil && !segments.isEmpty }

    /// Whether the chapter is in Chinese, from how it opens: a book's language is often missing, and then says English.
    var isChinese: Bool { segments.prefix(5).contains { $0.text.prefix(200).contains(where: \.isHan) } }

    /// The player item it plays as (nil: nothing to play).
    public var item: AudioPlayer.Item? {
        guard isPlayable else { return nil }
        return isLive ? .live(bookID: bookID, sectionID: sectionID) : .chapter(bookID: bookID, sectionID: sectionID)
    }

    /// What its paragraphs' drawings are kept for (a new render or new timings draw them again).
    public var id: String { "\(bookID)/\(sectionID)/\(isLive ? "live" : (audio?.jobId ?? "audio"))" }

    /// What the page is built for: these words, whoever read them. Rendered while it was read live, or rendered again, the
    /// page stays as it is, with its lines and your place in it.
    var textID: String {
        var words = Hasher()
        for segment in segments {
            words.combine(segment.paragraphId)
            words.combine(segment.text)
            words.combine(segment.kind ?? .text)
        }
        return "\(bookID)/\(sectionID)/\(words.finalize())"
    }

    /// The spoken title's index (`sNN.title`, sent as a heading): the page shows it as the
    /// chapter heading.
    public var titleIndex: Int? {
        segments.first.map { $0.paragraphId.hasSuffix(".title") } == true ? 0 : nil
    }

    public func index(ofParagraph id: String?) -> Int? {
        guard let id else { return nil }
        return segments.firstIndex { $0.paragraphId == id }
    }

    /// Where a click plays from in a rendered chapter: the sentence's start (its paragraph's while
    /// only paragraphs are timed), else the paragraph's. nil when it has no file to play.
    public func startTime(segment: Int, target: TextTarget?) -> Double? {
        guard isRendered, segments.indices.contains(segment) else { return nil }
        return SeekTarget.time(for: target, in: segments[segment])
    }

    /// Where Play starts when nothing is loaded: the paragraph you are reading, else the start.
    public func startTime(fromParagraph id: String?) -> Double {
        guard isRendered, let i = index(ofParagraph: id), i > (titleIndex ?? -1) else { return 0 }
        return segments[i].startS
    }

    /// Where a click reads from in a chapter read live: the sentence clicked, else its paragraph's
    /// first. nil when it isn't read live.
    public func liveStart(segment: Int, target: TextTarget?) -> SentenceRef? {
        guard audio == nil, segments.indices.contains(segment), !segments[segment].sentences.isEmpty else { return nil }
        if case .sentence(let s)? = target, segments[segment].sentences.indices.contains(s) {
            return SentenceRef(segment: segment, sentence: s)
        }
        return SentenceRef(segment: segment, sentence: 0)
    }

    /// Where Play reads from in a chapter read live: the paragraph you are reading, else the start
    /// (its title first).
    public func liveStart(fromParagraph id: String?) -> SentenceRef {
        guard let i = index(ofParagraph: id), i > (titleIndex ?? -1) else { return SentenceRef(segment: 0, sentence: 0) }
        return SentenceRef(segment: i, sentence: 0)
    }

    /// About where a sentence is in a file the text isn't timed on: as far into it as into the text.
    func untimedStart(_ ref: SentenceRef) -> Double {
        let lengths = segments.map { $0.text.unicodeScalars.count }, whole = lengths.reduce(0, +)
        guard let untimedLength, whole > 0, segments.indices.contains(ref.segment) else { return 0 }
        let sentences = segments[ref.segment].sentences
        let before = lengths[..<ref.segment].reduce(0, +) + (sentences.indices.contains(ref.sentence) ? sentences[ref.sentence].start : 0)
        return untimedLength * Double(before) / Double(whole)
    }

    /// What the text highlights at a time in its rendered file (a live chapter's cursor comes
    /// from its `LiveSession`).
    public func cursor(at time: Double) -> PlaybackCursor? {
        isRendered ? PlaybackCursor(segments: segments, time: time) : nil
    }

    /// The sentence a click picks (ready for a run of them: the passage picker).
    public func sentence(segment: Int, target: TextTarget?) -> SentenceRef? {
        guard segments.indices.contains(segment), case .sentence(let s)? = target,
              segments[segment].sentences.indices.contains(s) else { return nil }
        return SentenceRef(segment: segment, sentence: s)
    }

    /// Where `cursor`, a place in `other`, is in this text of the same chapter (the render that came while it was read
    /// live, or a new one): found by its paragraph's id and the offset in it, as finely as this text has words and
    /// sentences. nil when the paragraph isn't here or says something else.
    func cursor(_ cursor: PlaybackCursor, of other: ReaderDocument) -> PlaybackCursor? {
        let read = other.segments[cursor.segment]
        guard let i = index(ofParagraph: read.paragraphId), segments[i].text == read.text else { return nil }
        let offset: Int
        switch cursor.highlight {
        case .none, .paragraph: return PlaybackCursor(segment: i, highlight: cursor.highlight)
        case .sentence(let s): offset = read.sentences[s].start
        case .word(let w, _): offset = read.words[w].start
        }
        let sentence = TimingLookup.containing(offset: offset, in: segments[i].sentences)
        // The last word that starts before it needn't be the one there: this text may have no time for that.
        if case .word = cursor.highlight, let word = TimingLookup.containing(offset: offset, in: segments[i].words),
           segments[i].words[word].end > offset {
            return PlaybackCursor(segment: i, highlight: .word(word, sentence: sentence))
        }
        return PlaybackCursor(segment: i, highlight: sentence.map { .sentence($0) } ?? .paragraph)
    }

    /// The paragraph playing at a time (your place moves with the voice while you listen).
    public func paragraphID(at time: Double) -> String? {
        guard isRendered, let i = CueLayout.segmentIndex(at: time, in: segments) else { return nil }
        return segments[i].paragraphId
    }

    /// Where to go on in this render of the chapter after `old` (another render of it) played to `seconds`: the start
    /// of the sentence that was playing, found by its paragraph's id and its index (the book's words never change, so
    /// a re-render has the same paragraphs and sentences, with new times). Its paragraph's start when `old` timed only
    /// paragraphs; 0 when the paragraph isn't here.
    public func resumeTime(after old: ReaderDocument, at seconds: Double) -> Double {
        guard let cursor = PlaybackCursor(segments: old.segments, time: seconds) else { return 0 }
        let playing = old.segments[cursor.segment]
        guard let i = index(ofParagraph: playing.paragraphId) else { return 0 }
        let sentence = playing.sentencesAreTimed ? playing.sentences.lastIndex { $0.t0 <= seconds } : nil
        return startTime(segment: i, target: sentence.map { .sentence($0) }) ?? segments[i].startS
    }

    /// The same when nothing is known of `old` but how much of it had played (0...1): the sentence as far into this one.
    func resumeTime(share: Double) -> Double { resumeTime(after: self, at: share * (audio?.durationS ?? 0)) }
}

/// The sentences selected on the Read page's text: in one chapter's document (by its id: a new
/// render, or the text alone, lays the chapter out in other segments, so a selection made in
/// another one means nothing there).
public struct ReaderSelection: Equatable, Sendable {
    public var bookID: String
    public var sectionID: String
    public var documentID: String
    public var selection: SentenceSelection

    public init(bookID: String, sectionID: String, documentID: String, selection: SentenceSelection) {
        self.bookID = bookID
        self.sectionID = sectionID
        self.documentID = documentID
        self.selection = selection
    }
}

/// The Read page's chapter list and where playback goes next.
public enum ReaderNavigation {
    /// The chapter to open: the one you were reading if the book still has it, else the first
    /// included chapter.
    public static func openingSection(in book: Book, remembered: String?) -> BookSection? {
        if let id = remembered, let section = book.sections.first(where: { $0.id == id }) { return section }
        return book.firstReadableSection
    }

    /// The chapter playback goes on to when one ends, and the next button plays: the next included section with text,
    /// in book order, rendered or read live. Sections switched off for the audiobook (front matter, tables) are passed
    /// over. `rendered` (offline: the stored chapters): only these count.
    public static func nextToPlay(after sectionID: String, in book: Book, rendered: Set<String>? = nil) -> BookSection? {
        guard let i = book.sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
        return book.sections[(i + 1)...].first { $0.include && $0.words > 0 && rendered?.contains($0.id) != false }
    }

    /// The section the previous button plays: `nextToPlay`, backward.
    public static func previousToPlay(before sectionID: String, in book: Book, rendered: Set<String>? = nil) -> BookSection? {
        guard let i = book.sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
        return book.sections[..<i].last { $0.include && $0.words > 0 && rendered?.contains($0.id) != false }
    }

    /// The section before (-1) or after (+1) this one, for the chapter arrows.
    public static func neighbor(of sectionID: String, in book: Book, offset: Int) -> BookSection? {
        guard let i = book.sections.firstIndex(where: { $0.id == sectionID }), book.sections.indices.contains(i + offset) else { return nil }
        return book.sections[i + offset]
    }

    /// The paragraph to open a chapter at: the remembered one when it is in this chapter.
    public static func openingParagraph(remembered: String?, sectionID: String) -> String? {
        guard let id = remembered, id.hasPrefix(sectionID + ".") else { return nil }
        return id
    }
}

/// What happens when a chapter has played to its end (chapter-to-chapter round).
public enum ReaderAdvance: Equatable, Sendable {
    /// Playback stops: going on is turned off, or nothing follows ("Next: …" shows over the page).
    case stop
    /// The next chapter plays; the page goes with it when it showed the chapter that ended (even
    /// if you had scrolled in it), else it stays where you are reading.
    case next(sectionID: String, movePage: Bool)

    public static func decide(continues: Bool, next: BookSection?, pageShowsEnded: Bool) -> ReaderAdvance {
        guard continues, let next else { return .stop }
        return .next(sectionID: next.id, movePage: pageShowsEnded)
    }
}

/// How a chapter plays when you click in its text now.
enum ChapterPlayback {
    case rendered, live, notDownloaded
    /// Offline, and never rendered: there is nothing to download either.
    case needsStudio

    /// `stored`: offline, the chapters that play (`AppState.playableOffline`), whatever the book says is rendered; nil online.
    init(_ section: BookSection, stored: Set<String>?) {
        if let stored {
            self = stored.contains(section.id) ? .rendered : section.rendered != nil ? .notDownloaded : .needsStudio
        } else {
            self = section.rendered != nil ? .rendered : .live
        }
    }
}

/// One row of the chapter list.
public struct ReaderChapterRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// It has a rendered file to play.
    public var isRendered: Bool
    /// Offline, why there is nothing of it to play; nil when there is.
    var missing: String?
    /// "41:15" for a rendered chapter, "Rendering 22%" / "Queued" / "Paused" while one is under way. Offline the stored book
    /// says what was under way when it was downloaded: nothing now.
    public var detail: String?
    /// Not included in the audiobook (front matter, a table, one you switched off).
    public var isExcluded: Bool
    /// The tooltip: the title, and what a click in the chapter's text does.
    public var help: String

    /// `stored`: as `ChapterPlayback`'s.
    public init(_ section: BookSection, stored: Set<String>? = nil) {
        id = section.id
        title = section.displayTitle
        let playback = ChapterPlayback(section, stored: stored)
        isRendered = playback == .rendered
        missing = playback == .notDownloaded ? "isn't downloaded" : playback == .needsStudio ? "not rendered: needs the Studio" : nil
        switch playback {
        case .rendered: help = "\(title) · rendered: click a sentence to listen"
        case .live: help = "\(title) · not rendered: click a sentence to hear it read live"
        case .notDownloaded, .needsStudio: help = "\(title) · \(missing ?? "")"
        }
        isExcluded = !section.include
        let state = ChapterState(section)
        if missing != nil {
            detail = nil   // its length is no use now
        } else if let rendered = section.rendered, stored != nil || !state.isInProgress {
            detail = rendered.durationS > 0 ? Format.clock(rendered.durationS) : nil
        } else if stored != nil {
            detail = nil
        } else if case .queued = state {
            detail = "Queued"   // the contents are narrow: no queue position
        } else if state.isInProgress {
            detail = state.title
        } else {
            detail = nil
        }
    }

    public static func rows(for book: Book, stored: Set<String>? = nil) -> [ReaderChapterRow] {
        book.sections.map { ReaderChapterRow($0, stored: stored) }
    }
}

/// Whether the page follows the voice. Scrolling yourself stops it ("Back to playing" then
/// shows while the voice goes on elsewhere); playing from a sentence or "Back to playing"
/// starts it again.
public struct ReaderFollow: Equatable, Sendable {
    public private(set) var isFollowing = true

    public init() {}

    public mutating func userScrolled() { isFollowing = false }

    public mutating func follow() { isFollowing = true }
}
