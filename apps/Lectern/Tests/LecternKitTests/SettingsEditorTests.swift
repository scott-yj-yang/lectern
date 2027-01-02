import Foundation
import Testing
@testable import LecternKit

/// Settings apply at once, each on its own: what is sent, what the window shows meanwhile, and where an error goes.
@MainActor @Suite("Settings: one change at a time") struct SettingsEditorTests {
    private nonisolated static let patch = "PATCH /studio/settings"

    private func state(_ client: APIClient) throws -> AppState {
        let s = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        return s
    }

    /// Answers like the service: each PATCH changes the settings it keeps, and it answers with all of them.
    private func service() async throws -> StubServer {
        let server = StubServer()
        let saved = try StudioJSON.encode(decodeFixture(StudioPrefs.self, "settings"))
        let kept = Locked(try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any]))
        await server.onRequest { s, request in
            guard request.httpMethod == "PATCH", let change = bodyJSON(request) else { return }
            let all = kept.withLock { settings in
                settings.merge(change) { _, new in new }
                return try? JSONSerialization.data(withJSONObject: settings)
            }
            s.on(Self.patch, json: String(decoding: all ?? Data(), as: UTF8.self))
        }
        return server
    }

    /// A client whose answers to the requests `held` picks wait for `gate`: the service has done them already.
    private func client(_ server: StubServer, gate: RequestGate, held: @escaping @Sendable (URLRequest) -> Bool) -> APIClient {
        APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                  transport: { request in
                      let reply = try await server.handle(request)
                      if held(request) { await gate.hold() }
                      return reply
                  })
    }

    /// The bodies of the changes sent so far, in order.
    private func sent(_ server: StubServer) async -> [String] {
        await server.requests.filter { $0.httpMethod == "PATCH" }.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
    }

    // MARK: What is sent

    nonisolated static let oneOfEach: [(PrefChange, String)] = [
        (.batchHoldoffS(75), #"{"batch_holdoff_s":75}"#), (.enrichHoldoffS(150), #"{"enrich_holdoff_s":150}"#),
        (.outputDir("~/Books/Audio"), #"{"output_dir":"~/Books/Audio"}"#), (.asrCheck(false), #"{"asr_check":false}"#),
        (.llmModel("mine"), #"{"llm_model":"mine"}"#), (.defaultVoice("nova"), #"{"default_voice":"nova"}"#),
        (.defaultVoiceChinese("nova"), #"{"default_voice_chinese":"nova"}"#),
        (.discoverAppleBooks(false), #"{"discover_apple_books":false}"#), (.appleBooksDir("~/Mine"), #"{"apple_books_dir":"~/Mine"}"#),
        (.discoverIntervalS(600), #"{"discover_interval_s":600}"#), (.remoteBrowse(true), #"{"remote_browse":true}"#),
    ]

    @Test func everySettingCanBeChanged() {
        #expect(Set(Self.oneOfEach.map(\.0.key)) == Set(PrefKey.allCases))
    }

    @Test(arguments: oneOfEach)
    func aChangeSendsOnlyItsOwnSetting(_ change: PrefChange, _ body: String) async throws {
        let server = try await service()
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        let before = try #require(s.prefs)
        editor.change(change)
        #expect(editor.shown == change.applied(to: before) && editor.shown != before)     // shown at once
        #expect(s.prefs == before && editor.saving == [change.key])
        await editor.flush()
        #expect(await sent(server) == [body])
        #expect(s.prefs == change.applied(to: before) && editor.shown == s.prefs)
        #expect(editor.saving.isEmpty && editor.errors.isEmpty)
    }

    @Test func theServicesAnswerIsWhatTheAppShows() async throws {
        let server = StubServer()
        var answer = try decodeFixture(StudioPrefs.self, "settings")
        answer.batchHoldoffS = 75; answer.llmModel = "changed on another Mac"
        await server.on(Self.patch, json: try jsonText(answer))
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75))
        await editor.flush()
        #expect(s.prefs == answer && editor.shown == answer)
    }

    @Test func theValueAlreadyShownIsNotSentAgain() async throws {
        let server = try await service()
        let editor = SettingsEditor(state: try state(localClient(server)))
        editor.change(.llmModel("mine"))                                  // ⏎
        editor.change(.llmModel("mine"))                                  // then the field loses focus
        editor.change(.batchHoldoffS(60))                                 // what it is already
        await editor.flush()
        #expect(await sent(server) == [#"{"llm_model":"mine"}"#])
    }

    // MARK: Refused

    @Test func aRefusedChangeShowsWhyInItsRowAndGoesBack() async throws {
        let server = StubServer()
        let why = "The audiobooks folder must be inside your home folder."
        await server.on(Self.patch, status: 400, json: #"{"error":{"message":"\#(why)","param":"output_dir"}}"#)
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        let before = s.prefs
        editor.change(.outputDir("/tmp/books"))
        await editor.flush()
        #expect(editor.errors == [.outputDir: why] && editor.saving.isEmpty)
        #expect(editor.shown == before && s.prefs == before && s.alert == nil)

        try await server.on(Self.patch, fixture: "settings")
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(editor.errors == [.outputDir: why])                       // another row's change is not its answer
        editor.change(.outputDir("~/Books"))
        await editor.flush()
        #expect(editor.errors.isEmpty)
    }

    @Test func goingBackToTheOldValueClearsTheError() async throws {
        let server = StubServer()
        await server.on(Self.patch, status: 400, json: #"{"error":{"message":"No."}}"#)
        let editor = SettingsEditor(state: try state(localClient(server)))
        editor.change(.defaultVoice("gone"))
        await editor.flush()
        #expect(editor.errors[.defaultVoice] == "No.")
        editor.change(.defaultVoice("drama3-narrator"))
        await editor.flush()
        #expect(editor.errors.isEmpty)
        #expect(await sent(server).count == 1)
    }

    /// The row says it once the service is back, too: that is when it is seen, and the change is lost. So it may not say
    /// how the service is now.
    @Test(arguments: [(false, false, "The service didn't answer. Try again."), (true, false, "The Studio didn't answer. Try again."),
                      (true, true, "The Studio didn't answer. Try again.")])
    func aChangeLostToAServiceThatDidNotAnswerSaysSo(_ remote: Bool, _ isOnlyStopped: Bool, _ why: String) async throws {
        let server = StubServer()
        await server.on(Self.patch, status: 502, json: "")                // Tailscale Serve answers for a stopped service
        if !isOnlyStopped { await server.failAll(URLError(.cannotConnectToHost)) }
        let s = try state(remote ? remoteClient(server) : localClient(server)), editor = SettingsEditor(state: s)
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(editor.errors == [.asrCheck: why])
        #expect(editor.shown?.asrCheck == true && s.alert == nil)
        if !isOnlyStopped { #expect(!s.connection.isReachable) }          // the rest of the app knows it too
        s.handle(.event(.status(PreviewData.status)))
        #expect(editor.errors == [.asrCheck: why])
        await server.recover()
        try await server.on(Self.patch, fixture: "settings")
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(editor.errors.isEmpty)
    }

    /// The connection dropped before the answer came. Read again, the settings say whether the change was saved: then the
    /// row has nothing left to say (for a switch, trying again would undo it).
    @Test(arguments: [true, false])
    func whetherALostAnswerWasSavedShowsOnceTheSettingsAreReadAgain(_ wasSaved: Bool) async throws {
        let server = try await service(), isLost = Locked(true)
        try await server.on("GET /studio/settings", fixture: "settings")
        let s = try state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                                    transport: { request in
                                        let isPatch = request.httpMethod == "PATCH", drops = isPatch && isLost.withLock { $0 }
                                        if drops, !wasSaved { throw URLError(.networkConnectionLost) }
                                        let reply = try await server.handle(request)
                                        if isPatch { await server.on("GET /studio/settings", json: String(decoding: reply.0, as: UTF8.self)) }
                                        if drops { throw URLError(.networkConnectionLost) }
                                        return reply
                                    }))
        let editor = SettingsEditor(state: s), why = "The service didn't answer. Try again."
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(editor.errors == [.asrCheck: why] && editor.shown?.asrCheck == true)
        await s.refreshPrefs()
        #expect(editor.shown?.asrCheck == !wasSaved)
        #expect(editor.errors == (wasSaved ? [:] : [.asrCheck: why]))
        guard wasSaved else { return }

        isLost.withLock { $0 = false }
        editor.change(.asrCheck(true))
        #expect(editor.errors.isEmpty)                                    // the old message doesn't come back meanwhile
        await editor.flush()
        #expect(editor.errors.isEmpty && editor.shown?.asrCheck == true)
    }

    /// The change was saved and only the answer got lost: once that showed, the message is over for good, also when another Mac
    /// sets something else later. `isSeenFirst`: the settings with the change were read before the answer was given up.
    @Test(arguments: [true, false])
    func aMessageThatIsOverStaysAway(_ isSeenFirst: Bool) async throws {
        let server = StubServer(), gate = RequestGate()
        let s = try state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                                    transport: { request in
                                        await gate.hold()
                                        _ = try await server.handle(request)
                                        throw URLError(.networkConnectionLost)
                                    }))
        let editor = SettingsEditor(state: s), before = try #require(s.prefs)
        editor.change(.asrCheck(false))
        #expect(await eventually { await gate.held == 1 })
        if isSeenFirst { s.prefs = PrefChange.asrCheck(false).applied(to: before) }
        await gate.open()
        await editor.flush()
        #expect(editor.errors.isEmpty == isSeenFirst)
        s.prefs = PrefChange.asrCheck(false).applied(to: before)
        #expect(editor.errors.isEmpty)
        s.prefs = before
        #expect(editor.errors.isEmpty)
    }

    // MARK: Quitting

    @Test func quittingWaitsForWhatIsNotSavedYet() async throws {
        let server = try await service(), gate = RequestGate()
        let s = try state(client(server, gate: gate) { $0.httpMethod == "PATCH" }), editor = SettingsEditor(state: s)
        #expect(!s.hasUnsavedSettings)
        editor.change(.batchHoldoffS(75), after: .seconds(600))
        #expect(s.hasUnsavedSettings)
        let saving = Task { await s.saveSettings(within: .seconds(60)) }
        #expect(await eventually { await gate.held == 1 })
        await gate.open()
        await saving.value
        #expect(s.prefs?.batchHoldoffS == 75 && !s.hasUnsavedSettings)
    }

    /// A Studio that doesn't answer never keeps the app from quitting.
    @Test func quittingDoesNotWaitForLong() async throws {
        let server = try await service(), gate = RequestGate()
        let s = try state(client(server, gate: gate) { $0.httpMethod == "PATCH" }), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75))
        await s.saveSettings(within: .milliseconds(50))
        #expect(editor.saving == [.batchHoldoffS])
        await gate.open()
        await editor.flush()
    }

    @Test(arguments: [(PrefChange.outputDir(""), "Choose a folder."), (.appleBooksDir(" \n"), "Choose a folder."),
                      (.llmModel("  "), "Type the model's name.")])
    func blankTextIsNeverSent(_ change: PrefChange, _ problem: String) async throws {
        let server = try await service()
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        editor.change(change, after: .seconds(600))
        #expect(editor.errors == [change.key: problem] && editor.shown == s.prefs)       // said at once
        await editor.flush()
        #expect(await s.changePref(change, generation: s.connectionGeneration) == problem)
        #expect(await server.requests.isEmpty)
    }

    @Test func clearingTheNameDropsTheOneThatWasWaiting() async throws {
        let server = try await service()
        let editor = SettingsEditor(state: try state(localClient(server)))
        editor.change(.llmModel("half a na"), after: .seconds(600))
        #expect(editor.shown?.llmModel == "half a na")
        editor.change(.llmModel(""))
        #expect(editor.shown?.llmModel == "qwen3.8-27b-mlx")
        await editor.flush()
        #expect(await server.requests.isEmpty)
    }

    @Test func anOlderAnswerDoesNotClearANewerProblem() async throws {
        let server = try await service(), gate = RequestGate()
        let s = try state(client(server, gate: gate) { $0.httpMethod == "PATCH" }), editor = SettingsEditor(state: s)
        editor.change(.llmModel("mine"))
        #expect(await eventually { await gate.held == 1 })
        editor.change(.llmModel(""))
        await gate.open()
        await editor.flush()
        #expect(editor.errors == [.llmModel: "Type the model's name."] && editor.shown?.llmModel == "mine")
    }

    // MARK: Steppers

    @Test func aHeldStepperSendsOnlyItsLastValue() async throws {
        let server = try await service()
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        let waits = [RequestGate(), RequestGate()], started = Locked(0)
        editor.sleep = { _ in
            try Task.checkCancellation()                                  // replaced before its wait began
            await waits[started.withLock { $0 += 1; return $0 } - 1].hold()
        }
        editor.change(.batchHoldoffS(75), after: .seconds(0.6))
        #expect(await eventually { await waits[0].held == 1 })
        for value in [90.0, 105, 120, 135] {
            #expect(editor.shown?.batchHoldoffS == value - 15)            // the next step starts from here
            editor.change(.batchHoldoffS(value), after: .seconds(0.6))
        }
        #expect(await eventually { await waits[1].held == 1 })
        await waits[0].open()                                             // the first press's wait is over: too early
        try await Task.sleep(for: .milliseconds(50))
        #expect(await sent(server).isEmpty && editor.saving.isEmpty)
        await waits[1].open()
        #expect(await eventually { s.prefs?.batchHoldoffS == 135 })
        #expect(await sent(server) == [#"{"batch_holdoff_s":135}"#])
    }

    @Test func closingTheWindowSendsWhatIsWaitingAtOnce() async throws {
        let server = try await service()
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75), after: .seconds(600))
        editor.change(.batchHoldoffS(90), after: .seconds(600))
        editor.change(.enrichHoldoffS(315), after: .seconds(600))
        #expect(await server.requests.isEmpty)
        await editor.flush()
        #expect(await sent(server).sorted() == [#"{"batch_holdoff_s":90}"#, #"{"enrich_holdoff_s":315}"#])
        #expect(s.prefs?.batchHoldoffS == 90 && s.prefs?.enrichHoldoffS == 315)
        await editor.flush()
        #expect(await sent(server).count == 2)                            // nothing left to send
    }

    @Test func aWaitingChangeDoesNotHoldUpAnother() async throws {
        let server = try await service()
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75), after: .seconds(600))
        editor.change(.asrCheck(false))
        #expect(await eventually { s.prefs?.asrCheck == false })
        #expect(await sent(server) == [#"{"asr_check":false}"#])
        #expect(editor.shown?.batchHoldoffS == 75 && s.prefs?.batchHoldoffS == 60)       // still waiting, still shown
        await editor.flush()
    }

    // MARK: Answers in any order

    @Test func aSecondValueWaitsForTheFirstAnswer() async throws {
        let server = try await service(), gate = RequestGate()
        let s = try state(client(server, gate: gate) { $0.httpMethod == "PATCH" }), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75))
        #expect(await eventually { await gate.held == 1 })
        editor.change(.batchHoldoffS(90))
        #expect(editor.shown?.batchHoldoffS == 90)
        #expect(await sent(server).count == 1)                            // two at once could end on the first
        await gate.open()
        await editor.flush()
        #expect(await sent(server) == [#"{"batch_holdoff_s":75}"#, #"{"batch_holdoff_s":90}"#])
        #expect(s.prefs?.batchHoldoffS == 90 && editor.shown?.batchHoldoffS == 90)
    }

    @Test func aLateAnswerBringsNoOldValueBack() async throws {
        let server = try await service(), gate = RequestGate()
        let s = try state(client(server, gate: gate) { bodyJSON($0)?["batch_holdoff_s"] != nil }), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75))
        #expect(await eventually { await gate.held == 1 })                // answered before the next change: Whisper on
        editor.change(.asrCheck(false))
        #expect(await eventually { s.prefs?.asrCheck == false })
        #expect(editor.saving == [.batchHoldoffS])
        await gate.open()
        await editor.flush()
        #expect(s.prefs?.asrCheck == false && s.prefs?.batchHoldoffS == 75)
    }

    @Test func settingsReadBeforeAChangeBringNoOldValueBack() async throws {
        let server = try await service(), gate = RequestGate()
        try await server.on("GET /studio/settings", fixture: "settings")
        let s = try state(client(server, gate: gate) { $0.httpMethod == "GET" && $0.url?.path == "/studio/settings" })
        let editor = SettingsEditor(state: s)
        let load = Task { await s.loadStudioData() }                      // after a reconnect
        #expect(await eventually { await gate.held == 1 })
        editor.change(.batchHoldoffS(75))
        await editor.flush()
        await gate.open()
        _ = await load.value
        #expect(s.prefs?.batchHoldoffS == 75)
    }

    @Test func aValueWithADelayStillWaitsForItAfterTheAnswer() async throws {
        let server = try await service(), gate = RequestGate(), wait = RequestGate()
        let s = try state(client(server, gate: gate) { bodyJSON($0)?["batch_holdoff_s"] as? Double == 75 }), editor = SettingsEditor(state: s)
        editor.sleep = { _ in await wait.hold() }
        editor.change(.batchHoldoffS(75))
        #expect(await eventually { await gate.held == 1 })
        editor.change(.batchHoldoffS(90), after: .seconds(0.6))           // the stepper goes on
        #expect(await eventually { await wait.held == 1 })
        await gate.open()
        #expect(await eventually { s.prefs?.batchHoldoffS == 75 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(await sent(server).count == 1 && editor.shown?.batchHoldoffS == 90)
        await wait.open()
        #expect(await eventually { s.prefs?.batchHoldoffS == 90 })
        #expect(await sent(server) == [#"{"batch_holdoff_s":75}"#, #"{"batch_holdoff_s":90}"#])
    }

    // MARK: Another connection

    @Test func anAnswerFromTheOldServiceDoesNotEndANewChange() async throws {
        let old = try await service(), new = try await service(), first = RequestGate(), second = RequestGate()
        let s = try state(client(old, gate: first) { _ in true }), editor = SettingsEditor(state: s)
        editor.change(.batchHoldoffS(75))
        #expect(await eventually { await first.held == 1 })
        s.adopt(client(new, gate: second) { _ in true })
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        editor.change(.batchHoldoffS(90))
        #expect(await eventually { await second.held == 1 })
        await first.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(editor.saving == [.batchHoldoffS] && editor.shown?.batchHoldoffS == 90)
        await second.open()
        await editor.flush()
        #expect(s.prefs?.batchHoldoffS == 90 && editor.saving.isEmpty)
    }

    @Test func aSwitchDropsWhatWasWaiting() async throws {
        let old = try await service(), here = try await service()
        let s = try state(remoteClient(old)), editor = SettingsEditor(state: s)
        let wait = RequestGate()
        editor.sleep = { _ in await wait.hold() }
        editor.change(.llmModel(""))
        editor.change(.batchHoldoffS(75), after: .seconds(0.6))
        #expect(await eventually { await wait.held == 1 })
        s.adopt(localClient(here))
        #expect(editor.errors.isEmpty && editor.saving.isEmpty && editor.shown == nil)
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        #expect(editor.shown == s.prefs)                                  // this Mac's, without the Studio's change on top
        await wait.open()
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(await sent(here) == [#"{"asr_check":false}"#])
        #expect(await old.requests.isEmpty)
        #expect(s.prefs?.batchHoldoffS == 60)
    }

    @Test(arguments: [200, 400])
    func anAnswerFromTheOldServiceIsNotShown(_ status: Int) async throws {
        let old = StubServer(), here = StubServer(), gate = RequestGate()
        try await old.on(Self.patch, status: status, fixture: "settings")
        let s = try state(client(old, gate: gate) { _ in true }), editor = SettingsEditor(state: s)
        editor.change(.llmModel("mine"))
        #expect(await eventually { await gate.held == 1 })
        editor.change(.llmModel("another"))                               // waits for the first answer
        s.adopt(localClient(here))
        await gate.open()
        await editor.flush()
        try await Task.sleep(for: .milliseconds(50))
        #expect(s.prefs == nil && editor.errors.isEmpty && editor.saving.isEmpty && s.alert == nil)
        #expect(await here.requests.isEmpty)
    }

    // MARK: Apple Books

    @Test(arguments: [PrefChange.discoverAppleBooks(false), .appleBooksDir("~/Mine")])
    func anAppleBooksChangeReadsTheLibraryAgain(_ change: PrefChange) async throws {
        let server = try await service()
        let s = try state(localClient(server)), editor = SettingsEditor(state: s)
        s.discoveryScanTime = 0.01
        editor.change(.asrCheck(false))
        await editor.flush()
        #expect(await server.calls("GET /studio/library") == 0)
        editor.change(change)
        await editor.flush()
        #expect(await eventually { await server.calls("GET /studio/library") == 2 })     // at once, and after the scan
    }

    // MARK: The demo

    @Test func theDemoTakesAChangeWithoutAService() async throws {
        let s = PreviewData.appState(), editor = SettingsEditor(state: s)
        let on = try #require(s.prefs).asrCheck
        editor.change(.asrCheck(!on))
        await editor.flush()
        #expect(s.prefs?.asrCheck == !on && editor.errors.isEmpty)
    }
}
