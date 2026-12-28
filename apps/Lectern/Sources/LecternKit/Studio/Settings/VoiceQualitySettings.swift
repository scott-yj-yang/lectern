import SwiftUI

/// Settings › Voice and quality.
package struct VoiceQualitySettings: View {
    var form: SettingsForm

    @Environment(AppState.self) private var state

    package var body: some View {
        SettingsGroup {
            voice("Default voice", key: .defaultVoice, current: form.prefs.defaultVoice,
                  selection: form.binding(\.defaultVoice, PrefChange.defaultVoice),
                  items: VoiceField.items(state, language: .english, current: form.prefs.defaultVoice),
                  info: "Reads a new book until you choose another voice for it.")
            if let chinese = form.prefs.defaultVoiceChinese {   // a Studio from before it has one for every language
                voice("Default voice for Mandarin", key: .defaultVoiceChinese, current: chinese,
                      selection: form.binding(\.defaultVoiceChinese, or: chinese, PrefChange.defaultVoiceChinese),
                      items: Self.mandarinVoices(state, current: chinese),
                      info: "Reads a new book in Chinese until you choose another voice for it.")
            }
            SettingsSwitch(title: "Check every paragraph with Whisper", info: "Redoes a paragraph once if words are missing or wrong.",
                           error: form.error(.asrCheck), isOn: form.binding(\.asrCheck, PrefChange.asrCheck))
            SettingsRow(title: "LLM for cues", info: "The model that adds cues to the text, by its LM Studio key.",
                        error: form.error(.llmModel)) {
                SettingsNameField(label: "LLM for cues", text: form.binding(\.llmModel, PrefChange.llmModel))
                    .frame(width: SettingsMetrics.textField)
            }
        }
    }

    /// None of its own (""), then the voices, those made from Mandarin speech first (the pictures draw the open list with them).
    package static func mandarinVoices(_ state: AppState, current: String) -> [MenuFieldItem<String>] {
        [MenuFieldItem(value: "", title: sameVoice, detail: "It reads Chinese books too")]
            + VoiceField.items(state, language: .chinese, current: current)
    }

    private static let sameVoice = "Same as the default voice"

    /// Until the voices are read there is only the name of the one in use, and no saying that it is gone.
    private func voice(_ title: String, key: PrefKey, current: String, selection: Binding<String>, items: [MenuFieldItem<String>],
                       info: String) -> some View {
        SettingsRow(title: title, info: info,
                    error: form.error(key) ?? (current.isEmpty ? nil : StyleText.missingVoice(current, in: state.voices))) {
            if state.voices.isEmpty {
                SettingsValue(current.isEmpty ? Self.sameVoice : StyleText.voice(current, in: []))
            } else {
                MenuField(title, selection: selection, items: items, placeholder: "Choose a voice")
                    .frame(width: SettingsMetrics.field)
            }
        }
    }
}
