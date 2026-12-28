import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Settings window as one uses it: every category opens, a refusal stands in its row, and what is typed is saved once
/// and only where it was meant.
@MainActor @Suite("Settings window") struct SettingsWindowTests {
    private func tree(_ state: AppState, _ category: SettingsCategory) -> AccessibilityTree {
        state.settingsCategory = category
        return AccessibilityTree(SettingsWindow(previewing: state), width: 720, height: 700)
    }

    /// Whether the window says this, now or in a moment.
    private func says(_ tree: AccessibilityTree, _ text: String) async -> Bool { await eventually(within: 10) { tree.says(text) } }

    @Test(arguments: [(SettingsCategory.voice, "LLM for cues"), (.library, "Removed books"), (.performance, "Wait before narrating"),
                      (.connection, "Connect"), (.downloads, "Remove all downloads…")])
    func itOpensOnTheCategoryItIsGiven(_ category: SettingsCategory, _ row: String) async {
        let tree = tree(PreviewData.appState(remote: true), category)
        #expect(await says(tree, row))
    }

    @Test func withoutTheServiceEveryCategoryStillOpens() async {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"))
        for category in [SettingsCategory.voice, .library, .performance] {
            let tree = tree(state, category)
            #expect(await says(tree, "Start the service"), "\(category)")
        }
        let connection = tree(state, .connection)
        #expect(await connection.find("Connect") != nil)
        #expect(connection.element("Start") != nil)
    }

    @Test func switchingBackToThisMacWhileInDownloadsGoesToConnection() async {
        let state = PreviewData.appState(remote: true)
        let tree = tree(state, .downloads)
        #expect(await tree.find("Remove all downloads…") != nil)
        state.adopt(localClient(StubServer()))
        #expect(await eventually { _ = tree.count; return state.settingsCategory == .connection })
        #expect(await tree.find("Connect") != nil)
        #expect(tree.element("Downloads") == nil)
    }

    @Test func fromAnotherMacTheStudiosFoldersCanOnlyBeRead() async {
        let remote = tree(PreviewData.appState(remote: true), .library)
        #expect(await says(remote, "Scan now"))
        #expect(remote.says("~/Audiobooks"))
        #expect(!remote.says("Choose the audiobooks folder") && remote.element("Show") == nil)
        let here = tree(PreviewData.appState(), .library)
        #expect(await says(here, "Choose the audiobooks folder"))
        #expect(here.element("Show") != nil)
    }

    // MARK: Rows

    @Test func aRefusalStandsInItsRow() async {
        let state = PreviewData.appState()
        state.settingsCategory = .library
        let editor = SettingsEditor(state: state)
        editor.change(.outputDir(""))
        let tree = AccessibilityTree(SettingsWindow(previewing: state, editor: editor), width: 720, height: 700)
        #expect(await says(tree, "Choose a folder."))
        #expect(tree.says("~/Audiobooks"))
    }

    @Test func untilTheVoicesAreReadTheDefaultVoiceIsOnlyNamed() async throws {
        let state = PreviewData.appState()
        state.voices = []
        let unread = tree(state, .voice)
        #expect(await says(unread, "Narrator"))
        #expect(!unread.says("no longer there"))
        state.voices = PreviewData.voices.filter { $0.id != PreviewData.prefs.defaultVoice }
        let gone = tree(state, .voice)
        #expect(await says(gone, "no longer there"))
    }

    @Test func aPinnedModelIsKeptLoaded() async {
        var status = PreviewData.status
        status.policy = PolicyInfo(idleUnloadS: 900, pinned: false)
        let timed = tree(PreviewData.appState(status: status), .performance)
        let field = await timed.find("Unload the model when idle")
        #expect(field != nil && timed.says("15 min"))
        status.policy.pinned = true
        let pinned = tree(PreviewData.appState(status: status), .performance)
        #expect(await says(pinned, "Kept loaded"))
        #expect(!pinned.says("15 min"))
    }

    // MARK: What isn't a Studio setting has its own error

    private func connected(_ server: StubServer) throws -> AppState {
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.prefs = try decodeFixture(StudioPrefs.self, "settings")
        (state.status, state.connection) = (PreviewData.status, .live)
        return state
    }

    @Test func anIdleTimeThatIsRefusedIsSaidWhereItWasChosen() async throws {
        let server = StubServer()
        try await server.on("GET /studio/status", fixture: "status")
        await server.on("POST /studio/policy", status: 400, json: #"{"error":{"message":"Not now."}}"#)
        let state = try connected(server)
        #expect(await state.setIdlePolicy(seconds: 300, alerts: false) == "Not now." && state.alert == nil)
        #expect(await state.setIdlePolicy(seconds: 300) == nil && state.alert == "Not now.")   // the panel's way
    }

    @Test func aScanThatIsRefusedIsSaidWhereItWasAskedFor() async throws {
        let server = StubServer()
        let state = try connected(server)
        #expect(await state.scanAppleBooks()?.isEmpty == false && state.alert == nil)
        #expect(await state.showRemovedListed()?.isEmpty == false && state.alert == nil)
        await server.failAll(URLError(.cannotConnectToHost))
        #expect(await state.scanAppleBooks() == ConnectionCopy.unreachable(remote: false) && !state.connection.isReachable)
    }

    // MARK: From the keyboard

    @Test(.typing) func theArrowKeysMoveAmongTheCategories() async {
        let state = PreviewData.appState()
        let window = TypingWindow(SettingsWindow(previewing: state))
        #expect(await eventually { window.press(.down); return state.settingsCategory != .voice })
        state.settingsCategory = .performance
        window.settle()
        window.press(.down)
        #expect(state.settingsCategory == .connection)
        window.press(.down)
        #expect(state.settingsCategory == .connection)   // the last one: Downloads is another Mac's
        window.press(.up, .up)
        #expect(state.settingsCategory == .library)
    }

    /// The names typed that reached the service.
    private func names(_ server: StubServer) async -> [String] {
        await server.requests.filter { $0.httpMethod == "PATCH" }.compactMap { bodyJSON($0)?["llm_model"] as? String }
    }

    private func typing(_ server: StubServer) async throws -> (AppState, TypingWindow, SettingsEditor) {
        try await server.on("PATCH /studio/settings", fixture: "settings")
        let state = try connected(server), editor = SettingsEditor(state: state)
        let window = TypingWindow(SettingsWindow(previewing: state, editor: editor))
        #expect(await window.edit(state.prefs?.llmModel))
        return (state, window, editor)
    }

    @Test(.typing) func aNameIsSavedOnceWithReturn() async throws {
        let server = StubServer()
        let (_, window, editor) = try await typing(server)
        window.type(" mine ")
        #expect(await names(server).isEmpty)
        window.press(.enter)
        window.leave()
        await editor.flush()
        #expect(await names(server) == ["mine"])
    }

    @Test(.typing) func aNameIsSavedAsItsFieldIsLeftOrGoes() async throws {
        let server = StubServer()
        let (state, window, editor) = try await typing(server)
        window.type("left")
        window.leave()
        await editor.flush()
        #expect(await names(server) == ["left"])
        #expect(await window.edit(state.prefs?.llmModel))
        window.type("gone")
        state.settingsCategory = .library
        window.settle()
        await editor.flush()
        #expect(await names(server) == ["left", "gone"])
    }

    @Test(.typing) func escapePutsTheNameBackAndABlankOneIsRefused() async throws {
        let server = StubServer()
        let (state, window, editor) = try await typing(server)
        window.type("oops")
        window.press(.escape)
        window.leave()
        #expect(await window.edit(state.prefs?.llmModel))   // the old name again
        window.type(" ")
        window.press(.enter)
        await editor.flush()
        #expect(editor.errors[.llmModel] == "Type the model's name.")
        #expect(await names(server).isEmpty)
        #expect(await window.edit(state.prefs?.llmModel))
    }

    /// Half typed on one Studio while the app moves to another: it was meant for the first.
    @Test(.typing, arguments: [SettingsCategory.voice, .performance])
    func whatIsHalfTypedNeverReachesAnotherService(_ category: SettingsCategory) async throws {
        let old = StubServer(), new = StubServer()
        try await new.on("PATCH /studio/settings", fixture: "settings")
        let state = try connected(old), editor = SettingsEditor(state: state)
        state.settingsCategory = category
        let window = TypingWindow(SettingsWindow(previewing: state, editor: editor))
        #expect(await window.edit(category == .voice ? state.prefs?.llmModel : "min"))
        window.type("7")
        state.adopt(localClient(new))
        state.prefs = try decodeFixture(StudioPrefs.self, "settings")   // the new one's, at once
        (state.status, state.connection) = (PreviewData.status, .live)
        window.settle()
        await editor.flush()
        #expect(await old.requests.filter { $0.httpMethod == "PATCH" }.isEmpty)
        #expect(await new.requests.filter { $0.httpMethod == "PATCH" }.isEmpty)
        #expect(editor.shown == state.prefs)
    }

    @Test(.typing) func aHalfTypedWaitIsSavedAsTheWindowCloses() async throws {
        let server = StubServer()
        try await server.on("PATCH /studio/settings", fixture: "settings")
        let state = try connected(server)
        state.settingsCategory = .performance
        let editor = SettingsEditor(state: state)
        editor.sleep = { _ in try await Task.sleep(for: .seconds(3_600)) }   // closing doesn't wait for the delay
        let window = TypingWindow(SettingsWindow(previewing: state, editor: editor))
        #expect(await window.edit("min"))
        window.type("2 min 30 s")
        window.window.contentView = NSView()   // its content goes, as when it closes
        #expect(await eventually { await server.requests.contains { bodyJSON($0)?["batch_holdoff_s"] as? Double == 150 } })
    }
}
