import Foundation
import Testing
@testable import LecternKit

/// Tests never leave a UserDefaults suite in the real ~/Library/Preferences.
@Suite struct HermeticDefaultsTests {
    @Test func noTestMakesASuiteExceptTheHelper() throws {
        let tests = URL(filePath: #filePath).deletingLastPathComponent()
        let skipped: Set = ["RemoteTestSupport.swift", "HermeticDefaultsTests.swift"]
        let files = try FileManager.default.contentsOfDirectory(at: tests, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && !skipped.contains($0.lastPathComponent) }
        #expect(!files.isEmpty)
        let needle = "UserDefaults(" + "suiteName"
        let offenders = try files.filter { try String(contentsOf: $0, encoding: .utf8).contains(needle) }.map(\.lastPathComponent)
        #expect(offenders.isEmpty, "Use withTestDefaults, not a direct suite: \(offenders)")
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
