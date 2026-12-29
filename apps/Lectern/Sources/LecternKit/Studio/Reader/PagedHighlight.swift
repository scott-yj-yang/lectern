import Foundation

/// What the highlight draws on the text of Pages, where the voice is: `HighlightStyle.look` of the pieces of the paragraph
/// read, as ranges of the chapter's text.
struct PagedHighlight: Equatable {
    /// The ink of the text that isn't read.
    var ink = PieceLook.Ink.normal
    var wash: NSRange?
    var shape: Part<PieceLook.Shape>?
    /// The text in another ink than the rest.
    var inked: Part<PieceLook.Ink>?

    struct Part<Look: Equatable>: Equatable {
        var look: Look
        var range: NSRange
    }

    init() {}

    init(_ style: HighlightStyle, at cursor: PlaybackCursor, playing: Bool, in segments: [TakeSegment], map: PagedTextMap) {
        guard segments.indices.contains(cursor.segment) else { return }
        // The heading isn't what is spoken word by word ("Chapter 3. Snow-Storms."): it is read as a whole.
        let isHeading = cursor.segment == map.titleIndex
        ink = style.look(word: nil, sentence: nil, inPlayingParagraph: false, highlight: .none, playing: playing).ink
        var washed: Range<Int>?, shaped: (PieceLook.Shape, Range<Int>)?, other: (PieceLook.Ink, Range<Int>)?
        for piece in isHeading ? [TakeSegment.Piece(range: 0..<1)] : segments[cursor.segment].pieces {
            let look = style.look(word: piece.word, sentence: piece.sentence, inPlayingParagraph: true,
                                  highlight: isHeading ? .paragraph : cursor.highlight, playing: playing)
            func from(_ start: Int?) -> Range<Int> { (start ?? piece.range.lowerBound)..<piece.range.upperBound }
            if look.wash { washed = from(washed?.lowerBound) }
            if let shape = look.shape { shaped = (shape, from(shaped?.1.lowerBound)) }
            if look.ink != ink { other = (look.ink, from(other?.1.lowerBound)) }
        }
        func range(_ scalars: Range<Int>) -> NSRange? {
            map.range(segment: cursor.segment, start: scalars.lowerBound, end: scalars.upperBound)
        }
        wash = washed.flatMap(range)
        shape = shaped.flatMap { shape, scalars in range(scalars).map { Part(look: shape, range: $0) } }
        inked = other.flatMap { ink, scalars in range(scalars).map { Part(look: ink, range: $0) } }
    }
}

extension TakeSegment {
    /// A word, or the text between two, in Unicode scalars of the paragraph.
    struct Piece {
        var range: Range<Int>
        var word: Int?
        var sentence: Int?
    }

    var pieces: [Piece] {
        let n = text.unicodeScalars.count
        let wordAt = CueLayout.indexMap(words, count: n), sentenceAt = CueLayout.indexMap(sentences, count: n)
        var pieces: [Piece] = []
        for i in 0..<n {
            let word = wordAt?[i], sentence = sentenceAt?[i]
            if let last = pieces.last, last.word == word, last.sentence == sentence {
                pieces[pieces.count - 1].range = last.range.lowerBound..<(i + 1)
            } else {
                pieces.append(Piece(range: i..<(i + 1), word: word, sentence: sentence))
            }
        }
        return pieces
    }
}
