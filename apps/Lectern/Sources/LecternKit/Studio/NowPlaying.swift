import Foundation

/// What is playing, whatever page or book shows (the persistent player). It holds nothing that changes many times a
/// second (no position, no play state): page bodies read it.
public struct NowPlaying: Equatable, Sendable {
    public enum Kind: Hashable, Sendable {
        case chapter(sectionID: String), live(sectionID: String), take(id: String)
        /// `id`: a voice's, or a new one's (a candidate).
        case sample(id: String, language: VoiceLanguage)
    }
    public var kind: Kind
    /// A take's own book, not the selected one (nil: the take is no longer listed, or a voice's sample).
    public var bookID: String?
    /// The chapter's short title, the take's name or the voice's; the player's own when it is no longer listed.
    public var title: String
    /// The book's title ("The Yosemite"), with "take 4" for a take; "Sample in English" for a voice's sample.
    public var subtitle: String
    /// Asked for, not loaded yet.
    public var isLoading: Bool
    /// Not read live, not loading.
    public var canSeek: Bool
    /// The section the previous / next buttons play (previous restarts the chapter when there is none, or well into it).
    public var previous: String?
    public var next: String?

    public var isLive: Bool {
        if case .live = kind { return true }
        return false
    }

    /// A voice's, or a new one's: there is no book to show a cover of.
    var isSample: Bool {
        if case .sample = kind { return true }
        return false
    }

    // What the player's buttons, the Playback menu and the media keys can do.

    /// Back and ahead 15 s, or a sentence.
    var canSkip: Bool { !isLoading }

    /// With none before it, or well into it, previous starts the chapter again.
    var canPlayPrevious: Bool {
        switch kind {
        case .take, .sample: return false
        case .chapter, .live: return previous != nil || !isLoading
        }
    }

    var canPlayNext: Bool { next != nil }
}

/// A click whose audio isn't loaded yet.
struct PendingPlayback: Equatable {
    var item: AudioPlayer.Item
    var title: String
    /// nil for a voice's sample.
    var bookID: String?
    var autoplay: Bool
    var marksReading: Bool
    /// Once it plays, your place goes with the voice in it (`readAlongChapter`).
    var readsAlong = false
}

/// The actions the player bar, the menus and the media keys call.
extension AppState {
    /// nil: nothing loaded or loading.
    public var nowPlaying: NowPlaying? {
        if let pending = pendingPlayback {
            return nowPlaying(pending.item, title: pending.title, bookID: pending.bookID, isLoading: true)
        }
        return player.item.map { nowPlaying($0, title: player.title, bookID: nil, isLoading: false) }
    }

    private func nowPlaying(_ item: AudioPlayer.Item, title: String, bookID: String?, isLoading: Bool) -> NowPlaying {
        var now: NowPlaying
        switch item {
        case .take(let id):
            let take = take(id: id)
            let owner = take?.bookId ?? bookID
            var subtitle = book(id: owner)?.title ?? ""
            if let take, !subtitle.isEmpty { subtitle += ", take \(take.number)" }
            now = NowPlaying(kind: .take(id: id), bookID: owner, title: take?.displayName ?? title, subtitle: subtitle,
                             isLoading: isLoading, canSeek: !isLoading)
        case .sample(let id, let language, _):
            now = NowPlaying(kind: .sample(id: id, language: language), bookID: nil, title: voiceLibrary?.name(of: id) ?? title,
                             subtitle: language == .unknown ? "Sample" : "Sample in \(language.title)",
                             isLoading: isLoading, canSeek: !isLoading)
        case .chapter(let bookID, let sectionID), .live(let bookID, let sectionID):
            let book = book(id: bookID)
            let section = book?.sections.first { $0.id == sectionID }
            now = NowPlaying(kind: item.isLive ? .live(sectionID: sectionID) : .chapter(sectionID: sectionID), bookID: bookID,
                             title: section?.shortTitle ?? title, subtitle: book?.title ?? "",
                             isLoading: isLoading, canSeek: !isLoading && !item.isLive)
            if let book, section != nil {
                let only = playableOffline(in: book)
                now.previous = ReaderNavigation.previousToPlay(before: sectionID, in: book, rendered: only)?.id
                now.next = ReaderNavigation.nextToPlay(after: sectionID, in: book, rendered: only)?.id
            }
        }
        return now
    }

    /// The chapter that "Next: …" names in the player, near the end of the one playing.
    func nextNamed(_ now: NowPlaying) -> BookSection? {
        guard !now.isLoading, let id = now.next else { return nil }
        guard PlaybackBarModel.namesNext(continues: readerContinues, isNearEnd: player.isNearEnd, live: now.isLive ? live : nil)
        else { return nil }
        return book(id: now.bookID)?.sections.first { $0.id == id }
    }

    /// A take of any book.
    func take(id: String) -> Take? {
        takes.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// The takes compared, when the one playing is one of them (the player's A/B switch).
    func comparedPair(for now: NowPlaying) -> (a: Take, b: Take)? {
        guard case .take(let id) = now.kind, let pair = comparedTakes(bookID: now.bookID),
              pair.a.id == id || pair.b.id == id else { return nil }
        return pair
    }

    /// Offline, only stored chapters play (nil: online, any chapter, rendered or read live).
    func playableOffline(in book: Book) -> Set<String>? {
        guard isOffline else { return nil }
        return Set(book.sections.map(\.id).filter { sectionID in
            let key = Self.readingKey(book.id, sectionID)
            switch chapterDownloads[key] {
            case .downloaded, .updateAvailable: return true
            // Queued or downloading again, over a copy that is stored.
            default: return storedChapterDownloads[key] != nil
            }
        })
    }

    // MARK: Requests (the last click wins)

    /// Drops whatever was asked for and hasn't loaded: its answer, when it comes, plays nothing.
    func supersedePlayback() {
        playbackRequest += 1
        sampleRequest?.cancel()
        sampleRequest = nil
        if pendingPlayback != nil { pendingPlayback = nil }
    }

    /// A click to play a take or a chapter: it replaces what was asked for before, and live reading stops now (its
    /// requests are cancelled, and the player lets go of its pieces). Returns the request, to check after each wait.
    func newPlaybackRequest() -> Int {
        keepPlaceOfVoice()
        supersedePlayback()
        endComparison()
        stopLive()
        if player.item?.isLive == true { player.stop() }
        return playbackRequest
    }

    /// The Studio window is open, and some of it is on the screen: not minimized, nor behind other windows.
    private var studioIsSeen: Bool { studioIsOpen && studioWindow?.occlusionState.contains(.visible) != false }

    /// The chapter is about to leave the player, stops, or the app quits. Listened to from another page, or with the window
    /// closed or out of sight (the page stands still then), it went on without the Read page, which would have remembered
    /// where it is: back there, you go on from that paragraph. Not when you had left the voice for a place of your own, nor
    /// when you only listened (`readAlongChapter`).
    package func keepPlaceOfVoice() {
        guard let (bookID, sectionID) = readerPlayingItem()?.chapter, readerFollow.isFollowing,
              !(studioIsSeen && showsReadPage && selectedBookID == bookID),
              let book = book(id: bookID), readPageGoesOn(from: sectionID, in: book),
              let document = readerDocument(bookID: bookID, sectionID: sectionID), let cursor = readerCursor(for: document) else { return }
        rememberReaderParagraph(document.segments[cursor.segment].paragraphId, bookID: bookID)
    }

    /// `request` has to wait for the service: what plays pauses, and the player shows what is coming. `readsAlong`: as
    /// `startedPlaying`'s.
    func awaitPlayback(_ item: AudioPlayer.Item, title: String, bookID: String?, autoplay: Bool = true,
                       marksReading: Bool, readsAlong: Bool? = nil, request: Int) {
        guard request == playbackRequest else { return }
        let along = readsAlong ?? pendingPlayback?.readsAlong
            ?? (marksReading || item.chapter.map { readAlongChapter == Self.readingKey($0.bookID, $0.sectionID) } ?? false)
        player.pause()   // whatever it says of itself: just after Play that can be late
        pendingPlayback = PendingPlayback(item: item, title: title, bookID: bookID, autoplay: autoplay,
                                          marksReading: marksReading, readsAlong: along)
    }

    /// Whether what is playing (or coming) marks its book Reading: not a chapter started from a list, nor anything it
    /// goes on to.
    var playingMarksReading: Bool { pendingPlayback?.marksReading ?? readerMarksReading }

    /// The chapter now loaded, which goes on into the next one at its end. Only now is the one before it gone, with what
    /// was left of its live reading: until something else starts, Play goes back to it. `readsAlong`: whether your place goes
    /// with the voice from here on (nil: as it did); always for one that marks its book Reading.
    func startedPlaying(_ item: AudioPlayer.Item, marksReading: Bool, readsAlong along: Bool? = nil) {
        if !item.isLive { stopLive() }
        readerItem = item
        readerMarksReading = marksReading
        if let (bookID, sectionID) = item.chapter, let along = marksReading ? true : along {
            readsAlong(along, bookID: bookID, sectionID: sectionID)
        }
        readerEnded = nil
    }

    /// `request` is over, whether it loaded or failed (nothing when a later one took its place).
    func finishPlayback(_ request: Int) {
        if request == playbackRequest, pendingPlayback != nil { pendingPlayback = nil }
    }

    // MARK: The play button

    /// The Read page's chapter, which the button starts while nothing plays.
    var offeredPage: ReaderDocument? {
        guard nowPlaying == nil, page == .book, tab == .read, let book = selectedBook, let section = readerSection(of: book),
              let document = readerDocument(bookID: book.id, sectionID: section.id), canPlay(document) else { return nil }
        return document
    }

    var hasSomethingToPlay: Bool { nowPlaying != nil || offeredPage != nil }

    /// What the button shows.
    var playButton: PlayButton.State {
        guard let now = nowPlaying else { return .paused }
        return PlaybackBarModel.playButton(isLoading: now.isLoading, isPlaying: player.isPlaying, isStarved: player.isStarved, live: live)
    }

    /// The button, Space, ⌘P and the media keys: plays and pauses what is loaded, cancels what is loading; with nothing
    /// playing, starts the Read page's chapter from the paragraph being read.
    func playOrPause() async {
        if let offeredPage { await playPage(offeredPage) } else { await togglePlayback() }
    }

    // MARK: Actions

    /// Pauses or resumes what is loaded. While something is loading, drops it. With nothing sounding, a live piece that
    /// couldn't be read, or is to be read in another voice, is asked for; a chapter read live to its end starts again.
    public func togglePlayback() async {
        if pendingPlayback != nil { return supersedePlayback() }
        if player.isPlaying, !player.isStarved { return player.togglePlay() }   // a piece ahead may have failed: still pause
        if await retryLivePiece() { return }
        if await restartFinishedLive() { return }
        guard player.item != nil else { return }
        toggleLoadedPlayback()
    }

    /// A live chapter that played to its end has no piece left to resume: it starts again. False when that isn't the case.
    func restartFinishedLive() async -> Bool {
        guard let item = player.item, item.isLive, !player.isPlaying, let (bookID, sectionID) = item.chapter,
              readerEnded == Self.readingKey(bookID, sectionID) else { return false }
        supersedePlayback()
        await restartChapter()
        return true
    }

    // MARK: Clicks in lists (over anything still loading)

    /// A chapter row's play / pause.
    func toggleChapter(bookID: String, sectionID: String, title: String) async {
        if player.item == .chapter(bookID: bookID, sectionID: sectionID) {
            toggleLoadedPlayback()
        } else {
            await playChapter(bookID: bookID, sectionID: sectionID, title: title)
        }
    }

    /// A take's play / pause. `selects`: as `play(take:)`'s.
    func toggleTake(_ take: Take, selects: Bool = true) async {
        if player.takeID == take.id { toggleLoadedPlayback() } else { await play(take: take, selects: selects) }
    }

    /// A click in a take's text: plays it from there.
    func playTake(_ take: Take, from seconds: Double) async {
        guard player.takeID == take.id else { return await play(take: take, at: seconds) }
        supersedePlayback()
        player.seek(to: seconds)
        player.play()
    }

    /// Play / pause on what the player holds, over anything still loading.
    func toggleLoadedPlayback() {
        supersedePlayback()
        if !player.isPlaying { readerEnded = nil }   // played again after its end: the page's "Next: …" goes
        player.togglePlay()
        reloadToPlay()
        if player.isPlaying, player.isStarved {   // a sentence chosen while it was paused, or a last piece with nothing to say: the end
            enqueueLive()
            pumpLive()
        }
    }

    /// Asks for the live piece to go on with when nobody has: it failed, or another voice was chosen while it was paused.
    /// One ahead that failed is asked for while the voice goes on where it was. False when the live chapter loaded has none.
    func retryLivePiece() async -> Bool {
        guard let session = live, session.failure != nil || (!player.isPlaying && readerEnded == nil && !session.isAskedFor),
              player.item == .live(bookID: session.bookID, sectionID: session.sectionID),
              session.plan.pieces.indices.contains(session.current) else { return false }
        if player.livePosition() != nil {
            live?.failure = nil
            toggleLoadedPlayback()
            pumpLive()
            return true
        }
        let piece = session.plan.pieces[session.current]
        await playLive(session.document, from: SentenceRef(segment: piece.segment, sentence: session.startSentence ?? piece.start),
                       follow: session.failure != nil, marksReading: playingMarksReading)
        return true
    }

    /// Back or ahead by `seconds`; a chapter read live steps to the sentence before or after.
    public func skip(by seconds: Double) {
        guard pendingPlayback == nil, let item = player.item, seconds != 0 else { return }
        if item.isLive {
            Task { await skipLiveSentence(seconds < 0 ? -1 : 1) }
        } else {
            player.seek(to: player.currentTime + seconds)
        }
    }

    /// The previous (-1) or next (+1) chapter of the book that is playing, rendered or read live, left-out ones passed
    /// over. Previous restarts the chapter when more than 3 s into it, or when nothing comes before.
    public func playNeighbor(_ offset: Int) async {
        guard offset != 0, let item = pendingPlayback?.item ?? player.item, let (bookID, sectionID) = item.chapter,
              let book = book(id: bookID), book.sections.contains(where: { $0.id == sectionID }) else { return }
        let only = playableOffline(in: book)
        let target: BookSection
        if offset < 0 {
            let wellIn = pendingPlayback == nil && (player.currentTime > 3 || (item.isLive && (live?.current ?? 0) > 0))
            guard !wellIn, let previous = ReaderNavigation.previousToPlay(before: sectionID, in: book, rendered: only) else {
                return await restartChapter()
            }
            target = previous
        } else {
            guard let next = ReaderNavigation.nextToPlay(after: sectionID, in: book, rendered: only) else { return }
            target = next
        }
        // Both read before the request drops what is pending.
        let movePage = pendingPlayback.map { $0.readsAlong && readerSection(of: book)?.id == sectionID }
            ?? readPageGoesOn(from: sectionID, in: book)
        let marksReading = playingMarksReading
        await playFromStart(target, bookID: bookID, movePage: movePage, marksReading: marksReading, request: newPlaybackRequest())
    }

    /// The loaded chapter from its start (one still loading starts there anyway).
    private func restartChapter() async {
        guard pendingPlayback == nil, let item = player.item, let (bookID, sectionID) = item.chapter else { return }
        if !item.isLive {
            supersedePlayback()
            readerEnded = nil
            player.seek(to: 0)
        } else if let document = readerDocument(bookID: bookID, sectionID: sectionID) {
            if document.isLive {
                await playLive(document, from: SentenceRef(segment: 0, sentence: 0), follow: false,
                               marksReading: playingMarksReading)
            } else if document.untimedLength != nil {
                await playUntimed(document, from: SentenceRef(segment: 0, sentence: 0), follow: false, marksReading: playingMarksReading)
            } else {   // rendered since it was started live
                await playReader(document, at: 0, follow: false, marksReading: playingMarksReading)
            }
        }
    }

    /// Whether what plays has a page to go to: its book is listed, and a take still is too. A voice's is the Voices page.
    var canReturnToPlaying: Bool {
        guard let now = nowPlaying else { return false }
        if now.isSample { return !isOffline }
        guard book(id: now.bookID) != nil else { return false }
        if case .take(let id) = now.kind { return take(id: id) != nil }
        return true
    }

    /// Goes to what is playing: the Read page at the voice, Tune with the take, or the Voices page.
    public func returnToPlaying() async {
        guard canReturnToPlaying else { return }
        switch pendingPlayback?.item ?? player.item {
        case .chapter(let bookID, let sectionID)?, .live(let bookID, let sectionID)?:
            changeReaderPlace(bookID: bookID) { $0.sectionID = sectionID }
            readerFollow.follow()
            await open(bookID: bookID, tab: .read)
            await loadReader(bookID: bookID, sectionID: sectionID)
        case .take(let id)?:
            guard let take = take(id: id) else { return }
            await open(take: take)
        case .sample(let id, let language, _)?:
            // Its row shows it as playing. A new voice's own language is no choice of yours.
            goVoices()
            if voiceLibrary?.voices.contains(where: { $0.id == id }) == true { voicesPage.language = language }
        case nil:
            return
        }
    }

    /// Stops and leaves nothing to show: what is loading, live reading and the player.
    public func stopPlayback() {
        keepPlaceOfVoice()
        supersedePlayback()
        endComparison()
        unloadPlayer()
    }

    /// Empties the player (and ends live reading), leaving what is still loading to come.
    func unloadPlayer() {
        stopLive()
        player.stop()
        readerRender = nil
        readerEnded = nil
    }
}
