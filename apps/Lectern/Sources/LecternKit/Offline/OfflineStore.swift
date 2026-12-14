import CryptoKit
import Foundation

/// One downloaded chapter: the render it came from, its length (to spot a repackage, which keeps the job id), its
/// timing quality and size.
public struct OfflineChapter: Codable, Equatable, Sendable {
    public var jobId: String
    public var bytes: Int64
    public var durationS: Double
    public var timing: ReadingTiming
    public var downloadedAt: Double

    public init(jobId: String, bytes: Int64, durationS: Double, timing: ReadingTiming, downloadedAt: Double) {
        self.jobId = jobId
        self.bytes = bytes
        self.durationS = durationS
        self.timing = timing
        self.downloadedAt = downloadedAt
    }
}

/// What is stored for one book. Written last, so a book without a manifest is a partial download.
public struct OfflineManifest: Codable, Equatable, Sendable {
    public var bookId: String
    /// `epub` or `pdf`.
    public var source: String
    public var downloadedAt: Double
    /// Section id → the page's EPUB path as served in `X-Epub-Path`.
    public var pages: [String: String]
    public var chapters: [String: OfflineChapter]

    public init(bookId: String, source: String, downloadedAt: Double, pages: [String: String],
                chapters: [String: OfflineChapter]) {
        self.bookId = bookId
        self.source = source
        self.downloadedAt = downloadedAt
        self.pages = pages
        self.chapters = chapters
    }
}

public enum DownloadBadge: Equatable, Sendable {
    case downloaded
    case partly(downloaded: Int, rendered: Int)
    case updating
    case updateAvailable(Int)

    public var title: String {
        switch self {
        case .downloaded: "Downloaded"
        case .partly: "Partly downloaded"
        case .updating: "Updating…"
        case .updateAvailable: "Update available"
        }
    }
}

/// The offline library of one Studio: `<base>/<server-key>/<book_id>/` holding what the app needs to read and play a
/// book with no Studio. All files 0600, folders 0700; a file appears whole or not at all.
public struct OfflineStore: Sendable {
    /// Two chapter lengths this close are the same: the Studio rounds them, a repackage moves them more.
    static let durationTolerance = 0.01

    public let root: URL

    /// `~/Library/Application Support/Lectern/Offline`. Only the running app in remote mode passes this.
    public static var defaultBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Lectern").appending(path: "Offline")
    }

    /// Paths only: no file is touched until the first write.
    public init(baseURL: URL, base: URL) {
        root = base.appending(path: Self.serverKey(for: baseURL))
    }

    /// The first 16 hex characters of SHA-256 over `scheme://host[:port]`, lowercased, default port dropped.
    public static func serverKey(for baseURL: URL) -> String {
        let scheme = (baseURL.scheme ?? "").lowercased()
        let host = (baseURL.host() ?? "").lowercased()
        var origin = "\(scheme)://\(host)"
        if let port = baseURL.port, !(scheme == "https" && port == 443), !(scheme == "http" && port == 80) {
            origin += ":\(port)"
        }
        return SHA256.hash(data: Data(origin.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16).lowercased()
    }

    // MARK: Writing

    /// Writes `<root>/<bookID>/<rel>` privately and atomically: `<rel>.part` (0600) renamed into place.
    public func write(_ data: Data, _ rel: String, bookID: String) throws {
        try Self.checkComponent(bookID)
        for part in rel.split(separator: "/", omittingEmptySubsequences: false) { try Self.checkComponent(String(part)) }
        try writeFile(data, to: root.appending(path: bookID).appending(path: rel))
    }

    public func saveManifest(_ manifest: OfflineManifest) throws {
        try Self.checkComponent(manifest.bookId)
        try writeFile(Self.plainEncoder.encode(manifest), to: bookDir(manifest.bookId).appending(path: "manifest.json"))
    }

    public func saveLibrary(_ info: LibraryInfo) throws {
        try writeFile(StudioJSON.encoder().encode(info), to: root.appending(path: "library.json"))
    }

    private func writeFile(_ data: Data, to file: URL) throws {
        try makeFolders(above: file)
        let part = URL(fileURLWithPath: file.path + ".part")
        try? FileManager.default.removeItem(at: part)      // a crash's leftover keeps its old mode
        guard FileManager.default.createFile(atPath: part.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(part.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: part)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Creates the base, the store's root and every folder down to `file`'s, each missing one 0700; those under `root`
    /// are made 0700 even when they already existed.
    private func makeFolders(above file: URL) throws {
        let fm = FileManager.default
        let base = root.deletingLastPathComponent()
        if fm.fileExists(atPath: base.path) {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        } else {
            try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let below = file.deletingLastPathComponent().pathComponents.dropFirst(root.pathComponents.count)
        var dir = root
        for name in [""] + Array(below) {
            if !name.isEmpty { dir = dir.appending(path: name) }
            if fm.fileExists(atPath: dir.path) {
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            } else {
                try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
        }
    }

    // MARK: Reading

    public func manifest(bookID: String) -> OfflineManifest? {
        read(bookID, "manifest.json").flatMap { try? JSONDecoder().decode(OfflineManifest.self, from: $0) }
    }

    /// Books with a manifest, sorted (a book without one is a partial download).
    public func bookIDs() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { FileManager.default.fileExists(atPath: bookDir($0).appending(path: "manifest.json").path) }.sorted()
    }

    public func book(id: String) -> Book? {
        read(id, "book.json").flatMap { try? StudioJSON.decode(Book.self, from: $0) }
    }

    public func sectionText(bookID: String, sectionID: String) -> SectionText? {
        read(bookID, "sections/\(sectionID).json").flatMap { try? StudioJSON.decode(SectionText.self, from: $0) }
    }

    public func reading(bookID: String, sectionID: String) -> SectionReading? {
        read(bookID, "chapters/\(sectionID).reading.json").flatMap { try? StudioJSON.decode(SectionReading.self, from: $0) }
    }

    /// The chapter's file: only when the manifest's render is the one the stored reading (and so its timings) belongs
    /// to, and the file is there.
    public func chapterAudio(bookID: String, sectionID: String) -> URL? {
        guard let stored = manifest(bookID: bookID)?.chapters[sectionID],
              let audio = reading(bookID: bookID, sectionID: sectionID)?.audio, audio.jobId == stored.jobId,
              let file = fileURL(bookID, "chapters/\(sectionID).m4a"),
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    /// The stored page and the path it is served at (`/studio/books/<id>/epub/<epub path>`), so its relative links resolve.
    public func page(bookID: String, sectionID: String) -> (data: Data, location: String)? {
        guard let epubPath = manifest(bookID: bookID)?.pages[sectionID],
              let data = read(bookID, "pages/\(sectionID).html") else { return nil }
        return (data, "/studio/books/\(bookID)/epub/\(epubPath)")
    }

    /// A stylesheet, image or font of the stored EPUB. The path is percent-decoded and resolved with symlinks followed;
    /// anything that ends up outside `source/`, or is not one of those types, is nil.
    public func resource(bookID: String, epubPath: String) -> (Data, String)? {
        guard Self.isSafe(bookID), let decoded = epubPath.removingPercentEncoding, !decoded.contains("\0"), !decoded.hasPrefix("/") else { return nil }
        let source = bookDir(bookID).appending(path: "source").resolvingSymlinksInPath()
        let file = URL(fileURLWithPath: source.path + "/" + decoded).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(source.path + "/") else { return nil }
        // By extension alone: the shared helper calls anything under a `/pages/` folder HTML.
        let type = BookPageScheme.mimeType(forPath: "resource." + (decoded as NSString).pathExtension)
        guard type == "text/css" || type.hasPrefix("image/") || type.hasPrefix("font/"),
              let data = try? Data(contentsOf: file) else { return nil }
        return (data, type)
    }

    public func cover(bookID: String) -> Data? { read(bookID, "cover") }

    /// The stored reading as written (the Studio's own JSON).
    func rawReading(bookID: String, sectionID: String) -> Data? { read(bookID, "chapters/\(sectionID).reading.json") }

    public func library() -> LibraryInfo? {
        (try? Data(contentsOf: root.appending(path: "library.json"))).flatMap { try? StudioJSON.decode(LibraryInfo.self, from: $0) }
    }

    // MARK: Staleness and badges

    /// Downloaded chapters the Studio has re-rendered since (another job) or repackaged (same job, another length), in
    /// section order. A chapter that is no longer rendered on the Studio is kept, not stale.
    public func staleChapters(bookID: String, book: Book) -> [String] {
        guard let stored = manifest(bookID: bookID)?.chapters else { return [] }
        return book.sections.compactMap { section in
            guard let have = stored[section.id], let now = section.rendered, let job = now.jobId else { return nil }
            let moved = job != have.jobId || abs(now.durationS - have.durationS) > Self.durationTolerance
            return moved ? section.id : nil
        }
    }

    /// Nil when the book is not downloaded. `checkingUpdates` false (`book` is not the Studio's listing now: offline, or a
    /// book it no longer lists): the Studio's renders aren't known, so nothing counts as stale.
    public func badge(bookID: String, book: Book, updating: Bool, checkingUpdates: Bool = true) -> DownloadBadge? {
        guard let manifest = manifest(bookID: bookID) else { return nil }
        if updating { return .updating }
        let stale = checkingUpdates ? staleChapters(bookID: bookID, book: book).count : 0
        if stale > 0 { return .updateAvailable(stale) }
        let rendered = book.sections.filter { $0.rendered != nil }
        let have = rendered.filter { manifest.chapters[$0.id] != nil }.count
        return have < rendered.count ? .partly(downloaded: have, rendered: rendered.count) : .downloaded
    }

    // MARK: Sizes and removal

    public func size(bookID: String) -> Int64 {
        Self.fileBytes(under: bookDir(bookID))
    }

    /// Everything the store holds for books, partial downloads included.
    public func totalSize() -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.reduce(0) { $0 + Self.fileBytes(under: root.appending(path: $1)) }
    }

    public func remove(bookID: String) throws {
        try Self.checkComponent(bookID)
        let dir = bookDir(bookID)
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    /// Deletes what an interrupted download leaves: `*.part` files, staged chapter audio (`chapters/*.next.m4a`) and
    /// `source.part/`.
    public func discardPartials(bookID: String) {
        guard Self.isSafe(bookID) else { return }
        let fm = FileManager.default
        let dir = bookDir(bookID)
        try? fm.removeItem(at: dir.appending(path: "source.part"))
        guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return }
        let doomed = walker.compactMap { $0 as? URL }.filter {
            $0.lastPathComponent.hasSuffix(".part") || ($0.deletingLastPathComponent().lastPathComponent == "chapters"
                                                        && $0.lastPathComponent.hasSuffix(".next.m4a"))
        }
        for url in doomed { try? fm.removeItem(at: url) }
    }

    // MARK: Downloads in progress (DownloadManager)

    /// Writes `<root>/<name>`, the store's own bookkeeping (`queue.json`), as privately and atomically as every other file.
    func writeRootFile(_ data: Data, name: String) throws {
        try Self.checkComponent(name)
        try writeFile(data, to: root.appending(path: name))
    }

    /// `chapters/<sid>.next.m4a`, where a chapter's audio downloads before it replaces the stored copy; its folders are
    /// made (0700). `discardPartials` deletes what an interrupted download leaves there.
    func stagedChapterAudio(bookID: String, sectionID: String) throws -> URL {
        let staged = try chapterAudioFile(bookID, sectionID, staged: true)
        try makeFolders(above: staged)
        return staged
    }

    /// Renames the staged audio over `chapters/<sid>.m4a` (0600).
    func commitStagedChapterAudio(bookID: String, sectionID: String) throws {
        let staged = try chapterAudioFile(bookID, sectionID, staged: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        guard rename(staged.path, try chapterAudioFile(bookID, sectionID, staged: false).path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Where the book's stored copy is staged, both emptied first and their folders made (0700): the downloaded zip
    /// (`source.epub.part`) and the folder it is extracted into (`source.part/`). `discardPartials` deletes both.
    func sourceStaging(bookID: String) throws -> (zip: URL, folder: URL) {
        let (zip, folder, _) = try sourceFiles(bookID)
        try makeFolders(above: zip)
        try? FileManager.default.removeItem(at: zip)
        try? FileManager.default.removeItem(at: folder)
        return (zip, folder)
    }

    /// Makes the extracted `source.part/` private (folders 0700, files 0600; links are left alone, never followed), puts
    /// it in place of `source/` and deletes the zip.
    func commitSource(bookID: String) throws {
        let (zip, folder, source) = try sourceFiles(bookID)
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let walker = fm.enumerator(at: folder, includingPropertiesForKeys: keys)
        while let url = walker?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            } else if values.isRegularFile == true {
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        if fm.fileExists(atPath: source.path) {
            _ = try fm.replaceItemAt(source, withItemAt: folder)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path)   // keeps the old folder's mode
        } else {
            try fm.moveItem(at: folder, to: source)
        }
        try? fm.removeItem(at: zip)
    }

    private func chapterAudioFile(_ bookID: String, _ sectionID: String, staged: Bool) throws -> URL {
        try Self.checkComponent(bookID)
        try Self.checkComponent(sectionID)
        return bookDir(bookID).appending(path: "chapters").appending(path: sectionID + (staged ? ".next.m4a" : ".m4a"))
    }

    private func sourceFiles(_ bookID: String) throws -> (zip: URL, folder: URL, source: URL) {
        try Self.checkComponent(bookID)
        let dir = bookDir(bookID)
        return (dir.appending(path: "source.epub.part"), dir.appending(path: "source.part"), dir.appending(path: "source"))
    }

    // MARK: Helpers

    private static let plainEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private func bookDir(_ id: String) -> URL { root.appending(path: id) }

    private func fileURL(_ bookID: String, _ rel: String) -> URL? {
        guard Self.isSafe(bookID), rel.split(separator: "/").allSatisfy({ Self.isSafe(String($0)) }) else { return nil }
        return bookDir(bookID).appending(path: rel)
    }

    private func read(_ bookID: String, _ rel: String) -> Data? {
        fileURL(bookID, rel).flatMap { try? Data(contentsOf: $0) }
    }

    /// One path component that stays where it is put: not empty, `.`, `..`, and no `/` or NUL.
    static func isSafe(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".." && !component.contains("/") && !component.contains("\0")
    }

    private static func checkComponent(_ component: String) throws {
        if !isSafe(component) { throw CocoaError(.fileWriteInvalidFileName) }
    }

    private static func fileBytes(under dir: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}
