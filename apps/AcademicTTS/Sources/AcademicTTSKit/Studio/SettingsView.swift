import AppKit
import SwiftUI

/// Studio settings (the panel's ⚙ and ⌘,): Zotero hold-offs, output folder, ASR check, LLM model,
/// default voice; plus the service address this app talks to.
public struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var draft: StudioPrefs?
    @AppStorage("serviceURL") private var serviceURL = APIClient.defaultBaseURL.absoluteString
    @State private var urlDraft = ""

    public init() {}

    public var body: some View {
        Form {
            if let binding = Binding($draft) {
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
                Section("Voices and LLM") {
                    Picker("Default voice", selection: binding.defaultVoice) {
                        ForEach(voiceChoices(binding.wrappedValue.defaultVoice)) { Text($0.name).tag($0.id) }
                    }
                    TextField("LLM model (LM Studio key)", text: binding.llmModel)
                }
            } else {
                Section {
                    Text(state.serviceUp
                         ? "This service doesn't offer Studio settings yet (it needs academic-tts 0.2). Restart the service after updating."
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
            if draft != nil {
                HStack {
                    Spacer()
                    Button("Revert") { draft = state.prefs }.disabled(draft == state.prefs)
                    Button("Save") { if let draft { Task { await state.updatePrefs(draft) } } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft == state.prefs)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            draft = state.prefs
            urlDraft = state.client.baseURL.absoluteString
        }
        .onDisappear {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                AppActivation.returnToMenuBarIfNoWindows()
            }
        }
        .onChange(of: state.prefs) { _, new in if draft == nil || draft == state.prefs { draft = new } }
        .navigationTitle("Audiobook Studio Settings")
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
