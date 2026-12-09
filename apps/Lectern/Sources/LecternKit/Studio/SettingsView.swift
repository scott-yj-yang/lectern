import AppKit
import SwiftUI

/// Studio settings (the panel's ⚙ and ⌘,): Zotero hold-offs, output folder, ASR check, Apple Books, LLM model,
/// default voice; plus the service address this app talks to.
public struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var draft = SettingsDraft(prefs: nil, generation: 0)
    @AppStorage("serviceURL") private var serviceURL = APIClient.defaultBaseURL.absoluteString
    @State private var urlDraft = ""
    @State private var scanning = false

    public init() {}

    /// Opens with these settings already in the form (snapshots, which can't wait for `onAppear`).
    public init(draft: StudioPrefs?) {
        _draft = State(initialValue: SettingsDraft(prefs: draft, generation: 0))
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
                        Button("Choose…") { chooseFolder(binding.outputDir) }
                    }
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
                         : "The service isn't running, so its settings can't be read.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Connection") {
                HStack {
                    TextField("Service address", text: $urlDraft)
                        .onSubmit(applyURL)
                    Button("Apply", action: applyURL)
                        .disabled(URL(string: urlDraft)?.scheme == nil || urlDraft == state.client.baseURL.absoluteString)
                }
                LabeledContent("API key file") {
                    Text(abbreviateHome(state.client.tokenURL.path)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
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
            urlDraft = state.client.baseURL.absoluteString
        }
        .onDisappear {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                AppActivation.returnToMenuBarIfNoWindows()
            }
        }
        .onChange(of: state.prefs) { draft.sync(prefs: state.prefs, generation: state.connectionGeneration) }
        .onChange(of: state.connectionGeneration) { draft.sync(prefs: state.prefs, generation: state.connectionGeneration) }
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
                Button("Choose…") { chooseFolder(prefs.appleBooksDir) }
            }
            .disabled(!prefs.wrappedValue.discoverAppleBooks)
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

    private func applyURL() {
        guard let url = URL(string: urlDraft.trimmingCharacters(in: .whitespaces)), url.scheme != nil else { return }
        serviceURL = url.absoluteString
        state.reconnect(baseURL: url)
    }
}

#Preview("Settings") {
    SettingsView().environment(PreviewData.appState())
}
