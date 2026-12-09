import Foundation
@testable import LecternKit

/// Shared helpers for the remote-access suites. Every key store here lives in a temp folder: tests never
/// touch the real ~/Library/Application Support/Lectern/remote.key.

/// A new, created folder `lectern-test-<UUID>` under the temporary directory.
func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "lectern-test-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A fresh, empty UserDefaults suite.
func testDefaults() -> UserDefaults { UserDefaults(suiteName: "lectern-test-\(UUID().uuidString)")! }

/// A key store under `tempDir()`, holding `key` when it is non-nil.
func remoteKeyStore(_ key: String? = "k-123") -> RemoteKeyStore {
    let store = RemoteKeyStore(url: tempDir().appending(path: "Lectern").appending(path: "remote.key"))
    if let key { try? store.save(key) }
    return store
}

func remoteClient(_ server: StubServer, key: String = "k-123",
                  base: String = "https://studio.example.ts.net") -> APIClient {
    APIClient(baseURL: URL(string: base)!, token: .remoteKey(remoteKeyStore(key)),
              transport: { try await server.handle($0) })
}

func localClient(_ server: StubServer) -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!,
              tokenURL: tempDir().appending(path: "api.token"),
              transport: { try await server.handle($0) })
}

func bodyJSON(_ request: URLRequest?) -> [String: Any]? {
    guard let data = request?.httpBody else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

/// An NSLock box for state shared with @Sendable closures in tests.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&stored)
    }
}
