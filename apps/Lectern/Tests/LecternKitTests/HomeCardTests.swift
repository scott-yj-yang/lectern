import SwiftUI
import Testing
@testable import LecternKit

@MainActor @Suite("Home's card") struct HomeCardTests {
    /// The smallest window with its sidebar at the widest leaves 700 pt: the buttons go on in a second row, whole.
    @Test func itsButtonsAreWholeInTheSmallestWindow() async throws {
        let labels = ["Tune", "Render", "Chapters", "Show in Finder"]
        func sizes(_ width: CGFloat) async throws -> [CGSize] {
            let home = AccessibilityTree(HomeView(importAction: {}).environment(PreviewData.appState()), width: width, height: 600)
            _ = try #require(await home.find("Tune"))
            return try labels.map { label in try #require(home.controls.first { $0.label == label }).size }
        }
        let (wide, narrow) = (try await sizes(1_100), try await sizes(700))
        #expect(wide == narrow)
        #expect(narrow.allSatisfy { $0.height >= 28 })
    }

    /// The service runs and says no: Home says what it said, not that nothing runs.
    @Test func aServiceThatRefusesIsNotCalledStopped() async throws {
        let state = PreviewData.appState()
        state.books = []
        state.status = nil
        state.handle(.problem("Wrong key."))
        let home = AccessibilityTree(HomeView(importAction: {}).environment(state), width: 1_100, height: 600)
        #expect(await eventually { home.says(ConnectionCopy.refusedTitle) })
        #expect(home.says("Wrong key."))
        #expect(!home.says(ConnectionCopy.serviceDownTitle(remote: false)))
    }

    /// Tune's buttons over the text, and the choice of what it shows, can be hit as easily as the rest.
    @Test func tunesButtonsAreHighEnough() async throws {
        let state = PreviewData.appState()
        let book = try #require(state.books.first { $0.id == PreviewData.bookID })
        let tune = AccessibilityTree(TuneView(book: book).environment(state), width: 1_100, height: 700)
        for label in ["Choose…", "Surprise me"] + TextMode.allCases.map(\.rawValue) {
            _ = try #require(await tune.find(label), "\(label)")
            let control = try #require(tune.controls.first { $0.label == label }, "\(label)")
            #expect(control.size.height >= 28, "\(label)")
        }
    }
}
