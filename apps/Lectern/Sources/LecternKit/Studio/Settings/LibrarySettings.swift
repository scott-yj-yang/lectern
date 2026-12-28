import AppKit
import SwiftUI

/// Which rows of Settings › Library can be used now.
struct LibraryRows: Equatable {
    /// The Studio's folders are changed on the Studio, and so is who may see them.
    var folders: Bool
    var browsing: Bool
    /// The rows under "Find books in Apple Books".
    var appleBooks: Bool
    var scan: Bool
    var showAgain: Bool
}

extension LibraryRows {
    init(prefs: StudioPrefs, info: LibraryInfo?, controls: ControlsShown, isScanning: Bool) {
        folders = controls.folderSettingsEditable
        browsing = controls.browseSwitchEditable
        appleBooks = prefs.discoverAppleBooks
        scan = appleBooks && info?.discoverEnabled == true && !isScanning
        showAgain = appleBooks && (info?.removed ?? 0) > 0
    }
}

/// Settings › Library: the audiobooks folder, and the books found in Apple Books.
struct LibrarySettings: View {
    var form: SettingsForm

    @Environment(AppState.self) private var state
    @State private var isScanning = false
    /// Why the last scan, or bringing back the removed books, didn't work.
    @State private var scanFailure: String?
    @State private var showAgainFailure: String?

    var body: some View {
        let rows = LibraryRows(prefs: form.prefs, info: state.libraryInfo, controls: state.controls, isScanning: isScanning)
        SettingsGroup("Audiobooks") {
            folder("Audiobooks folder", of: "audiobooks", form.prefs.outputDir, key: .outputDir, isEditable: rows.folders, shows: true,
                   selection: form.binding(\.outputDir, PrefChange.outputDir),
                   info: "Finished audiobooks are saved here, each book in its own folder.")
            SettingsSwitch(title: "Let other Macs browse this folder",
                           info: "Lets your other Macs with the remote key list and download the files in the audiobooks folder." + onStudio(rows.browsing),
                           error: form.error(.remoteBrowse), isOn: form.binding(\.remoteBrowse, PrefChange.remoteBrowse))
                .disabled(!rows.browsing)
        }
        SettingsGroup("Apple Books") {
            SettingsSwitch(title: "Find books in Apple Books",
                           info: "Lists the books in your Apple Books library (synced through iCloud) without copying them; a book is imported when you open it.",
                           error: form.error(.discoverAppleBooks),
                           isOn: form.binding(\.discoverAppleBooks, PrefChange.discoverAppleBooks))
            folder("Folder", of: "Apple Books", form.prefs.appleBooksDir, key: .appleBooksDir, isEditable: rows.folders, shows: false,
                   selection: form.binding(\.appleBooksDir, PrefChange.appleBooksDir),
                   info: "Lectern only reads this folder; it never changes your Apple Books library.")
                .disabled(!rows.appleBooks)
            SettingsRow(title: "Last scan", error: rows.appleBooks ? scanFailure ?? state.libraryInfo?.scanError?.message : nil) {
                SettingsValue(Self.scanLine(state.libraryInfo, now: state.now))
                Button(isScanning ? "Scanning…" : "Scan now", action: scan).disabled(!rows.scan)
            }
            .disabled(!rows.appleBooks)
            SettingsRow(title: "Removed books", info: "Books you removed from the Library come back; Apple Books always kept them.",
                        error: showAgainFailure) {
                SettingsValue(Format.count(state.libraryInfo?.removed ?? 0))
                Button("Show again") { Task { showAgainFailure = await state.showRemovedListed() } }.disabled(!rows.showAgain)
            }
            .disabled(!rows.appleBooks)
        }
        .buttonStyle(SecondaryActionStyle())
    }

    private func folder(_ title: String, of name: String, _ path: String, key: PrefKey, isEditable: Bool, shows: Bool,
                        selection: Binding<String>, info: String) -> some View {
        SettingsRow(title: title, info: info + onStudio(isEditable), error: form.error(key)) {
            SettingsValue(path)
            if isEditable {
                if shows {
                    Button("Show") { state.revealFiles([Self.existingFolder(path)]) }.help("Show in Finder")
                }
                Button("Choose…") { choose(selection) }.accessibilityLabel("Choose the \(name) folder")
            }
        }
        .buttonStyle(SecondaryActionStyle())
    }

    private func onStudio(_ isEditable: Bool) -> String { isEditable ? "" : " Change it on the Studio." }

    private func choose(_ path: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Self.existingFolder(path.wrappedValue)
        if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = abbreviateHome(url.path) }
    }

    private func scan() {
        isScanning = true
        scanFailure = nil
        Task {
            scanFailure = await state.scanAppleBooks()
            isScanning = false
        }
    }

    /// The folder, or the nearest one it will be in: it is made with the first audiobook.
    nonisolated static func existingFolder(_ path: String) -> URL {
        var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) { url.deleteLastPathComponent() }
        return url
    }

    /// "21:40, 212 books"
    nonisolated static func scanLine(_ info: LibraryInfo?, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let info else { return "Not scanned yet" }
        guard info.discoverEnabled else { return "Off" }
        guard let at = info.scannedAt else { return "Not scanned yet" }
        let isToday = calendar.isDate(Date(timeIntervalSince1970: at), inSameDayAs: now)
        let time = isToday ? Format.time(at, calendar: calendar, locale: locale)
                           : Format.when(at, now: now, calendar: calendar, locale: locale)
        return "\(time), \(Format.count(info.entries)) book\(info.entries == 1 ? "" : "s")"
    }
}
