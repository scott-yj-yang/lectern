import Foundation
import UniformTypeIdentifiers

/// What the Studio accepts as a book, for drops and the Import… panel.
enum BookImport {
    /// EPUB and PDF files, plus the Apple Books library's EPUBs: Books keeps those as folders
    /// (`com.apple.ibooks.epub`, a package that doesn't conform to `.epub`), and the service packs them.
    static let contentTypes: [UTType] = [.epub, .pdf] + [UTType("com.apple.ibooks.epub")].compactMap { $0 }

    /// The dropped items that are books, by extension: a Books folder is named `*.epub` too.
    static func books(in urls: [URL]) -> [URL] {
        urls.filter { ["epub", "pdf"].contains($0.pathExtension.lowercased()) }
    }
}

/// Gets a book file ready to send to the Studio (`APIClient.uploadBook`).
enum BookUpload {
    static let maxBytes = 300 * 1024 * 1024
    static let tooLarge = "This file is larger than 300 MB, the most the Studio accepts."

    /// The file to send: a file of up to `maxBytes` as it is; a larger one is refused; an Apple Books `*.epub` folder
    /// is zipped (contents at the root) into a fresh temp directory, which the caller removes after the upload.
    static func file(for url: URL) throws -> URL {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if !isFolder { return try checked(url) }
        let dir = FileManager.default.temporaryDirectory.appending(path: "lectern-upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let zip = dir.appending(path: url.lastPathComponent)
        do {
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--norsrc", "--noextattr", url.path, zip.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else {
                throw ImportFailure(message: "Couldn't prepare this book for upload.")
            }
            return try checked(zip)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// Removes the temp folder `file(for:)` zipped `original` into; a file that was sent as it is stays. Only a
    /// `lectern-upload-*` folder in the temporary directory is ever removed.
    static func discard(_ file: URL, madeFor original: URL) {
        let dir = file.deletingLastPathComponent()
        guard file.standardizedFileURL != original.standardizedFileURL, dir.lastPathComponent.hasPrefix("lectern-upload-"),
              dir.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    private static func checked(_ url: URL) throws -> URL {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maxBytes { throw ImportFailure(message: tooLarge) }
        return url
    }
}
