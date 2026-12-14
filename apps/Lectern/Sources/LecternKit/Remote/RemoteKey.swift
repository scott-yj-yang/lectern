import Foundation

/// The remote key (`lectern remote-key` on the Studio) kept in a private file on this Mac:
/// file 0600 in a 0700 directory. Never UserDefaults, logs or URLs.
public struct RemoteKeyStore: Sendable, CustomStringConvertible {
    public static var defaultURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/Lectern/remote.key")
    }
    public static let standard = RemoteKeyStore(url: defaultURL)

    public let url: URL

    public init(url: URL) { self.url = url }

    /// The trimmed key; an empty or missing file is nil.
    public func read() -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// Writes a 0600 temp file beside `url`, then renames it over `url`, so a reader never sees a partial key.
    public func save(_ key: String) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let temp = dir.appendingPathComponent(".remote-key-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: Data(trimmed.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    public func remove() throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
    }

    /// The path only, never the key.
    public var description: String { "RemoteKeyStore(\(url.path))" }
}
