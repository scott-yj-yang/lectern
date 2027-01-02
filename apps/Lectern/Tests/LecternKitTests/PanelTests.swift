import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The menu bar panel as a whole. What its card says of a job: `CurrentJobTests`.
@MainActor @Suite("The menu bar panel") struct PanelTests {
    private func panel(_ state: AppState) -> AccessibilityTree {
        AccessibilityTree(PanelView().environment(state), width: 348, height: 700)
    }

    @Test func everythingInItIsEasyToHit() async {
        let running = PreviewData.appState(), idle = PreviewData.appState(status: PreviewData.idleStatus)
        running.alert = "The Studio didn't answer."
        idle.jobs = [:]
        let down = PreviewData.appState(status: nil, connection: .unreachable("down"))
        for (name, state) in [("running", running), ("idle", idle), ("down", down)] {
            let tree = panel(state)
            #expect(await tree.find("Settings") != nil, "\(name)")
            for control in tree.controls { #expect(control.size.height >= 28, "\(name): \(control)") }
        }
        #expect(panel(running).controls.contains { $0.label == "Dismiss" && $0.size.width >= 28 })
    }

    /// It answers, and refuses: the card says why, once. Of an answer nobody understands it says that.
    @Test func aRefusalIsSaidAsItIs() async {
        let why = "The Studio is starting up. Try again in a moment."
        for remote in [false, true] {
            let state = PreviewData.appState(status: nil, connection: .polling, remote: remote)
            state.handle(.problem(why))
            let tree = panel(state)
            #expect(await tree.find("Settings") != nil)
            #expect(tree.says("The connection isn't working") && !tree.says("wasn't understood"))
            #expect(!tree.says("Connecting") && !tree.says("stopped") && !tree.says("not answering"))
            #expect(tree.texts.filter { $0 == why }.count == 1)
            state.alert = nil   // dismissed
            #expect(await eventually { tree.says(why) })
        }
        let unread = panel(PreviewData.appState(status: nil, connection: .polling))
        #expect(await unread.find("Settings") != nil)
        #expect(unread.says("wasn't understood"))
    }
}
