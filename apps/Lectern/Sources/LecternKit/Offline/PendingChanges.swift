import Foundation
import os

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
    private static let log = Logger(subsystem: "local.lectern.app", category: "offline")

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
        try write(readSettingAsideIfUnreadable() + [change])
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
            } catch APIClientError.http(status: let status, _) where Self.isPermanentRefusal(status) {
                Self.log.error("a queued change was refused and dropped: status \(status, privacy: .public)")
            } catch {
                return sent
            }
            remove(change)
            sent += 1
        }
        return sent
    }

    /// A 4xx that resending can't fix. Sign-in problems (401, 403) and timeouts or rate limits (408, 429) are not: those
    /// keep the change.
    private static func isPermanentRefusal(_ status: Int) -> Bool {
        (400..<500).contains(status) && ![401, 403, 408, 429].contains(status)
    }

    private func remove(_ change: PendingChange) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var queue = readSettingAsideIfUnreadable()
        guard let i = queue.firstIndex(of: change) else { return }
        queue.remove(at: i)
        try? write(queue)
    }

    private func read() -> [PendingChange] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PendingChange].self, from: $0) } ?? []
    }

    /// The queue; a file that is there but can't be decoded is first moved to `<name>.corrupt` (0600), not overwritten.
    private func readSettingAsideIfUnreadable() -> [PendingChange] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let queue = try? JSONDecoder().decode([PendingChange].self, from: data) { return queue }
        let aside = URL(fileURLWithPath: url.path + ".corrupt")
        try? FileManager.default.removeItem(at: aside)
        if rename(url.path, aside.path) == 0 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
            Self.log.error("the queue of offline changes was unreadable and was set aside")
        }
        return []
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
