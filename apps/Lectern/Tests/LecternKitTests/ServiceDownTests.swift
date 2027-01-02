import AppKit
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
        (state.voiceLibrary, state.voiceLibraryProblem) = (nil, ConnectionCopy.unreachable(remote: remote))
        return state
    }

    /// The panel's card, Home, a book's page without a book, and Voices without the voices. Settings: `SettingsWindowTests`.
    private func places(_ state: AppState) -> [(name: String, tree: AccessibilityTree)] {
        [("panel", AccessibilityTree(ServiceDownCard {}.environment(state), width: 348)),
         ("Home", AccessibilityTree(HomeView(importAction: {}).environment(state), height: 700)),
         ("book", AccessibilityTree(ServiceDownPage().environment(state), height: 700)),
         ("Voices", AccessibilityTree(VoicesPage().environment(state), height: 700))]
    }

    private func press(_ element: NSObject?) { _ = element?.perform(NSSelectorFromString("accessibilityPerformPress")) }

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

    /// It didn't come up: every place with the button says so, with the log once beside it, until the service answers or the
    /// button is pressed again. Home has the button in two places before any book was read, and says it once.
    @Test(arguments: [nil, "Bootstrap failed: 5"], [true, false])
    func whyItDidNotStartIsSaidInEveryPlace(_ refusal: String?, noBooks: Bool) async {
        let state = down(), why = refusal ?? "The service still isn't answering. Its log may say why."
        if !noBooks { state.books = PreviewData.books }
        state.serviceStartTime = 0.001
        let isSlow = Locked(false)
        state.serviceCommand = { _ in
            while isSlow.value { try await Task.sleep(for: .milliseconds(5)) }
            if let refusal { throw ServiceControlError(message: refusal) }
            return "started"
        }
        state.settingsCategory = .voice
        let settings = AccessibilityTree(SettingsWindow(previewing: state), width: 720, height: 700)
        let places = places(state) + [("Settings", settings)]
        for (name, tree) in places { #expect(!tree.says(why), "\(name)") }
        press(await places[1].tree.find("Start Service"))
        for (name, tree) in places {
            #expect(await eventually { tree.says(why) && tree.element("Start Service") != nil }, "\(name)")
            #expect(tree.controls.filter { $0.label == "Open Log" }.count == 1, "\(name)")
        }
        isSlow.withLock { $0 = true }
        press(places[2].tree.element("Start Service"))
        for (name, tree) in places {
            #expect(await eventually { !tree.says(why) && tree.element("Starting service…") != nil }, "\(name)")
        }
        isSlow.withLock { $0 = false }
        #expect(await eventually { places.allSatisfy { $0.tree.says(why) } })
        state.handle(.event(.status(PreviewData.status)))
        for (name, tree) in places { #expect(await eventually { !tree.says(why) }, "\(name)") }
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
            press(button)
            AppActivation.staysBehind = false
            #expect(state.settingsCategory == .connection, "\(name)")
        }
    }

    /// Where it was never installed it isn't "not running": the panel's head, the sidebar's line, and above the buttons that
    /// would render.
    @Test(arguments: [true, false]) func nothingIsCalledNotRunningThatIsNotInstalled(_ installed: Bool) async {
        let state = down(installed: installed)
        let words = installed ? "Service not running" : "Service not installed"
        let head = AccessibilityTree(PanelHeader().environment(state), width: 348)
        #expect(await eventually { head.says(words) })
        #expect(state.serviceSummary == (words, .warning))
        state.books = PreviewData.books
        let places = [AccessibilityTree(RenderView(book: PreviewData.walkBook).environment(state), width: 1000, height: 900),
                      AccessibilityTree(AddToQueueSheet(bookIDs: [PreviewData.walkBook.id]).environment(state), width: 640, height: 700)]
        for tree in places {
            #expect(await eventually { tree.says(installed ? "Service not running." : "Lectern's service isn't installed on this Mac.") })
        }
    }

    /// Only this Mac's service has a Restart in the menu bar.
    @Test func anOutdatedServiceIsRestartedWhereItRuns() async {
        for (remote, installed) in [(false, true), (false, false), (true, false)] {
            let state = PreviewData.appState(remote: remote)
            state.serviceInstalled = installed
            state.status?.service.version = ServiceInfo.legacyVersion
            state.status?.job = nil
            (state.books, state.jobs, state.selectedBookID) = ([], [:], nil)
            for (name, tree) in [("Home", AccessibilityTree(HomeView(importAction: {}).environment(state), height: 700)),
                                 ("panel", AccessibilityTree(AudiobookCard {}.environment(state), width: 348))] {
                #expect(await eventually { tree.says("from before the Audiobook Studio") }, "\(name)")
                #expect(tree.says("from the menu bar") == installed, "\(name)")
                #expect(tree.says("on the Studio") == remote, "\(name)")
            }
        }
    }

    @Test func fromAnotherMacTheStudioIsAskedAgain() async {
        let state = down(remote: true)
        for (name, tree) in places(state) {
            #expect(await tree.find("Retry") != nil, "\(name)")
            #expect(tree.says("Can't reach the Studio") && !offersStart(tree), "\(name)")
            #expect((tree.element("Work Offline") != nil) == ["book", "Voices"].contains(name), "\(name)")
        }
        state.settingsCategory = .downloads
        let settings = AccessibilityTree(SettingsWindow(previewing: state), width: 720, height: 700)
        #expect(await settings.find("Work Offline") != nil)
    }

    /// The Read page says so itself, for the sidebar is away there. From another Mac you can work offline instead.
    @Test(arguments: [false, true]) func theReadPageSaysSoToo(remote: Bool) async {
        let state = remote ? PreviewData.appState(status: nil, connection: .live, remote: true) : down()
        if remote { state.handle(.problem(APIClientError.unauthorized.localizedDescription)) }   // unreachable, it is offline by itself
        state.changeReaderPlace(bookID: PreviewData.bookID) { $0.sectionID = "s11" }   // not loaded yet
        let tree = AccessibilityTree(ReaderView(book: PreviewData.book).environment(state), height: 600)
        #expect(await tree.find(remote ? "Connection settings…" : "Start Service") != nil)
        #expect((tree.element("Work Offline") != nil) == remote)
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

    /// `--demo` shows the same buttons, and none of them reaches the service, its key or its log.
    @Test func aDemoLeavesTheServiceAlone() async throws {
        let state = down(), board = NSPasteboard.general, copied = board.changeCount
        (state.books, state.serviceStartTime) = (PreviewData.books, 0.001)
        let card = AccessibilityTree(ServiceDownCard {}.environment(state), width: 348)
        #expect(await state.runService(.start) == AppState.demoLeavesServiceAlone)
        #expect(await eventually { card.says(AppState.demoLeavesServiceAlone) })
        let running = PreviewData.appState()
        for command in [ServiceCommand.restart, .stop] {
            running.alert = nil
            #expect(await running.runService(command) == AppState.demoLeavesServiceAlone)
            #expect(running.alert == AppState.demoLeavesServiceAlone && running.serviceUp)
        }
        for action in [state.copyAPIKey, state.openServiceLog] {
            state.alert = nil
            action()
            #expect(state.alert == AppState.demoLeavesServiceAlone)
        }
        #expect(board.changeCount == copied)
        #expect(!FileManager.default.fileExists(atPath: state.client.tokenURL.path))
        // Settings › Connection, to a service that is there.
        let server = StubServer()
        try await server.on("GET /studio/status", fixture: "status")
        state.connect(client: localClient(server))
        await state.refreshStatus()
        #expect(state.status == nil && state.connectionGeneration == 1)
        #expect(await server.requests.isEmpty)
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
