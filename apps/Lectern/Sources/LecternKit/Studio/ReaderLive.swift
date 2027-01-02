import Foundation

/// Live reading in `AppState` (live-reading round): a chapter that isn't rendered is read by Drama 3
/// piece by piece (`LivePlan`): the piece you clicked first, then the next ones asked for while one
/// plays, queued in the player so they follow each other without a gap. What to ask for and what is
/// highlighted is decided by `LiveSession`; this only runs it.
extension AppState {
    // MARK: Playing

    /// Plays a chapter from a click: a rendered chapter from its file (from about there, when its text isn't timed on it), one
    /// read live from the sentence.
    public func playReader(_ document: ReaderDocument, segment: Int, target: TextTarget?, follow: Bool = true) async {
        if document.isLive {
            guard let ref = document.liveStart(segment: segment, target: target) else { return }
            await playLive(document, from: ref, follow: follow)
        } else if document.untimedLength != nil {
            guard let ref = document.liveStart(segment: segment, target: target) else { return }
            await playUntimed(document, from: ref, follow: follow)
        } else if let start = document.startTime(segment: segment, target: target) {
            await playReader(document, at: start, follow: follow)
        }
    }

    /// Reads a chapter live from a sentence: plays at once what is already here, else asks for its
    /// piece first (and returns once that is here, or failed), then keeps the next ones coming.
    /// `marksReading`: as `playReader`'s. `plays` false: it only stands there, paused, and nothing is asked for until Play
    /// (`retryLivePiece`). `readsAlong`: as `startedPlaying`'s.
    public func playLive(_ document: ReaderDocument, from ref: SentenceRef, follow: Bool = true,
                         marksReading: Bool = true, readsAlong along: Bool? = nil, plays: Bool = true) async {
        guard document.isLive, let item = document.item else { return }
        let plan = LivePlan(segments: document.segments)
        guard let index = plan.index(of: ref) ?? plan.firstIndex(atOrAfter: ref.segment) else { return }
        if isOffline, player.item != item || pendingPlayback != nil {
            // It can't be read now: what plays goes on, and with nothing playing nothing opens.
            alert = offlineProblem(bookID: document.bookID, sectionID: document.sectionID)
            return
        }
        let here = live?.document == document ? live?.ready : nil
        if isOffline, plays, let here, here[index] == nil, player.livePosition() != nil {
            alert = Self.needsStudioToRead   // nobody can read it now, and what came before goes on
            return
        }
        supersedePlayback()   // a click: whatever was still loading is dropped
        if follow { readerFollow.follow() }
        let ended = readerEnded
        startedPlaying(item, marksReading: marksReading, readsAlong: along)
        if !plays { readerEnded = ended }   // over it stays over: Play starts the chapter again
        if marksReading, plays { Task { await markPlaybackStarted(bookID: document.bookID) } }   // no status / To read -> Reading
        let sentence = plan.pieces[index].contains(ref) ? ref.sentence : nil
        if var session = live, session.document == document {
            for dropped in session.jump(to: index, sentence: sentence) { cancelLiveRequest(dropped) }
            live = session
        } else {
            stopLive()
            var session = LiveSession(document: document, current: index, startSentence: sentence,
                                      voice: liveVoice(bookID: document.bookID))
            if let ahead = liveAhead.removeValue(forKey: "\(document.id)#\(index)") { session.ready[index] = ahead }
            live = session
        }
        let title = book(id: document.bookID)?.sections.first { $0.id == document.sectionID }?.shortTitle
            ?? (player.item == item ? player.title : document.sectionID)
        guard plays else {
            let voice = live?.voice ?? live?.requestedVoice ?? ownLiveVoice(document.bookID)?.voice   // no answer names it yet
            live?.voice = voice
            if isPreview { live?.ready = [:] }   // nothing to play in them: Play "reads" its piece anew
            return player.beginLive(item: item, title: title, playing: false)
        }
        if isOffline, here?[index] == nil {   // the Studio went while Drama 3 read it there: nothing is asked for
            player.beginLive(item: item, title: title)
            live?.failure = Self.needsStudio
            return
        }
        if isPreview {
            previewLive(item: item, title: title)
            return
        }
        player.beginLive(item: item, title: title)
        enqueueLive()
        pumpLive()
        await liveRequests[index]?.value   // the piece you clicked: here (or failed) when this returns
    }

    /// The voice a book is read live with (nil: its own, which the service picks: the last render
    /// or take, else the Studio's default). One that was removed since counts as none: the service would refuse it.
    public func liveVoice(bookID: String) -> String? {
        readerPlace(bookID: bookID).liveVoice.flatMap { id in voices.isEmpty || voices.contains { $0.id == id } ? id : nil }
    }

    /// Reads live with another voice from now on; the sentence playing starts again in it (paused, once you press Play),
    /// unless the next chapter is already on its way.
    public func setLiveVoice(_ voice: String?, bookID: String) async {
        changeReaderPlace(bookID: bookID) { $0.liveVoice = voice }
        liveAhead = [:]   // read in the other voice
        guard let place = livePlace(bookID: bookID) else { return }
        stopLive()
        await goOn(from: place)
    }

    /// Ends live reading: its requests are cancelled (one already on the GPU still finishes and is
    /// cached by the service, so coming back to it is instant).
    public func stopLive() {
        for task in liveRequests.values { task.cancel() }
        liveRequests = [:]
        liveGeneration += 1
        if live != nil { live = nil }
    }

    /// The sentence before (-1) or after (+1) the one being read live (the player's ⏪ / ⏩). Paused, or over, it is only
    /// chosen: Play reads on from there.
    public func skipLiveSentence(_ offset: Int) async {
        guard let session = live, let now = liveCursor?.sentence else { return }
        let counts = session.document.segments.map(\.sentences.count)
        var target = now
        if offset > 0 {
            if target.sentence + 1 < counts[target.segment] {
                target.sentence += 1
            } else if let next = counts.indices.dropFirst(target.segment + 1).first(where: { counts[$0] > 0 }) {
                target = SentenceRef(segment: next, sentence: 0)
            } else { return }
        } else {
            if target.sentence > 0 {
                target.sentence -= 1
            } else if let previous = counts.indices.prefix(target.segment).last(where: { counts[$0] > 0 }) {
                target = SentenceRef(segment: previous, sentence: counts[previous] - 1)
            } else { return }
        }
        let plays = player.isPlaying
        await playLive(session.document, from: target, follow: readerFollow.isFollowing, marksReading: playingMarksReading, plays: plays)
        if !plays { readerEnded = nil }
    }

    /// The sentence read live now, or waited for: a place in the session's own text.
    var liveCursor: PlaybackCursor? { liveSpoken?.cursor }

    private var liveSpoken: SpokenPlace? {
        guard let session = live else { return nil }
        return player.livePosition().flatMap { session.spokenPlace(piece: $0.piece, time: $0.time) } ?? session.waitingPlace
    }

    /// The player holds the document's chapter, in its file or read live, whichever of its texts the page shows.
    private func holds(_ document: ReaderDocument) -> Bool {
        player.item?.chapter.map { $0 == (document.bookID, document.sectionID) } ?? false
    }

    /// The document's chapter is read aloud now: the page's highlight moves.
    func isReadAloud(_ document: ReaderDocument) -> Bool { player.isPlaying && holds(document) }

    /// What the page highlights for a document: the time in its file, or the sentence read live. When the voice reads
    /// another text of the chapter than the page shows by now (it was rendered since, or rendered again), the same words.
    func readerCursor(for document: ReaderDocument) -> PlaybackCursor? { spokenPlace(for: document)?.cursor }

    /// The same, and how far the voice is in that paragraph.
    func spokenPlace(for document: ReaderDocument) -> SpokenPlace? {
        guard holds(document) else { return nil }
        if player.item?.isLive == true {
            guard let session = live, let place = liveSpoken else { return nil }
            return document.spokenPlace(place, of: session.document)
        }
        let time = player.isPlaying ? player.playbackTime() : player.currentTime   // as `TimedText.cursor`'s
        if let loaded = readerRender, loaded.item == player.item, !isLoaded(document.audio) {
            return loaded.document.spokenPlace(at: time).flatMap { document.spokenPlace($0, of: loaded.document) }
        }
        return document.spokenPlace(at: time)
    }

    // MARK: Pieces

    /// Asks for the pieces the session wants now (two on their way at a time).
    func pumpLive() {
        guard let session = live, !isPreview else { return }
        for index in session.requests() { requestLive(index, session: session) }
    }

    private func requestLive(_ index: Int, session: LiveSession) {
        let piece = session.plan.pieces[index]
        let generation = liveGeneration
        live?.inFlight.insert(index)
        let client = self.client
        liveRequests[index] = Task { [weak self] in
            let result: Result<LivePiece, any Error>
            do {
                result = .success(try await client.live(bookID: session.bookID, sectionID: session.sectionID,
                                                        paragraphID: piece.paragraphID, startSentence: piece.start,
                                                        endSentence: piece.end, voice: session.requestedVoice))
            } catch {
                result = .failure(error)
            }
            self?.liveAnswered(index, result, generation: generation)
        }
    }

    private func cancelLiveRequest(_ index: Int) {
        liveRequests.removeValue(forKey: index)?.cancel()
    }

    private func liveAnswered(_ index: Int, _ result: Result<LivePiece, any Error>, generation: Int) {
        guard generation == liveGeneration, var session = live else { return }
        liveRequests[index] = nil
        session.inFlight.remove(index)
        switch result {
        case .success(let piece):
            let file = piece.audio.isEmpty ? nil : Self.writeLiveAudio(piece, in: client.folder)
            session.ready[index] = LiveAudio(sentences: piece.sentences, durationS: piece.durationS, file: file)
            if !piece.voice.isEmpty { session.voice = piece.voice }
            live = session
            enqueueLive()
            pumpLive()
        case .failure(let error):
            if error is CancellationError {
                live = session
                return
            }
            session.failure = Self.liveProblem(error, remote: isRemote)
            live = session
        }
    }

    /// Queues the pieces that are here, in order, after what the player has (the first one from
    /// the sentence you clicked). A piece with no audio (nothing to say) is passed over; when that is the last one, the
    /// chapter is done once the voice comes to it (paused before it: once you press play).
    func enqueueLive() {
        guard var session = live, let item = player.item, item == .live(bookID: session.bookID, sectionID: session.sectionID) else { return }
        var next = player.queuedPieces.last.map { $0 + 1 } ?? session.current
        while let audio = session.ready[next] {
            if let file = audio.file {
                let first = player.queuedPieces.isEmpty && next == session.current
                player.appendPiece(next, file: file, startAt: first ? session.startTime(piece: next, sentence: session.startSentence) : 0)
                if first { session.startSentence = nil }
            } else if player.queuedPieces.isEmpty, next == session.current {   // nothing to say here: on to the next
                if session.isLast(next) {
                    live = session
                    return liveChapterEnded(item)
                }
                session.current = next + 1
            }
            next += 1
        }
        live = session
    }

    /// A piece played to its end: on to the next (it plays at once when it is queued, else when it
    /// comes); after the chapter's last piece the chapter is done.
    func livePieceEnded(_ item: AudioPlayer.Item, piece: Int) {
        guard var session = live, item == .live(bookID: session.bookID, sectionID: session.sectionID) else { return }
        if session.isLast(piece) { return liveChapterEnded(item) }
        session.current = piece + 1
        session.startSentence = nil
        live = session
        enqueueLive()
        pumpLive()
        if session.plan.pieces.count - session.current <= 2 { Task { await readNextChapterAhead(after: session) } }
    }

    /// Not when it was paused first (the news of the end comes after): Play then reads its last piece again.
    private func liveChapterEnded(_ item: AudioPlayer.Item) {
        guard player.isMeantToPlay else { return }
        player.pause()
        playbackFinished(item)
    }

    /// Near the end of a chapter read live, the next chapter's first piece is asked for (when it
    /// will be read live too), so going on into it starts at once.
    func readNextChapterAhead(after session: LiveSession) async {
        guard readerContinues, !isPreview, let book = book(id: session.bookID),
              let next = chapterToGoOnTo(after: session.sectionID, in: book), next.rendered == nil else { return }
        await loadSection(bookID: book.id, sectionID: next.id)
        guard let document = readerDocument(bookID: book.id, sectionID: next.id), document.isLive,
              let first = LivePlan(segments: document.segments).pieces.first else { return }
        let key = "\(document.id)#0"
        guard liveAhead[key] == nil, live?.document.id != document.id else { return }
        let voice = liveVoice(bookID: book.id)
        do {
            let piece = try await fromService {
                try await $0.live(bookID: book.id, sectionID: next.id, paragraphID: first.paragraphID,
                                  startSentence: first.start, endSentence: first.end, voice: voice)
            }
            guard liveVoice(bookID: book.id) == voice else { return }   // another was chosen meanwhile
            let file = piece.audio.isEmpty ? nil : Self.writeLiveAudio(piece, in: client.folder)
            liveAhead = [key: LiveAudio(sentences: piece.sentences, durationS: piece.durationS, file: file)]
        } catch {
            // Quiet: going on asks for it again.
        }
    }

    /// What the player says when a piece couldn't be read.
    static func liveProblem(_ error: any Error, remote: Bool = false) -> String {
        switch error as? APIClientError {
        case .refused(let refusal)?: return refusal.message
        case .notConfigured(let message)?: return message
        case .http(404, _)?: return "This service can't read live yet: restart it after updating Lectern."
        case .http(_, let message)?: return message
        case .unreachable?: return ConnectionCopy.unreachable(remote: remote)
        case .unauthorized?: return "The service rejected the API key."
        default: return error.localizedDescription
        }
    }

    /// The piece's audio in a temp file named by its cache key (no text in file names).
    static func writeLiveAudio(_ piece: LivePiece, in folder: URL) -> URL? {
        let dir = folder.appendingPathComponent("lectern-live", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = piece.key.isEmpty ? UUID().uuidString : piece.key
        let file = dir.appendingPathComponent(name).appendingPathExtension(piece.fileExtension)
        do {
            try piece.audio.write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    // MARK: Previews

    /// Previews and snapshots: the piece is "read" at once, with demo timings (~2.6 words a second).
    private func previewLive(item: AudioPlayer.Item, title: String) {
        guard var session = live else { return }
        let piece = session.plan.pieces[session.current]
        let segment = session.document.segments[piece.segment]
        var t = 0.02
        var sentences: [TextTiming] = []
        for s in segment.sentences[piece.start..<piece.end] {
            let words = Double(s.text(in: segment.text).split(whereSeparator: \.isWhitespace).count)
            sentences.append(TextTiming(start: s.start, end: s.end, t0: t, t1: t + words / 2.6))
            t += words / 2.6 + 0.6
        }
        session.ready[session.current] = LiveAudio(sentences: sentences, durationS: t, file: nil)
        session.voice = session.requestedVoice ?? prefs?.defaultVoice ?? "drama3-narrator"
        let start = session.startTime(piece: session.current, sentence: session.startSentence) + 1.2
        live = session
        player.showPreview(item: item, title: title, duration: t, at: start, playing: true, piece: session.current)
    }
}
