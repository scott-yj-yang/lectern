import SwiftUI

/// Settings › Voice and quality.
struct VoiceQualitySettings: View {
    var form: SettingsForm

    @Environment(AppState.self) private var state

    var body: some View {
        SettingsGroup {
            voice("Default voice", key: .defaultVoice, current: form.prefs.defaultVoice,
                  selection: form.binding(\.defaultVoice, PrefChange.defaultVoice),
                  info: "Reads a new book until you choose another voice for it.")
            SettingsSwitch(title: "Check every paragraph with Whisper", info: "Redoes a paragraph once if words are missing or wrong.",
                           error: form.error(.asrCheck), isOn: form.binding(\.asrCheck, PrefChange.asrCheck))
            SettingsRow(title: "LLM for cues", info: "The model that adds cues to the text, by its LM Studio key.",
                        error: form.error(.llmModel)) {
                SettingsNameField(label: "LLM for cues", text: form.binding(\.llmModel, PrefChange.llmModel))
                    .frame(width: SettingsMetrics.textField)
            }
        }
    }

    /// Until the voices are read there is only the name of the one in use, and no saying that it is gone.
    private func voice(_ title: String, key: PrefKey, current: String, selection: Binding<String>, info: String) -> some View {
        SettingsRow(title: title, info: info, error: form.error(key) ?? StyleText.missingVoice(current, in: state.voices)) {
            if state.voices.isEmpty {
                SettingsValue(StyleText.voice(current, in: []))
            } else {
                MenuField(title, selection: selection, items: VoiceField.items(state, language: .english, current: current),
                          placeholder: "Choose a voice")
                    .frame(width: SettingsMetrics.field)
            }
        }
    }
}
