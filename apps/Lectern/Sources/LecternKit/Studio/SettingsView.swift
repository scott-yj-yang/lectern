import AppKit
import SwiftUI

/// Studio settings (the panel's ⚙ and ⌘,): Zotero hold-offs, output folder, Browse on Studio, ASR check, Apple Books,
/// LLM model, default voice; plus the service address this app talks to.
public struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var draft = SettingsDraft(prefs: nil, generation: 0)
    @State private var urlDraft = ""
    /// The connection editor; nil until the first edit or `onAppear`, shown from `initialForm` meanwhile (a snapshot
    /// can't wait for `onAppear`).
    @State private var editedForm: ConnectionForm?
    @State private var connectionError: String?
    /// Whether a remote key is saved: read when the view appears or the connection changes, not on every redraw.
    @State private var hasSavedKey = false
    /// Where the connection setting is kept (previews get a suite in the temp folder, never this Mac's settings).
    private let defaults: UserDefaults
    @State private var scanning = false
    @State private var confirmingRemoveAll = false

    public init() { defaults = .standard }

    /// Opens with these settings already in the form (snapshots, which can't wait for `onAppear`); they read neither
    /// this Mac's connection settings nor its remote key: `hasSavedKey` is what the preview says.
    public init(draft: StudioPrefs?, hasSavedKey: Bool = false) {
        _draft = State(initialValue: SettingsDraft(prefs: draft, generation: 0))
        _hasSavedKey = State(initialValue: hasSavedKey)
        // A suite named by a path keeps its plist there, in the temp folder, never in ~/Library/Preferences.
        let path = FileManager.default.temporaryDirectory.appending(path: "lectern-preview-defaults").path
        defaults = UserDefaults(suiteName: path) ?? .standard
    }

    public var body: some View {
        Form {
            if let binding = Binding($draft.prefs) {
                Section("Zotero goes first") {
                    holdOff("Wait after Zotero before narrating", value: binding.batchHoldoffS,
                            help: "Seconds without a Zotero request before a take or render uses the GPU again.")
                    holdOff("Wait after Zotero before loading the LLM", value: binding.enrichHoldoffS,
                            help: "Seconds of quiet before a render unloads Drama 3 and loads the LLM to add cues.")
                }
                Section("Output") {
                    HStack {
                        TextField("Audiobooks folder", text: binding.outputDir)
                            .disabled(!folders)
                        if folders { Button("Choose…") { chooseFolder(binding.outputDir) } }
                    }
                    Toggle(isOn: binding.remoteBrowse) {
                        Text("Browse on Studio")
                        Text("Lets your other Macs with the remote key list and download the files in the audiobooks folder.")
                    }
                    .disabled(!state.controls.browseSwitchEditable)
                    if !folders || !state.controls.browseSwitchEditable { studioFolderNote }
                    Toggle(isOn: binding.asrCheck) {
                        Text("Check every paragraph with Whisper")
                        Text("Redoes a paragraph once if words are missing or wrong.")
                    }
                }
                appleBooks(binding)
                Section("Voices and LLM") {
                    Picker("Default voice", selection: binding.defaultVoice) {
                        ForEach(voiceChoices(binding.wrappedValue.defaultVoice)) { Text($0.name).tag($0.id) }
                    }
                    TextField("LLM model (LM Studio key)", text: binding.llmModel)
                }
            } else {
                Section {
                    Text(state.serviceUp
                         ? "This service doesn't offer Studio settings yet (it needs Lectern 0.2). Restart the service after updating."
                         : (state.isRemote ? "The Studio isn't answering, so its settings can't be read."
                                           : "The service isn't running, so its settings can't be read."))
                        .foregroundStyle(.secondary)
                }
            }
            if state.isRemote { downloadsSection }
            connectionSection
            if draft.prefs != nil {
                HStack {
                    Spacer()
                    Button("Revert") { draft.prefs = state.prefs }.disabled(draft.prefs == state.prefs)
                    Button("Save") {
                        if let prefs = draft.prefs {
                            let generation = draft.generation
                            Task { await state.updatePrefs(prefs, generation: generation) }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave(current: state.prefs, generation: state.connectionGeneration))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            draft = SettingsDraft(prefs: state.prefs, generation: state.connectionGeneration)
            resetConnection()
        }
        .onDisappear {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                AppActivation.returnToMenuBarIfNoWindows()
            }
        }
        .onChange(of: state.prefs) { draft.sync(prefs: state.prefs, generation: state.connectionGeneration) }
        .onChange(of: state.connectionGeneration) {
            draft.sync(prefs: state.prefs, generation: state.connectionGeneration)
            resetConnection()
        }
        .task { await state.refreshLibrary() }
        .navigationTitle("Audiobook Studio Settings")
    }

    /// Apple Books: whether Lectern lists the books there, where the folder is, the last scan, its error, and
    /// the books removed from the Library.
    private func appleBooks(_ prefs: Binding<StudioPrefs>) -> some View {
        let info = state.libraryInfo
        return Section {
            Toggle(isOn: prefs.discoverAppleBooks) {
                Text("Find books in Apple Books")
                Text("Lists the books in your Apple Books library (synced through iCloud) without copying them; a book is imported when you open it.")
            }
            HStack {
                TextField("Apple Books folder", text: prefs.appleBooksDir)
                    .disabled(!folders)
                if folders { Button("Choose…") { chooseFolder(prefs.appleBooksDir) } }
            }
            .disabled(!prefs.wrappedValue.discoverAppleBooks)
            if !folders { studioFolderNote }
            HStack {
                Text(scanLine(info)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(scanning ? "Scanning…" : "Scan Now") {
                    scanning = true
                    Task {
                        await state.scanAppleBooks()
                        scanning = false
                    }
                }
                .disabled(scanning || info?.discoverEnabled != true)
            }
            if let error = info?.scanError {
                Text(error.message).foregroundStyle(.red).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("Removed books: \(info?.removed ?? 0)")
                Spacer()
                Button("Show Again") { Task { await state.showRemovedListed() } }
                    .disabled((info?.removed ?? 0) == 0)
                    .help("Books you removed from the Library come back; Apple Books always kept them.")
            }
        } header: {
            Text("Apple Books")
        } footer: {
            Text("Lectern only reads this folder; it never changes your Apple Books library.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func scanLine(_ info: LibraryInfo?) -> String {
        guard let info, let at = info.scannedAt else {
            return info?.discoverEnabled == false ? "Off" : "Not scanned yet"
        }
        let time = Date(timeIntervalSince1970: at).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return "Last scan \(time) · \(info.entries) book\(info.entries == 1 ? "" : "s")"
    }

    private func holdOff(_ title: String, value: Binding<Double>, help: String) -> some View {
        Stepper(value: value, in: 0...3_600, step: 15) {
            HStack {
                Text(title)
                Spacer()
                Text(Format.duration(value.wrappedValue)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .help(help)
    }

    private func voiceChoices(_ current: String) -> [Voice] {
        state.voices.contains { $0.id == current } ? state.voices : state.voices + [Voice(id: current, name: current, model: "")]
    }

    private func chooseFolder(_ path: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: (path.wrappedValue as NSString).expandingTildeInPath)
        if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = abbreviateHome(url.path) }
    }

    // MARK: - Downloads

    /// Another Mac: what is stored for offline reading, Work Offline, and removing it all.
    private var downloadsSection: some View {
        Section("Downloads") {
            LabeledContent("Stored on this Mac") {
                Text(Format.bytes(state.downloadsTotalBytes)).monospacedDigit()
            }
            if let problem = state.downloads?.lastError {
                Label("Last download: \(problem)", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Tint.orange)
            }
            Toggle(isOn: Binding(get: { state.workOffline }, set: { state.setWorkOffline($0) })) {
                Text("Work Offline")
                Text("Stops talking to the Studio and pauses downloads; the books you downloaded still read and play.")
            }
            HStack {
                Spacer()
                Button("Remove All Downloads…", role: .destructive) { confirmingRemoveAll = true }
                    .disabled(state.downloadsTotalBytes == 0 && state.downloadBadges.isEmpty)
            }
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmingRemoveAll) {
            Button("Remove All Downloads", role: .destructive) { state.removeAllDownloads() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The books and chapter audio stored on this Mac are deleted. The Studio keeps everything; you can download again.")
        }
    }

    // MARK: - Connection

    private var folders: Bool { state.controls.folderSettingsEditable }

    private var studioFolderNote: some View {
        Text("Change these on the Studio")
            .font(.system(size: 11)).foregroundStyle(.secondary)
    }

    /// The settings as saved, with what the app is connected to now taking precedence over a stale mode.
    private var savedSettings: ConnectionSettings {
        var settings = ConnectionSettings.load(defaults)
        if state.client.isRemote {
            settings.mode = .anotherMac
            settings.remoteAddress = state.client.baseURL
        } else {
            settings.mode = .thisMac
            settings.localURL = state.client.baseURL
        }
        return settings
    }

    private var initialForm: ConnectionForm {
        ConnectionForm(settings: savedSettings, hasSavedKey: hasSavedKey)
    }

    private var form: Binding<ConnectionForm> {
        Binding(get: { editedForm ?? initialForm }, set: { editedForm = $0 })
    }

    private func resetConnection() {
        hasSavedKey = state.remoteKeyStore.read() != nil
        editedForm = initialForm
        urlDraft = savedSettings.localURL.absoluteString
        connectionError = nil
    }

    private var localURLDraft: URL? {
        URL(string: urlDraft.trimmingCharacters(in: .whitespaces)).flatMap { $0.scheme == nil ? nil : $0 }
    }

    private var connectionSection: some View {
        let current = form.wrappedValue
        return Section("Connection") {
            Picker("Service", selection: form.mode) {
                ForEach(ConnectionMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if current.mode == .anotherMac {
                TextField("Studio address", text: form.address,
                          prompt: Text("https://mac-studio.tailnet.ts.net"))
                    .onSubmit(connect)
                SecureField("Remote key", text: form.key,
                            prompt: Text(current.hasSavedKey ? "Saved: paste a new one to replace it" : "Paste the key from `lectern remote-key`"))
                    .onSubmit(connect)
                if let problem = connectionError ?? current.problem {
                    Text(problem).foregroundStyle(.red).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                TextField("Service address", text: $urlDraft)
                    .onSubmit(connect)
                LabeledContent("API key file") {
                    Text(abbreviateHome(APIClient.defaultTokenURL.path)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let connectionError {
                    Text(connectionError).foregroundStyle(.red).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Connect", action: connect).disabled(!canConnect(current))
            }
        }
    }

    private func canConnect(_ current: ConnectionForm) -> Bool {
        switch current.mode {
        case .anotherMac: return current.problem == nil
        case .thisMac: return localURLDraft != nil && (state.client.isRemote || urlDraft != state.client.baseURL.absoluteString)
        }
    }

    /// Saves the key (if one was typed) and the setting, then talks to that service from now on.
    private func connect() {
        let current = form.wrappedValue
        guard canConnect(current) else { return }
        if let error = ConnectionApply.run(form: current, localURL: localURLDraft, defaults: defaults, state: state) {
            connectionError = error
            return
        }
        // `connect` bumps the generation (which resets the form); this also clears the key typed here.
        resetConnection()
    }
}

#Preview("Settings") {
    SettingsView().environment(PreviewData.appState())
}
