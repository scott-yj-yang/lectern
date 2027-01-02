import SwiftUI

/// The one line about the service under the sidebar: the status button's tooltip and what VoiceOver reads.
enum ServiceSummary {
    enum Level: CaseIterable {
        case ready, busy, warning, off

        var symbol: String {
            switch self {
            case .ready: "checkmark.circle"
            case .busy: "waveform"
            case .warning: "exclamationmark.triangle"
            case .off: "circle.dashed"
            }
        }

        var color: Color {
            switch self {
            case .ready: Tint.green
            case .busy: Tint.blue
            case .warning: Tint.red
            case .off: .gray
            }
        }
    }

    /// `connecting`: nothing has answered yet, which is not the same as down. `problem`: why it refuses requests; the
    /// `status` is then an old one. `down`: what to say when it doesn't answer.
    static func line(status: StudioStatus?, serviceUp: Bool, offline: Bool, remote: Bool,
                     connecting: Bool = false, problem: String? = nil, down: String? = nil) -> (text: String, level: Level) {
        if offline { return ("Offline", .off) }
        if let problem { return (problem, .warning) }
        guard serviceUp, let s = status else {
            return connecting ? ("Connecting…", .off) : (down ?? ConnectionCopy.serviceDownTitle(remote: remote), .warning)
        }
        if s.isLegacy { return ("Studio: needs service 0.2", .warning) }
        let line: (String, Level) = if s.zotero.active {
            ("Zotero: reading now", .busy)
        } else if s.job?.kind == .render && s.job?.status == .running {
            ("Rendering", .busy)
        } else if s.job?.kind == .voices && s.job?.status == .running {
            ("Making voices", .busy)
        } else if s.llm.loaded {
            ("LLM: loaded", .busy)
        } else if !s.models.loaded.isEmpty {
            ("Drama 3 in memory", .ready)
        } else {
            ("Nothing in memory", .off)
        }
        return remote ? ("Studio · \(line.0)", line.1) : line
    }
}

extension AppState {
    var serviceSummary: (text: String, level: ServiceSummary.Level) {
        ServiceSummary.line(status: status, serviceUp: serviceUp, offline: isOffline, remote: isRemote,
                            connecting: connection == .connecting, problem: connectionProblem, down: serviceDownLine)
    }
}

/// The row under the sidebar's list: Import book…, the service's status, Settings.
package struct SidebarFooter: View {
    private static let height: CGFloat = 44

    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    private let importAction: () -> Void

    package init(importAction: @escaping () -> Void) {
        self.importAction = importAction
    }

    package var body: some View {
        HStack(spacing: 2) {
            if state.importing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Importing…").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            } else {
                importButton.padding(.trailing, 2)
            }
            ServiceStatusButton()
            Button {
                AppActivation.bringToFront()
                openSettings()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(IconActionStyle(size: 28))
            .help("Settings… (⌘,)")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
    }

    private var importButton: some View {
        Button(action: importAction) {
            // The sidebar goes down to 190 pt: the words shorten before they truncate.
            ViewThatFits(in: .horizontal) {
                Label("Import book…", systemImage: "plus").labelStyle(TightLabel())
                Text("Import book…")
                Label("Import…", systemImage: "plus").labelStyle(TightLabel())
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryActionStyle(padding: 6))
        .accessibilityLabel("Import book…")
        .offersImport(state, help: "Import an EPUB or PDF (⌘O)")
    }

    private struct TightLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.icon
                configuration.title
            }
        }
    }
}

/// A dot and a symbol; the popover says what each part of the service is doing.
private struct ServiceStatusButton: View {
    @Environment(AppState.self) private var state
    @State private var isOpen = false
    @State private var press = PopoverPress()

    var body: some View {
        let line = state.serviceSummary
        Button { isOpen = press.opens() } label: {
            HStack(spacing: 3) {
                StatusDot(color: line.level.color, size: 6)
                Image(systemName: line.level.symbol)
            }
        }
        .buttonStyle(IconActionStyle(size: 32) { press.begin(isOpen: isOpen, at: ProcessInfo.processInfo.systemUptime) })
        .onChange(of: isOpen) { if !isOpen { press.closed(at: ProcessInfo.processInfo.systemUptime) } }
        .popover(isPresented: $isOpen, arrowEdge: .top) { ServiceDetails().environment(state) }
        .help(line.text)
        .accessibilityLabel(line.text)
    }
}

/// What the status button's popover holds: Drama 3, the LLM and Zotero, the memory, and the way to the connection.
package struct ServiceDetails: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    package init() {}

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = state.status, state.serviceUp, !state.isOffline, state.connectionProblem == nil {
                // Of a busy service: what its symbol stands for. The rows say the rest.
                if state.serviceSummary.level == .busy {
                    summary.fontWeight(.semibold)
                } else if state.isRemote {
                    Text("On the Studio").fontWeight(.semibold)
                }
                drama3(s)
                if s.isLegacy {
                    row(ServiceSummary.Level.warning.color, "LLM", "Studio: needs service 0.2")
                } else {
                    llm(s.llm)
                }
                row(s.zotero.active ? Tint.orange : Tint.green, "Zotero", s.zotero.active ? "Reading now" : "Idle")
                Divider()
                Text("Memory: \(Format.gb(s.memory.freeGb)) free").foregroundStyle(.secondary)
            } else {
                summary
            }
            Button {
                state.settingsCategory = .connection
                dismiss()
                AppActivation.bringToFront()
                openSettings()
            } label: {
                Text("Connection settings…").frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryActionStyle())
            .padding(.top, 2)
        }
        .font(.system(size: 12.5))
        .frame(width: 220, alignment: .leading)
        .padding(14)
    }

    private var summary: some View {
        let line = state.serviceSummary
        return HStack(spacing: 7) {
            Image(systemName: line.level.symbol).foregroundStyle(line.level.color).accessibilityHidden(true)
            Text(line.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func drama3(_ s: StudioStatus) -> some View {
        if s.isLoadingModel { return row(Tint.blue, "Drama 3", "Loading…") }
        return s.models.loaded.isEmpty ? row(.gray, "Drama 3", "Not in memory") : row(Tint.green, "Drama 3", "In memory")
    }

    private func llm(_ l: LLMInfo) -> some View {
        if l.loaded { return row(Tint.purple, "LLM", "Loaded") }
        return row(.gray, "LLM", l.reachable ? "Not loaded" : "LM Studio not running")
    }

    private func row(_ dot: Color, _ title: String, _ value: String) -> some View {
        HStack(spacing: 7) {
            StatusDot(color: dot, size: 7)
            Text(title).frame(width: 58, alignment: .leading)
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
