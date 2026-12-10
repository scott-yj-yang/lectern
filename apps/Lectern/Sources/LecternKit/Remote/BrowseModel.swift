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

/// Paths inside the Studio's audiobooks folder, pure.
public enum BrowseModel {
    /// The first breadcrumb: the top of the audiobooks folder.
    public static let topName = "Audiobooks"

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
    /// if nothing is there (`O_EXCL`): two downloads at once never get the same file, nor the same `.part`.
    static func reserve(_ name: String, in folder: URL) throws -> URL {
        while true {
            let url = destination(for: name, in: folder) { url in
                var info = stat()
                return lstat(url.path, &info) == 0    // a link counts as there, as it does for O_EXCL
            }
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
    /// Opens Browse on Studio at `book`'s folder.
    public func browse(book: Book) {
        browsing = BrowseRequest(bookID: book.id, path: BrowseModel.startPath(for: book))
    }

    /// Downloads the files among `files` (folders are skipped) of the Studio folder at `path` into
    /// `browseDownloadsFolder` (made 0700), each under a name nothing there has yet (0600), then shows the last one in
    /// Finder. A refusal or failure stops there and shows its message (the Studio's own words, or the refusal's copy);
    /// the files already saved stay and nothing is shown in Finder.
    public func downloadFromStudio(_ files: [StudioFile], in path: String) async {
        let wanted = files.filter { $0.kind == .file }
        guard !wanted.isEmpty else { return }
        let folder = browseDownloadsFolder
        var last: URL?
        do {
            try DownloadsFolder.prepare(folder)
            for file in wanted {
                last = try await saveStudioFile(BrowseModel.child(path, file.name), named: file.name, in: folder)
            }
        } catch RangeStreamError.changed {
            alert = "This file changed on the Studio while it downloaded. Download it again."
            return
        } catch {
            report(error)
            return
        }
        if let last { revealFiles([last]) }
    }

    /// One file to a free name in `folder`, claimed before it downloads (`DownloadsFolder.reserve`) and removed again if
    /// it doesn't finish. A file that changes on the Studio while it comes (a chapter re-rendered) is fetched once more,
    /// whole: two versions are never mixed.
    private func saveStudioFile(_ path: String, named name: String, in folder: URL) async throws -> URL {
        let destination = try DownloadsFolder.reserve(name, in: folder)
        do {
            do {
                _ = try await fromService { try await $0.downloadStudioFile(path: path, to: destination) }
            } catch RangeStreamError.changed {
                _ = try await fromService { try await $0.downloadStudioFile(path: path, to: destination) }
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}
