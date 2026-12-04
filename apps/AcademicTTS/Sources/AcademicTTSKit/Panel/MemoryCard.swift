import SwiftUI

/// Memory: stacked bar (Drama 3 · LLM · other · free), LLM state, idle-unload picker, Load/Unload.
struct MemoryCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Card {
            CardLabel(title: "Memory", detail: Format.installedMemory(bytes: ProcessInfo.processInfo.physicalMemory))
            if let s = state.status {
                MemoryBar(memory: s.memory)
                legend(s.memory)
                if !s.isLegacy {
                    Text(llmLine(s.llm))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.top, 8)
                }
                idleRow(s)
                    .padding(.top, 8)
                HStack(spacing: 7) {
                    Button("Load now") { Task { await state.warmup() } }
                        .disabled(!s.models.loaded.isEmpty || s.models.busy != nil || state.actionNote != nil)
                        .help("Load Drama 3 and run a short test sentence")
                    Button("Unload now") { Task { await state.unloadModels() } }
                        .disabled(s.models.loaded.isEmpty || (s.models.busy ?? "").hasPrefix("synth:") || state.actionNote != nil)
                        .help("Free Drama 3's memory; it loads again on the next request")
                }
                .buttonStyle(PanelButtonStyle())
                .padding(.top, 9)
            }
        }
    }

    private func legend(_ m: MemoryInfo) -> some View {
        HStack(spacing: 10) {
            if m.drama3Gb > 0 { swatch(Tint.blue, "Drama 3 · \(Format.gb(m.drama3Gb))") }
            if m.llmGb > 0 { swatch(Tint.purple, "LLM · \(Format.gb(m.llmGb))") }
            swatch(Tint.otherMemory, "Other · \(Format.gb(m.otherGb))")
            swatch(.primary.opacity(0.1), "Free · \(Format.gb(m.availableGb))", outlined: true)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.top, 6)
    }

    private func swatch(_ color: Color, _ text: String, outlined: Bool = false) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(outlined ? 0.25 : 0), lineWidth: 0.5))
                .frame(width: 8, height: 8)
            Text(text).lineLimit(1).fixedSize()
        }
    }

    private func llmLine(_ llm: LLMInfo) -> String {
        if llm.loaded { return "LLM: \(llm.model) loaded (adding cues)" }
        if !llm.reachable { return "LLM: LM Studio not running (needed only to Enrich)" }
        return "LLM: not loaded (only during Enrich)"
    }

    private func idleRow(_ s: StudioStatus) -> some View {
        HStack {
            Text("Unload Drama 3 when idle for").font(.system(size: 12))
            Spacer()
            if s.policy.pinned {
                Text("Kept loaded").font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                Picker("Unload Drama 3 when idle for", selection: Binding(
                    get: { s.policy.idleUnloadS },
                    set: { seconds in Task { await state.setIdlePolicy(seconds: seconds) } })) {
                    ForEach(IdleChoice.all) { Text($0.label).tag($0.seconds) }
                    if !IdleChoice.all.contains(where: { $0.seconds == s.policy.idleUnloadS }) {
                        Text(Format.duration(Double(s.policy.idleUnloadS))).tag(s.policy.idleUnloadS)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
            }
        }
    }
}

struct MemoryBar: View {
    var memory: MemoryInfo

    var body: some View {
        GeometryReader { geo in
            let total = max(memory.totalGb, 0.001)
            HStack(spacing: 0) {
                Rectangle().fill(Tint.blue).frame(width: geo.size.width * memory.drama3Gb / total)
                Rectangle().fill(Tint.purple).frame(width: geo.size.width * memory.llmGb / total)
                Rectangle().fill(Tint.otherMemory).frame(width: geo.size.width * memory.otherGb / total)
                Spacer(minLength: 0)
            }
            .background(.primary.opacity(0.1))
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Memory: Drama 3 \(Format.gb(memory.drama3Gb)), free \(Format.gb(memory.availableGb))")
    }
}

#Preview {
    MemoryCard().environment(PreviewData.appState()).padding().frame(width: 348)
}
