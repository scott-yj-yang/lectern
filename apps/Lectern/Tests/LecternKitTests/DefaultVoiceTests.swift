import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The default voices are chosen in two places, Settings › Voice and quality and the Voices page: both always say the same.
@MainActor @Suite("The default voices, in Settings and on the Voices page") struct DefaultVoiceTests {
    private nonisolated static let patch = "PATCH /studio/settings", settings = "GET /studio/settings", list = "GET /studio/voices"
    private nonisolated static let linden = "drama3-chinese-linden", fern = "drama3-chinese-fern", narrator = "drama3-narrator"

    /// A Studio with these voices that keeps its default voices as the service does, and lists whose default each one is.
    private static func studio(chinese: String = "") async throws -> StubServer {
        let server = StubServer()
        let fields = try #require(try JSONSerialization.jsonObject(with: fixture("settings")) as? [String: Any])
        let kept = Locked(fields.merging(["default_voice_chinese": chinese]) { $1 })
        @Sendable func text(_ object: Any) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self)
        }
        await server.onRequest { s, request in
            if request.httpMethod == "PATCH", let change = bodyJSON(request) { kept.withLock { $0.merge(change) { $1 } } }
            let now = kept.withLock { text($0) }, english = kept.withLock { $0["default_voice"] as? String ?? "" }
            let chosen = kept.withLock { $0["default_voice_chinese"] as? String ?? "" }, chinese = chosen.isEmpty ? english : chosen
            let voices = [(narrator, "english"), (linden, "chinese"), (fern, "chinese")].map { id, language in
                let of = [(english, "english"), (chinese, "chinese")].filter { $0.0 == id }.map(\.1)
                return ["id": id, "name": id, "language": language, "default_for": of, "used_by": of.isEmpty ? [] : ["default"]] as [String: Any]
            }
            for path in [patch, settings] { s.on(path, json: now) }
            s.on(list, json: text(["voices": voices, "defaults": ["english": english, "chinese": chinese]]))
        }
        return server
    }

    private static func state(_ client: APIClient) async throws -> AppState {
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        await state.loadVoiceLibrary()
        state.prefs = try await client.prefs()
        return state
    }

    /// The languages the Voices page says it is the default for.
    private func defaults(_ state: AppState, _ id: String) -> [VoiceLanguage]? { state.voiceLibrary?.voices.first { $0.id == id }?.defaultFor }

    // MARK: One value in both places

    @Test func aDefaultChosenInSettingsIsOnTheVoicesPage() async throws {
        let server = try await Self.studio(), state = try await Self.state(localClient(server)), editor = SettingsEditor(state: state)
        #expect(defaults(state, Self.narrator) == [.english, .chinese])
        editor.change(.defaultVoiceChinese(Self.linden))
        await editor.flush()
        #expect(await eventually { defaults(state, Self.linden) == [.chinese] && defaults(state, Self.narrator) == [.english] })
        editor.change(.defaultVoice(Self.fern))
        await editor.flush()
        #expect(await eventually { defaults(state, Self.fern) == [.english] })
        editor.change(.defaultVoiceChinese(""))   // as the default voice again
        await editor.flush()
        #expect(await eventually { defaults(state, Self.fern) == [.english, .chinese] && defaults(state, Self.linden) == [] })
        #expect(state.prefs?.defaultVoiceChinese == "" && editor.errors.isEmpty && state.alert == nil)
    }

    @Test(arguments: [VoiceLanguage.english, .chinese])
    func aDefaultChosenOnTheVoicesPageIsInSettings(_ language: VoiceLanguage) async throws {
        let state = try await Self.state(localClient(try await Self.studio())), editor = SettingsEditor(state: state)
        await state.setDefaultVoice(try VoiceLibraryTests.voice(state, Self.fern), language: language)
        #expect(editor.shown?.defaultVoice == (language == .english ? Self.fern : Self.narrator))
        #expect(editor.shown?.defaultVoiceChinese == (language == .chinese ? Self.fern : ""))
    }

    /// The page's list is read again after the save, and that may fail. The answer to the save tells whose default each voice
    /// is now, and the old one can be chosen again.
    @Test(arguments: [true, false]) func aDefaultIsShownThoughTheListCantBeReadAgain(onThePage: Bool) async throws {
        let server = try await Self.studio(), isBroken = Locked(false)
        let state = try await Self.state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token")) {
            isBroken.value && $0.url?.path == "/studio/voices" ? try Self.refusal($0) : try await server.handle($0)
        })
        let editor = SettingsEditor(state: state)
        isBroken.withLock { $0 = true }
        for id in [Self.fern, Self.narrator] {
            if onThePage { await state.setDefaultVoice(try VoiceLibraryTests.voice(state, id), language: .chinese) } else {
                editor.change(.defaultVoiceChinese(id))
                await editor.flush()
            }
            #expect(editor.shown?.defaultVoiceChinese == id)
            #expect(defaults(state, Self.fern) == (id == Self.fern ? [.chinese] : []))
            #expect(defaults(state, Self.narrator) == (id == Self.fern ? [.english] : [.english, .chinese]))
            #expect(state.voiceLibrary?.defaults == .init(english: Self.narrator, chinese: id))
            #expect(VoiceText.reasonsToStay(try Self.made(state, id)) == ["It is the default for \(id == Self.fern ? "Mandarin" : "English and Mandarin")"])
            #expect(VoiceText.reasonsToStay(try Self.made(state, Self.fern)).isEmpty == (id != Self.fern))
        }
        #expect(await server.calls(Self.patch) == 2)
    }

    /// The old default may be Zotero's voice too, which the service doesn't tell of a language's default: until the list is
    /// read again nothing offers to remove it. One that was read as no default is free again at once.
    @Test func anOldDefaultIsNotRemovableBeforeTheListIsReadAgain() throws {
        func voice(_ id: String, _ of: [VoiceLanguage], _ uses: [VoiceUse]) -> StudioVoice {
            StudioVoice(id: id, name: id, language: .english, band: .lower, defaultFor: of, removable: true, usedBy: uses)
        }
        var library = VoiceLibrary(voices: [voice("old", [.english, .chinese], [.render, .default]), voice("free", [], []), voice("zotero", [], [.default])],
                                   defaults: .init(english: "old", chinese: "old"))
        var prefs = PreviewData.prefs
        func choose(_ id: String) -> [[VoiceUse]] {
            (prefs.defaultVoice, prefs.defaultVoiceChinese) = (id, id)
            library.follow(prefs)
            return library.voices.map(\.usedBy)
        }
        #expect(choose("free") == [[.render, .unsure], [.default], [.default]])
        #expect(VoiceText.reasonsToStay(library.voices[0])[1] == "It was a default until just now, and the voices haven't been read again since")
        #expect(choose("zotero") == [[.render, .unsure], [], [.default]])
        #expect(choose("old") == [[.render, .default], [], [.default]])   // still Zotero's
    }

    /// The Studio's rule for a default voice that is gone (`default_voice_for`).
    @Test func aDefaultThatIsGoneHasTheDefaultVoiceInItsPlace() throws {
        var library = VoiceLibrary(voices: [Self.narrator, Self.fern].map { StudioVoice(id: $0, name: $0, language: .english, band: .lower) },
                                   defaults: .init(english: Self.narrator, chinese: Self.narrator))
        var prefs = PreviewData.prefs
        (prefs.defaultVoice, prefs.defaultVoiceChinese) = (Self.fern, "gone")
        library.follow(prefs)
        #expect(library.defaults == .init(english: Self.fern, chinese: Self.fern))
        prefs.defaultVoice = "gone too"
        library.follow(prefs)
        #expect(library.defaults == .init(english: Self.fern, chinese: Self.fern))
        #expect(library.voices.map(\.defaultFor) == [[], [.english, .chinese]])
    }

    /// The voice as one made here, which only its being a default keeps.
    private static func made(_ state: AppState, _ id: String) throws -> StudioVoice {
        var voice = try VoiceLibraryTests.voice(state, id)
        voice.removable = true
        return voice
    }

    private nonisolated static func refusal(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        return (Data(), try #require(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)))
    }

    /// A list asked for before the choice and answered after it knows only the old default.
    @Test func aListOnItsWayDoesNotUndoTheChoice() async throws {
        let server = try await Self.studio(), gates = [RequestGate(), RequestGate()], reads = Locked(-1)
        let state = try await Self.state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token")) { request in
            let answer = try await server.handle(request)
            guard request.url?.path == "/studio/voices" else { return answer }
            let read = reads.withLock { $0 += 1; return $0 }
            if read > 0 { await gates[read - 1].hold() }
            return read > 1 ? try Self.refusal(request) : answer
        })
        let read = Task { await state.loadVoiceLibrary() }
        #expect(await eventually { await gates[0].held == 1 })
        let choice = Task { await state.setDefaultVoice(try VoiceLibraryTests.voice(state, Self.fern), language: .chinese) }
        #expect(await eventually { await gates[1].held == 1 })
        await gates[0].open()
        await read.value
        #expect(defaults(state, Self.fern) == [.chinese])
        await gates[1].open()
        try await choice.value
        #expect(defaults(state, Self.fern) == [.chinese] && state.prefs?.defaultVoiceChinese == Self.fern)
    }

    /// Settings read just before the choice, and answered after it, don't bring the old default back.
    @Test func settingsOnTheirWayDoNotUndoTheVoicesPagesChoice() async throws {
        let server = try await Self.studio(), gate = RequestGate(), isSlow = Locked(false)
        let state = try await Self.state(steppedClient(server) { request in
            if request.httpMethod == "GET", request.url?.path == "/studio/settings", isSlow.withLock({ $0 }) { await gate.hold() }
        })
        isSlow.withLock { $0 = true }
        let read = Task { await state.refreshPrefs() }   // the Settings window opens
        #expect(await eventually { await gate.held == 1 })
        await state.setDefaultVoice(try VoiceLibraryTests.voice(state, Self.linden), language: .chinese)
        await gate.open()
        await read.value
        #expect(state.prefs?.defaultVoiceChinese == Self.linden)
    }

    /// Its row's message was about another voice than the one that stands there now.
    @Test func aDefaultFromTheVoicesPageEndsTheRowsRefusal() async throws {
        let server = StubServer()
        await server.on(Self.patch, status: 400, json: #"{"error":{"message":"Unknown voice 'gone'."}}"#)
        try await server.on(Self.list, fixture: "voices")
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil)), editor = SettingsEditor(state: state)
        state.prefs = PreviewData.prefs
        await state.loadVoiceLibrary()
        editor.change(.defaultVoiceChinese("gone"))
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(Set(editor.errors.keys) == [.defaultVoiceChinese, .asrCheck])
        var answer = PreviewData.prefs
        answer.defaultVoiceChinese = "drama3-zh-d3000"
        await server.on(Self.patch, json: try jsonText(answer))
        await state.setDefaultVoice(try VoiceLibraryTests.voice(state, "drama3-zh-d3000"), language: .chinese)
        #expect(editor.shown?.defaultVoiceChinese == "drama3-zh-d3000" && Set(editor.errors.keys) == [.asrCheck])
    }

    /// A voice kept, or made the default, on another Mac since.
    @Test func openingSettingsReadsTheVoicesAgain() async throws {
        let server = try await Self.studio(chinese: Self.fern)
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.prefs = PreviewData.prefs
        (state.status, state.connection) = (PreviewData.status, .live)
        let tree = tree(state)
        #expect(await eventually { _ = tree.count; return defaults(state, Self.fern) == [.chinese] && state.prefs?.defaultVoiceChinese == Self.fern })
    }

    // MARK: The row

    private func tree(_ state: AppState) -> AccessibilityTree {
        state.settingsCategory = .voice
        return AccessibilityTree(SettingsWindow(previewing: state), width: 720, height: 700)
    }

    private static let row = "Default voice for Mandarin"

    @Test(arguments: [("drama3-chinese-fern", "Fern"), ("drama3-2008", "Voice 2008"), ("", "Same as the default voice")])
    func theRowShowsTheVoiceOfChineseBooks(_ id: String, _ title: String) async {
        let state = PreviewData.appState()
        state.prefs?.defaultVoiceChinese = id
        let tree = tree(state)
        #expect(await eventually { tree.controls.contains { $0.label == Self.row } && tree.says(title) })
        #expect(!tree.says("no longer there"))
    }

    @Test func aStudioWithoutItHasNoRow() async {
        let state = PreviewData.appState(remote: true)
        state.prefs?.defaultVoiceChinese = nil
        let tree = tree(state)
        #expect(await eventually { tree.says("LLM for cues") && tree.says("Default voice") })
        #expect(!tree.says("Mandarin"))
    }

    @Test func aVoiceThatIsGoneIsSaidInTheRow() async {
        let state = PreviewData.appState()
        state.voices.removeAll { $0.id == Self.linden }
        let tree = tree(state)
        #expect(await eventually { tree.says("is no longer there.") })
        // Until the voices are read there is only a name, and no saying that it is gone.
        for (id, title) in [(Self.linden, "Chinese-linden"), ("", "Same as the default voice")] {
            let unread = PreviewData.appState()
            unread.voices = []
            unread.prefs?.defaultVoiceChinese = id
            let names = self.tree(unread)
            #expect(await eventually { names.says(title) }, "\(title)")
            #expect(!names.says("no longer there"))
        }
    }

    /// First what happens without one, then the voices made from Mandarin speech.
    @Test func theMenuPutsMandarinVoicesFirst() {
        let state = PreviewData.appState()
        let items = VoiceQualitySettings.mandarinVoices(state, current: Self.linden)
        #expect(items.first == MenuFieldItem(value: "", title: "Same as the default voice", detail: "It reads Chinese books too"))
        #expect(items.dropFirst().map(\.section).prefix(4) == ["Mandarin", "Mandarin", "Mandarin", "English"])
        #expect(items.dropFirst().map(\.value) == VoiceField.items(state, language: .chinese, current: "").map(\.value))
    }
}
