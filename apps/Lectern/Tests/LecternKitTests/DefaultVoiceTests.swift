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
                ["id": id, "name": id, "language": language,
                 "default_for": [(english, "english"), (chinese, "chinese")].filter { $0.0 == id }.map(\.1)] as [String: Any]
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
