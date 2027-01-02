import Foundation

// *Use for all books* in the Aa menu: one book's look for every book, and for a while the way back to the looks they had.

/// The looks the books had before one was used for all of them.
struct ReaderLooksBefore: Equatable {
    /// The one they were given.
    var given: ReaderPlace
    /// Each book's place as it was, by the book's id.
    var places: [String: ReaderPlace]
    /// What a book opened for the first time started with.
    var ofNewBooks: ReaderPlace
}

extension ReaderPlace {
    /// Whether a book looks like this one already, whatever its chapter, its voice, and Text or Original.
    func looksLike(_ other: ReaderPlace) -> Bool { other.dressing(self) == self }
}

extension AppState {
    /// How long Undo is offered.
    static let undoesLooksFor: Duration = .seconds(120)

    /// *Use for all books*: every book looks like this one from now on. `undo`: how long the looks they had can be had back.
    func useReaderLookForAllBooks(of bookID: String, undo: Duration = AppState.undoesLooksFor) {
        let look = readerPlace(bookID: bookID), before = readerMemory.useLook(look)
        readerPlaces = readerPlaces.mapValues { look.dressing($0) }
        readerLooksBefore = before
        Task { [weak self] in
            try? await Task.sleep(for: undo)
            if self?.readerLooksBefore == before { self?.readerLooksBefore = nil }
        }
    }

    /// *Undo*: every book that still has the look it was given has its own one again, and so have new ones.
    func takeBackReaderLooks() {
        guard let before = readerLooksBefore else { return }
        readerLooksBefore = nil
        readerMemory.takeBack(before)
        for id in readerPlaces.keys { readerPlaces[id] = readerMemory.place(bookID: id) }
    }

    /// How many other books of the library have a look of their own, which *Use for all books* replaces; and whether it does
    /// anything: a book opened for the first time may look otherwise too.
    func readerLooksToReplace(of bookID: String) -> (books: Int, isAny: Bool) {
        let look = readerPlace(bookID: bookID)
        let others = books.filter { book in
            guard book.id != bookID, let place = readerPlaces[book.id] ?? readerMemory.storedPlace(bookID: book.id) else { return false }
            return !place.looksLike(look)
        }
        return (others.count, !others.isEmpty || !readerMemory.lookOfNewBooks.looksLike(look))
    }
}
