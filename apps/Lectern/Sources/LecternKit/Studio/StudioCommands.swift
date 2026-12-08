import SwiftUI

/// The Go menu: Home (⇧⌘H), Rendering (⇧⌘R), Library (⇧⌘L) and the current book's tabs (⌘1–4;
/// from another page, the book you used last), so the Studio can be moved around by keyboard.
public struct StudioCommands: Commands {
    var state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        CommandMenu("Go") {
            Button("Home") { state.goHome() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Rendering") { state.goRendering() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Library") { state.goLibrary() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            ForEach(Array(StudioTab.allCases.enumerated()), id: \.element) { i, tab in
                Button(tab.rawValue) { state.open(tab: tab) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
        }
    }
}
