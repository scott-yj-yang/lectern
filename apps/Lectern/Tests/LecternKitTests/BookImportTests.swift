import Foundation
import Testing
import UniformTypeIdentifiers
@testable import LecternKit

@Suite("Importing books")
struct BookImportTests {
    @Test("drops keep EPUBs and PDFs, whatever the case of the extension")
    func dropFilter() {
        let urls = ["/b/Muir.epub", "/b/Scan.PDF", "/b/notes.txt", "/b/Folder"].map { URL(fileURLWithPath: $0) }
        #expect(BookImport.books(in: urls).map(\.lastPathComponent) == ["Muir.epub", "Scan.PDF"])
    }

    @Test("an EPUB from the Apple Books library is a folder: it can still be dropped")
    func booksLibraryFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-import-\(UUID().uuidString)")
        let folder = dir.appendingPathComponent("Meditations.epub", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(BookImport.books(in: [folder]) == [folder])
    }

    @Test("the open panel accepts the Apple Books library's EPUB folders, not just .epub files")
    func panelTypes() {
        #expect(BookImport.contentTypes.contains(.epub))
        #expect(BookImport.contentTypes.contains(.pdf))
        if let books = UTType("com.apple.ibooks.epub") {   // declared wherever Books is installed
            #expect(!books.conforms(to: .epub))              // why it has to be listed on its own
            #expect(BookImport.contentTypes.contains(books))
        }
    }
}
