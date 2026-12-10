import Foundation

/// One change made to a library item while the Studio was out of reach, kept until it can be sent.
public struct PendingChange: Codable, Equatable, Sendable {
    public var key: String
    /// Whether this change sets the reading status (`status` nil then clears it).
    public var setsStatus: Bool
    public var status: ReadingStatus?
    /// The item's whole tag list after the change; nil when the change leaves the tags alone.
    public var tags: [String]?
    /// Epoch seconds when it was made: the Studio keeps a record it changed later (last write wins).
    public var changedAt: Double

    public init(key: String, setsStatus: Bool, status: ReadingStatus?, tags: [String]?, changedAt: Double) {
        self.key = key
        self.setsStatus = setsStatus
        self.status = status
        self.tags = tags
        self.changedAt = changedAt
    }
}

/// The queue of `PendingChange`s in `<offline.root>/pending.json` (0600, written atomically), oldest first. Reading and
/// writing it is serialized process-wide, so a change made while a flush is under way is kept.
public struct PendingChanges: Sendable {
    private static let lock = NSLock()

    public let url: URL

    public init(url: URL) { self.url = url }

    public init(store: OfflineStore) { url = store.root.appending(path: "pending.json") }

    /// The queue in order; empty when there is none (or it can't be read).
    public func load() -> [PendingChange] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return read()
    }

    public func append(_ change: PendingChange) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        try write(read() + [change])
    }

    /// Sends the queue as it is now, oldest first, with `send`. A change leaves the queue once the service answered it:
    /// with the item (applied, or `stale` because the Studio's record is newer) or `http(404, _)` (the item is gone
    /// there). The first other error stops the flush, keeping that change and the rest in order. Changes made while it
    /// runs wait for the next flush. Returns how many were sent; never retries within one call.
    public func flush(send: @Sendable (PendingChange) async throws -> LibraryItem?) async -> Int {
        var sent = 0
        for change in load() {
            do {
                _ = try await send(change)
            } catch APIClientError.http(status: 404, _) {
                // gone on the Studio: the change has nowhere to go
            } catch {
                return sent
            }
            remove(change)
            sent += 1
        }
        return sent
    }

    private func remove(_ change: PendingChange) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var queue = read()
        guard let i = queue.firstIndex(of: change) else { return }
        queue.remove(at: i)
        try? write(queue)
    }

    private func read() -> [PendingChange] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PendingChange].self, from: $0) } ?? []
    }

    private func write(_ queue: [PendingChange]) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let part = URL(fileURLWithPath: url.path + ".part")
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path, contents: try encoder.encode(queue), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(part.path, url.path) == 0 else {
            try? fm.removeItem(at: part)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
