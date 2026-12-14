import Foundation

// Browse on Studio (spec 2026-12-09-remote-client §6): another Mac lists the Studio's audiobooks folder and downloads
// its files into ~/Downloads/Lectern. Paths are relative to that folder ("" is the top) and travel as query items.
// Nothing here logs a name or a path: they are book titles.

/// Where Browse on Studio opens: a book's folder, or the top of the audiobooks folder.
public struct BrowseRequest: Identifiable, Equatable, Sendable {
    /// The book it was opened from (nil: none).
    public var bookID: String?
    /// The folder it opens at, relative to the audiobooks folder.
    public var path: String
    public var id: String { "\(bookID ?? "")|\(path)" }

    public init(bookID: String? = nil, path: String = "") {
        self.bookID = bookID
        self.path = path
    }
}

/// What the Browse on Studio sheet shows for a folder.
public enum BrowseListing: Equatable, Sendable {
    case folder(StudioFolder)
    /// The Studio's switch is off (`browse_off`): `Refusal.browseOff.message`.
    case off
    /// Any other failure, in the Studio's own words (or the app's for a lost connection).
    case failed(String)
}

/// A Browse on Studio download under way: the file coming in now and how far it is.
public struct BrowseProgress: Equatable, Sendable {
    /// The file's name on the Studio.
    public var name: String
    /// Its place among the files asked for, from 1, and how many there are.
    public var index: Int
    public var count: Int
    /// Bytes written so far, and the file's length (the listing's size until the Studio says).
    public var written: Int64
    public var total: Int64

    public init(name: String, index: Int, count: Int, written: Int64, total: Int64) {
        self.name = name
        self.index = index
        self.count = count
        self.written = written
        self.total = total
    }

    /// 0…1 (0 while the length isn't known).
    public var fraction: Double { total > 0 ? min(1, Double(written) / Double(total)) : 0 }
}

/// Paths inside the Studio's audiobooks folder, and the sheet's rules, pure.
public enum BrowseModel {
    /// The first breadcrumb: the top of the audiobooks folder.
    public static let topName = "Audiobooks"

    /// A book's menu offers "Browse on Studio" on another Mac whose Studio has the switch on (its settings say so).
    public static func offered(remote: Bool, prefs: StudioPrefs?) -> Bool {
        remote && prefs?.remoteBrowse == true
    }

    /// The files to download: those among `selected` (by name), or every file of the folder when `selected` is nil
    /// ("Download All"). Folders are never downloaded. In the listing's order.
    public static func files(in entries: [StudioFile], selected: Set<String>? = nil) -> [StudioFile] {
        entries.filter { $0.kind == .file && (selected?.contains($0.id) ?? true) }
    }

    /// The SF Symbol for an entry: a folder, a book (.m4b), a chapter's audio, or another file.
    public static func symbol(for entry: StudioFile) -> String {
        switch entry.kind {
        case .folder: return "folder.fill"
        case .file, .unknown:
            switch (entry.name as NSString).pathExtension.lowercased() {
            case "m4b": return "books.vertical.fill"
            case "m4a", "mp3", "wav", "aac": return "waveform"
            default: return "doc"
            }
        }
    }

    /// A book's folder inside the audiobooks folder: the last component of its output folder, else of its .m4b's
    /// folder, else the top ("").
    public static func startPath(for book: Book) -> String {
        let candidates = [book.output.folder, book.output.m4b.map { ($0 as NSString).deletingLastPathComponent }]
        for case let path? in candidates {
            let name = (path as NSString).lastPathComponent
            if !name.isEmpty, name != "/" { return name }
        }
        return ""
    }

    /// `name` inside the folder at `path`.
    public static func child(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : path + "/" + name
    }

    /// The folder holding `path`; nil at the top.
    public static func parent(_ path: String) -> String? {
        let parts = components(path)
        return parts.isEmpty ? nil : parts.dropLast().joined(separator: "/")
    }

    /// The breadcrumbs down to `path`, starting with the top (`topName`, "").
    public static func crumbs(_ path: String) -> [(name: String, path: String)] {
        var crumbs: [(name: String, path: String)] = [(topName, "")]
        for part in components(path) {
            crumbs.append((part, child(crumbs[crumbs.count - 1].path, part)))
        }
        return crumbs
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }
}

/// The folder Browse on Studio downloads into, and the names files get there.
public enum DownloadsFolder {
    /// `~/Downloads/Lectern`.
    public static var defaultURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Downloads").appending(path: "Lectern")
    }

    /// Where a file called `name` goes in `folder` without replacing anything there: `name`, else `name 2.ext`,
    /// `name 3.ext`, …. `/` and `:` in the name become `-`, and so do leading dots (the file stays in `folder` and is
    /// never hidden); an empty name is "Untitled".
    public static func destination(for name: String, in folder: URL, exists: (URL) -> Bool) -> URL {
        let safe = safeName(name)
        let first = folder.appending(path: safe, directoryHint: .notDirectory)
        if !exists(first) { return first }
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var n = 2
        while true {
            let next = folder.appending(path: ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)", directoryHint: .notDirectory)
            if !exists(next) { return next }
            n += 1
        }
    }

    /// Claims the free name for `name` in `folder` (`destination(for:in:exists:)`) by creating it, empty and 0600, only
    /// if nothing is there (`O_EXCL`): two downloads at once never get the same file, nor the same `.part`. A name whose
    /// `<name>.part` is there is taken too: the download writes through that `.part` (removing what is there first), so
    /// an earlier download literally called `X.part` is never replaced by the download of `X`.
    static func reserve(_ name: String, in folder: URL) throws -> URL {
        func there(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0            // a link counts as there, as it does for O_EXCL
        }
        while true {
            let url = destination(for: name, in: folder) { there($0.path) || there($0.path + ".part") }
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            if fd >= 0 {
                close(fd)
                return url
            }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    static func safeName(_ name: String) -> String {
        let flat = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dots = flat.prefix { $0 == "." }.count
        let safe = String(repeating: "-", count: dots) + flat.dropFirst(dots)
        return safe.isEmpty ? "Untitled" : safe
    }

    /// Makes `folder` (and what is missing above it) private: created 0700, or set to 0700 when it is already there.
    static func prepare(_ folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }
}

extension AppState {
    /// A book's menu offers "Browse on Studio": another Mac, and the Studio's switch is on (`BrowseModel.offered`).
    public var offersBrowse: Bool { BrowseModel.offered(remote: isRemote, prefs: prefs) }

    /// Opens Browse on Studio at `book`'s folder.
    public func browse(book: Book) {
        browsing = BrowseRequest(bookID: book.id, path: BrowseModel.startPath(for: book))
    }

    /// The Studio folder at `path` for the Browse on Studio sheet. Opened at a book's folder (`fallBackToTop`) that is
    /// gone on the Studio (404), it shows the top instead: once, without a message. Nil when the answer belongs to a
    /// Studio this app no longer talks to, or the sheet stopped waiting. A `browse_off` answer also turns the book menu's
    /// item off (`prefs.remoteBrowse`) until the next settings read. The demo lists `PreviewData`'s folders and asks no
    /// one.
    public func listStudioFolder(_ path: String, fallBackToTop: Bool) async -> BrowseListing? {
        if isPreview { return .folder(PreviewData.studioFolder(at: path)) }
        do {
            do {
                return .folder(try await fromService { try await $0.studioFiles(path: path) })
            } catch APIClientError.http(404, _) where fallBackToTop && !path.isEmpty {
                return .folder(try await fromService { try await $0.studioFiles(path: "") })
            }
        } catch is CancellationError {
            return nil
        } catch APIClientError.refused(.browseOff) {
            prefs?.remoteBrowse = false                   // the book menu stops offering it at once
            return .off
        } catch {
            return Task.isCancelled ? nil : .failed(message(error))
        }
    }

    /// Downloads the files among `files` (folders are skipped) of the Studio folder at `path` into
    /// `browseDownloadsFolder` (made 0700), each under a name nothing there has yet (0600), then shows the last one in
    /// Finder. A refusal or failure stops there and shows its message (the Studio's own words, the refusal's copy, or
    /// that the Studio isn't answering: the sheet covers the window's banner); the files already saved stay and nothing
    /// is shown in Finder. The demo downloads nothing. `progress` hears, on the main actor, each file as it
    /// starts (0 of the listing's size) and as it comes (the newest only, when ranges come faster than it is drawn),
    /// in order; nothing after this returns.
    public func downloadFromStudio(_ files: [StudioFile], in path: String,
                                   progress: (@MainActor @Sendable (BrowseProgress) -> Void)? = nil) async {
        let wanted = BrowseModel.files(in: files)
        guard !isPreview, !wanted.isEmpty else { return }   // the demo and Xcode's canvas download nothing
        let folder = browseDownloadsFolder
        var last: URL?
        do {
            try DownloadsFolder.prepare(folder)
            for (i, file) in wanted.enumerated() {
                try Task.checkCancellation()           // stopped (the sheet closed) between two files
                let (name, index, count) = (file.name, i + 1, wanted.count)
                progress?(BrowseProgress(name: name, index: index, count: count, written: 0, total: file.size ?? 0))
                let deliver = progress.map { report in
                    { @MainActor @Sendable (written: Int64, total: Int64) in
                        report(BrowseProgress(name: name, index: index, count: count, written: written, total: total))
                    }
                }
                last = try await Self.relayingProgress(deliver) { relay in
                    try await saveStudioFile(BrowseModel.child(path, name), named: name, in: folder, progress: relay)
                }
            }
        } catch RangeStreamError.changed {
            alert = "This file changed on the Studio while it downloaded. Download it again."
            return
        } catch {
            if case APIClientError.refused(.browseOff)? = error as? APIClientError { prefs?.remoteBrowse = false }
            report(error)
            // A lost connection is shown in the window's banner, which the sheet covers: the sheet says it too.
            if case APIClientError.unreachable? = error as? APIClientError { alert = message(error) }
            return
        }
        if let last { revealFiles([last]) }
    }

    /// One file to a free name in `folder`, claimed before it downloads (`DownloadsFolder.reserve`) and removed again if
    /// it doesn't finish. A file that changes on the Studio while it comes (a chapter re-rendered) is fetched once more,
    /// whole: two versions are never mixed.
    private func saveStudioFile(_ path: String, named name: String, in folder: URL,
                                progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> URL {
        let destination = try DownloadsFolder.reserve(name, in: folder)
        do {
            do {
                _ = try await fromService { try await $0.downloadStudioFile(path: path, to: destination, progress: progress) }
            } catch RangeStreamError.changed {
                _ = try await fromService { try await $0.downloadStudioFile(path: path, to: destination, progress: progress) }
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Runs `work` with a progress callback it may call from anywhere; each report reaches `deliver` on the main actor,
    /// in order (only the newest while the main actor is busy), and all of them before this returns. No `deliver`: no
    /// callback.
    private static func relayingProgress<T>(_ deliver: (@MainActor @Sendable (Int64, Int64) -> Void)?,
                                            _ work: ((@Sendable (Int64, Int64) -> Void)?) async throws -> T) async throws -> T {
        guard let deliver else { return try await work(nil) }
        let (reports, relay) = AsyncStream.makeStream(of: (Int64, Int64).self, bufferingPolicy: .bufferingNewest(1))
        let drain = Task { @MainActor in
            for await (written, total) in reports { deliver(written, total) }
        }
        let result: Result<T, any Error>
        do { result = .success(try await work { relay.yield(($0, $1)) }) } catch { result = .failure(error) }
        relay.finish()
        await drain.value
        return try result.get()
    }
}
