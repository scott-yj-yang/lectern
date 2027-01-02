import SwiftUI

/// In the text's place, when the service answers but the chapter's text couldn't be had.
struct ReaderMissingText: View {
    /// Why, in words.
    var problem: String
    var askAgain: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("The chapter couldn't be loaded", systemImage: "exclamationmark.triangle")
        } description: {
            Text(problem)
        } actions: {
            Button("Try again") { Task { await askAgain() } }.buttonStyle(PrimaryActionStyle())
        }
    }
}

extension AppState {
    /// Why a chapter's page has no text; nil: it is there, or on its way.
    func missingText(bookID: String, sectionID: String) -> String? {
        let key = Self.readingKey(bookID, sectionID)
        return readerDocument(bookID: bookID, sectionID: sectionID) != nil ? nil : sectionProblems[key] ?? (isOffline ? readingProblems[key] : nil)
    }

    func askAgainForText(bookID: String, sectionID: String) async {
        sectionProblems[Self.readingKey(bookID, sectionID)] = nil
        await loadReader(bookID: bookID, sectionID: sectionID)
    }
}
