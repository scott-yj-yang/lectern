import Foundation
import Testing
@testable import LecternKit

/// Tests never leave a UserDefaults suite in the real ~/Library/Preferences, nor folders in the temporary directory.
@Suite struct HermeticDefaultsTests {
    /// The test files that say `needle`, apart from the helpers' own.
    private func files(with needle: String) throws -> [String] {
        let tests = URL(filePath: #filePath).deletingLastPathComponent()
        let skipped: Set = ["RemoteTestSupport.swift", "HermeticDefaultsTests.swift"]
        let files = try FileManager.default.contentsOfDirectory(at: tests, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && !skipped.contains($0.lastPathComponent) }
        #expect(!files.isEmpty)
        return try files.filter { try String(contentsOf: $0, encoding: .utf8).contains(needle) }.map(\.lastPathComponent)
    }

    @Test func noTestMakesASuiteExceptTheHelper() throws {
        let offenders = try files(with: "UserDefaults(suiteName")
        #expect(offenders.isEmpty, "Use withTestDefaults, not a direct suite: \(offenders)")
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
