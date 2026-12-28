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
        old.caller = .remote
        #expect(notice(status: old, remote: true) { $0.prefs = nil }?.help == .openConnection)
    }

    @Test func aKeyThatIsRefusedLeadsToConnection() {
        #expect(notice(status: nil, connection: .polling) { $0.alert = "Wrong key." } == SettingsNotice(text: "Wrong key.", help: .openConnection))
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
        #expect(line(status: nil, connection: .unreachable("x")) == ConnectionLine(text: ConnectionCopy.unreachable(remote: false), kind: .problem))
        #expect(line(status: nil, connection: .unreachable("x"), remote: true)
            == ConnectionLine(text: ConnectionCopy.unreachable(remote: true), kind: .problem))
        #expect(line(status: nil, connection: .polling) { $0.alert = "Wrong key." } == ConnectionLine(text: "Wrong key.", kind: .problem))
        #expect(line(status: nil, connection: .connecting) == ConnectionLine(text: "Connecting…", kind: .waiting))
        #expect(line(remote: true) { $0.workOffline = true } == ConnectionLine(text: "Working offline", kind: .waiting))
        var old = PreviewData.status
        old.service.version = ServiceInfo.legacyVersion
        #expect(line(status: old) == ConnectionLine(text: "Connected, but it needs Lectern 0.2", kind: .problem))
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
