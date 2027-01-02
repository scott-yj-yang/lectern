import Foundation
import Testing
@testable import LecternKit

/// Tests never leave a UserDefaults suite in the real ~/Library/Preferences, nor folders in the temporary directory, and don't
/// read what an earlier run or another test left there.
@Suite struct HermeticDefaultsTests {
    /// The test files whose text `says` something, apart from the helpers' own.
    private func files(where says: (String) -> Bool) throws -> [String] {
        let tests = URL(filePath: #filePath).deletingLastPathComponent()
        let skipped: Set = ["RemoteTestSupport.swift", "HermeticDefaultsTests.swift"]
        let files = try FileManager.default.contentsOfDirectory(at: tests, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && !skipped.contains($0.lastPathComponent) }
        #expect(!files.isEmpty)
        return try files.filter { says(try String(contentsOf: $0, encoding: .utf8)) }.map(\.lastPathComponent)
    }

    private func files(with needle: String) throws -> [String] { try files { $0.contains(needle) } }

    @Test func noTestMakesASuiteExceptTheHelper() throws {
        let offenders = try files(with: "UserDefaults(suiteName")
        #expect(offenders.isEmpty, "Use withTestDefaults, not a direct suite: \(offenders)")
    }

    /// An `AppState` that is no preview remembers reading in the test program's own settings, unless it is told where.
    @Test func noTestReadsTheSavedSettings() throws {
        let offenders = try files { text in
            text.replacing("offlineAppState(", with: "").components(separatedBy: "AppState(").dropFirst().contains { rest in
                var open = 1
                let call = rest.prefix { open += $0 == "(" ? 1 : $0 == ")" ? -1 : 0; return open > 0 }
                return call.hasPrefix("client:") && !call.contains("readerMemory:") && !call.contains("preview: true")
            }
        }
        #expect(offenders.isEmpty, "Give the state readerMemory: ReaderMemory(defaults: nil): \(offenders)")
    }

    /// Chapters, samples and live pieces used to go to the folders of the app itself, under names that several tests share.
    @Test func whatATestFetchesGoesToAFolderOfItsOwn() {
        let url = URL(string: "http://127.0.0.1:8000")!
        let clients = [APIClient(baseURL: url, tokenURL: tempDir(), transport: { _ in throw URLError(.cancelled) }),
                       APIClient(baseURL: url, token: .remoteKey(remoteKeyStore()), transport: { _ in throw URLError(.cancelled) })]
        for client in clients { #expect(client.folder.deletingLastPathComponent().path == TestFolder.url.path) }
        #expect(clients[0].folder != clients[1].folder)
    }

    /// What `tempDir` makes goes when the run ends. Folders used to stay: 300,000 of them, and a test that looked through
    /// the temporary directory took seconds.
    @Test func noTestUsesTheTemporaryDirectoryItself() throws {
        let offenders = try files(with: "temporaryDirectory")
        #expect(offenders.isEmpty, "Use tempDir(): \(offenders)")
        #expect(tempDir().deletingLastPathComponent().path == TestFolder.url.path)
    }

    @Test func theHelperKeepsItsSuiteInATempFolderAndDeletesIt() {
        let folder = tempDir()
        withTestDefaults(folder: folder) { defaults in
            defaults.set("x", forKey: "k")
            defaults.synchronize()
            #expect(defaults.string(forKey: "k") == "x")
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: "defaults.plist").path))
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
