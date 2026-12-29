import SwiftUI

/// The Go menu: Home (⇧⌘H), Rendering (⇧⌘R), Voices (⇧⌘V), Library (⇧⌘L), the current book's tabs (⌘1–4;
/// from another page, the book you used last) and, on the Read page, the previous / next chapter
/// (⌘[ / ⌘]), the contents (⌘T) and the text's size (⌘+ / ⌘−), so the Studio can be moved around by keyboard.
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
            Button("Voices") { state.goVoices() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("Library") { state.goLibrary() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            ForEach(Array(StudioTab.allCases.enumerated()), id: \.element) { i, tab in
                Button(tab.rawValue) { state.open(tab: tab) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Divider()
            // The Read page's chapters (not ⌘← / ⌘→: text fields use those).
            Button("Previous chapter") { Task { await state.goToReaderChapter(-1) } }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!state.canGoToReaderChapter(-1))
            Button("Next chapter") { Task { await state.goToReaderChapter(1) } }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!state.canGoToReaderChapter(1))
            Section("Reading") {
                Button("Contents") { state.toggleReaderContents() }
                    .keyboardShortcut("t", modifiers: .command)
                    .disabled(!state.showsReadPage)
                Button("Larger text") { state.changeReaderSize(1) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(!state.canChangeReaderSize(1))
                Button("Smaller text") { state.changeReaderSize(-1) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!state.canChangeReaderSize(-1))
            }
        }
    }
}
