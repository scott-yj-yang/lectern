import AppKit
import Foundation
import Testing
@testable import LecternKit

/// The rules behind the Settings window: which categories there are, what its lines say and which rows can be used.
@MainActor @Suite("Settings: categories and rows") struct SettingsCategoryTests {

    // MARK: Categories

    @Test func onlyAnotherMacHasDownloads() {
        #expect(SettingsCategory.shown(remote: false) == [.voice, .library, .performance, .connection])
        #expect(SettingsCategory.shown(remote: true) == [.voice, .library, .performance, .connection, .downloads])
    }

    @Test func aCategoryThatIsGoneGivesWayToConnection() {
        #expect(SettingsCategory.downloads.kept(remote: false) == .connection)
        #expect(SettingsCategory.downloads.kept(remote: true) == .downloads)
        for category in SettingsCategory.shown(remote: false) { #expect(category.kept(remote: false) == category) }
    }

    @Test func everyCategoryHasItsNameAndSymbol() {
        #expect(SettingsCategory.allCases.map(\.title) == ["Voice and quality", "Library", "Performance", "Connection", "Downloads"])
        for category in SettingsCategory.allCases {
            #expect(NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil) != nil, "\(category.symbol)")
        }
    }

    // MARK: Library

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func scanLine(_ info: LibraryInfo?, locale: String = "de_DE") -> String {
        // 28 December 2026, 22:00 UTC
        LibrarySettings.scanLine(info, now: Date(timeIntervalSince1970: 1_798_495_200), calendar: calendar, locale: Locale(identifier: locale))
    }

    @Test func theLastScanIsATimeAndACount() {
        let at = 1_798_494_000.0   // 21:40
        #expect(scanLine(LibraryInfo(scannedAt: at, discoverEnabled: true, entries: 212)) == "21:40, 212 books")
        #expect(scanLine(LibraryInfo(scannedAt: at, discoverEnabled: true, entries: 1)) == "21:40, 1 book")
        #expect(scanLine(LibraryInfo(scannedAt: at, discoverEnabled: true, entries: 1_212)) == "21:40, 1,212 books")
        #expect(scanLine(LibraryInfo(scannedAt: at, discoverEnabled: true, entries: 2), locale: "en_US")
            .replacing("\u{202F}", with: " ") == "9:40 PM, 2 books")
    }

    @Test func aScanOfAnotherDaySaysWhichDay() {
        #expect(scanLine(LibraryInfo(scannedAt: 1_798_494_000 - 86_400, discoverEnabled: true, entries: 3)) == "Yesterday 21:40, 3 books")
    }

    @Test func withoutAScanTheLineSaysWhy() {
        #expect(scanLine(nil) == "Not scanned yet")
        #expect(scanLine(LibraryInfo(discoverEnabled: true)) == "Not scanned yet")
        #expect(scanLine(LibraryInfo(scannedAt: 1_798_494_000, discoverEnabled: false, entries: 3)) == "Off")
    }

    private func rows(finds: Bool = true, info: LibraryInfo? = LibraryInfo(discoverEnabled: true, removed: 2), remote: Bool = false,
                      scanning: Bool = false) -> LibraryRows {
        var prefs = PreviewData.prefs
        prefs.discoverAppleBooks = finds
        return LibraryRows(prefs: prefs, info: info, controls: ControlsShown(remote: remote), isScanning: scanning)
    }

    @Test func theRowsUnderTheSwitchNeedIt() {
        #expect(rows() == LibraryRows(folders: true, browsing: true, appleBooks: true, scan: true, showAgain: true))
        #expect(rows(finds: false) == LibraryRows(folders: true, browsing: true, appleBooks: false, scan: false, showAgain: false))
    }

    @Test func aScanNeedsTheServiceToKnowTheSwitchIsOnAndNoOtherScan() {
        #expect(!rows(info: LibraryInfo(discoverEnabled: false)).scan)
        #expect(!rows(info: nil).scan)
        #expect(!rows(scanning: true).scan)
    }

    @Test func thereIsNothingToShowAgainWithoutRemovedBooks() {
        #expect(!rows(info: LibraryInfo(discoverEnabled: true, removed: 0)).showAgain)
        #expect(!rows(info: nil).showAgain)
    }

    @Test func theStudiosFoldersAreChangedOnTheStudio() {
        #expect(rows(remote: true) == LibraryRows(folders: false, browsing: false, appleBooks: true, scan: true, showAgain: true))
    }

    /// "Show" on a folder that isn't there yet (nothing was ever rendered) shows the one it will be in.
    @Test func showOpensTheNearestFolderThereIs() throws {
        let folder = tempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(LibrarySettings.existingFolder(folder.path).path == folder.path)
        #expect(LibrarySettings.existingFolder(folder.path + "/Audiobooks/New").path == folder.path)
        #expect(LibrarySettings.existingFolder("~").path == NSHomeDirectory())
    }

    // MARK: Performance

    @Test func anIdleTimeSetElsewhereIsAmongTheChoices() {
        #expect(IdleChoice.choices(current: 900) == IdleChoice.all)
        #expect(IdleChoice.choices(current: 0) == IdleChoice.all)
        #expect(IdleChoice.choices(current: 1200).map(\.label) == ["5 min", "15 min", "20 min", "30 min", "1 h", "2 h", "Never"])
        #expect(IdleChoice.choices(current: 14_400).map(\.label).suffix(3) == ["2 h", "4 h", "Never"])
    }

    // MARK: Without the service's settings

    private func notice(status: StudioStatus? = PreviewData.status, connection: ConnectionState = .live, remote: Bool = false,
                        _ change: (AppState) -> Void = { _ in }) -> SettingsNotice? {
        let state = PreviewData.appState(status: status, connection: connection, remote: remote)
        change(state)
        return state.settingsNotice
    }

    @Test func aServiceThatAnswersNeedsNoNotice() {
        #expect(notice() == nil)
        #expect(notice(remote: true) == nil)
    }

    @Test func aStoppedServiceCanBeStartedHereAndNotFromAnotherMac() {
        let here = notice(status: nil, connection: .unreachable("down"))
        #expect(here?.help == .startService && here?.text == "The service isn't running, so its settings can't be read.")
        let there = notice(status: nil, connection: .unreachable("down"), remote: true)
        #expect(there?.help == .openConnection && there?.text == "The Studio isn't answering, so its settings can't be read.")
    }

    @Test func workingOfflineLeadsToTheSwitchThatEndsIt() {
        #expect(notice(remote: true) { $0.workOffline = true }?.help == .openDownloads)
        #expect(notice(status: nil, connection: .unreachable("offline"), remote: true) { $0.workOffline = true }?.help == .openDownloads)
    }

    @Test func anOldServiceNeedsAnUpdate() {
        var old = PreviewData.status
        old.service.version = ServiceInfo.legacyVersion
        #expect(notice(status: old) { $0.prefs = nil }?.help == .restartService)
        #expect(notice(status: old) { $0.prefs = nil; $0.serviceInstalled = false }?.help == .openConnection)
        old.caller = .remote
        #expect(notice(status: old, remote: true) { $0.prefs = nil }?.help == .openConnection)
    }

    @Test func aServiceThatRefusesIsRestartedHereAndConnectedToFromAnotherMac() {
        func refused(_ help: SettingsNotice.Help) -> SettingsNotice { SettingsNotice(text: "Wrong key.", help: help) }
        #expect(notice(status: nil, connection: .connecting) { $0.handle(.problem("Wrong key.")) } == refused(.restartService))
        #expect(notice { $0.serviceInstalled = false; $0.handle(.problem("Wrong key.")) } == refused(.openConnection))
        #expect(notice(remote: true) { $0.handle(.problem("Wrong key.")) } == refused(.openConnection))   // the settings read before it can't be saved
    }

    @Test func aMacWithoutTheServiceIsNotOfferedToStartIt() {
        let missing = notice(status: nil, connection: .unreachable("down")) { $0.serviceInstalled = false }
        #expect(missing == SettingsNotice(text: "Lectern's service isn't installed on this Mac.", help: .openConnection))
        #expect(notice { $0.serviceInstalled = false } == nil)   // it answers, wherever its command is
    }

    @Test func whileItIsReadThereIsOnlyWaiting() {
        #expect(notice(status: nil, connection: .connecting) == SettingsNotice(text: "Connecting…", help: nil))
        #expect(notice(status: nil, connection: .live) == SettingsNotice(text: "Connecting…", help: nil))
        #expect(notice { $0.prefs = nil } == SettingsNotice(text: "Reading the settings…", help: nil))
    }

    @Test func settingsThatCouldNotBeReadCanBeReadAgain() async {
        let server = StubServer()   // 404 to everything
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.status, .live)
        await state.loadStudioData()
        #expect(state.settingsNotice?.help == .readAgain)
    }

    // MARK: Connection

    private func line(status: StudioStatus? = PreviewData.status, connection: ConnectionState = .live, remote: Bool = false,
                      _ change: (AppState) -> Void = { _ in }) -> ConnectionLine {
        let state = PreviewData.appState(status: status, connection: connection, remote: remote)
        change(state)
        return state.connectionLine
    }

    @Test func theStatusLineSaysWhereAndWhichVersion() {
        let version = PreviewData.status.service.version
        #expect(line() == ConnectionLine(text: "Connected to this Mac, version \(version)", kind: .connected))
        #expect(line(remote: true) == ConnectionLine(text: "Connected to mac-studio.example.ts.net, version \(version)", kind: .connected))
    }

    @Test func theStatusLineSaysWhatIsWrong() {
        #expect(line(status: nil, connection: .unreachable("x")) == ConnectionLine(text: "Not running on this Mac", kind: .problem))
        #expect(line(status: nil, connection: .unreachable("x")) { $0.serviceInstalled = false }
            == ConnectionLine(text: "Lectern's service isn't installed on this Mac", kind: .problem))
        #expect(line(status: nil, connection: .unreachable("x"), remote: true)
            == ConnectionLine(text: ConnectionCopy.unreachable(remote: true), kind: .problem))
        #expect(line(status: nil, connection: .connecting) { $0.handle(.problem("Wrong key.")) } == ConnectionLine(text: "Wrong key.", kind: .problem))
        #expect(line(status: nil, connection: .connecting) == ConnectionLine(text: "Connecting…", kind: .waiting))
        #expect(line(remote: true) { $0.workOffline = true } == ConnectionLine(text: "Working offline", kind: .waiting))
        var old = PreviewData.status
        old.service.version = ServiceInfo.legacyVersion
        #expect(line(status: old) == ConnectionLine(text: "Connected, but it needs Lectern 0.2", kind: .problem))
    }

    nonisolated static let studioStopped = "Lectern isn't running on the Studio. Start it there."

    /// The remote key is replaced on the Studio, or its service is down behind Tailscale Serve, which then answers for it:
    /// every poll is refused while the status and the settings read before are still here.
    @Test(arguments: [(401, "", Refusal.badRemoteKey.message), (502, "", studioStopped), (503, "<html>No.</html>", studioStopped),
                      (504, "", studioStopped), (503, #"{"error":{"message":"Queue full"}}"#, "Queue full")])
    func aRefusedPollIsTheStatusUntilTheNextGoodOne(_ code: Int, _ body: String, _ why: String) async throws {
        let server = StubServer()
        await server.on("GET /studio/status", status: code, json: body)
        let client = remoteClient(server)
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        state.prefs = try decodeFixture(StudioPrefs.self, "settings")
        (state.status, state.connection) = (PreviewData.status, .live)
        #expect(state.connectionLine.kind == .connected && state.settingsNotice == nil)

        let error = await #expect(throws: APIClientError.self) { _ = try await client.status() }
        state.handle(EventStream.update(for: try #require(error)))
        for alert in [why, nil, "Only EPUB and PDF files can be imported."] {   // its banner, closed, then another one
            state.alert = alert
            #expect(state.connectionLine == ConnectionLine(text: why, kind: .problem))
            #expect(state.settingsNotice == SettingsNotice(text: why, help: .openConnection))
        }
        state.handle(.event(.status(PreviewData.status)))
        #expect(state.connectionLine.kind == .connected && state.settingsNotice == nil)
    }

    /// Here the service itself answered, or something else on its port did: there is no Studio to go to.
    @Test func onThisMacA502IsNotTheStudios() async {
        let server = StubServer()
        await server.on("GET /studio/status", status: 502, json: "")
        let error = await #expect(throws: APIClientError.self) { _ = try await localClient(server).status() }
        #expect(error?.errorDescription?.contains("Studio") == false)
    }

    @Test func aReasonIsForgottenWithItsConnection() {
        let waiting = ConnectionLine(text: "Connecting…", kind: .waiting)
        let state = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        state.handle(.problem("Wrong key."))
        state.handle(.connection(.unreachable("asleep")))
        #expect(state.connectionLine.text == ConnectionCopy.unreachable(remote: true))
        state.handle(.connection(.polling))
        #expect(state.connectionLine == waiting)
        state.handle(.problem("Wrong key."))
        state.adopt(localClient(StubServer()))
        state.handle(.connection(.live))
        #expect(state.connectionLine == waiting)
        state.alert = "Only EPUB and PDF files can be imported."   // says nothing about the connection
        #expect(state.connectionLine == waiting && state.settingsNotice == SettingsNotice(text: "Connecting…"))
    }

    /// As the window opens, closes or connects: also the key that was typed is gone.
    @Test func aFormThatIsResetIsTheConnectionInUse() {
        withTestDefaults { defaults in
            let state = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), remoteKeyStore: remoteKeyStore())
            state.serviceInstalled = true   // whatever this Mac has: where it isn't, the form is another Mac's until one connects
            let draft = ConnectionDraft(state: state, defaults: defaults, hasSavedKey: false)
            draft.localAddress = "nowhere"
            #expect(draft.missing == ConnectionApply.localAddressMissing && !draft.canConnect)
            (draft.form.mode, draft.form.address, draft.form.key) = (.anotherMac, "studio.example.ts.net", "typed")
            #expect(draft.missing == nil && draft.canConnect)
            draft.reset()
            #expect(draft.form == ConnectionForm(settings: .inUse(state.client, defaults), hasSavedKey: true))
            #expect(draft.localAddress == state.client.baseURL.absoluteString && !draft.canConnect)
        }
    }

    // MARK: Connect

    /// The app of another Mac at work: a book is open, and its next take's direction and its style are typed.
    private func atWork(_ change: (AppState) -> Void = { _ in }) -> AppState {
        let state = PreviewData.appState(remote: true)
        var settings = StyleSettings.defaults()
        settings.direction = "Slower, please"
        state.setTuneDraft(settings, bookID: PreviewData.bookID)
        change(state)
        return state
    }

    private func isStillAtWork(_ state: AppState) -> Bool {
        state.connectionGeneration == 0 && !state.books.isEmpty && state.page == .book
            && state.tuneDraft(PreviewData.bookID).direction == "Slower, please"
    }

    /// Connecting forgets everything read from the Studio, and what is typed in Tune with it: not from a page where
    /// nothing was changed. Return in a field asks the same.
    @Test func connectedWithNothingChangedThereIsNothingToConnect() {
        withTestDefaults { defaults in
            let state = atWork(), draft = ConnectionDraft(state: state, defaults: defaults, hasSavedKey: true)
            #expect(state.connectionLine.kind == .connected && draft.missing == nil && !draft.canConnect)
            draft.connect()
            #expect(isStillAtWork(state))
            let address = draft.form.address
            for same in [" \(address) ", address.replacingOccurrences(of: "https://", with: ""), address + "/"] {
                draft.form.address = same
                #expect(!draft.canConnect, "\(same)")
            }
            draft.form.key = "  "
            #expect(!draft.canConnect)
            draft.form.key = "typed"
            #expect(draft.canConnect)
            draft.form.key = ""
            draft.form.address = "https://another.example.ts.net"
            #expect(draft.canConnect)
            draft.reset()
            draft.form.mode = .thisMac
            #expect(draft.canConnect)
        }
    }

    /// Then Connect tries the same Studio again, and what is open stays open.
    @Test func withoutAConnectionConnectTriesAgainAndForgetsNothing() async {
        let ways: [(String, (AppState) -> Void)] = [
            ("asleep", { $0.connection = .unreachable("asleep") }), ("refused", { $0.handle(.problem("Wrong key.")) }),
            ("connecting", { $0.connection = .connecting }), ("offline", { $0.setWorkOffline(true) }),
        ]
        for (name, way) in ways {
            withTestDefaults { defaults in
                let state = atWork(way), draft = ConnectionDraft(state: state, defaults: defaults, hasSavedKey: true)
                #expect(draft.canConnect, "\(name)")
                draft.connect()
                #expect(isStillAtWork(state) && !state.workOffline, "\(name)")
                #expect(defaults.string(forKey: ConnectionSettings.modeKey) == nil, "\(name)")
            }
        }
    }

    @Test func offlineAnotherAddressIsConnectedTo() {
        withTestDefaults { defaults in
            let state = atWork { $0.setWorkOffline(true) }, draft = ConnectionDraft(state: state, defaults: defaults, hasSavedKey: true)
            draft.form.address = "https://another.example.ts.net"
            draft.connect()
            #expect(state.client.baseURL.host == "another.example.ts.net" && state.connectionGeneration == 1 && !state.workOffline)
        }
    }

    /// The updates start again at once instead of after the wait they are in.
    @Test func tryingAgainListensAnew() async {
        let state = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        var streams = 0
        state.liveUpdates = { _ in
            streams += 1
            return AsyncStream { $0.yield(.connection(.connecting)) }
        }
        state.start()
        state.handle(.problem("Wrong key."))
        state.retryConnection()
        #expect(streams == 2)
        #expect(await eventually { state.connectionLine == ConnectionLine(text: "Connecting…", kind: .waiting) })
        state.stop()
    }

    /// The saved mode may be stale (a connection made in another way): what the app talks to now is what the form opens with.
    @Test func theConnectionInUseWinsOverTheSavedOne() {
        withTestDefaults { defaults in
            let studio = remoteClient(StubServer()), here = localClient(StubServer())
            let known = URL(string: "https://known.example.ts.net")!
            ConnectionSettings(mode: .thisMac, localURL: URL(string: "http://127.0.0.1:8123")!, remoteAddress: known).save(defaults)
            let remote = ConnectionSettings.inUse(studio, defaults)
            #expect(remote.mode == .anotherMac && remote.remoteAddress == studio.baseURL && remote.localURL.port == 8123)
            ConnectionSettings(mode: .anotherMac, remoteAddress: known).save(defaults)
            let local = ConnectionSettings.inUse(here, defaults)
            #expect(local.mode == .thisMac && local.localURL == here.baseURL && local.remoteAddress == known)
        }
    }
}
