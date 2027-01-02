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
}
