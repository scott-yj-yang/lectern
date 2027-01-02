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
            #expect(await tree.find("Start Service") != nil, "\(category)")
        }
        let connection = tree(state, .connection)
        #expect(await connection.find("Connect") != nil)
        #expect(connection.element("Start Service") != nil)
    }

    private func press(_ element: NSObject?) { _ = element?.perform(NSSelectorFromString("accessibilityPerformPress")) }

    /// Start is this Mac's: under the other Mac's address it would look like the Studio's.
    @Test func startIsOfferedOnlyWithThisMacChosen() async {
        let tree = tree(PreviewData.appState(status: nil, connection: .unreachable("down")), .connection)
        #expect(await tree.find("Start Service") != nil)
        #expect(tree.says("Not running on this Mac"))
        press(tree.element("Another Mac"))
        #expect(await says(tree, "Remote key"))
        #expect(tree.element("Start Service") == nil && tree.says("Not running on this Mac"))
        press(tree.element("This Mac"))
        #expect(await tree.find("Start Service") != nil)
    }

    /// The first launch on a MacBook.
    @Test func whereTheServiceIsNotInstalledNothingSaysItIs() async {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"))
        state.serviceInstalled = false
        let connection = tree(state, .connection)
        #expect(await says(connection, "Lectern's service isn't installed on this Mac"))
        press(connection.element("This Mac"))
        #expect(await says(connection, "Service address"))
        #expect(!connection.says("installed here") && connection.element("Start Service") == nil)
        let voice = tree(state, .voice)
        #expect(await voice.find("Open Connection") != nil)
        #expect(voice.element("Start Service") == nil)
    }

    @Test func theChosenMacIsStillChosenAfterALookAtAnotherCategory() async {
        let state = PreviewData.appState()
        let tree = tree(state, .connection)
        press(await tree.find("Another Mac"))
        #expect(await says(tree, "Studio address"))
        state.settingsCategory = .library
        #expect(await says(tree, "Removed books"))
        state.settingsCategory = .connection
        #expect(await says(tree, "Studio address"))
        #expect(!tree.says("Service address"))
    }

    @Test func connectedToTheStudioConnectWaitsForAChange() async {
        let state = PreviewData.appState(remote: true)
        let tree = tree(state, .connection)
        let connect = await tree.find("Connect")
        #expect(connect.map(AccessibilityTree.isEnabled) == false)
        state.handle(.problem("Wrong key."))
        #expect(await eventually { _ = tree.count; return tree.element("Connect").map(AccessibilityTree.isEnabled) == true })
    }

    /// Its row's title stands beside a field, which VoiceOver doesn't know.
    @Test func everyTextFieldHasAName() async {
        func names(_ category: SettingsCategory, remote: Bool, _ expected: [String]) async {
            let tree = tree(PreviewData.appState(remote: remote), category)
            #expect(await eventually(within: 10) { tree.textFields == expected }, "\(category), remote \(remote): \(tree.textFields)")
        }
        await names(.voice, remote: false, ["LLM for cues"])
        await names(.connection, remote: false, ["Service address"])
        await names(.connection, remote: true, ["Studio address", "Remote key"])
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
        #expect(here.element("Show the audiobooks folder in Finder") != nil)
        #expect(here.element("Let other Macs browse this folder").map(AccessibilityTree.isEnabled) == true)
        #expect(remote.element("Let other Macs browse this folder").map(AccessibilityTree.isEnabled) == false)
    }

    @Test func withAppleBooksOffItsRowsCannotBeUsed() async {
        let rows = ["Choose the Apple Books folder", "Scan now", "Show again the removed books"]
        for isOn in [true, false] {
            let state = PreviewData.appState()
            state.prefs?.discoverAppleBooks = isOn
            state.libraryInfo?.removed = 2
            let tree = tree(state, .library)
            #expect(await says(tree, "Scan now"))
            for row in rows { #expect(tree.element(row).map(AccessibilityTree.isEnabled) == isOn, "\(row), \(isOn)") }
        }
    }

    /// Saved by the window before this one, which let them through.
    @Test func aBlankFolderOrNameSaysWhatIsMissing() async {
        let state = PreviewData.appState()
        state.prefs?.outputDir = ""
        state.prefs?.llmModel = " "
        let tree = tree(state, .library)
        #expect(await says(tree, "Choose a folder."))
        state.settingsCategory = .voice
        #expect(await says(tree, "Type the model's name."))
    }

    /// From another Mac there is no button to choose one with.
    @Test func aBlankFolderOfTheStudiosIsChosenThere() async {
        let state = PreviewData.appState(remote: true)
        state.prefs?.outputDir = ""
        state.prefs?.appleBooksDir = " "
        state.prefs?.llmModel = ""
        let tree = tree(state, .library)
        #expect(await says(tree, "No folder is chosen. Choose it on the Studio."))
        #expect(!tree.says("Choose a folder."))
        state.settingsCategory = .voice
        #expect(await says(tree, "Type the model's name."))   // this one can be typed here
    }

    /// Settings may have been changed on another Mac since they were read.
    @Test func openingTheWindowReadsTheSettingsAndTheLibraryAgain() async throws {
        let server = StubServer()
        var changed = try decodeFixture(StudioPrefs.self, "settings")
        changed.llmModel = "changed on another Mac"
        await server.on("GET /studio/settings", json: try jsonText(changed))
        let state = try connected(server)
        let tree = tree(state, .voice)
        #expect(await eventually { _ = tree.count; return state.prefs == changed })
        #expect(await eventually { await server.calls("GET /studio/library") == 1 })
    }

    // MARK: Ways in

    /// What the status popover's button does before it opens the window.
    @Test func theStatusPopoverSaysWhatIsWrong() async {
        let state = PreviewData.appState(remote: true)
        let well = AccessibilityTree(ServiceDetails().environment(state), width: 260)
        #expect(await says(well, "Memory:"))
        state.handle(.problem("Wrong key."))
        #expect(state.serviceSummary == ("Wrong key.", .warning))
        let refused = AccessibilityTree(ServiceDetails().environment(state), width: 260)
        #expect(await says(refused, "Wrong key."))
        #expect(!refused.says("Memory:"))
    }

    /// What the menu bar panel and the popover do before they open the window.
    @Test func connectionSettingsOpensThem() async {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"))
        state.serviceInstalled = false
        for tree in [AccessibilityTree(ServiceDetails().environment(state), width: 260),
                     AccessibilityTree(ServiceDownCard {}.environment(state), width: 348)] {
            state.settingsCategory = .voice
            let button = await tree.find("Connection settings…")
            AppActivation.staysBehind = true   // the tests don't take the screen
            press(button)
            AppActivation.staysBehind = false
            #expect(state.settingsCategory == .connection)
        }
    }

    /// A MacBook's first launch: the card that can't work isn't the chosen one.
    @Test func theFirstLaunchWithoutTheServiceAsksForTheStudiosAddress() async {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"))
        state.serviceInstalled = false
        let tree = tree(state, .connection)
        #expect(await says(tree, "Enter the Studio's address"))
        #expect(tree.textFields == ["Studio address", "Remote key"])
        press(tree.element("This Mac"))
        #expect(await says(tree, "Service address"))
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
        state.voices = PreviewData.offeredVoices.filter { $0.id != PreviewData.prefs.defaultVoice }
        let gone = tree(state, .voice)
        #expect(await says(gone, "The voice “Narrator” is no longer there."))
    }

    @Test func aPinnedModelIsKeptLoaded() async {
        var status = PreviewData.status
        status.policy = PolicyInfo(idleUnloadS: 900, pinned: false)
        let timed = tree(PreviewData.appState(status: status), .performance)
        let field = await timed.find("Unload Drama 3 when idle")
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
        state.loadedStudioData = true   // else the next status reads all of it, and what is missing here is an alert of its own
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
        #expect(await state.scanAppleBooks() == "The service didn't answer. Try again." && !state.connection.isReachable)
    }

    /// The window keeps it, as there is no alert: a look at another category loses neither that a scan runs nor why it failed.
    @Test func aScanGoesOnAndItsFailureStaysWhenAnotherCategoryIsShown() async throws {
        let server = StubServer(), gate = RequestGate()
        await server.on("POST /studio/discovery/scan", status: 500, json: #"{"error":{"message":"Not now."}}"#)
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"), transport: { request in
            if request.url?.path == "/studio/discovery/scan" { await gate.hold() }
            return try await server.handle(request)
        })
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        state.prefs = try decodeFixture(StudioPrefs.self, "settings")
        (state.status, state.connection) = (PreviewData.status, .live)
        state.prefs?.discoverAppleBooks = true
        state.libraryInfo = LibraryInfo(discoverEnabled: true)
        let tree = tree(state, .library)
        func lookAway() async {
            state.settingsCategory = .performance
            #expect(await says(tree, "Wait before narrating"))
            state.settingsCategory = .library
            #expect(await says(tree, "Removed books"))
        }
        press(await tree.find("Scan now"))
        #expect(await tree.find("Scanning…") != nil)
        await lookAway()
        #expect(tree.element("Scanning…") != nil)
        await gate.open()
        #expect(await says(tree, "Not now."))
        #expect(tree.element("Scan now") != nil && state.alert == nil)
        await lookAway()
        #expect(tree.says("Not now."))
        state.adopt(localClient(server))
        state.prefs = try decodeFixture(StudioPrefs.self, "settings")
        (state.status, state.connection) = (PreviewData.status, .live)
        #expect(await says(tree, "Not scanned yet") && !tree.says("Not now."))
    }

    @Test func whyADownloadOrARemovalFailedIsInDownloads() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        await server.on("GET /studio/books/b_off1/sections/s03/reading",
                        json: #"{"section_id":"s03","rendered":false,"audio":null,"timing":"paragraphs","segments":[]}"#)
        let (state, store) = try offlineAppState(server)
        state.downloads?.downloadChapters(["s03"], bookID: "b_off1")
        await state.downloads?.idle()
        #expect(await says(tree(state, .downloads), "Last download: This chapter isn't rendered on the Studio."))

        state.alert = nil
        let locked = store.root.appending(path: "b_off1/book.json").path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked)
        let failure = state.removeAllDownloads()
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
        #expect(failure?.isEmpty == false && state.alert == nil)
    }

    // MARK: Starting the service

    /// An app whose `lectern` command is a stand-in: `answering` looks later the service answers, never with nil.
    private func stopped(answering: Int?) async throws -> (AppState, StubServer) {   // a look is a request
        let server = StubServer()
        try await server.on("GET /studio/status", fixture: "status")
        await server.failAll(URLError(.cannotConnectToHost))
        await server.onRequest { s, _ in if let answering, s.requests.count >= answering { s.recover() } }
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.connection = .unreachable("down")
        state.serviceCommand = { _ in "started" }
        state.serviceStartTime = 0.01
        return (state, server)
    }

    /// It takes the service some seconds: no error meanwhile.
    @Test func startWaitsUntilTheServiceAnswers() async throws {
        let (state, server) = try await stopped(answering: 4)
        #expect(await state.runService(.start) == nil)
        #expect(state.serviceUp && state.actionNote == nil && state.alert == nil)
        #expect(await server.requests.count == 4)
    }

    /// It may still be on its way, so nothing says that it failed.
    @Test func aServiceThatNeverAnswersLeadsToItsLog() async throws {
        let (state, server) = try await stopped(answering: nil)
        #expect(await state.runService(.start) == "The service still isn't answering. Its log may say why.")
        #expect(state.actionNote == nil)
        #expect(await server.requests.count == 8)   // 16 s
    }

    /// The old one gives what is still open 30 s, audio on its way to Zotero for one, before the new one starts.
    @Test func restartWaitsForTheOldServiceToEnd() async throws {
        let (state, server) = try await stopped(answering: 20)
        #expect(await state.runService(.restart) == nil)
        #expect(state.serviceUp)
        #expect(await server.requests.count == 20)
        let (stuck, silent) = try await stopped(answering: nil)
        #expect(await stuck.runService(.restart) == "The service still isn't answering. Its log may say why.")
        #expect(await silent.requests.count == 23)   // 46 s
    }

    /// The app's own live updates would keep the old service for those 30 s: they end before the command, and start again
    /// once the wait is over, be the command refused.
    @Test(arguments: [nil, "Bootstrap failed: 5"])
    func restartLetsGoOfTheLiveUpdates(_ refusal: String?) async throws {
        let (state, _) = try await stopped(answering: 2)
        let opened = Locked(0), open = Locked(0), openThen = Locked(-1)
        state.liveUpdates = { _ in
            AsyncStream { updates in
                opened.withLock { $0 += 1 }
                open.withLock { $0 += 1 }
                updates.onTermination = { _ in open.withLock { $0 -= 1 } }
                updates.yield(.connection(.connecting))
            }
        }
        state.serviceCommand = { _ in
            _ = await eventually { open.withLock { $0 } == 0 }   // told to end before the command, they do so at their next turn
            openThen.withLock { $0 = open.withLock { $0 } }
            if let refusal { throw ServiceControlError(message: refusal) }
            return "restarted"
        }
        state.start()
        #expect(await eventually { state.connection == .connecting })     // it listens
        #expect(await state.runService(.restart) == refusal)
        #expect(openThen.withLock { $0 } == 0)
        #expect(opened.withLock { $0 } == 2 && open.withLock { $0 } == 1)
        state.stop()
    }

    @Test func restartStartsNoLiveUpdatesThatWereOff() async throws {
        let (state, _) = try await stopped(answering: 1)
        let opened = Locked(0)
        state.liveUpdates = { _ in opened.withLock { $0 += 1 }; return AsyncStream { $0.finish() } }
        #expect(await state.runService(.restart) == nil)
        #expect(opened.withLock { $0 } == 0)
    }

    @Test func aRefusedCommandIsSaidAtOnce() async throws {
        let (state, server) = try await stopped(answering: nil)
        state.serviceCommand = { _ in throw ServiceControlError(message: "Bootstrap failed: 5") }
        #expect(await state.runService(.restart) == "Bootstrap failed: 5")
        #expect(await server.requests.count == 1)
        #expect(state.alert == nil)   // Start Service, in its place now, has it beside it
    }

    /// No place offers to start or restart a service that runs: what a menu's command came to is an alert.
    @Test(arguments: [ServiceCommand.restart, .stop]) func aCommandRefusedWhileTheServiceRunsIsAnAlert(_ command: ServiceCommand) async throws {
        let (state, server) = try await stopped(answering: 1)
        for (path, json) in [("books", #"{"books":[]}"#), ("jobs", #"{"jobs":[]}"#)] { await server.on("GET /studio/\(path)", json: json) }
        await state.refreshStatus()
        state.serviceCommand = { _ in throw ServiceControlError(message: "Bootstrap failed: 5") }
        #expect(await state.runService(command) == "Bootstrap failed: 5")
        #expect(state.serviceUp && state.alert == "Bootstrap failed: 5")
    }

    /// The live updates start again after it. The service goes on as it was, answering with an error or from before the
    /// Studio: the row keeps the reason and Open Log until it answers as it should.
    @Test(arguments: [false, true]) func whyARestartWasRefusedStays(isOld: Bool) async throws {
        let server = StubServer(), opened = Locked(0)
        if isOld { try await server.on("GET /admin/status", fixture: "admin_status_legacy") }   // else /studio/status isn't there
        else { await server.on("GET /studio/status", status: 500, json: "{}") }
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.serviceInstalled) = (PreviewData.status, true)   // it answered once
        state.serviceStartTime = 0.01
        state.serviceCommand = { _ in throw ServiceControlError(message: "Bootstrap failed: 5") }
        let old = try StudioStatus(legacy: decodeFixture(LegacyAdminStatus.self, "admin_status_legacy"))
        state.liveUpdates = { _ in
            AsyncStream { updates in
                opened.withLock { $0 += 1 }
                for update in [.connection(.connecting), .connection(.live), isOld ? .event(.status(old)) : .problem("Internal server error"),
                               .connection(.live)] as [StreamUpdate] { updates.yield(update) }
            }
        }
        state.start()
        defer { state.stop() }
        let tree = tree(state, .connection)
        press(await tree.find("Restart Service"))
        #expect(await tree.find("Open Log") != nil && tree.says("Bootstrap failed: 5"))
        #expect(await eventually { opened.value == 2 && state.actionNote == nil })
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(10))
            #expect(tree.says("Bootstrap failed: 5") && tree.element("Open Log") != nil && tree.element("Restart Service") != nil)
        }
        state.handle(.event(.status(PreviewData.status)))
        #expect(await eventually { !tree.says("Bootstrap failed: 5") && tree.element("Open Log") == nil })
    }

    /// It came up later than the app waited, but answers with an error or is from before the Studio: that it isn't answering
    /// is no longer so.
    @Test(arguments: [false, true]) func aServiceThatAnswersLateIsNotSaidToBeSilent(isOld: Bool) async throws {
        let (state, _) = try await stopped(answering: nil)
        state.serviceInstalled = true
        let why = await state.runService(.start) ?? "nothing", tree = tree(state, .connection)
        #expect(await says(tree, why) && tree.element("Open Log") != nil)
        let old = try StudioStatus(legacy: decodeFixture(LegacyAdminStatus.self, "admin_status_legacy"))
        state.handle(isOld ? .event(.status(old)) : .problem("Internal server error"))
        #expect(await tree.find("Restart Service") != nil)
        #expect(!tree.says(why) && tree.element("Open Log") == nil)
    }

    /// On this Mac a service that answers with an error can be restarted from both places.
    @Test func aServiceThatRefusesCanBeRestartedInConnection() async {
        let state = PreviewData.appState()
        state.handle(.problem("Internal server error"))
        let tree = tree(state, .connection)
        #expect(await tree.find("Restart Service") != nil)
        #expect(tree.element("Start Service") == nil)
    }

    /// Open Log then stands beside it, and the row is full: the status goes on a second line, the button keeps its words.
    @Test func afterAFailedStartTheButtonIsStillWhole() async {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"))
        state.serviceCommand = { _ in throw ServiceControlError(message: "Bootstrap failed: 5") }
        state.serviceStartTime = 0.01
        let tree = tree(state, .connection)
        func width() -> CGFloat? { tree.controls.first { $0.label == "Start Service" }?.size.width }
        let button = await tree.find("Start Service"), whole = width()
        press(button)
        #expect(await tree.find("Open Log") != nil && tree.says("Bootstrap failed: 5"))
        #expect(whole != nil && width() == whole)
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

    /// ⌘Q in the middle of a name, and right after a press on + whose wait still runs.
    @Test(.typing) func quittingSavesWhatIsHalfTyped() async throws {
        let server = StubServer()
        let (state, window, editor) = try await typing(server)
        #expect(state.hasUnsavedSettings)   // the field has the keyboard: there may be something in it
        window.type("half")
        editor.change(.batchHoldoffS(75), after: .seconds(600))
        await state.saveSettings(within: .seconds(60))
        #expect(await names(server) == ["half"])
        #expect(await server.requests.contains { bodyJSON($0)?["batch_holdoff_s"] as? Double == 75 })
        #expect(!state.hasUnsavedSettings)
    }

    /// The app is busy just then, and the field hasn't heard yet that it lost the keyboard.
    @Test(.typing) func quittingWhileTheAppIsBusySavesItToo() async throws {
        let server = StubServer()
        let (state, window, _) = try await typing(server)
        window.type("half")
        Task { usleep(200_000) }   // begins as soon as the saving waits for something
        await state.saveSettings(within: .seconds(60))
        #expect(await names(server) == ["half"])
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

    /// What the refusal asks for: a name, be it the one saved.
    @Test(.typing) func theOldNameAgainClearsTheRefusal() async throws {
        let server = StubServer()
        let (state, window, editor) = try await typing(server)
        let old = try #require(state.prefs?.llmModel)
        let ways: [(String, (TypingWindow) -> Void)] = [
            ("typed", { $0.type(old); $0.press(.enter) }), ("typed, then left", { $0.type(old); $0.leave() }),
            ("only return", { $0.press(.enter) }), ("escape", { $0.press(.escape) }),
        ]
        for (name, way) in ways {
            #expect(await window.edit(old), "\(name)")
            window.type(" ")
            window.press(.enter)
            #expect(editor.errors[.llmModel] == "Type the model's name.", "\(name)")
            #expect(await window.edit(old), "\(name)")
            way(window)
            #expect(editor.errors.isEmpty, "\(name)")
        }
        await editor.flush()
        #expect(await names(server).isEmpty)
    }

    /// Nothing applies until Connect, so a look at another category must not lose what is typed. Another connection does.
    @Test(.typing, arguments: [false, true])
    func whatIsTypedInConnectionStaysUntilTheConnectionChanges(_ remote: Bool) async throws {
        let state = AppState(client: remote ? remoteClient(StubServer()) : localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.status, .live)
        state.serviceInstalled = true   // whatever this Mac has: where it isn't, the form is another Mac's until one connects
        state.settingsCategory = .connection
        let window = TypingWindow(SettingsWindow(previewing: state))
        #expect(await window.edit("http"))
        window.type("http://10.0.0.9:1")
        for category in [SettingsCategory.voice, .connection] {
            state.settingsCategory = category
            window.settle()
        }
        #expect(await window.edit("http://10.0.0.9:1"))
        window.leave()
        let new = StubServer(), port = URL(string: "http://127.0.0.1:8111")!
        state.adopt(remote ? remoteClient(new, base: "https://new.example.ts.net")
                           : APIClient(baseURL: port, tokenURL: tempDir().appending(path: "api.token"), transport: { try await new.handle($0) }))
        #expect(await window.edit(remote ? "https://new.example.ts.net" : port.absoluteString))
    }

    /// The notice takes the rows' place. What was typed so far was not finished.
    @Test(.typing, arguments: [StreamUpdate.problem("Wrong key."), .connection(.unreachable("asleep"))])
    func aNameHalfTypedWhenTheServiceIsGoneIsNotSaved(_ update: StreamUpdate) async throws {
        let server = StubServer()
        let (state, window, editor) = try await typing(server)
        window.type("half")
        state.handle(update)
        window.settle()
        await editor.flush()
        #expect(await names(server).isEmpty)
        #expect(editor.errors.isEmpty)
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
