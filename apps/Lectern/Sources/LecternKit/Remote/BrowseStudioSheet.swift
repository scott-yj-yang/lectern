import SwiftUI

/// Browse on Studio (spec 2026-12-09-remote-client §6), opened from a book's menu on another Mac: the Studio's
/// audiobooks folder, read only. It opens at the book's folder (the top when that is gone), moves through folders by
/// the breadcrumbs or a double click, and downloads the selected files, or every file of the folder shown, into
/// ~/Downloads/Lectern (`AppState.downloadFromStudio`) with progress. Closing it stops a download; the files already
/// saved stay. Nothing here logs a name or a path.
public struct BrowseStudioSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    private let request: BrowseRequest
    /// The folder asked for. The crumbs follow the listing's own path (the top, after a fallback).
    @State private var path: String
    /// Bumped by Try Again: the folder is read again.
    @State private var attempt = 0
    /// nil while the folder is being read.
    @State private var listing: BrowseListing?
    @State private var selection: Set<String>
    @State private var progress: BrowseProgress?
    @State private var download: Task<Void, Never>?
    /// The sheet came with its listing (snapshots, which can't wait for `task`): the first read is skipped.
    @State private var skipsFirstRead: Bool

    /// `listing`, `selection` and `progress` start the sheet in that state (snapshots); left out, it reads the folder.
    public init(request: BrowseRequest, listing: BrowseListing? = nil, selection: Set<String> = [],
                progress: BrowseProgress? = nil) {
        self.request = request
        _path = State(initialValue: request.path)
        _listing = State(initialValue: listing)
        _selection = State(initialValue: selection)
        _progress = State(initialValue: progress)
        _skipsFirstRead = State(initialValue: listing != nil)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let alert = state.alert {
                AlertBanner(text: alert) { state.alert = nil }
                    .padding(.horizontal, 20).padding(.top, 10)
            }
            footer
                .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 680, height: 540)
        .task(id: "\(attempt)|\(path)") { await read() }
        .onDisappear { download?.cancel() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Browse on Studio").font(.system(size: 16, weight: .semibold))
                Text("The audiobooks folder on the Studio, read only. Downloads go to \(abbreviateHome(state.browseDownloadsFolder.path)) and never replace a file there.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isOff { crumbBar }      // switched off on the Studio: no folder to move through
        }
    }

    /// The enclosing-folder button, then Audiobooks › folder › …: each crumb but the last opens its folder.
    private var crumbBar: some View {
        let shown = shownPath
        let crumbs = BrowseModel.crumbs(shown)
        return HStack(spacing: 6) {
            Button { open(BrowseModel.parent(shown) ?? "") } label: {
                Image(systemName: "chevron.left").frame(width: 14)
            }
            .disabled(BrowseModel.parent(shown) == nil)
            .keyboardShortcut(.upArrow, modifiers: .command)
            .help("Enclosing folder (⌘↑)")
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, crumb in
                if i > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                }
                let icon = i == 0 ? "externaldrive" : "folder"
                if i == crumbs.count - 1 {
                    Label(crumb.name, systemImage: icon)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .help(crumb.name)
                } else {
                    Button { open(crumb.path) } label: {
                        Label(crumb.name, systemImage: icon).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .help("Open “\(crumb.name)”")
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Folder

    @ViewBuilder private var content: some View {
        switch listing {
        case nil:
            ProgressView("Reading the folder…").controlSize(.small)
        case .off?:
            ContentUnavailableView {
                Label("Can't browse the Studio", systemImage: "lock")
            } description: {
                Text(Refusal.browseOff.message)
            }
        case .failed(let message)?:
            ContentUnavailableView {
                Label("Can't show this folder", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { attempt += 1 }
            }
        case .folder(let folder)?:
            if folder.entries.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: "folder",
                                       description: Text("This folder on the Studio is empty."))
            } else {
                table(folder)
            }
        }
    }

    private func table(_ folder: StudioFolder) -> some View {
        Table(folder.entries, selection: $selection) {
            TableColumn("Name") { entry in
                Label {
                    Text(entry.name).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: BrowseModel.symbol(for: entry))
                        .foregroundStyle(entry.kind == .folder ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.secondary))
                        .frame(width: 18)       // the names line up whatever the symbol's width
                }
                .help(entry.name)
            }
            .width(min: 260, ideal: 400)
            TableColumn("Size") { entry in
                Group {
                    if entry.kind == .folder || entry.size == nil {
                        Text("—").foregroundStyle(.tertiary)
                    } else {
                        Text(Format.bytes(entry.size ?? 0)).monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 84)
            TableColumn("Modified") { entry in
                Text(entry.mtime.map { Format.when($0, now: state.now) } ?? "—")
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 110, ideal: 140)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { names in
            let files = BrowseModel.files(in: folder.entries, selected: names)
            if let child = openable(names, in: folder) {
                Button("Open") { open(child) }
            }
            Button(files.count > 1 ? "Download \(files.count) Files" : "Download") { start(files, from: folder.path) }
                .disabled(files.isEmpty || downloading)
        } primaryAction: { names in
            // A double click opens a folder, and downloads a file.
            if let child = openable(names, in: folder) {
                open(child)
            } else if !downloading {
                start(BrowseModel.files(in: folder.entries, selected: names), from: folder.path)
            }
        }
        .accessibilityLabel("Files on the Studio")
    }

    /// The folder to open for `names`: one folder chosen.
    private func openable(_ names: Set<String>, in folder: StudioFolder) -> String? {
        guard names.count == 1, let name = names.first,
              folder.entries.contains(where: { $0.id == name && $0.kind == .folder }) else { return nil }
        return BrowseModel.child(folder.path, name)
    }

    // MARK: Footer

    private var footer: some View {
        let folder = shownFolder
        let all = folder.map { BrowseModel.files(in: $0.entries) } ?? []
        let chosen = folder.map { BrowseModel.files(in: $0.entries, selected: selection) } ?? []
        return HStack(alignment: .center, spacing: 10) {
            if let progress {
                progressView(progress)
            } else if !all.isEmpty {
                Text(summary(chosen.isEmpty ? all : chosen, selected: !chosen.isEmpty))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            Button("Download All") { if let folder { start(all, from: folder.path) } }
                .disabled(all.isEmpty || downloading)
                .help("Download every file of this folder")
            Button("Download") { if let folder { start(chosen, from: folder.path) } }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || downloading)
                .help("Download the selected files")
            Button(downloading ? "Stop and Close" : "Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private func progressView(_ p: BrowseProgress) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(p.count > 1 ? "Downloading \(p.index) of \(p.count): \(p.name)" : "Downloading \(p.name)")
                    .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                    .help(p.name)
                ProgressView(value: p.fraction).controlSize(.small)
                Text(p.total > 0 ? "\(Format.bytes(p.written)) of \(Format.bytes(p.total))" : Format.bytes(p.written))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { download?.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Stop the download; the files already saved stay")
                .accessibilityLabel("Stop the download")
        }
        .frame(maxWidth: 290, alignment: .leading)
    }

    /// "3 files · 71.2 MB" (the folder's), or "2 selected · 47 MB".
    private func summary(_ files: [StudioFile], selected: Bool) -> String {
        let bytes = files.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        let count = selected ? "\(files.count) selected" : "\(files.count) file\(files.count == 1 ? "" : "s")"
        return "\(count) · \(Format.bytes(bytes))"
    }

    // MARK: Actions

    private var shownFolder: StudioFolder? {
        if case .folder(let folder)? = listing { return folder }
        return nil
    }

    private var shownPath: String { shownFolder?.path ?? path }

    private var isOff: Bool {
        if case .off? = listing { return true }
        return false
    }

    private var downloading: Bool { download != nil || progress != nil }

    private func open(_ folder: String) {
        guard folder != shownPath || shownFolder == nil else { return }
        selection = []
        listing = nil
        if folder == path { attempt += 1 } else { path = folder }
    }

    private func read() async {
        if skipsFirstRead {
            skipsFirstRead = false
            return
        }
        listing = nil
        guard let result = await state.listStudioFolder(path, fallBackToTop: path == request.path), !Task.isCancelled else { return }
        listing = result
        selection = []
    }

    private func start(_ files: [StudioFile], from folder: String) {
        guard !files.isEmpty, download == nil else { return }
        state.alert = nil
        download = Task {
            await state.downloadFromStudio(files, in: folder) { progress = $0 }
            progress = nil
            download = nil
        }
    }
}

#Preview("Browse on Studio") {
    let state = PreviewData.appState(remote: true)
    let folder = PreviewData.studioFolder
    return BrowseStudioSheet(request: BrowseRequest(bookID: "b_5e77a910", path: folder.path), listing: .folder(folder))
        .environment(state)
}
