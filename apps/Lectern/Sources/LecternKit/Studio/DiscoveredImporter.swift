import Foundation

// Opening a book listed from Apple Books (spec 2026-12-08-apple-books-discovery, §2): every way of opening one
// (click, Read, Render, Tune) imports it first, through this one path. A book iCloud has evicted is downloaded
// first: the service answers 409, the app asks macOS to download it and waits for the next scans to see it.

/// What the row of a book being opened says.
public enum ImportStep: Equatable, Sendable {
    /// "Preparing…": the service is importing it.
    case preparing
    /// "Downloading from iCloud…".
    case downloading
    case failed(String)

    public var title: String {
        switch self {
        case .preparing: return "Preparing…"
        case .downloading: return "Downloading from iCloud…"
        case .failed(let message): return message
        }
    }
}

public struct ImportFailure: Error, Equatable, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
}

/// Imports a listed book; pure apart from the injected calls, so it can be tested.
public struct DiscoveredImporter: Sendable {
    public static let timedOut = "The book didn't finish downloading from iCloud. Try again in a moment."
    public static let downloadRefused = "macOS didn't start downloading this book from iCloud. Open it once in Books, then try again."

    /// The service's import of an entry (`POST /studio/discovered/{key}/import`).
    public var importEntry: @Sendable (String) async throws -> Book
    /// Asks for the entry to be downloaded from iCloud: macOS on this Mac, or the Studio's iCloud for a remote client.
    public var requestDownload: @Sendable (LibraryItem) async throws -> Void
    /// Scans again and returns the library's items.
    public var refresh: @Sendable () async throws -> [LibraryItem]
    public var sleep: @Sendable (Double) async throws -> Void
    public var interval: Double
    public var timeout: Double
    /// Talking to another Mac's Studio: its wording, not this Mac's.
    public var remote: Bool

    public init(importEntry: @escaping @Sendable (String) async throws -> Book,
                requestDownload: @escaping @Sendable (LibraryItem) async throws -> Void,
                refresh: @escaping @Sendable () async throws -> [LibraryItem],
                sleep: @escaping @Sendable (Double) async throws -> Void,
                interval: Double = 2.0, timeout: Double = 300.0, remote: Bool = false) {
        self.remote = remote
        self.importEntry = importEntry
        self.requestDownload = requestDownload
        self.refresh = refresh
        self.sleep = sleep
        self.interval = interval
        self.timeout = timeout
    }

    /// Why a download didn't start: the Studio's own words when it answered (`download_refused` names the Studio's
    /// Books), else this Mac's wording.
    static func downloadFailure(_ error: any Error, remote: Bool = false) -> String {
        switch error as? APIClientError {
        case .http(_, let message)?: return message
        case .refused(let refusal)?: return refusal.message
        case .notConfigured(let message)?: return message
        case .unreachable?: return ConnectionCopy.unreachable(remote: remote)
        case .unauthorized?: return (error as? LocalizedError)?.errorDescription ?? downloadRefused
        default: return downloadRefused
        }
    }

    public func run(_ item: LibraryItem, progress: @Sendable (ImportStep) async -> Void) async -> Result<Book, ImportFailure> {
        // The service's view is the truth (the list may be older than a download): always try the import first.
        if item.availability != .inIcloud { await progress(.preparing) }
        var asked = false
        var waited = 0.0
        while true {
            do {
                return .success(try await importEntry(item.key))
            } catch APIClientError.http(status: 409, _) {
                if !asked {
                    await progress(.downloading)
                    do { try await requestDownload(item) } catch { return .failure(ImportFailure(message: Self.downloadFailure(error, remote: remote))) }
                    asked = true
                }
                // Wait for a scan to see the book on this Mac.
                while true {
                    if waited >= timeout { return .failure(ImportFailure(message: Self.timedOut)) }
                    do { try await sleep(interval) } catch { return .failure(ImportFailure(message: Self.timedOut)) }
                    waited += interval
                    if let fresh = try? await refresh().first(where: { $0.key == item.key }),
                       fresh.availability == .available || fresh.bookId != nil {
                        break
                    }
                }
                await progress(.preparing)
            } catch let APIClientError.http(_, message) {
                return .failure(ImportFailure(message: message))
            } catch {
                return .failure(ImportFailure(message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
    }
}

/// Asks macOS to download an item of Apple Books' iCloud folder: `startDownloadingUbiquitousItem`, else
/// `brctl download`. Only asks: Lectern never writes to that folder.
public enum ICloudDownload {
    public static func request(folder: String, name: String) throws {
        let url = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).appending(path: name)
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            let brctl = Process()
            brctl.executableURL = URL(fileURLWithPath: "/usr/bin/brctl")
            brctl.arguments = ["download", url.path]
            try brctl.run()
            brctl.waitUntilExit()
            if brctl.terminationStatus != 0 { throw error }
        }
    }
}
