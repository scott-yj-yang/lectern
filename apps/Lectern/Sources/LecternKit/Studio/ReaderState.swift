import Foundation

/// The Read page's state in `AppState`: your place per book, chapter readings, alignment, and
/// playing chapters (on to the next rendered one at the end).
extension AppState {
    static func readingKey(_ bookID: String, _ sectionID: String) -> String { "\(bookID)/\(sectionID)" }

    public func reading(bookID: String, sectionID: String) -> SectionReading? {
        readings[Self.readingKey(bookID, sectionID)]
    }

    // MARK: Your place

    public func readerPlace(bookID: String) -> ReaderPlace {
        readerPlaces[bookID] ?? readerMemory.place(bookID: bookID)
    }

    /// Changes and saves what the Read page remembers for a book.
    public func changeReaderPlace(bookID: String, _ change: (inout ReaderPlace) -> Void) {
        var place = readerPlace(bookID: bookID)
        change(&place)
        place.textSize = ReaderTextSize.clamped(place.textSize)
        guard place != readerPlaces[bookID] else { return }
        readerPlaces[bookID] = place
        readerMemory.save(place, bookID: bookID)
    }

    /// The chapter the Read page shows for a book.
    public func readerSection(of book: Book) -> BookSection? {
        ReaderNavigation.openingSection(in: book, remembered: readerPlace(bookID: book.id).sectionID)
    }

    /// The paragraph at the top of the page (not observed: it changes as you scroll).
    public func rememberReaderParagraph(_ paragraphID: String, bookID: String) {
        readerMemory.saveParagraph(paragraphID, bookID: bookID)
    }

    // MARK: Chapters

    /// What the Read page shows for a chapter: its rendered reading, else the section's text, read
    /// live (its spoken title first), or played from the finished file when the Studio said why it has no reading of it
    /// (`readingProblems`); nil while neither is loaded.
    public func readerDocument(bookID: String, sectionID: String) -> ReaderDocument? {
        if let reading = reading(bookID: bookID, sectionID: sectionID), reading.isPlayable {
            return ReaderDocument(bookID: bookID, reading: reading)
        }
        if let text = sectionText(bookID: bookID, sectionID: sectionID) {
            let section = book(id: bookID)?.sections.first { $0.id == sectionID }
            let file = isOffline || readingProblems[Self.readingKey(bookID, sectionID)] == nil ? nil : section?.rendered
            return ReaderDocument(bookID: bookID, text: text, title: section?.spokenTitle ?? "", untimed: file?.durationS)
        }
        return nil
    }

    /// Opens a chapter on the Read page (and remembers it). Leaving the chapter being read stops
    /// following the voice ("Back to playing" brings you back).
    public func openReaderSection(_ sectionID: String, bookID: String) async {
        if let (playingBook, playingSection) = readerPlayingItem()?.chapter, playingBook == bookID,
           playingSection != sectionID {
            readerFollow.userScrolled()
        }
        changeReaderPlace(bookID: bookID) { $0.sectionID = sectionID }
        await loadReader(bookID: bookID, sectionID: sectionID)
    }

    /// Loads a chapter's reading, and its text when it has nothing to play.
    public func loadReader(bookID: String, sectionID: String) async {
        await refreshReading(bookID: bookID, sectionID: sectionID)
        if reading(bookID: bookID, sectionID: sectionID)?.isPlayable != true {
            await loadSection(bookID: bookID, sectionID: sectionID)
        }
    }

    /// Reads (or re-reads) a chapter's reading. A rendered chapter timed coarser than words asks
    /// the service to align it, once per session; clicks play from paragraph starts until then.
    /// Offline, the stored reading (`showStoredReading`).
    public func loadReading(bookID: String, sectionID: String) async {
        await loadReading(bookID: bookID, sectionID: sectionID, quiet: false)
    }

    /// `quiet`: a failure isn't said (the chapter's file plays without its reading); a lost Studio still counts. False:
    /// the Studio didn't say what the chapter is now (no answer, or one of no use).
    @discardableResult
    func loadReading(bookID: String, sectionID: String, quiet: Bool) async -> Bool {
        let key = Self.readingKey(bookID, sectionID)
        if isPreview {
            if readings[key] == nil { readings[key] = PreviewData.reading(bookID: bookID, sectionID: sectionID) }
            return true
        }
        guard !isOffline else {
            showStoredReading(bookID: bookID, sectionID: sectionID)
            return false
        }
        do {
            let fresh = try await fromService { try await $0.reading(bookID: bookID, sectionID: sectionID) }
            guard !isOffline else {   // gone offline meanwhile
                showStoredReading(bookID: bookID, sectionID: sectionID)
                return false
            }
            if readings[key] != fresh { readings[key] = fresh }
            if readingProblems[key] != nil { readingProblems[key] = nil }
            if fresh.needsAlignment, !alignAsked.contains(key) { await requestAlign(bookID: bookID, sectionID: sectionID) }
        } catch APIClientError.http(404, _) {
            // A service without the reader: the text only.
            readings[key] = SectionReading(sectionId: sectionID, rendered: false, audio: nil, timing: .paragraphs, segments: [])
        } catch APIClientError.http(409, let message) {
            // Rendered, but its narrated files are gone: the text, and why it can't play.
            readings[key] = SectionReading(sectionId: sectionID, rendered: false, audio: nil, timing: .paragraphs, segments: [])
            readingProblems[key] = message
        } catch {
            if case APIClientError.unreachable? = error as? APIClientError { report(error) } else if !quiet { report(error) }
            if isOffline { showStoredReading(bookID: bookID, sectionID: sectionID) }   // the Studio just went
            return false
        }
        return true
    }

    func requestAlign(bookID: String, sectionID: String) async {
        let key = Self.readingKey(bookID, sectionID)
        alignAsked.insert(key)
        do {
            let job = try await fromService { try await $0.align(bookID: bookID, sectionID: sectionID) }
            alignJobs[job.id] = key
            readings[key]?.aligning = true
            merge(job)
        } catch {
            // Quiet: the page still plays from paragraph starts. Only a lost service is worth a word.
            if case APIClientError.unreachable? = error as? APIClientError { report(error) }
        }
    }

    /// An align job (ours, or one that was running when the page opened) finished: read the
    /// chapters it timed again.
    func alignFinished(_ job: JobSummary, bookID: String) {
        var keys = Set<String>()
        if let key = alignJobs.removeValue(forKey: job.id) { keys.insert(key) }
        if job.kind == .align {
            for (key, reading) in readings where key.hasPrefix(bookID + "/") && reading.aligning { keys.insert(key) }
        }
        for key in keys {
            guard let sectionID = key.split(separator: "/").last.map(String.init) else { continue }
            Task { await loadReading(bookID: bookID, sectionID: sectionID) }
        }
    }

    /// A render finished these chapters: their readings (if the page read them, or one plays without) change.
    func refreshReadings(bookID: String, sectionIDs: [String]) {
        guard !isPreview else { return }
        for sectionID in sectionIDs where readings[Self.readingKey(bookID, sectionID)] != nil
            || player.item == .chapter(bookID: bookID, sectionID: sectionID) {
            Task { await refreshReading(bookID: bookID, sectionID: sectionID) }
        }
    }

    /// Reads a chapter's reading again. When the Studio has another render of it than the file in the player, that one
    /// goes on in its place: now if it plays, else once it is to play. A stream finds out for itself (`onChanged`).
    /// `quiet`: as `loadReading`'s.
    private func refreshReading(bookID: String, sectionID: String, quiet: Bool = false) async {
        await loadReading(bookID: bookID, sectionID: sectionID, quiet: quiet)
        guard !isOffline, let loaded = readerRender, player.item == loaded.item,
              loaded.item == .chapter(bookID: bookID, sectionID: sectionID) else { return }
        if staleRender != nil { return reloadToPlay() }   // known already
        guard let fresh = reading(bookID: bookID, sectionID: sectionID), fresh.isPlayable, !isLoaded(fresh.audio) else { return }
        if case .stream? = player.source { return }
        staleRender = (loaded.document, isReloading: false)
        reloadToPlay()
    }

    /// The Studio answers again: whether it has another render of the chapter in the player was perhaps never heard, or the
    /// new one couldn't be loaded.
    func refreshLoadedReading() {
        guard let (bookID, sectionID) = readerRender?.item.chapter else { return }
        Task { await refreshReading(bookID: bookID, sectionID: sectionID, quiet: true) }
    }

    // MARK: Selecting a passage

    /// The sentences selected in this chapter's document (nil: none here).
    public func readerSelection(for document: ReaderDocument) -> SentenceSelection? {
        guard let selected = readerSelection, selected.documentID == document.id else { return nil }
        return selected.selection
    }

    /// Changes the selection in a chapter's document (one made in another document is dropped).
    public func changeReaderSelection(_ document: ReaderDocument, _ change: (inout SentenceSelection) -> Void) {
        var selection = readerSelection(for: document) ?? SentenceSelection()
        change(&selection)
        let next = ReaderSelection(bookID: document.bookID, sectionID: document.sectionID, documentID: document.id,
                                   selection: selection)
        if next != readerSelection { readerSelection = next }
    }

    public func clearReaderSelection() {
        if readerSelection != nil { readerSelection = nil }
    }

    /// How many sentences are selected in this chapter's document (nil: none).
    public func readerSelectedSentences(in document: ReaderDocument) -> Int? {
        guard let range = readerSelection(for: document)?.range else { return nil }
        return range.count(in: document.segments.map(\.sentences.count))
    }

    /// Tune this passage: the Read page's selected sentences become the book's passage (matched
    /// to the section's paragraphs by id; the spoken title isn't one), and Tune opens on it.
    public func tuneReaderSelection(bookID: String) async {
        guard let selected = readerSelection, selected.bookID == bookID, let range = selected.selection.range,
              let book = book(id: bookID), let section = book.sections.first(where: { $0.id == selected.sectionID }),
              let document = readerDocument(bookID: bookID, sectionID: section.id), document.id == selected.documentID
        else { return }
        await loadSection(bookID: bookID, sectionID: section.id)
        guard let text = sectionText(bookID: bookID, sectionID: section.id),
              let passage = PassageBuilder.passage(range, segments: document.segments, in: text, section: section) else {
            alert = "The selected sentences couldn't be matched to the chapter's text."
            return
        }
        passages[bookID] = passage
        selectedBookID = bookID
        showsHome = false
        tab = .tune
    }

    // MARK: Playback

    /// The chapter the player holds, once it has started playing (nil: none, a take, or still loading).
    public func readerPlayingItem() -> AudioPlayer.Item? {
        guard let readerItem, player.item == readerItem else { return nil }
        return readerItem
    }

    /// Plays a chapter from a time (loading its file first when another item, another render of
    /// it, or the same render from another source is loaded). The page follows the voice again unless `follow` is false
    /// (going on to the next chapter while you read elsewhere). `autoplay` false: loaded at that time, paused.
    /// A downloaded copy plays when it is this render; online a stale copy is passed over for the Studio's file (its
    /// timings are that render's), offline only stored copies play.
    /// `marksReading`: a book with no status, or To read, becomes Reading (not for a chapter started from a list).
    public func playReader(_ document: ReaderDocument, at seconds: Double, follow: Bool = true, autoplay: Bool = true,
                           marksReading: Bool = true) async {
        guard document.item != nil, document.audio != nil else { return }
        let request = newPlaybackRequest()
        defer { finishPlayback(request) }
        await startReader(document, at: seconds, follow: follow, autoplay: autoplay, marksReading: marksReading, request: request)
    }

    /// `playReader` as part of `request`. `title`: shown when the book doesn't list the chapter. `readsAlong`: as
    /// `startedPlaying`'s.
    func startReader(_ document: ReaderDocument, at seconds: Double, follow: Bool = true, autoplay: Bool = true,
                     marksReading: Bool, readsAlong along: Bool? = nil, title fallback: String? = nil, request: Int) async {
        guard request == playbackRequest, let item = document.item, let audio = document.audio else { return }
        if follow { readerFollow.follow() }
        if marksReading { Task { await markPlaybackStarted(bookID: document.bookID) } }   // no status / To read -> Reading
        let downloaded = storedChapterAudio(bookID: document.bookID, sectionID: document.sectionID, for: audio)
        let source = isOffline ? downloaded.map(AudioSource.file)
            : AudioSourcing.chapter(localFile: audio.file, route: audio.url, remote: isRemote, downloaded: downloaded)
        // The render loaded, from where it would load now: a seek. Another render's times would land elsewhere in this
        // one's audio; the same render from another source (streamed, now downloaded) loads that source.
        if player.item == item, let loaded = readerRender, loaded.item == item, loaded.document.item != nil, loaded.audio.isSameRender(as: audio),
           isPreview || playerHolds(source) {
            finishPlayback(request)
            startedPlaying(item, marksReading: marksReading, readsAlong: along)
            player.seek(to: seconds)
            if autoplay { player.play() }
            reloadToPlay()
            return
        }
        let title = book(id: document.bookID)?.sections.first { $0.id == document.sectionID }?.shortTitle
            ?? fallback ?? document.sectionID
        if isPreview {
            finishPlayback(request)
            startedPlaying(item, marksReading: marksReading, readsAlong: along)
            player.showPreview(item: item, title: title, duration: audio.durationS, at: seconds, playing: autoplay)
            readerRender = (item, audio, document)
            return
        }
        guard let source else {
            alert = isOffline ? Self.notDownloaded
                : "The chapter's audio file is missing (\(URL(fileURLWithPath: audio.file).lastPathComponent))."
            return
        }
        var onChanged: (@MainActor @Sendable () -> Void)?
        var confirm: (@MainActor @Sendable () async -> Bool)?
        if case .stream = source {
            let (bookID, sectionID) = (document.bookID, document.sectionID)
            // The Studio replaced the file mid-stream (a re-render): the new one, from the same sentence. The times are
            // this document's (the reading may already be the new render's: a render's end refreshes it).
            onChanged = { [weak self] in
                guard let self, self.readerPlayingItem() == item else { return }
                Task.immediate {   // what it reloads is what plays now, not what a click has made of it by the next turn
                    await self.reloadChangedChapter(bookID: bookID, sectionID: sectionID, at: self.player.currentTime, from: document)
                }
            }
            confirm = streamConfirmation(for: document, item: item, source: source)
        }
        do {
            if try await load(source, item: item, title: title, startAt: seconds, autoplay: autoplay, onChanged: onChanged,
                              confirm: confirm, marksReading: marksReading, request: request) {
                startedPlaying(item, marksReading: marksReading, readsAlong: along)
                readerRender = (item, audio, document)
            }
        } catch {
            if request == playbackRequest { report(error) }
        }
    }

    /// `audio` is the render the player was given. One whose file plays without its text is known by its job alone: its
    /// length is the book's own of it, which needn't be to the same digit.
    func isLoaded(_ audio: ReadingAudio?) -> Bool {
        guard let audio, let loaded = readerRender else { return false }
        return loaded.document.segments.isEmpty ? audio.jobId == loaded.audio.jobId : audio.isSameRender(as: loaded.audio)
    }

    /// The player holds `source`. A route downloaded first plays from a temp file that only that render can be.
    private func playerHolds(_ source: AudioSource?) -> Bool {
        if case .download? = source { return true }
        return source != nil && player.source == source
    }

    /// A reader stream's `confirm` (`StreamingAudio.asset`): replaced before the stream's first request, the file can't
    /// tell the stream, the reading can. It asks only while the player still holds that stream on the service it
    /// started on (made now: this connection); otherwise it would ask another service, or about another chapter.
    func streamConfirmation(for document: ReaderDocument, item: AudioPlayer.Item,
                            source: AudioSource) -> @MainActor @Sendable () async -> Bool {
        let generation = connectionGeneration
        return { [weak self] in
            guard let self, self.connectionGeneration == generation, self.player.item == item,
                  self.player.source == source else { return true }
            return await self.isStillTheRender(of: document)
        }
    }

    /// The Studio's chapter is still the render `document` is timed on (same job and length), read again once its
    /// stream knows the file's length: whatever the stream plays is then that render. No answer says nothing changed.
    func isStillTheRender(of document: ReaderDocument) async -> Bool {
        guard let audio = document.audio,
              let fresh = try? await fromService({ try await $0.reading(bookID: document.bookID, sectionID: document.sectionID) })
        else { return true }
        return fresh.isPlayable && fresh.audio.map { $0.isSameRender(as: audio) } == true
    }

    /// A chapter re-rendered (or repackaged) while it streamed: its new reading, and the new file from the sentence that
    /// was playing at `seconds` in the old one (`from`: the document that played; default the chapter's reading now).
    /// The old audio sounds on until the reading is here, so what you do meanwhile counts: paused it stays paused, and
    /// moved it goes on from there. Over by then, or with something else on its way, it is left as it is until you play it
    /// (`reloadToPlay`), and so it is when nobody answers: nobody said that the old one is gone. `standsStill`: the old audio
    /// has nothing left to play. Returns where it goes on from; nil when it doesn't.
    @discardableResult
    public func reloadChangedChapter(bookID: String, sectionID: String, at seconds: Double,
                                     from played: ReaderDocument? = nil, standsStill: Bool = false) async -> Double? {
        let key = Self.readingKey(bookID, sectionID)
        guard let old = played ?? readings[key].map({ ReaderDocument(bookID: bookID, reading: $0) }) else { return nil }
        let (playing, jumps, before, problem) = (player.item, player.jumps, readings[key], readingProblems[key])
        staleRender = (old, isReloading: true)
        let isAnswered = await loadReading(bookID: bookID, sectionID: sectionID, quiet: false)
        guard player.item == playing, staleRender?.document == old else { return nil }   // something else is loaded
        // Offline a stored copy, whichever render it is, plays on in its place.
        let staysOld = !isAnswered && !(isOffline && readings[key]?.isPlayable == true)
        if staysOld { (readings[key], readingProblems[key]) = (before, problem) }
        guard pendingPlayback == nil, readerEnded != key, !staysOld else {
            staleRender?.isReloading = false
            if staysOld, standsStill, player.isMeantToPlay {
                player.pause()
                if isOffline { alert = Self.notDownloaded }
            } else if staysOld, case .stream? = player.source {
                Task { await watchOldStream() }
            }
            return nil
        }
        let place = player.jumps == jumps ? seconds : player.playbackTime(), length = player.duration
        let autoplay = playing == nil || player.goesOn
        player.stop()   // so `playReader` loads the new file rather than seeking in the one that failed
        guard let reading = readings[key], reading.isPlayable else {
            alert = readingProblems[key] ?? "This chapter's audio is no longer on the Studio."
            return nil
        }
        let new = ReaderDocument(bookID: bookID, reading: reading)
        let time = old.segments.isEmpty ? new.resumeTime(share: length > 0 ? min(place / length, 1) : 0) : new.resumeTime(after: old, at: place)
        // Following the voice or not, as you were; the same listening, so it marks as it did.
        await playReader(new, at: time, follow: false, autoplay: autoplay, marksReading: playingMarksReading)
        return player.item == new.item ? time : nil
    }

    /// The stream of a chapter rendered again has no more than its buffer, and after that AVPlayer is silent for good, often
    /// without saying so. Once its clock stands still, the Studio is asked again; without an answer the chapter pauses, and
    /// says why (`reloadChangedChapter`).
    private func watchOldStream() async {
        var place = player.playbackTime()
        while true {
            try? await Task.sleep(for: .seconds(2))
            guard player.isMeantToPlay, let (stale, isReloading) = staleRender, !isReloading, holdsFile(of: stale) else { return }
            let now = player.playbackTime()
            if now == place {
                await reloadChangedChapter(bookID: stale.bookID, sectionID: stale.sectionID, at: now, from: stale, standsStill: true)
                return
            }
            place = now
        }
    }

    private func holdsFile(of document: ReaderDocument) -> Bool {
        player.item == .chapter(bookID: document.bookID, sectionID: document.sectionID)
    }

    /// After Play: a stale chapter whose reload was called off, or got no answer, is loaded again, from where it plays.
    func reloadToPlay() {
        guard player.isMeantToPlay, let (stale, isReloading) = staleRender, !isReloading, holdsFile(of: stale) else { return }
        Task.immediate {
            await reloadChangedChapter(bookID: stale.bookID, sectionID: stale.sectionID, at: player.playbackTime(), from: stale)
        }
    }

    /// Whether a click can play it now.
    func canPlay(_ document: ReaderDocument) -> Bool { PlaybackBarModel.canPlay(document, isOffline: isOffline) }

    /// Why a chapter's page has nothing to play, when that is known.
    func readingProblem(_ document: ReaderDocument) -> String? {
        guard !canPlay(document) else { return nil }
        return readingProblems[Self.readingKey(document.bookID, document.sectionID)]
            ?? (document.isPlayable ? offlineProblem(bookID: document.bookID, sectionID: document.sectionID) : nil)
    }

    /// Plays the chapter on the Read page from the paragraph you are reading: the player's button while nothing plays, and
    /// the page's own *Play this chapter* while something else does.
    func playPage(_ document: ReaderDocument) async {
        guard canPlay(document) else {   // gone offline since the button was drawn: what plays goes on
            if isOffline { alert = offlineProblem(bookID: document.bookID, sectionID: document.sectionID) }
            return
        }
        let paragraph = readerMemory.paragraph(bookID: document.bookID)
        if document.isLive {
            await playLive(document, from: document.liveStart(fromParagraph: paragraph))
        } else if document.untimedLength != nil {
            await playUntimed(document, from: document.liveStart(fromParagraph: paragraph))
        } else {
            await playReader(document, at: document.startTime(fromParagraph: paragraph))
        }
    }

    /// Plays the finished file of a chapter whose text isn't timed on it, from about there.
    func playUntimed(_ document: ReaderDocument, from ref: SentenceRef, follow: Bool = true, marksReading: Bool = true) async {
        let request = newPlaybackRequest()
        defer { finishPlayback(request) }
        let title = book(id: document.bookID)?.sections.first { $0.id == document.sectionID }?.shortTitle ?? document.sectionID
        await playChapterFile(bookID: document.bookID, sectionID: document.sectionID, title: title, at: document.untimedStart(ref),
                              follow: follow, marksReading: marksReading, request: request)
    }

    /// A chapter the Read page played came to its end: on with the next chapter (`continueReading`).
    func playbackFinished(_ item: AudioPlayer.Item) {
        if case .sample = item { return playSampleToFollow(item) }
        guard item == readerItem else { return }
        Task { await continueReading(after: item) }
    }

    /// Goes on into the next chapter with text: its rendered file, else read live. The page goes
    /// with it when you read the chapter that ended there (and follows the voice again); with going on
    /// turned off (or nothing next) playback stops and the page offers the next chapter. Until the next one is here the
    /// one that ended stays loaded: Play drops what is coming, and then starts it again.
    public func continueReading(after item: AudioPlayer.Item) async {
        // Not over a later click: something else loading, or loaded.
        guard item == readerItem, player.item == item, pendingPlayback == nil,
              let (bookID, sectionID) = item.chapter, let book = book(id: bookID) else { return }
        readerEnded = Self.readingKey(bookID, sectionID)
        let next = chapterToGoOnTo(after: sectionID, in: book)
        guard let next, case .next(_, let movePage) = ReaderAdvance.decide(continues: readerContinues, next: next,
                                                                           pageShowsEnded: readPageGoesOn(from: sectionID, in: book))
        else { return }
        supersedePlayback()   // a request of its own: the end of the one that played this chapter isn't its end
        await playFromStart(next, bookID: bookID, movePage: movePage, marksReading: playingMarksReading, request: playbackRequest)
    }

    /// From now on your place goes with the voice in this chapter, or (played from a list) no longer.
    func readsAlong(_ on: Bool, bookID: String, sectionID: String) {
        let key = Self.readingKey(bookID, sectionID)
        if on != (readAlongChapter == key) { readAlongChapter = on ? key : nil }
    }

    /// The Read page is at this chapter, and your place there goes with the voice: into the next chapter, too.
    func readPageGoesOn(from sectionID: String, in book: Book) -> Bool {
        readAlongChapter == Self.readingKey(book.id, sectionID) && readerSection(of: book)?.id == sectionID
    }

    /// A chapter played from a list that the Read page shows by now, going along with the voice: from here on you read it
    /// (`readsAlong`). nil once that is known.
    var chapterToReadAlong: String? {
        guard studioIsOpen, showsReadPage, readerFollow.isFollowing, let (bookID, sectionID) = readerPlayingItem()?.chapter,
              let book = selectedBook, book.id == bookID, readerSection(of: book)?.id == sectionID,
              readAlongChapter != Self.readingKey(bookID, sectionID) else { return nil }
        return sectionID
    }

    /// The chapter a chapter's end, the next button and the "Next: …" hints go on to (offline: stored ones only).
    func chapterToGoOnTo(after sectionID: String, in book: Book) -> BookSection? {
        ReaderNavigation.nextToPlay(after: sectionID, in: book, rendered: playableOffline(in: book))
    }

    /// What "Next: …" offers once playback stopped at a chapter's end: the chapter it would have gone on to, else
    /// (online) the section that follows.
    func chapterToOffer(after sectionID: String, in book: Book) -> BookSection? {
        chapterToGoOnTo(after: sectionID, in: book)
            ?? (isOffline ? nil : ReaderNavigation.neighbor(of: sectionID, in: book, offset: 1))
    }

    /// The chapter that "Next: …" offers over the page of `section`: playback stopped at its end, and nothing is coming.
    func nextOffered(over section: BookSection, in book: Book) -> BookSection? {
        guard readerEnded == Self.readingKey(book.id, section.id), readerPlayingItem()?.chapter?.sectionID == section.id,
              !player.isPlaying, pendingPlayback == nil else { return nil }
        return chapterToOffer(after: section.id, in: book)
    }

    /// Whether "Back to playing" shows over the page of `section`: the voice reads another chapter of the book, or
    /// somewhere you scrolled away from.
    func offersBackToPlaying(over section: BookSection, in book: Book) -> Bool {
        guard player.isPlaying, canReturnToPlaying, let (bookID, sectionID) = readerPlayingItem()?.chapter else { return false }
        return !readerFollow.isFollowing || (bookID == book.id && sectionID != section.id)
    }

    /// A click on that "Next: …": the page goes there and it plays from its start.
    func playOffered(_ sectionID: String, bookID: String) async {
        guard let section = book(id: bookID)?.sections.first(where: { $0.id == sectionID }) else { return }
        await playFromStart(section, bookID: bookID, movePage: true, marksReading: true, request: newPlaybackRequest())
    }

    /// Loads a chapter and plays it from its start as part of `request`: its rendered reading (its file alone when the
    /// narrated paragraphs are gone), or, when it isn't rendered, read live. The player shows it as loading until it is
    /// here. `movePage`: the Read page goes with it and follows the voice.
    func playFromStart(_ section: BookSection, bookID: String, movePage: Bool, marksReading: Bool, request: Int) async {
        let sectionID = section.id
        defer { finishPlayback(request) }
        awaitPlayback(section.rendered == nil ? .live(bookID: bookID, sectionID: sectionID)
                          : .chapter(bookID: bookID, sectionID: sectionID),
                      title: section.shortTitle, bookID: bookID, marksReading: marksReading, readsAlong: movePage, request: request)
        if movePage {
            changeReaderPlace(bookID: bookID) { $0.sectionID = sectionID }
            readerFollow.follow()
        }
        await loadReading(bookID: bookID, sectionID: sectionID, quiet: true)
        guard request == playbackRequest else { return }
        if reading(bookID: bookID, sectionID: sectionID)?.isPlayable != true {
            // Only a chapter that isn't rendered (as the book says now) is read live.
            if let now = book(id: bookID)?.sections.first(where: { $0.id == sectionID }), now.rendered != nil {
                await playChapterFile(bookID: bookID, sectionID: sectionID, title: now.shortTitle, follow: movePage,
                                      marksReading: marksReading, readsAlong: movePage, request: request)
                if movePage { await loadSection(bookID: bookID, sectionID: sectionID) }   // the page's text
                return
            }
            await loadSection(bookID: bookID, sectionID: sectionID)
            guard request == playbackRequest else { return }
        }
        guard let document = readerDocument(bookID: bookID, sectionID: sectionID), document.isPlayable else { return }
        if movePage, let first = document.segments.first { rememberReaderParagraph(first.paragraphId, bookID: bookID) }
        if document.isLive {
            await playLive(document, from: SentenceRef(segment: 0, sentence: 0), follow: movePage, marksReading: marksReading,
                           readsAlong: movePage)
        } else {
            await startReader(document, at: 0, follow: movePage, marksReading: marksReading, readsAlong: movePage, request: request)
        }
    }

    /// Turns going on into the next chapter on or off (remembered).
    public func setReaderContinues(_ on: Bool) {
        readerContinues = on
        readerMemory.continuesToNextChapter = on
    }

    // MARK: Round the page

    /// The Read page shows a book.
    var showsReadPage: Bool { page == .book && tab == .read && selectedBook != nil }

    /// Shows or hides the contents (the toolbar's first button, ⌘T).
    func toggleReaderContents() { readerShowsContents.toggle() }

    /// The contents go when they were only over the text: a chapter was chosen, or something else asked for.
    func closeReaderDrawer() {
        if readerShowsContents, !readerKeepsContents { readerShowsContents = false }
    }

    /// Contents beside the text, from now on; off: closed, until they are asked for.
    func setReaderKeepsContents(_ on: Bool) {
        readerKeepsContents = on
        readerShowsContents = on
        readerMemory.keepsContentsOpen = on
    }

    func setReaderKeepsLibrary(_ on: Bool) {
        readerKeepsLibrary = on
        readerMemory.keepsLibraryOpen = on
    }

    public func setReaderFadesToolbar(_ on: Bool) {
        readerFadesToolbar = on
        readerMemory.fadesToolbar = on
    }

    // MARK: The look

    /// Larger (1) or smaller (-1) text on the Read page (⌘+, ⌘−).
    func canChangeReaderSize(_ step: Int) -> Bool {
        guard showsReadPage, let id = selectedBookID else { return false }
        let size = readerPlace(bookID: id).textSize
        return step > 0 ? ReaderTextSize.canGrow(size) : ReaderTextSize.canShrink(size)
    }

    func changeReaderSize(_ step: Int) {
        guard canChangeReaderSize(step), let id = selectedBookID else { return }
        changeReaderPlace(bookID: id) {
            $0.textSize = step > 0 ? ReaderTextSize.larger(than: $0.textSize) : ReaderTextSize.smaller(than: $0.textSize)
        }
    }

    /// *Use for all books*: every book looks like this one from now on.
    func useReaderLookForAllBooks(of bookID: String) {
        let look = readerPlace(bookID: bookID)
        readerMemory.useLook(look)
        readerPlaces = readerPlaces.mapValues { look.dressing($0) }
    }

    /// *Back to the usual look*, for this book and new ones.
    func useUsualReaderLook(bookID: String) {
        changeReaderPlace(bookID: bookID) { $0 = ReaderPlace().dressing($0) }
    }

    // MARK: Chapters by keyboard

    /// The Read page shows a book and has a chapter before (-1) or after (+1) the one it shows.
    public func canGoToReaderChapter(_ offset: Int) -> Bool {
        guard page == .book, tab == .read, let book = selectedBook, let section = readerSection(of: book) else { return false }
        return ReaderNavigation.neighbor(of: section.id, in: book, offset: offset) != nil
    }

    /// ⌘[ / ⌘] (and the toolbar's arrows): the previous or next section on the Read page.
    public func goToReaderChapter(_ offset: Int) async {
        guard let book = selectedBook, let section = readerSection(of: book),
              let next = ReaderNavigation.neighbor(of: section.id, in: book, offset: offset) else { return }
        await openReaderSection(next.id, bookID: book.id)
    }
}
