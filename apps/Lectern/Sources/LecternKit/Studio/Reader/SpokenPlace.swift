import Foundation

/// Where the voice is in the text, to the character, as well as what is timed tells: Pages turn by it.
struct SpokenPlace: Equatable {
    var cursor: PlaybackCursor
    /// In the cursor's paragraph, in Unicode scalars: where its word starts. Where no word is timed, as much of the
    /// sentence, or of the paragraph, is read as of its time is over.
    var offset: Int
}

extension TextTiming {
    /// The character read at a time, if each took as long as the others. `next`: what comes after it starts then, which
    /// counts where its own end isn't known.
    func offset(at time: Double, next: Double? = nil) -> Int {
        let over = t1 > t0 ? t1 : next ?? t0
        guard over > t0, end > start else { return start }
        let share = min(1, max(0, (time - t0) / (over - t0)))
        return min(start + Int(Double(end - start) * share), end - 1)
    }
}

extension ReaderDocument {
    /// Where the voice is at a time in its rendered file.
    func spokenPlace(at time: Double) -> SpokenPlace? {
        guard let cursor = cursor(at: time) else { return nil }
        let segment = segments[cursor.segment]
        switch cursor.highlight {
        case .word(let w, _):
            return SpokenPlace(cursor: cursor, offset: segment.words[w].start)
        case .sentence(let s):
            let next = segment.sentences.indices.contains(s + 1) ? segment.sentences[s + 1].t0 : segment.endS
            return SpokenPlace(cursor: cursor, offset: segment.sentences[s].offset(at: time, next: next))
        case .paragraph, .none:
            let whole = TextTiming(start: 0, end: segment.text.unicodeScalars.count, t0: segment.startS, t1: segment.endS)
            return SpokenPlace(cursor: cursor, offset: whole.offset(at: time))
        }
    }

    /// The same place in this text of the chapter, where `other` is the one that is read (`cursor(_:of:)`).
    func spokenPlace(_ place: SpokenPlace, of other: ReaderDocument) -> SpokenPlace? {
        cursor(place.cursor, of: other).map { SpokenPlace(cursor: $0, offset: place.offset) }
    }
}

extension LiveSession {
    /// Where the voice is at a time in a piece.
    func spokenPlace(piece: Int, time: Double) -> SpokenPlace? {
        guard let cursor = cursor(piece: piece, time: time), let place = start(of: cursor), let s = cursor.highlight.sentence else { return nil }
        let k = s - plan.pieces[piece].start
        guard let times = ready[piece]?.sentences, times.indices.contains(k) else { return place }
        // Its characters are the text's, its times the piece's.
        let sentence = document.segments[cursor.segment].sentences[s]
        let read = TextTiming(start: sentence.start, end: sentence.end, t0: times[k].t0, t1: times[k].t1)
        let next = times.indices.contains(k + 1) ? times[k + 1].t0 : ready[piece]?.durationS
        return SpokenPlace(cursor: cursor, offset: read.offset(at: time, next: next))
    }

    /// Where it will begin, while a piece is waited for.
    var waitingPlace: SpokenPlace? { waitingCursor.flatMap(start) }

    private func start(of cursor: PlaybackCursor) -> SpokenPlace? {
        let sentences = document.segments[cursor.segment].sentences
        guard let s = cursor.highlight.sentence, sentences.indices.contains(s) else { return nil }
        return SpokenPlace(cursor: cursor, offset: sentences[s].start)
    }
}
