import SwiftUI

/// Settings › Performance: how long the Studio waits after Zotero, and when Drama 3 leaves the memory.
struct PerformanceSettings: View {
    var form: SettingsForm

    @Environment(AppState.self) private var state
    /// The idle time isn't one of the Studio's settings: it has its own request, and its own refusal.
    @State private var idleFailure: String?

    var body: some View {
        SettingsGroup("Zotero goes first") {
            wait("Wait before narrating", key: .batchHoldoffS,
                 value: form.binding(\.batchHoldoffS, after: Self.pause, PrefChange.batchHoldoffS),
                 info: "Time without a Zotero request before a take or render uses the GPU again.")
            wait("Wait before loading the LLM", key: .enrichHoldoffS,
                 value: form.binding(\.enrichHoldoffS, after: Self.pause, PrefChange.enrichHoldoffS),
                 info: "Time of quiet before a render unloads Drama 3 and loads the LLM to add cues.")
        }
        if let policy = state.status?.policy {
            SettingsGroup("Memory") { idle(policy) }
        }
    }

    /// A button that is held down sends its last value only.
    private static let pause = Duration.seconds(0.6)

    private func wait(_ title: String, key: PrefKey, value: Binding<Double>, info: String) -> some View {
        SettingsRow(title: title, info: info, error: form.error(key)) {
            StepField(title, value: value, in: 0...3_600, step: 15, format: .minutes)
        }
    }

    private func idle(_ policy: PolicyInfo) -> some View {
        let title = "Unload the model when idle"
        return SettingsRow(title: title, info: policy.pinned ? "Lectern's configuration keeps Drama 3 in memory."
                                                             : "Frees Drama 3's memory; it loads again on the next request.",
                           error: idleFailure) {
            if policy.pinned {
                SettingsValue("Kept loaded")
            } else {
                MenuField(title, selection: Binding { state.status?.policy.idleUnloadS ?? policy.idleUnloadS } set: { seconds in
                    Task { idleFailure = await state.setIdlePolicy(seconds: seconds, alerts: false) }
                }, items: IdleChoice.choices(current: policy.idleUnloadS).map { MenuFieldItem(value: $0.seconds, title: $0.label) })
                .frame(width: 120)
            }
        }
    }
}
