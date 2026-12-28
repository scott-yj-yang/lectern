import Foundation
import Testing
@testable import LecternKit

/// Live reading (live-reading round): the pieces an unrendered chapter is read in, what is asked
/// for while one plays, what is highlighted, and the service's answer.
@Suite("Live reading")
struct LiveReadingTests {

    // MARK: The service's answer

    @Test func aPieceDecodesWithItsSentencesAndAudio() throws {
        let piece = try decodeFixture(LivePiece.self, "live_piece")
        #expect(piece.sectionId == "s09" && piece.paragraphId == "s09.p001")
        #expect(piece.startSentence == 0 && piece.endSentence == 2)
        #expect(piece.voice == "drama3-narrator" && !piece.cached && piece.format == "mp3")
        #expect(piece.durationS == 15.284 && piece.pauseAfterS == 0.6)
        #expect(piece.sentences == [TextTiming(start: 0, end: 155, t0: 0.02, t1: 8.418),
                                    TextTiming(start: 156, end: 288, t0: 9.031, t1: 14.684)])
        #expect(piece.audio.starts(with: Data("ID3".utf8)))
        #expect(piece.key.count == 64)
    }

    @Test func aPieceFromAnOlderOrOddServiceStillDecodes() throws {
        let piece = try decodeFixture(LivePiece.self, "live_piece_minimal")
        #expect(piece.sectionId == "s09" && piece.paragraphId == "s09.title")
        #expect(piece.startSentence == 0 && piece.endSentence == 1)
        #expect(piece.sentences.count == 1)
        #expect(piece.durationS == 1.62 && piece.pauseAfterS == 0)
        #expect(piece.audio.isEmpty && piece.voice.isEmpty && piece.fileExtension == "mp3")
    }

    // MARK: Pieces

    /// The title, a paragraph of short and long sentences, a subheading, a paragraph of one sentence.
    static let segments: [TakeSegment] = {
        func seg(_ id: String, _ kind: ParagraphKind, _ sentences: [String]) -> TakeSegment {
            let text = sentences.joined(separator: " ")
            var timings: [TextTiming] = []
            var offset = 0
            for s in sentences {
                let n = s.unicodeScalars.count
                timings.append(TextTiming(start: offset, end: offset + n, t0: 0, t1: 0))
                offset += n + 1
            }
            return TakeSegment(paragraphId: id, startS: 0, endS: 0, text: text, cues: [], kind: kind, sentences: timings)
        }
        let short = "Short one."                                   // 10 bytes
        let medium = String(repeating: "word ", count: 24) + "end."   // 124 bytes
        let long = String(repeating: "long ", count: 60) + "end."     // 304 bytes
        return [seg("s09.title", .heading, ["Chapter 7. The Big Trees."]),
                seg("s09.p001", .text, [short, medium, short, long, medium, medium]),
                seg("s09.p002", .subheading, ["The Giant Forest"]),
                seg("s09.p003", .text, [medium]),
                seg("s09.p004", .text, [])]
    }()

    @Test func piecesAreWholeSentencesOfOneParagraph() {
        let plan = LivePlan(segments: Self.segments)
        let shape = plan.pieces.map { "\($0.segment):\($0.start)-\($0.end)" }
        // ¶1: 10+124+10 fit in 200 bytes; the long sentence stands alone; 124+124 don't fit together.
        #expect(shape == ["0:0-1", "1:0-3", "1:3-4", "1:4-5", "1:5-6", "2:0-1", "3:0-1"])
        #expect(plan.pieces[0].paragraphID == "s09.title")
        #expect(plan.index(of: SentenceRef(segment: 1, sentence: 2)) == 1)
        #expect(plan.index(of: SentenceRef(segment: 1, sentence: 4)) == 3)
        #expect(plan.index(of: SentenceRef(segment: 4, sentence: 0)) == nil)
        #expect(plan.firstIndex(atOrAfter: 4) == nil)
        #expect(plan.firstIndex(atOrAfter: 3) == 6)
    }

    @Test func piecesDontDependOnWhereYouStart() {
        // The same text gives the same pieces: a click inside a piece plays that piece from its sentence.
        #expect(LivePlan(segments: Self.segments) == LivePlan(segments: Self.segments))
        #expect(LivePlan(segments: Self.segments).pieces[1].contains(SentenceRef(segment: 1, sentence: 1)))
    }

    @Test func theWindowReachesTheEndOfTheNextParagraph() {
        let plan = LivePlan(segments: Self.segments)
        #expect(plan.window(from: 0) == 0...4)          // the title, then all of ¶1
        #expect(plan.window(from: 1) == 1...5)          // ¶1 and the subheading after it
        #expect(plan.window(from: 4) == 4...6)          // at least two ahead
        #expect(plan.window(from: 6) == 6...6)          // the chapter's end
        #expect(plan.window(from: 1, maxAhead: 2) == 1...3)
    }

    // MARK: What to ask for

    static func session(at piece: Int = 1) -> LiveSession {
        var document = ReaderDocument(bookID: "b_ab12cd34", text: SectionText(id: "s09", title: "", paragraphs: []), title: "")
        document.segments = segments
        return LiveSession(document: document, current: piece, startSentence: 2)
    }

    @Test func twoPiecesAreOnTheirWayAtATime() {
        var s = Self.session()
        #expect(s.isWaiting)
        #expect(s.requests() == [1, 2])
        s.inFlight = [1, 2]
        #expect(s.requests() == [])
        s.inFlight = [2]
        s.ready[1] = LiveAudio(sentences: [], durationS: 5, file: nil)
        #expect(!s.isWaiting)
        #expect(s.requests() == [3])
        s.failure = "Server busy"
        #expect(s.requests() == [])
    }

    @Test func jumpingDropsWhatIsNoLongerWanted() {
        var s = Self.session(at: 0)
        s.inFlight = [0, 1, 2]
        #expect(s.jump(to: 1, sentence: 0) == [0])       // still wanted: 1 and 2
        #expect(s.current == 1 && s.startSentence == 0 && s.inFlight == [1, 2])
        var t = Self.session(at: 1)
        t.inFlight = [1, 2]
        #expect(t.jump(to: 5, sentence: nil) == [1, 2])
        #expect(t.inFlight.isEmpty && t.requests() == [5, 6])
    }

    @Test func theSentencePlayingIsHighlighted() {
        var s = Self.session()
        s.ready[1] = LiveAudio(sentences: [TextTiming(start: 0, end: 10, t0: 0.02, t1: 0.9),
                                           TextTiming(start: 11, end: 135, t0: 1.5, t1: 9.0),
                                           TextTiming(start: 136, end: 146, t0: 9.6, t1: 10.4)], durationS: 11, file: nil)
        #expect(s.cursor(piece: 1, time: 0.5) == PlaybackCursor(segment: 1, highlight: .sentence(0)))
        #expect(s.cursor(piece: 1, time: 5) == PlaybackCursor(segment: 1, highlight: .sentence(1)))
        #expect(s.cursor(piece: 1, time: 10.8) == PlaybackCursor(segment: 1, highlight: .sentence(2)))
        #expect(s.cursor(piece: 2, time: 1) == PlaybackCursor(segment: 1, highlight: .sentence(3)))   // not here yet: its first
        #expect(abs(s.startTime(piece: 1, sentence: 2) - 9.55) < 1e-9)   // a moment before it
        #expect(s.startTime(piece: 1, sentence: nil) == 0)
        #expect(s.waitingCursor == PlaybackCursor(segment: 1, highlight: .sentence(2)))
    }

    // MARK: The player's words

    @Test func waitingSaysWhenTheVoiceIsLoading() {
        #expect(LiveStatus.waiting(drama3Loaded: false, llmLoaded: false) == "Loading the voice…")
        #expect(LiveStatus.waiting(drama3Loaded: false, llmLoaded: true) == "Loading the voice…")
        #expect(LiveStatus.waiting(drama3Loaded: true, llmLoaded: true) == "Loading the voice…")
        #expect(LiveStatus.waiting(drama3Loaded: true, llmLoaded: false) == "Reading ahead…")
        #expect(LiveStatus.drama3Loaded(PreviewData.status))
        #expect(!LiveStatus.drama3Loaded(nil))
        #expect(LiveStatus.renderActive(PreviewData.status))
        #expect(!LiveStatus.renderActive(PreviewData.idleStatus))
    }

    @Test func theSpokenTitleIsTheServicesOne() {
        let section = BookSection(id: "s05", index: 5, label: "Chapter 3", title: "Snow-Storms", kind: .chapter, include: true,
                                  words: 100, estAudioS: 40)
        #expect(section.spokenTitle == "Chapter 3. Snow-Storms.")
        var odd = section
        odd.label = "  Part II: "
        odd.title = "Of Glaciers..."
        #expect(odd.spokenTitle == "Part II. Of Glaciers.")
        odd.label = ""
        odd.title = ""
        #expect(odd.spokenTitle == "")
    }
}
