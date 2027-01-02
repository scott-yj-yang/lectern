import AppKit
import SwiftUI

/// The menu bar panel (approved mockup B "Rich panel"): header with service state and ⋯ menu, what is playing,
/// Zotero card, Audiobook card, Memory card, footer.
public struct PanelView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader()
            if let alert = state.alert, state.serviceUp || alert != state.connectionProblem {   // the card says that one
                AlertBanner(text: alert) { state.alert = nil }
            }
            if let now = state.nowPlaying { NowPlayingRow(now: now, openStudio: openStudio) }
            if state.serviceUp {
                ZoteroCard()
                AudiobookCard(openStudio: openStudio)
                MemoryCard()
            } else {
                ServiceDownCard(openStudio: openStudio)
            }
            PanelFooter(openSettings: showSettings)
        }
        .padding(.top, 13)
        .padding(.horizontal, 14)
        .padding(.bottom, 5)
        .frame(width: 348)
        .font(.system(size: 13))
    }

    private func openStudio() {
        AppActivation.bringToFront()
        openWindow(id: "studio")
    }

    private func showSettings() {
        AppActivation.bringToFront()
        openSettings()
    }
}

// MARK: - Now playing

/// What the Studio plays (or loads), with play / pause and the next chapter; the title opens the Studio there. It stays
/// while the service is down: a file that is loaded plays on.
struct NowPlayingRow: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying
    var openStudio: () -> Void

    var body: some View {
        Card {
            HStack(spacing: 6) {
                Button { Task { await state.showPlayingInStudio(openStudio) } } label: {
                    HStack(spacing: 10) {
                        if now.isSample { VoiceMark(width: 27) } else {
                            BookCover(title: state.book(id: now.bookID)?.title ?? now.title,
                                      image: now.bookID.flatMap { state.covers[$0] }, width: 27, aspect: 40.0 / 54.0)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(now.title).font(.system(size: 13, weight: .semibold))
                            if !now.subtitle.isEmpty {
                                Text(now.subtitle).font(.system(size: 11.5)).foregroundStyle(Self.look.secondary)
                            }
                        }
                        .lineLimit(1)
                    }
                }
                .buttonStyle(TitleActionStyle(minHeight: 36))
                .disabled(!state.canReturnToPlaying)
                .help(state.canReturnToPlaying ? "Go to what's playing" : "")
                PlaybackPlayButton(now: now, look: Self.look)
                Button("Next chapter", systemImage: "forward.end.fill") { Task { await state.playNeighbor(1) } }
                    .buttonStyle(IconActionStyle(size: 32))
                    .disabled(now.next == nil)
                    .help("Next chapter")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now playing")
    }

    private static var look: PlaybackLook {
        var look = PlaybackLook()
        look.cutout = Color(nsColor: .controlBackgroundColor)   // the card's
        return look
    }
}

// MARK: - Header

struct PanelHeader: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(hex: 0x222938))
                .frame(width: 26, height: 26)
                .overlay(Image(systemName: "waveform").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 1) {
                Text("Lectern").font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 5) {
                    if state.actionNote != nil {
                        ProgressView().controlSize(.mini)
                    } else {
                        StatusDot(color: dotColor)
                    }
                    Text(line).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            ServiceMenu {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Service and app menu")
        }
    }

    /// What the service is at, while a job runs: it is not "Ready".
    static func doing(_ job: JobSummary) -> String? {
        guard job.status == .running else { return nil }
        switch job.kind {
        case .render: return "Rendering"
        case .voices: return "Making voices"
        case .take: return "Making a sample take"
        case .align: return "Timing a chapter for the reader"
        case .calibrate: return "Calibrating cues"
        case .unknown: return nil
        }
    }

    private var dotColor: Color {
        switch state.connection {
        case .unreachable: return Tint.red
        case .connecting: return .gray
        case .live, .polling:
            if state.connectionProblem != nil { return Tint.orange }
            if state.status?.zotero.active == true || state.currentJob.flatMap(Self.doing) != nil { return Tint.blue }
            return Color(hex: 0x34C759)
        }
    }

    private var line: String {
        if let note = state.actionNote { return note }
        switch state.connection {
        case .connecting: return state.isRemote ? "Connecting to the Studio…" : "Connecting to the service…"
        case .unreachable: return state.serviceDownLine
        case .live, .polling: if state.connectionProblem != nil { return ConnectionCopy.refusedTitle }
        }
        guard let s = state.status else { return state.isRemote ? "Connecting to the Studio…" : "Connecting to the service…" }
        if s.isLoadingModel { return "Loading Drama 3… (about 15 s)" }
        if s.zotero.active { return "Reading for Zotero" }
        if let doing = state.currentJob.flatMap(Self.doing) { return doing }
        if s.models.loaded.isEmpty { return "Ready · loads on the next request" }
        let pinned = s.models.loaded.contains(where: \.pinned) ? " (kept loaded)" : ""
        return "Ready · Drama 3 in memory" + pinned
    }
}

/// Restart / stop / start the service, copy the API key, open the log, quit.
struct ServiceMenu<Label: View>: View {
    @Environment(AppState.self) private var state
    @ViewBuilder var label: Label

    var body: some View {
        Menu {
            let up = state.serviceUp, hasCommands = !state.serviceCommands.isEmpty
            if hasCommands {
                let busy = state.actionNote != nil
                Button(ServiceCommand.start.title) { Task { await state.runService(.start) } }.disabled(up || busy)
                Button(ServiceCommand.restart.title) { Task { await state.runService(.restart) } }.disabled(!up || busy)
                Button("\(ServiceCommand.stop.title) (frees all memory)") { Task { await state.runService(.stop) } }.disabled(!up || busy)
                Divider()
            }
            if state.controls.serviceControls, up || hasCommands {
                Button("Copy API Key") { state.copyAPIKey() }
                Button("Open Log") { state.openServiceLog() }
                Divider()
            }
            if state.isRemote {
                Toggle("Work Offline", isOn: Binding(get: { state.workOffline }, set: { state.setWorkOffline($0) }))
                Divider()
            }
            Button("Quit Lectern") { NSApp.terminate(nil) }
                .help("The service keeps running. Open “Lectern” again from Spotlight or ~/Applications.")
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: - Service not running

struct ServiceDownCard: View {
    @Environment(AppState.self) private var state
    var openStudio: () -> Void

    var body: some View {
        Card {
            if state.connection == .connecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Connecting to the service…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            } else if state.connection.isReachable {
                // It answers, but refuses, or its status can't be read (incompatible version…).
                let refusal = state.connectionProblem
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Tint.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(refusal == nil ? "Can't read the service's status" : ConnectionCopy.refusedTitle)
                            .font(.system(size: 13, weight: .semibold))
                        Text(refusal ?? (state.isRemote
                                         ? "The Studio answered, but its answer wasn't understood. Check that it runs the same Lectern version."
                                         : "The service is running but its answer wasn't understood. The log may say more."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 7) {
                    if state.serviceCommands.contains(.restart) {
                        Button(state.actionNote ?? ServiceCommand.restart.title) { Task { await state.runService(.restart) } }
                            .buttonStyle(PanelButtonStyle(prominent: true))
                            .disabled(state.actionNote != nil)
                        Button("Open Log") { state.openServiceLog() }
                            .buttonStyle(PanelButtonStyle())
                    } else {
                        Button("Retry") { Task { await state.refreshStatus() } }
                            .buttonStyle(PanelButtonStyle(prominent: true))
                    }
                }
                .padding(.top, 10)
                ServiceFailureLine().padding(.top, 8)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: state.isRemote ? "network.slash" : "power.circle")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(state.serviceDownTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(state.serviceDownDetail(here: ConnectionCopy.serviceDownDetail(remote: false, host: nil)))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 7) {
                    ServiceDownButton(offersLog: false).buttonStyle(PanelButtonStyle(prominent: true))
                    if !state.serviceCommands.isEmpty {
                        Button("Open Log") { state.openServiceLog() }
                            .buttonStyle(PanelButtonStyle())
                    }
                }
                .padding(.top, 10)
                ServiceFailureLine().padding(.top, 8)
            }
        }
    }
}

struct AlertBanner: View {
    var text: String
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.orange)
            Text(text)
                .font(.system(size: 11.5))
                .lineLimit(4)
                .truncationMode(.tail)
                .help(text)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(IconActionStyle(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
                .padding(.vertical, -6)    // in line with the text
                .padding(.trailing, -4)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tint.orange.opacity(0.14)))
    }
}

// MARK: - Footer

struct PanelFooter: View {
    @Environment(AppState.self) private var state
    var openSettings: () -> Void

    var body: some View {
        HStack {
            Button { openSettings() } label: {
                Label("Settings", systemImage: "gearshape").frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            ServiceMenu {
                Text(serviceText).lineLimit(1).frame(minHeight: 28).contentShape(Rectangle())
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
    }

    private var serviceText: String {
        let remote = state.isRemote, hasCommands = !state.serviceCommands.isEmpty
        if let problem = state.connectionProblem {
            return problem == ConnectionCopy.studioStopped ? "Studio: service stopped" : remote ? "Studio: refuses requests" : "Service: refuses requests"
        }
        guard state.serviceUp, let s = state.status else {
            if remote { return "Studio: not answering" }
            return hasCommands ? "Service: stopped · ⋯ start" : "Service: not installed"
        }
        let version = s.isLegacy ? "" : " \(s.service.version)"
        if remote { return "Studio\(version): connected" }
        return "Service\(version): running" + (hasCommands ? " · ⋯ restart / stop" : "")
    }
}

#Preview("Panel · narrating") {
    PanelView()
        .environment(PreviewData.appState())
}

#Preview("Panel · paused for Zotero") {
    let state = PreviewData.appState()
    state.status?.job = PreviewData.zoteroPausedJob
    state.status?.zotero = ZoteroInfo(active: true, lastRequestSAgo: 2, queued: 1)
    state.jobs[PreviewData.zoteroPausedJob.id] = PreviewData.zoteroPausedJob
    return PanelView().environment(state)
}

#Preview("Panel · idle") {
    let state = PreviewData.appState(status: PreviewData.idleStatus)
    state.jobs = [:]
    return PanelView().environment(state)
}

#Preview("Panel · service down") {
    PanelView()
        .environment(PreviewData.appState(status: nil, connection: .unreachable("Could not connect to the server.")))
}
