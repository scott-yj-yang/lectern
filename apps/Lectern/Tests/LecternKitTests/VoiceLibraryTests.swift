import AVFoundation
import Foundation
import Testing
@testable import LecternKit

@Suite("Voices in their groups")
struct VoiceGroupsTests {
    private static func voice(_ id: String, _ language: VoiceLanguage, _ band: VoiceBand) -> StudioVoice {
        StudioVoice(id: id, name: id, language: language, band: band)
    }

    private static let voices = [voice("a", .chinese, .higher), voice("b", .english, .unknown), voice("c", .english, .higher),
                                 voice("d", .unknown, .lower), voice("e", .chinese, .lower), voice("f", .english, .lower),
                                 voice("g", .english, .middle), voice("h", .english, .lower)]

    private static func lines(_ groups: [VoiceGroup]) -> [String] {
        groups.map { "\($0.language.title), \($0.title): \($0.voices.map(\.id).joined())" }
    }

    @Test func byLanguageThenPitch() {
        #expect(Self.lines(VoiceGroups.make(Self.voices)) == [
            "English, Lower: fh", "English, Middle: g", "English, Higher: c", "English, Not measured yet: b",
            "Mandarin, Lower: e", "Mandarin, Higher: a", "Another language, Lower: d",
        ])
    }

    @Test func theLanguageAskedForComesFirst() {
        #expect(VoiceGroups.make(Self.voices, first: .chinese).map(\.language)
            == [.chinese, .chinese, .english, .english, .english, .english, .unknown])
    }

    @Test func oneLanguageAlone() {
        #expect(Self.lines(VoiceGroups.make(Self.voices, language: .chinese)) == ["Mandarin, Lower: e", "Mandarin, Higher: a"])
        #expect(VoiceGroups.make([], language: .english).isEmpty)
    }

    /// Two voices of one name need the rest of it, as in the voice menus.
    @Test func voicesAreNamedAsInTheMenus() {
        let named = { StudioVoice(id: $0, name: $1, language: .english, band: .lower) }
        let library = VoiceLibrary(voices: [named("n1", "Drama 3 · Narrator (BF16)"), named("n2", "Drama 3 · Narrator (8-bit, faster)"),
                                            named("v", "Drama 3 · Voice 2008 (female)")])
        #expect(["n1", "n2", "v", "gone"].map(library.name(of:)) == ["Narrator (BF16)", "Narrator (8-bit, faster)", "Voice 2008", nil])
    }

    /// Only Lectern's own labels are shortened: a name somebody gave is shown as it was typed, wherever a voice is named.
    @Test(arguments: ["Calm (Mandarin)", "林登 (柔和)", "Linden · evening", "Narrator"])
    func aNameSomebodyGaveIsShownWhole(_ name: String) {
        let named = { StudioVoice(id: $0, name: $1, language: .chinese, band: .lower) }
        let library = VoiceLibrary(voices: [named("given", name), named("own", "Drama 3 · Narrator (BF16)")])
        #expect(library.name(of: "given") == name)
        #expect(library.voices(matching: String(name.suffix(4))).map(\.id).first == "given")
        #expect(library.names(except: "own") == [name])
        let offered = library.voices.map { Voice(id: $0.id, name: $0.name, model: "drama3-bf16") }
        for known in [library.voices, []] {
            #expect(StyleText.voiceItems(offered, library: known, first: .chinese, current: "own").map(\.title)
                    == [name, name == "Narrator" ? "Narrator (BF16)" : "Narrator"])
        }
    }
}

/// Samples and candidates in the one player, and what changes the list of voices.
@Suite("The Studio's voices in the app")
@MainActor
struct VoiceLibraryTests {
    private static let list = "GET /studio/voices"
    private nonisolated static let sample = "/studio/voices/drama3-2008/sample"

    /// Silence as the service stores a sample: WAV. Five minutes of it: a busy run may look at the player seconds after it began.
    static let wav: Data = {
        let url = tempDir().appending(path: "silence.wav")
        let file = try! AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8_000,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_000)!
        buffer.frameLength = 8_000
        buffer.floatChannelData![0].update(repeating: 0, count: 8_000)
        for _ in 0..<300 { try! file.write(from: buffer) }
        file.close()
        return try! Data(contentsOf: url)
    }()

    /// A Studio with the fixture's voices. "drama3-2008" has its English sample, and gets its Mandarin one when asked.
    static func studio() async throws -> StubServer {
        let server = StubServer()
        try await server.on(list, fixture: "voices")
        try await server.on("GET /v1/audio/voices", fixture: "offered_voices")
        await server.on("GET \(sample)", bytes: wav, contentType: "audio/wav")
        await server.on("POST \(sample)", json: "{}")
        await server.on("GET /studio/voices/candidates/zh-d3001/audio", bytes: wav, contentType: "audio/wav")
        return server
    }

    static func state(_ client: APIClient) async -> AppState {
        let state = AppState(client: client, gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        await state.loadVoiceLibrary()
        return state
    }

    /// As the service refuses: `more` are the fields a code brings along.
    nonisolated static func refusal(_ code: String, _ message: String, more: String = "") -> String {
        #"{"error":{"message":"\#(message)","type":"invalid_request_error","param":null,"code":"\#(code)"\#(more)}}"#
    }

    static func voice(_ state: AppState, _ id: String = "drama3-2008") throws -> StudioVoice {
        try #require(state.voiceLibrary?.voices.first { $0.id == id })
    }

    static func candidate(_ state: AppState) throws -> VoiceCandidate { try #require(state.voiceLibrary?.candidates.first) }

    /// A client whose POST for a sample waits for `gate`.
    private static func slowMaker(_ server: StubServer, _ gate: RequestGate) -> APIClient {
        APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"), transport: { request in
            if request.httpMethod == "POST", request.url?.path == sample { await gate.hold() }
            return try await server.handle(request)
        })
    }

    private static func query(_ server: StubServer) async -> [String?] {
        await server.requests.filter { $0.httpMethod == "GET" && $0.url?.path == sample }.map { $0.url?.query }
    }

    // MARK: Samples

    @Test(arguments: [false, true])
    func aSampleThatIsReadyPlaysAtOnce(remote: Bool) async throws {
        let server = try await Self.studio()
        let state = await Self.state(remote ? remoteClient(server) : localClient(server))
        defer { state.stopPlayback() }
        await state.playSample(voice: try Self.voice(state), language: .english)
        #expect(state.player.item == .sample(id: "drama3-2008", language: .english) && state.player.isPlaying)
        #expect(state.nowPlaying?.title == "Voice 2008" && state.nowPlaying?.isLoading == false)
        #expect(await eventually { state.player.duration > 0.9 })   // AVFoundation opened it for the WAV it is
        #expect(await server.calls("POST \(Self.sample)") == 0)
        #expect(await Self.query(server) == ["language=english"])
    }

    @Test func aMissingSampleIsMadeWhileThePlayerSaysItIsLoadingThenPlays() async throws {
        let server = try await Self.studio(), gate = RequestGate()
        let state = await Self.state(Self.slowMaker(server, gate))
        defer { state.stopPlayback() }
        let voice = try Self.voice(state)
        let click = Task { await state.playSample(voice: voice, language: .chinese) }
        #expect(await eventually { await gate.held == 1 })
        #expect(state.nowPlaying == NowPlaying(kind: .sample(id: "drama3-2008", language: .chinese), title: "Voice 2008",
                                               subtitle: "Sample in Mandarin", isLoading: true, canSeek: false))
        #expect(state.player.item == nil)
        await gate.open()
        await click.value
        #expect(state.player.item == .sample(id: "drama3-2008", language: .chinese) && state.player.isPlaying)
        #expect(bodyJSON(await server.requests.first { $0.httpMethod == "POST" })?["language"] as? String == "chinese")
        #expect(await Self.query(server) == ["language=chinese"])
        // Kept by the Studio: the next click asks for nothing to be made, whatever the row still says.
        await state.playSample(voice: voice, language: .chinese)
        #expect(await server.calls("POST \(Self.sample)") == 1)
    }

    /// Two languages of one voice are two files: the second doesn't take the first one's place under the player.
    @Test func eachLanguageHasItsOwnFile() async throws {
        let client = localClient(try await Self.studio())
        let english = try await client.sampleAudio(voiceID: "drama3-2008", language: .english)
        let chinese = try await client.sampleAudio(voiceID: "drama3-2008", language: .chinese)
        #expect(english != chinese && english.pathExtension == "wav" && chinese.pathExtension == "wav")
    }

    @Test(arguments: ["another sample", "stop", "a second click"])
    func aSampleThatComesTooLateDoesNotPlay(after action: String) async throws {
        let server = try await Self.studio(), gate = RequestGate()
        let state = await Self.state(Self.slowMaker(server, gate))
        defer { state.stopPlayback() }
        let voice = try Self.voice(state)
        let click = Task { await state.toggleSample(voice: voice, language: .chinese) }
        #expect(await eventually { await gate.held == 1 })
        switch action {
        case "another sample": await state.playSample(voice: voice, language: .english)
        case "stop": state.stopPlayback()
        default: await state.toggleSample(voice: voice, language: .chinese)
        }
        await gate.open()
        await click.value
        #expect(state.player.item == (action == "another sample" ? .sample(id: "drama3-2008", language: .english) : nil))
        #expect(state.nowPlaying?.isLoading != true && state.alert == nil)
        #expect(await !Self.query(server).contains("language=chinese"))
        #expect(try Self.voice(state).hasSample(in: .chinese))   // made all the same
    }

    /// The Studio makes one sample at a time: the last voice clicked would wait for all those nobody is listening for by now.
    @Test(arguments: ["another voice", "stop", "a chapter", "compare, then stop"])
    func aSampleNobodyWaitsForIsGivenUp(after action: String) async throws {
        let server = try await Self.studio(), asked = Locked<[String]>([]), givenUp = Locked<[String]>([])
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"), transport: { request in
            if request.httpMethod == "POST", let path = request.url?.path, path.hasSuffix("/sample") {
                asked.withLock { $0.append(path) }
                do { try await Task.sleep(for: .seconds(30)) } catch {
                    givenUp.withLock { $0.append(path) }
                    throw URLError(.cancelled)   // as URLSession says it
                }
            }
            return try await server.handle(request)
        })
        let state = await Self.state(client)
        defer { state.stopPlayback() }
        let voice = try Self.voice(state), other = try Self.voice(state, "drama3-2009")
        let click = Task {
            if action.hasPrefix("compare") {
                await state.compareVoices(voice, other, language: .chinese)
            } else {
                await state.playSample(voice: voice, language: .chinese)
            }
        }
        #expect(await eventually { asked.value.count == 1 })
        let first = asked.value
        switch action {
        case "another voice": Task { await state.playSample(voice: other, language: .chinese) }
        case "a chapter": _ = state.newPlaybackRequest()
        default: state.stopPlayback()
        }
        #expect(await eventually { givenUp.value == first })
        await click.value
        #expect(state.alert == nil && asked.value.count == (action == "another voice" ? 2 : 1))
        #expect(state.nowPlaying?.title == (action == "another voice" ? "Voice 2009" : nil))
    }

    @Test func aSampleTheStudioNoLongerHasIsMadeAgain() async throws {
        let server = try await Self.studio()
        let gone = Self.refusal("sample_missing", "This voice has no sample in this language yet.")
        await server.on("GET \(Self.sample)", sequence: [.json(gone, status: 404), .init(body: Self.wav, contentType: "audio/wav")])
        let state = await Self.state(localClient(server))
        defer { state.stopPlayback() }
        await state.playSample(voice: try Self.voice(state), language: .english)
        #expect(state.player.item == .sample(id: "drama3-2008", language: .english) && state.alert == nil)
        #expect(await server.calls("POST \(Self.sample)") == 1)
    }

    /// Asking again at once wouldn't help: it is asked for once, and the service's words are shown.
    @Test(arguments: [
        (409, "model_in_use", "This voice uses another model, and there is no room for it beside the one that is loaded for reading. "
            + "Unload that one first, or try again once it has been unloaded."),
        (503, "sample_failed", "The sample didn't come out right. Try again."),
        (404, "voice_not_found", "No such voice. It may have been removed."),
    ])
    func aSampleThatCannotBeMadeSaysWhy(status: Int, code: String, why: String) async throws {
        let server = try await Self.studio()
        await server.on("POST \(Self.sample)", status: status, json: Self.refusal(code, why))
        let state = await Self.state(localClient(server))
        await state.playSample(voice: try Self.voice(state), language: .chinese)
        #expect(state.alert == why && state.nowPlaying == nil)
        #expect(try !Self.voice(state).hasSample(in: .chinese))
        #expect(await server.calls("POST \(Self.sample)") == 1)
    }

    @Test func aRowsButtonPausesAndPlaysOn() async throws {
        let state = await Self.state(localClient(try await Self.studio()))
        defer { state.stopPlayback() }
        let voice = try Self.voice(state), candidate = try Self.candidate(state)
        await state.toggleSample(voice: voice, language: .english)
        #expect(state.player.isPlaying)
        await state.toggleSample(voice: voice, language: .english)
        #expect(!state.player.isPlaying && state.player.item == .sample(id: voice.id, language: .english))
        await state.toggleCandidate(candidate)
        #expect(state.player.isPlaying && state.player.item == .sample(id: candidate.id, language: .chinese))
        #expect(state.nowPlaying?.title == "Voice 3001" && state.nowPlaying?.subtitle == "Sample in Mandarin")
        await state.toggleCandidate(candidate)
        #expect(!state.player.isPlaying)
    }

    /// Listening to a voice is no reading: the chapter's place and its book's status stay, and nothing follows the sample.
    @Test func aSampleLeavesTheChapterYouWereReadingAlone() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        defer { state.stopPlayback() }
        state.books = [offlineBook(rendered: ["s01": "j_1", "s02": "j_1"])]
        state.libraryInfo = LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "Offline")])
        state.changeReaderPlace(bookID: "b_off1") { $0.sectionID = "s01" }
        let place = state.readerPlace(bookID: "b_off1")
        state.startedPlaying(.chapter(bookID: "b_off1", sectionID: "s01"), marksReading: true)
        let before = await server.requests.count
        await state.playSample(voice: try Self.voice(state), language: .english)
        state.playbackFinished(.sample(id: "drama3-2008", language: .english))
        await state.continueReading(after: .sample(id: "drama3-2008", language: .english))
        #expect(state.player.item == .sample(id: "drama3-2008", language: .english) && state.readerEnded == nil)
        #expect(state.readerPlace(bookID: "b_off1") == place)
        #expect(state.libraryItem(bookID: "b_off1")?.status == nil)
        #expect(await server.requests.count == before + 1)
    }

    // MARK: Reading the list

    @Test func anOlderServiceNeedsAnUpdateAndLosesNothingElse() async throws {
        let server = StubServer()
        try await server.on("GET /v1/audio/voices", fixture: "offered_voices")
        await server.on("GET /studio/books", json: #"{"books":[]}"#)
        await server.on("GET /studio/jobs", json: #"{"jobs":[]}"#)
        let state = AppState(client: localClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        #expect(await state.loadStudioData())
        #expect(await eventually { state.voiceLibraryProblem == AppState.voicesNeedUpdate })
        #expect(await server.calls(Self.list) == 1 && state.voiceLibrary == nil)
        #expect(state.voices.count == 5 && state.alert == nil)
        // Updated and restarted.
        try await server.on(Self.list, fixture: "voices")
        await state.loadVoiceLibrary()
        #expect(state.voiceLibrary?.voices.count == 7 && state.voiceLibraryProblem == nil)
    }

    /// The Studio may still be measuring pitches: the books, the queue and the voice menus don't wait for that.
    @Test func aSlowListHoldsNothingElseUp() async throws {
        let server = try await Self.studio(), gate = RequestGate()
        await server.on("GET /studio/books", json: #"{"books":[]}"#)
        let state = AppState(client: gatedClient(server, holding: "/studio/voices", gate: gate), gpuSource: FixedGPUSource(values: []),
                             readerMemory: ReaderMemory(defaults: nil))
        let load = Task { await state.loadStudioData() }
        #expect(await eventually(within: 3) { !state.voices.isEmpty })
        #expect(state.voiceLibrary == nil && state.voiceLibraryProblem == nil)
        await gate.open()
        #expect(await load.value)
        #expect(await eventually { state.voiceLibrary?.voices.count == 7 })
    }

    @Test func aFailedReadKeepsTheVoicesAndSaysSo() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        await server.on(Self.list, status: 500, json: #"{"error":{"message":"The voices could not be read."}}"#)
        await state.loadVoiceLibrary()
        #expect(state.voiceLibrary?.voices.count == 7 && state.voiceLibraryProblem == "The voices could not be read.")
        #expect(state.alert == nil)
    }

    /// An answer that was overtaken by a later one is old news, and so is a failure.
    @Test(arguments: [200, 404, 500])
    func aLateAnswerDoesNotBringBackAnOlderList(status: Int) async throws {
        let server = StubServer(), gate = RequestGate(), first = Locked(true)
        let old = #"{"voices":[{"id":"old"}]}"#, new = #"{"voices":[{"id":"new"}]}"#
        await server.on(Self.list, sequence: [.json(old, status: status), .json(new)])
        let state = AppState(client: steppedClient(server) { _ in
            if first.withLock({ let was = $0; $0 = false; return was }) { await gate.hold() }
        }, gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        let slow = Task { await state.loadVoiceLibrary() }
        #expect(await eventually { await gate.held == 1 })
        await state.loadVoiceLibrary()
        await gate.open()
        await slow.value
        #expect(state.voiceLibrary?.voices.map(\.id) == ["new"] && state.voiceLibraryProblem == nil)
    }

    @Test func anotherServiceForgetsTheVoices() async throws {
        let state = await Self.state(localClient(try await Self.studio()))
        state.adopt(localClient(StubServer()))
        #expect(state.voiceLibrary == nil && state.voiceLibraryProblem == nil)
    }

    /// Voices are kept, named and made the default on the Studio: a second Mac that stays connected hears of it here only.
    @Test func whatChangedOnTheStudioIsInTheMenusToo() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        let narrator = #"{"id":"drama3-narrator","name":"Narrator","language":"english","model":"drama3-bf16"}"#
        let fern = { (name: String) in #"{"id":"drama3-zh-d3001","name":"\#(name)","language":"chinese","model":"drama3-bf16"}"# }
        let settings = String(decoding: try fixture("settings"), as: UTF8.self)
        func studio(_ voices: [String], chinese: String) async {
            let list = "[\(voices.joined(separator: ","))]"
            await server.on(Self.list, json: #"{"voices":\#(list),"defaults":{"english":"drama3-narrator","chinese":"\#(chinese)"}}"#)
            await server.on("GET /v1/audio/voices", json: #"{"voices":\#(list)}"#)
            await server.on("GET /studio/settings",
                            json: settings.replacingOccurrences(of: "{", with: #"{"default_voice_chinese":"\#(chinese)","#, range: settings.range(of: "{")))
        }
        await server.on("GET /studio/books", json: #"{"books":[]}"#)
        await studio([narrator], chinese: "drama3-narrator")
        await state.loadStudioData()
        #expect(await eventually { state.voiceLibrary?.voices.count == 1 })
        #expect(state.voices.map(\.id) == ["drama3-narrator"] && StyleText.missingVoice("drama3-zh-d3001", in: state.voices) != nil)
        // Kept there, and the default for Mandarin.
        await studio([narrator, fern("Fern")], chinese: "drama3-zh-d3001")
        await state.loadVoiceLibrary()
        #expect(state.voices.map(\.id) == ["drama3-narrator", "drama3-zh-d3001"])
        #expect(StyleText.missingVoice("drama3-zh-d3001", in: state.voices) == nil)
        #expect(state.prefs?.defaultVoice(for: .chinese) == "drama3-zh-d3001")
        // Another name.
        await studio([narrator, fern("Ferne")], chinese: "drama3-zh-d3001")
        await state.loadVoiceLibrary()
        #expect(state.voices.last?.name == "Ferne")
        // The same as before: nothing more is asked for.
        let (menus, prefs) = (await server.calls("GET /v1/audio/voices"), await server.calls("GET /studio/settings"))
        await state.loadVoiceLibrary()
        #expect(await server.calls("GET /v1/audio/voices") == menus && menus == 3)
        #expect(await server.calls("GET /studio/settings") == prefs && prefs == 2)
    }

    /// Two reads of the menus' list at once: the answer of the first, coming last, is old news.
    @Test func aLateMenuListDoesNotBringBackAnOlderOne() async throws {
        let server = StubServer(), gate = RequestGate(), first = Locked(true)
        let list = { (name: String) in StubServer.Reply.json(#"{"voices":[{"id":"v","name":"\#(name)","model":"drama3-bf16"}]}"#) }
        await server.on(Self.list, sequence: [list("One"), list("Two")])
        await server.on("GET /v1/audio/voices", sequence: [list("One"), list("Two")])
        let state = AppState(client: steppedClient(server) { request in
            guard request.url?.path == "/v1/audio/voices" else { return }
            if first.withLock({ let was = $0; $0 = false; return was }) { await gate.hold() }
        }, gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.voices = [Voice(id: "v", name: "Before", model: "drama3-bf16")]
        let slow = Task { await state.loadVoiceLibrary() }
        #expect(await eventually { await gate.held == 1 })
        await state.loadVoiceLibrary()
        #expect(state.voices.map(\.name) == ["Two"])
        await gate.open()
        await slow.value
        #expect(state.voices.map(\.name) == ["Two"])
    }

    /// A sample's file goes once the player has let go of it, whatever takes its place.
    @Test func samplesAreClearedAwayOnceHeard() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        defer { state.stopPlayback() }
        func file() throws -> URL {
            guard case .file(let url)? = state.player.source else { throw FixtureMissing(name: "a file in the player") }
            return url
        }
        let voice = try Self.voice(state)
        await state.playSample(voice: voice, language: .english)
        let first = try file()
        #expect(first.pathExtension == "wav" && FileManager.default.fileExists(atPath: first.path))
        await state.playSample(voice: voice, language: .english)   // the same one again
        let second = try file()
        #expect(!FileManager.default.fileExists(atPath: first.path) && FileManager.default.fileExists(atPath: second.path))
        await state.toggleCandidate(try Self.candidate(state))
        let third = try file()
        #expect(!FileManager.default.fileExists(atPath: second.path))
        // Any other file stays: a chapter the Studio rendered.
        let chapter = tempDir().appending(path: "chapter.wav")
        try Self.wav.write(to: chapter)
        try await state.hold(.file(chapter), item: .chapter(bookID: "b", sectionID: "s"))
        #expect(!FileManager.default.fileExists(atPath: third.path))
        state.stopPlayback()
        #expect(FileManager.default.fileExists(atPath: chapter.path))
    }

    // MARK: Keeping, naming, removing

    @Test func aKeptVoiceIsInThePageAndTheMenusAtOnce() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        let route = "POST /studio/voices/candidates/zh-d3001/keep"
        await server.on(route, json: #"{"id":"drama3-zh-d3001","name":"Fern","language":"chinese","band":"higher","made":"drama"}"#)
        await server.on(Self.list, json: #"{"voices":[{"id":"drama3-zh-d3001","name":"Fern","language":"chinese"}]}"#)
        await server.on("GET /v1/audio/voices", json: #"{"voices":[{"id":"drama3-zh-d3001","name":"Fern","model":"drama3-bf16"}]}"#)
        let voice = await state.keepCandidate(try Self.candidate(state), name: "  Fern ")
        #expect(voice?.id == "drama3-zh-d3001" && voice?.name == "Fern" && state.voicesPage.kept == voice?.id)
        #expect(bodyJSON(await server.requests.first { $0.url?.path.hasSuffix("/keep") == true })?["name"] as? String == "Fern")
        #expect(state.voiceLibrary?.voices.map(\.name) == ["Fern"] && state.voices.map(\.name) == ["Fern"])
    }

    @Test func discardingSeveralReadsTheListOnce() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        for id in ["one", "three"] { await server.on("POST /studio/voices/candidates/\(id)/discard", json: "{}") }
        await server.on("POST /studio/voices/candidates/two/discard", status: 409, json: Self.refusal("already_kept", "It is kept."))
        func discard(_ ids: [String]) async { await state.discardCandidates(ids.map { VoicesModelTests.candidate($0, at: 1) }) }
        await discard(["one", "three"])
        #expect(await server.calls(Self.list) == 2 && state.alert == nil)
        await discard(["two", "three"])   // stops at a refusal, and shows how far it came
        #expect(state.alert == "It is kept.")
        #expect(await server.calls("POST /studio/voices/candidates/three/discard") == 1)
        #expect(await server.calls(Self.list) == 3)
    }

    @Test func aRefusedChangeSaysWhyAndChangesNothing() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        await server.on("DELETE /studio/voices/drama3-zh-d3000", status: 409,
                        json: Self.refusal("voice_in_use", "This is a default voice: choose another default first.", more: #","used_by":["default"]"#))
        #expect(await !state.removeVoice(try Self.voice(state, "drama3-zh-d3000")))
        #expect(state.alert == "This is a default voice: choose another default first.")
        #expect(await server.calls(Self.list) == 1)
    }

    @Test(arguments: ["discard", "remove"], [false, true])
    func whatGoesStopsPlaying(_ action: String, whileLoading: Bool) async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        defer { state.stopPlayback() }
        await server.on("POST /studio/voices/candidates/zh-d3001/discard", json: "{}")
        await server.on("DELETE /studio/voices/drama3-q0001", json: #"{"deleted":"drama3-q0001"}"#)
        let candidate = try Self.candidate(state), voice = try Self.voice(state, "drama3-q0001")
        let item: AudioPlayer.Item = action == "discard" ? .sample(id: candidate.id, language: .chinese) : .sample(id: voice.id, language: .english)
        if whileLoading {
            state.awaitPlayback(item, title: "", bookID: nil, marksReading: false, request: state.newPlaybackRequest())
        } else {
            state.player.showPreview(item: item, title: "", duration: 9, at: 0, playing: true)
        }
        if action == "discard" { #expect(await state.discardCandidate(candidate)) } else { #expect(await state.removeVoice(voice)) }
        #expect(state.nowPlaying == nil)
        #expect(await server.calls(Self.list) == 2)
    }

    @Test func removingOneVoiceLeavesAnotherPlaying() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        defer { state.stopPlayback() }
        await server.on("DELETE /studio/voices/drama3-q0001", json: #"{"deleted":"drama3-q0001"}"#)
        state.player.showPreview(item: .sample(id: "drama3-2008", language: .english), title: "", duration: 9, at: 0, playing: true)
        await state.removeVoice(try Self.voice(state, "drama3-q0001"))
        #expect(state.nowPlaying?.kind == .sample(id: "drama3-2008", language: .english))
    }

    /// Compare: the second voice is removed while the first one plays. Nothing follows then, and nothing is said.
    @Test func aRemovedVoiceNoLongerFollows() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        defer { state.stopPlayback() }
        await server.on("DELETE /studio/voices/drama3-q0001", json: #"{"deleted":"drama3-q0001"}"#)
        let first = AudioPlayer.Item.sample(id: "drama3-2008", language: .english)
        state.player.showPreview(item: first, title: "", duration: 9, at: 0, playing: true)
        state.sampleToFollow = (first, VoiceSample(try Self.voice(state, "drama3-q0001"), .english))
        await state.removeVoice(try Self.voice(state, "drama3-q0001"))
        state.playbackFinished(first)
        #expect(state.sampleToFollow == nil && state.pendingPlayback == nil && state.alert == nil)
    }

    @Test func renaming() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        await server.on("PATCH /studio/voices/drama3-q0001", json: #"{"id":"drama3-q0001","name":"Quay"}"#)
        #expect(await state.renameVoice(try Self.voice(state, "drama3-q0001"), to: " Quay "))
        #expect(bodyJSON(await server.requests.first { $0.httpMethod == "PATCH" })?["name"] as? String == "Quay")
        #expect(await server.calls("GET /v1/audio/voices") == 1)
    }

    // MARK: Defaults

    @Test(arguments: [VoiceLanguage.english, .chinese])
    func aDefaultVoiceIsSetForItsLanguageAlone(_ language: VoiceLanguage) async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        let key = language == .chinese ? "default_voice_chinese" : "default_voice"
        try await server.on("PATCH /studio/settings", fixture: "settings")
        await state.setDefaultVoice(try Self.voice(state, "drama3-zh-d3000"), language: language)
        let body = try #require(bodyJSON(await server.requests.first { $0.httpMethod == "PATCH" }))
        #expect(body as? [String: String] == [key: "drama3-zh-d3000"])
        #expect(state.prefs?.defaultVoice == "drama3-narrator")
        #expect(await server.calls(Self.list) == 2)   // whose default each voice is
    }

    /// A Studio whose answer to `path` waits for `gate`, and a voice to choose there.
    private static func slowStudio(_ path: String, _ gate: RequestGate) async throws -> (StubServer, AppState, StudioVoice) {
        let server = try await studio()
        let state = AppState(client: gatedClient(server, holding: path, gate: gate), gpuSource: FixedGPUSource(values: []),
                             readerMemory: ReaderMemory(defaults: nil))
        return (server, state, StudioVoice(id: "drama3-2008", name: "Voice 2008", language: .english, band: .lower))
    }

    /// The answer is the whole of the settings: in at once, and never into another Studio's.
    @Test(arguments: ["/studio/voices", "/v1/audio/voices"])
    func aNewDefaultDoesNotFollowToAnotherStudio(whileReading path: String) async throws {
        let gate = RequestGate(), (server, state, voice) = try await Self.slowStudio(path, gate)
        try await server.on("PATCH /studio/settings", fixture: "settings")
        let change = Task { await state.setDefaultVoice(voice, language: .english) }
        #expect(await eventually { await gate.held == 1 })
        #expect(state.prefs?.defaultVoice == "drama3-narrator")
        state.adopt(localClient(StubServer()))
        var other = try decodeFixture(StudioPrefs.self, "settings")
        other.defaultVoice = "the-other-studios"
        state.prefs = other
        await gate.open()
        await change.value
        #expect(state.prefs == other && state.alert == nil)
    }

    @Test func settingsSavedWhileTheListIsReadStay() async throws {
        let gate = RequestGate(), (server, state, voice) = try await Self.slowStudio("/studio/voices", gate)
        let settings = String(decoding: try fixture("settings"), as: UTF8.self)
        let saved = { (folder: String) in StubServer.Reply.json(settings.replacingOccurrences(of: "~/Audiobooks", with: folder)) }
        await server.on("PATCH /studio/settings", sequence: [saved("~/first"), saved("~/second")])
        let prefs = try decodeFixture(StudioPrefs.self, "settings")
        state.prefs = prefs
        let change = Task { await state.setDefaultVoice(voice, language: .english) }
        #expect(await eventually { await gate.held == 1 })
        _ = await state.changePref(.asrCheck(false), generation: state.connectionGeneration)
        #expect(state.prefs?.outputDir == "~/second")
        await gate.open()
        await change.value
        #expect(state.prefs?.outputDir == "~/second")
    }

    /// Nor is a voice of the Studio left behind handed to the page, which shows another's now.
    @Test(arguments: ["/studio/voices", "/v1/audio/voices"])
    func aVoiceKeptBeforeASwitchIsNotHandedOn(whileReading path: String) async throws {
        let gate = RequestGate(), (server, state, _) = try await Self.slowStudio(path, gate), next = StubServer()
        await server.on("POST /studio/voices/candidates/c_1/keep", json: #"{"id":"fern","name":"Fern","language":"chinese"}"#)
        let candidate = try StudioJSON.decode(VoiceCandidate.self, from: Data(#"{"id":"c_1","language":"chinese"}"#.utf8))
        let keep = Task { await state.keepCandidate(candidate, name: "Fern") }
        #expect(await eventually { await gate.held == 1 })
        state.adopt(localClient(next))
        await gate.open()
        #expect(await keep.value == nil && state.alert == nil)
        #expect(await next.calls("GET /v1/audio/voices") == 0)
    }

    /// "" would take the choice away, and a service from before it refuses a key it doesn't know.
    @Test func savingAnotherSettingSendsNoMandarinVoice() async throws {
        let server = StubServer(), client = localClient(server)
        try await server.on("PATCH /studio/settings", fixture: "settings")
        _ = try await client.patchPrefs(.asrCheck(true))
        #expect(bodyJSON(await server.last) as? [String: Bool] == ["asr_check": true])
    }

    // MARK: Making new ones

    @Test func askingForNewVoicesStartsAJob() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        try await server.on("POST /studio/voices/make", fixture: "job-voices")
        #expect(await state.makeVoices(NewVoices(language: .chinese, method: .drama, count: 12)))
        var body = try #require(bodyJSON(await server.last))
        #expect(body["language"] as? String == "chinese" && body["method"] as? String == "drama" && body["count"] as? Int == 12)
        #expect(body["descriptions"] == nil)
        #expect(state.currentJob?.kind == .voices && state.liveQueue.jobs.isEmpty)
        _ = await state.makeVoices(NewVoices(language: .english, method: .qwen, count: 2, descriptions: ["Dry and precise."]))
        body = try #require(bodyJSON(await server.requests.last { $0.url?.path == "/studio/voices/make" }))
        #expect(body["method"] as? String == "qwen" && body["descriptions"] as? [String] == ["Dry and precise."])
        await server.on("POST /studio/voices/make", status: 409, json: Self.refusal("model_missing", "Qwen isn't installed."))
        #expect(await !state.makeVoices(NewVoices(language: .english, method: .qwen, count: 1)))
        #expect(state.alert == "Qwen isn't installed.")
    }

    @Test func eachVoiceMadeIsListedWithoutAsking() async throws {
        let server = try await Self.studio()
        let state = await Self.state(localClient(server))
        var job = try decodeFixture(JobSummary.self, "job-voices")
        state.merge(job)
        #expect(await eventually { await server.calls(Self.list) == 2 })
        job.phases["voices"]?.done = 3
        state.merge(job)
        #expect(await eventually { await server.calls(Self.list) == 3 })
        job.status = .failed
        job.message = "Drama 3 ran out of memory."
        state.merge(job)
        #expect(state.alert == "Making voices stopped with an error, 3 of 12 made. You can resume it on the Voices page.")
        #expect(await eventually { await server.calls(Self.list) == 4 })
    }
}
