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
