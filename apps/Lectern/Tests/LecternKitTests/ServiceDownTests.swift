import SwiftUI
import Testing
@testable import LecternKit

/// A service that doesn't answer: every place says it in the same words and offers the same button, and on a Mac without
/// the service none offers to start it.
@MainActor @Suite("Service down") struct ServiceDownTests {
    private func down(remote: Bool = false, installed: Bool = true) -> AppState {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"), remote: remote)
        state.serviceInstalled = installed
        state.books = []
        return state
    }

    /// The panel's card, Home, and a book's page without a book. Settings: `SettingsWindowTests`.
    private func places(_ state: AppState) -> [(name: String, tree: AccessibilityTree)] {
        [("panel", AccessibilityTree(ServiceDownCard {}.environment(state), width: 348)),
         ("Home", AccessibilityTree(HomeView(importAction: {}).environment(state), height: 700)),
         ("book", AccessibilityTree(ServiceDownPage().environment(state), height: 700))]
    }

    private func offersStart(_ tree: AccessibilityTree) -> Bool {
        tree.controls.contains { $0.label.localizedCaseInsensitiveContains("start") }   // Restart too
    }

    @Test func aStoppedServiceIsStartedFromEveryPlace() async {
        for (name, tree) in places(down()) {
            #expect(await tree.find("Start Service") != nil, "\(name)")
            #expect(tree.says("Service not running"), "\(name)")
            #expect(tree.element("Connection settings…") == nil, "\(name)")
        }
    }

    /// A MacBook that is to use the Studio's.
    @Test func whereItIsNotInstalledEveryPlaceLeadsToTheConnection() async {
        let state = down(installed: false)
        for (name, tree) in places(state) {
            state.settingsCategory = .voice
            let button = await tree.find("Connection settings…")
            #expect(button != nil && !offersStart(tree), "\(name)")
            #expect(tree.says("Lectern's service isn't installed on this Mac"), "\(name)")
            #expect(tree.says("Connect to the Mac that runs it"), "\(name)")
            AppActivation.staysBehind = true   // the tests don't take the screen
            _ = button?.perform(NSSelectorFromString("accessibilityPerformPress"))
            AppActivation.staysBehind = false
            #expect(state.settingsCategory == .connection, "\(name)")
        }
    }

    @Test func fromAnotherMacTheStudioIsAskedAgain() async {
        let state = down(remote: true)
        for (name, tree) in places(state) {
            #expect(await tree.find("Retry") != nil, "\(name)")
            #expect(tree.says("Can't reach the Studio") && !offersStart(tree), "\(name)")
            #expect((tree.element("Work Offline") != nil) == (name == "book"), "\(name)")
        }
        state.settingsCategory = .downloads
        let settings = AccessibilityTree(SettingsWindow(previewing: state), width: 720, height: 700)
        #expect(await settings.find("Work Offline") != nil)
    }

    @Test func theStudioWindowsButtonsAreEasyToHit() async {
        for state in [down(), down(installed: false), down(remote: true)] {
            for (name, tree) in places(state) where name != "panel" {
                #expect(await tree.find("Start Service", "Connection settings…", "Retry") != nil)
                for control in tree.controls { #expect(control.size.height >= 28, "\(name): \(control)") }
            }
        }
    }

    /// The panel's ⋯ and the line at its foot, which opens the same menu.
    @Test func thePanelsMenuHasTheServicesCommandsOnlyWhereItIs() async {
        #expect(down().serviceCommands == [.start, .restart, .stop])
        #expect(down(installed: false).serviceCommands.isEmpty && down(remote: true).serviceCommands.isEmpty)
        func foot(_ state: AppState, _ text: String) async {
            let tree = AccessibilityTree(PanelFooter {}.environment(state), width: 348)
            #expect(await tree.first { $0 == text } != nil, "\(text)")
        }
        await foot(down(), "Service: stopped · ⋯ start")
        await foot(down(installed: false), "Service: not installed")
        await foot(down(remote: true), "Studio: not answering")
        let version = PreviewData.status.service.version
        await foot(PreviewData.appState(), "Service \(version): running · ⋯ restart / stop")
        let elsewhere = PreviewData.appState()   // it answers, though this Mac can't start or stop it
        elsewhere.serviceInstalled = false
        await foot(elsewhere, "Service \(version): running")
    }

    /// An answer nobody understands, from something that isn't this Mac's service.
    @Test func anotherAnswerIsNotRestartedWithoutTheService() async {
        for installed in [true, false] {
            let state = PreviewData.appState(status: nil, connection: .polling)
            state.serviceInstalled = installed
            let card = AccessibilityTree(ServiceDownCard {}.environment(state), width: 348)
            #expect(await card.find(installed ? "Restart Service" : "Retry") != nil)
            #expect(offersStart(card) == installed)
        }
    }
}
