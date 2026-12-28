import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Playback routing") struct PlaybackRoutingTests {
    @Test func sourcesForChaptersAndTakes() {
        let route = "/studio/books/b_1/chapters/s01/audio", here = URL(fileURLWithPath: "/tmp/d.m4a")
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: route, remote: true, isReadable: { _ in true }) == .stream(path: route))
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: route, remote: false, isReadable: { _ in true }) == .file(URL(fileURLWithPath: "/Studio/x.m4a")))
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: route, remote: false, isReadable: { _ in false }) == .download(path: route))
        #expect(AudioSourcing.chapter(localFile: nil, route: route, remote: true, downloaded: here) == .file(here))
        #expect(AudioSourcing.chapter(localFile: nil, route: nil, remote: true) == nil)
        #expect(AudioSourcing.take(route: "/studio/takes/t_1/audio", remote: true) == .stream(path: "/studio/takes/t_1/audio"))
        // Not in the plan's list, but the same order: a remote chapter with no route, and a local one with nothing.
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: nil, remote: true, isReadable: { _ in true }) == nil)
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: nil, remote: false, isReadable: { _ in false }) == nil)
        #expect(AudioSourcing.take(route: "/studio/takes/t_1/audio", remote: false) == .download(path: "/studio/takes/t_1/audio"))
    }

    @Test func aRemoteReaderStreamsEvenWhenTheStudioPathExistsHere() async throws {
        let here = tempDir().appending(path: "same-path.m4a")
        try Data("not the studio's file".utf8).write(to: here)
        var reading = try decodeFixture(SectionReading.self, "reading_words"); reading.audio?.file = here.path
        let server = StubServer()
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        await state.playReader(ReaderDocument(bookID: "b_ab12cd34", reading: reading), at: 0)
        #expect(state.player.source == .stream(path: "/studio/books/b_ab12cd34/chapters/s05/audio"))
    }

    /// One paragraph of three sentences; `starts` are their `t0` in the render `jobID`.
    static func reading(jobID: String, starts: [Double]) -> SectionReading {
        let sentences = starts.enumerated().map { i, t in TextTiming(start: i * 5, end: i * 5 + 4, t0: t, t1: t + 3) }
        let segment = TakeSegment(paragraphId: "p1", startS: 0, endS: starts.last! + 3, text: "One. Two. Six.", cues: [],
                                  sentences: sentences)
        return SectionReading(sectionId: "s01", rendered: true,
                              audio: ReadingAudio(file: "/Studio/x.m4a", url: "/studio/books/b_1/chapters/s01/audio",
                                                  durationS: starts.last! + 3, jobId: jobID),
                              timing: .sentences, segments: [segment])
    }

    static func json(_ reading: SectionReading) throws -> String {
        String(decoding: try StudioJSON.encoder().encode(reading), as: UTF8.self)
    }

    @Test func aChapterReRenderedWhileStreamingResumesAtTheSameSentence() async throws {
        let old = Self.reading(jobID: "j_1", starts: [0, 4.0, 8.0])
        let new = Self.reading(jobID: "j_2", starts: [0, 5.5, 11.0])        // re-rendered slower
        let server = StubServer()
        await server.on("GET /studio/books/b_1/sections/s01/reading",
                        json: String(decoding: try StudioJSON.encoder().encode(new), as: UTF8.self))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = old
        let resumed = await state.reloadChangedChapter(bookID: "b_1", sectionID: "s01", at: 6.0)   // in sentence 2
        #expect(resumed == 5.5)
        #expect(state.readings["b_1/s01"]?.audio?.jobId == "j_2")
        #expect(state.player.source == .stream(path: "/studio/books/b_1/chapters/s01/audio"))
        let (o, n) = (ReaderDocument(bookID: "b_1", reading: old), ReaderDocument(bookID: "b_1", reading: new))
        #expect(n.resumeTime(after: o, at: 9.0) == 11.0 && n.resumeTime(after: o, at: 0.5) == 0)
    }

    /// A render's end may refresh the reading before the stream sees the change: the time is mapped through the
    /// document that was playing, not the reading the page has now.
    @Test func aReadingRefreshedBeforeTheStreamSawTheChangeStillResumesAtTheSameSentence() async throws {
        let old = Self.reading(jobID: "j_1", starts: [0, 4.0, 8.0]), new = Self.reading(jobID: "j_2", starts: [0, 5.5, 11.0])
        let server = StubServer()
        await server.on("GET /studio/books/b_1/sections/s01/reading", json: try Self.json(new))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = new
        let resumed = await state.reloadChangedChapter(bookID: "b_1", sectionID: "s01", at: 6.0,
                                                       from: ReaderDocument(bookID: "b_1", reading: old))
        #expect(resumed == 5.5)
    }

    @Test func aChapterThatNoLongerPlaysAfterTheChangeStops() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_1/sections/s01/reading", status: 409,
                        json: #"{"error":{"message":"This chapter's narrated paragraphs are missing."}}"#)
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = Self.reading(jobID: "j_1", starts: [0, 4.0, 8.0])
        let resumed = await state.reloadChangedChapter(bookID: "b_1", sectionID: "s01", at: 6.0)
        #expect(resumed == nil)
        #expect(state.player.item == nil && state.player.source == nil)
    }

    /// Timed only by paragraphs, every sentence starts with its paragraph: the paragraph is where you were.
    @Test func resumingFromAChapterTimedByParagraphsOrFromTextItNoLongerHas() {
        let paragraphs = [TakeSegment(paragraphId: "p1", startS: 0, endS: 10, text: "A. B.", cues: [],
                                      sentences: [TextTiming(start: 0, end: 2, t0: 0, t1: 10), TextTiming(start: 3, end: 5, t0: 0, t1: 10)]),
                          TakeSegment(paragraphId: "p2", startS: 10, endS: 20, text: "C. D.", cues: [],
                                      sentences: [TextTiming(start: 0, end: 2, t0: 10, t1: 20), TextTiming(start: 3, end: 5, t0: 10, t1: 20)])]
        let old = ReaderDocument(bookID: "b_1", reading: SectionReading(
            sectionId: "s01", rendered: true, audio: ReadingAudio(file: "/a.m4a", durationS: 20, jobId: "j_1"),
            timing: .paragraphs, segments: paragraphs))
        var timed = paragraphs
        timed[1].startS = 12
        timed[1].sentences = [TextTiming(start: 0, end: 2, t0: 12, t1: 15), TextTiming(start: 3, end: 5, t0: 15, t1: 21)]
        let new = ReaderDocument(bookID: "b_1", reading: SectionReading(
            sectionId: "s01", rendered: true, audio: ReadingAudio(file: "/a.m4a", durationS: 21, jobId: "j_2"),
            timing: .sentences, segments: timed))
        #expect(new.resumeTime(after: old, at: 17) == 12)         // in p2: its start, not its last sentence
        var other = new
        other.segments[1].paragraphId = "p9"
        #expect(other.resumeTime(after: old, at: 17) == 0)       // p2 isn't there
    }

    @Test func aRemoteTakeStreams() async throws {
        let take = try decodeFixture(Take.self, "take")
        let state = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        await state.play(take: take)
        #expect(state.player.source == .stream(path: take.audioUrl!))
    }

    /// The A/B prefetch leaves the takes it downloaded in `audioFiles`: a local take plays from there, not downloaded again.
    @Test func aLocalTakeAlreadyDownloadedPlaysFromItsFile() async throws {
        let take = try decodeFixture(Take.self, "take")
        let server = StubServer()
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        let cached = tempDir().appending(path: "t_0004.m4a")
        try m4a(seconds: 1, amplitude: 0).write(to: cached)
        state.audioFiles[take.id] = cached
        await state.play(take: take, autoplay: false)
        #expect(state.player.source == .file(cached))
        #expect(await server.calls("GET \(take.audioUrl!)") == 0)
    }

    @Test func aChapterPlayedFromTheChapterListStreamsRemotelyAndDownloadsLocally() async throws {
        let route = "/studio/books/b_1/chapters/s01/audio"
        let remote = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        await remote.playChapter(bookID: "b_1", sectionID: "s01", title: "Ch. 1")
        #expect(remote.player.source == .stream(path: route))

        let server = StubServer()
        await server.on("GET \(route)", bytes: try m4a(seconds: 1, amplitude: 0), contentType: "audio/mp4")
        let local = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        await local.playChapter(bookID: "b_1", sectionID: "s01", title: "Ch. 1")
        guard case .file? = local.player.source else { Issue.record("not played from a file: \(String(describing: local.player.source))"); return }
        #expect(await server.calls("GET \(route)") == 1)
    }

    // MARK: A render that changed before the stream's first request (Task 13 review)

    /// The page read render j_1; by the stream's first request the Studio has j_2. The stream can't see that change
    /// (its length is j_2's from the start), so the reading is checked once the stream knows its length.
    @Test func aRenderThatChangedBeforeTheStreamStartedIsReloaded() async throws {
        let route = "/studio/books/b_1/chapters/s01/audio"
        let old = Self.reading(jobID: "j_1", starts: [0, 0.4, 0.8]), new = Self.reading(jobID: "j_2", starts: [0, 0.5, 1.0])
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET /studio/books/b_1/sections/s01/reading", json: try Self.json(new))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: old), at: 0)
        #expect(await eventually { state.readings["b_1/s01"]?.audio?.jobId == "j_2" })
        #expect(state.player.source == .stream(path: route))
        #expect(state.player.item == .chapter(bookID: "b_1", sectionID: "s01"))
    }

    /// A repackage keeps the render's job id but changes its length and timings: another render all the same.
    @Test func aRepackagedChapterIsAnotherRenderToo() async throws {
        let route = "/studio/books/b_1/chapters/s01/audio"
        let old = Self.reading(jobID: "j_1", starts: [0, 0.4, 0.8]), repackaged = Self.reading(jobID: "j_1", starts: [0, 0.4, 1.3])
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET /studio/books/b_1/sections/s01/reading", json: try Self.json(repackaged))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: old), at: 0)
        #expect(await eventually { state.readings["b_1/s01"]?.audio?.durationS == repackaged.audio?.durationS })
        #expect(state.player.source == .stream(path: route))
    }

    /// The render check asks the service the stream started on, about the chapter the player still streams: before the
    /// player holds that stream, after it moved on, or after a switch to another service, it asks nothing (it would ask
    /// about the wrong chapter, or another service).
    @Test func aStreamsRenderCheckAsksOnlyWhileItsStreamPlaysOnItsService() async throws {
        let route = "/studio/books/b_1/chapters/s01/audio", reading = "GET /studio/books/b_1/sections/s01/reading"
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 1, amplitude: 0), contentType: "audio/mp4")
        await server.on(reading, json: try Self.json(Self.reading(jobID: "j_2", starts: [0, 0.5, 1.0])))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        let item = AudioPlayer.Item.chapter(bookID: "b_1", sectionID: "s01"), source = AudioSource.stream(path: route)
        let confirm = state.streamConfirmation(for: ReaderDocument(bookID: "b_1", reading: Self.reading(jobID: "j_1", starts: [0, 0.4, 0.8])),
                                               item: item, source: source)

        #expect(await confirm())                                // the player doesn't hold the stream
        #expect(await server.calls(reading) == 0)

        try await state.hold(source, item: item)
        #expect(await confirm() == false)                       // its stream: asked, and the render changed
        #expect(await server.calls(reading) == 1)

        let here = StubServer()
        await here.on("GET \(route)", ranged: try m4a(seconds: 1, amplitude: 0), contentType: "audio/mp4")
        state.adopt(localClient(here))
        try await state.hold(source, item: item)   // the same route, another service
        #expect(await confirm())
        #expect(await here.calls(reading) == 0)
        #expect(await server.calls(reading) == 1)
    }

    /// A render's end refreshes the reading while the old render plays: a click on the page then picks a time in the new
    /// render, which must not be a seek in the old one's audio. Another render loads its own file (here, as remotely).
    @Test func aClickInAnotherRenderOfThePlayingChapterLoadsThatRender() async throws {
        let (fileA, fileB) = (tempDir().appending(path: "a.m4a"), tempDir().appending(path: "b.m4a"))
        try m4a(seconds: 1, amplitude: 0).write(to: fileA)
        try m4a(seconds: 1, amplitude: 0).write(to: fileB)
        var a = Self.reading(jobID: "j_1", starts: [0, 0.2, 0.4]); a.audio?.file = fileA.path
        var b = Self.reading(jobID: "j_2", starts: [0, 0.3, 0.6]); b.audio?.file = fileB.path
        let state = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        await state.playReader(ReaderDocument(bookID: "b_1", reading: a), at: 0)
        #expect(state.player.source == .file(fileA))
        #expect(await eventually { state.player.duration > 0 })
        await state.playReader(ReaderDocument(bookID: "b_1", reading: a), at: 0.2)   // the same render: a seek
        #expect(state.player.source == .file(fileA) && state.player.duration > 0)
        await state.playReader(ReaderDocument(bookID: "b_1", reading: b), at: 0.3)
        #expect(state.player.source == .file(fileB))
        #expect(state.player.currentTime == 0.3)
    }

    /// Paused when the stream saw the change: the new render is loaded at the same sentence, still paused.
    @Test func aReloadKeepsAPausedChapterPaused() async throws {
        let route = "/studio/books/b_1/chapters/s01/audio", readingPath = "/studio/books/b_1/sections/s01/reading"
        let old = Self.reading(jobID: "j_1", starts: [0, 0.4, 0.8]), new = Self.reading(jobID: "j_2", starts: [0, 0.5, 1.0])
        let server = StubServer()
        await server.on("GET \(route)", ranged: LongSilence.audio, contentType: "audio/mp4")
        await server.on("GET \(readingPath)", json: try Self.json(new))
        let gate = RequestGate()
        let state = AppState(client: gatedClient(server, holding: readingPath, gate: gate), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: old), at: 0)
        #expect(await eventually { await gate.held == 1 })      // the stream's render check is on its way
        state.player.pause()
        state.player.tick(state.player.currentTime, rate: 1)    // AVPlayer can say it plays for a moment after the pause
        await gate.open()
        // The check, the reload, and the new stream's check.
        #expect(await eventually { await server.calls("GET \(readingPath)") == 3 })
        #expect(state.readings["b_1/s01"]?.audio?.jobId == "j_2")
        #expect(state.player.item == .chapter(bookID: "b_1", sectionID: "s01"))
        #expect(!state.player.isPlaying)
    }

    /// Pins: a file on this Mac that can't be played says so, and is unloaded so the next Play loads it again.
    @Test func aLocalFileThatCantBePlayedSaysSoAndIsUnloaded() async throws {
        let take = try decodeFixture(Take.self, "take")
        let garbage = tempDir().appending(path: "t_0004.m4a")
        try Data("not audio".utf8).write(to: garbage)
        let state = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        state.audioFiles[take.id] = garbage
        await state.play(take: take)
        #expect(state.player.source == .file(garbage))
        #expect(await eventually { state.alert != nil && state.player.item == nil })
    }

    /// Pins: on this Mac the reader plays the rendered file from disk and asks the service nothing about it (no stream,
    /// so no render check).
    @Test func aLocalReaderPlaysTheRenderedFileWithoutAskingTheService() async throws {
        let here = tempDir().appending(path: "chapter.m4a")
        try m4a(seconds: 1, amplitude: 0).write(to: here)
        var reading = Self.reading(jobID: "j_1", starts: [0, 0.2, 0.4]); reading.audio?.file = here.path
        let server = StubServer()
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        await state.playReader(ReaderDocument(bookID: "b_1", reading: reading), at: 0)
        #expect(state.player.source == .file(here))
        #expect(await eventually { state.player.duration > 0 })   // loaded: well past where a stream would have asked
        #expect(await server.calls("GET /studio/books/b_1/chapters/s01/audio") == 0)
        #expect(await server.calls("GET /studio/books/b_1/sections/s01/reading") == 0)
    }

    @Test func theSameRenderIsTheSameJobAndLength() {
        let audio = ReadingAudio(file: "/a.m4a", durationS: 10, jobId: "j_1")
        #expect(audio.isSameRender(as: ReadingAudio(file: "/b.m4a", url: "/x", durationS: 10, jobId: "j_1")))
        #expect(!audio.isSameRender(as: ReadingAudio(file: "/a.m4a", durationS: 10, jobId: "j_2")))
        #expect(!audio.isSameRender(as: ReadingAudio(file: "/a.m4a", durationS: 10.5, jobId: "j_1")))   // repackaged
    }

    // MARK: A stream that fails says why (Task 13 review)

    @Test func aStreamTheStudioRefusesSaysWhyByCode() async throws {
        let take = try decodeFixture(Take.self, "take")
        let server = StubServer()
        await server.on("GET \(take.audioUrl!)", status: 401, json: #"{"error":{"message":"Missing or invalid API key"}}"#)
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        await state.play(take: take)
        #expect(await eventually { state.alert == Refusal.badRemoteKey.message })   // a rotated remote key

        state.alert = nil
        await server.on("GET \(take.audioUrl!)", status: 403,
                        json: #"{"error":{"message":"Use the remote key","code":"remote_key_required"}}"#)
        await state.play(take: take)
        #expect(await eventually { state.alert == Refusal.remoteKeyRequired.message })
    }

    @Test func aStreamThatLosesTheStudioSaysItIsUnreachable() async throws {
        let take = try decodeFixture(Take.self, "take")
        let server = StubServer()
        await server.failAll(URLError(.networkConnectionLost))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.connection = .live
        await state.play(take: take)
        #expect(await eventually { if case .unreachable = state.connection { return true } else { return false } })
        #expect(state.player.item == nil && !state.player.isPlaying)   // the next Play loads it again
        #expect(state.message(APIClientError.unreachable("lost")) == ConnectionCopy.unreachable(remote: true))
    }

    @Test func aStreamCutOffAfterItStartedSaysTheStudioIsUnreachable() async throws {
        let take = try decodeFixture(Take.self, "take"), route = try #require(take.audioUrl)
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.onRequest { server, _ in      // the length came; the first read of the audio finds the Studio gone
            if server.calls("GET \(route)") == 2 { server.failAll(URLError(.networkConnectionLost)) }
        }
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.connection = .live
        await state.play(take: take)
        #expect(await eventually { if case .unreachable = state.connection { return true } else { return false } })
        #expect(state.player.item == nil)
    }

    /// The chapter lists play a chapter without its reading: a change there stops it and says so.
    @Test func aChapterFromTheListChangedMidStreamStopsAndSaysSo() async throws {
        let route = "/studio/books/b_1/chapters/s01/audio"
        let (two, three) = (try m4a(seconds: 2, amplitude: 0), try m4a(seconds: 3, amplitude: 0))
        let server = StubServer()
        await server.on("GET \(route)", ranged: two, contentType: "audio/mp4")
        await server.onRequest { server, _ in
            if server.calls("GET \(route)") == 2 { server.replaceRanged("GET \(route)", bytes: three) }
        }
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        await state.playChapter(bookID: "b_1", sectionID: "s01", title: "Ch. 1")
        #expect(await eventually { state.alert == RangeStreamError.changed.errorDescription })
        #expect(state.player.item == nil)
    }
}
