import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// Discard takes a new voice off the list at once. Undo brings it back, for a while.
@Suite("Undo for Discard")
@MainActor
struct VoiceUndoTests {
    private nonisolated static let list = "GET /studio/voices"
    private nonisolated static func route(_ id: String, _ change: String) -> String { "POST /studio/voices/candidates/\(id)/\(change)" }

    /// A Studio with these new voices that marks what is discarded and, `undoes`, takes it back as the service does, but for
    /// the `busy` one.
    private static func studio(_ ids: [String] = ["zh-d3001", "zh-d3002", "zh-d3003"], undoes: Bool = true,
                               busy: String? = nil) async -> StubServer {
        let server = StubServer(), gone = Locked(Set<String>())
        await server.onRequest { s, request in
            let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)
            if request.httpMethod == "POST", parts.count == 5, parts[2] == "candidates" {
                let (id, change) = (parts[3], parts[4]), route = Self.route(id, change)
                if change == "discard" {
                    gone.withLock { _ = $0.insert(id) }
                    s.on(route, json: "{}")
                } else if change == "restore", id == busy {
                    s.on(route, status: 500, json: VoiceLibraryTests.refusal("busy", "Not now."))
                } else if change == "restore", undoes {
                    if gone.withLock({ $0.remove(id) }) != nil { s.on(route, json: "{}") } else {
                        s.on(route, status: 409, json: VoiceLibraryTests.refusal("candidate_not_discarded", "This new voice isn't discarded."))
                    }
                }
            }
            let candidates = ids.enumerated().map { n, id in
                #"{"id":"\#(id)","language":"chinese","method":"drama","seed":\#(3001 + n),"status":"\#(gone.value.contains(id) ? "discarded" : "candidate")","made_at":\#(n)}"#
            }
            s.on(Self.list, json: #"{"voices":[{"id":"v","name":"Linden","language":"chinese","band":"lower"}],"candidates":[\#(candidates.joined(separator: ","))]}"#)
        }
        return server
    }

    private func press(_ element: NSObject?) throws {
        try #require(element).perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private func page(_ state: AppState, undoFor: Duration = .seconds(600)) -> AccessibilityTree {
        AccessibilityTree(VoicesPage(undoFor: undoFor).environment(state), width: 900, height: 900)
    }

    private func waiting(_ state: AppState) -> [String] {
        state.voiceLibrary?.candidates.filter { $0.status == .candidate }.map(\.id) ?? []
    }

    @Test func aLineStandsWhereTheVoiceWasAndBringsItBack() async throws {
        let server = await Self.studio(), state = await VoiceLibraryTests.state(localClient(server)), tree = page(state)
        func top(_ label: String) throws -> CGFloat { AccessibilityTree.frame(try #require(tree.element(label))).midY }
        _ = await tree.find("Discard Voice 3002")
        let place = try top("Discard Voice 3002")
        try press(tree.element("Discard Voice 3002"))
        #expect(await tree.find("Undo: Voice 3002 discarded") != nil && tree.says("Voice 3002 discarded"))
        #expect(await eventually { waiting(state) == ["zh-d3001", "zh-d3003"] })
        #expect(tree.element("Play Voice 3002") == nil && tree.element("New voices made earlier, 2") != nil)
        #expect(try abs(top("Undo: Voice 3002 discarded") - place) < 1)   // in its place: no other row has moved
        try press(tree.element("Undo: Voice 3002 discarded"))
        #expect(await tree.find("Play Voice 3002") != nil && tree.element("New voices made earlier, 3") != nil)
        #expect(try abs(top("Discard Voice 3002") - place) < 1)
        #expect(await server.calls(Self.route("zh-d3002", "restore")) == 1 && state.alert == nil)
        #expect(state.voicesPage.discarded.isEmpty && waiting(state).count == 3)
    }

    /// Where Discard was there is no Undo: the second click of a double-click would take it back.
    @Test func undoIsNotWhereDiscardWas() async throws {
        let state = await VoiceLibraryTests.state(localClient(await Self.studio())), tree = page(state)
        let button = AccessibilityTree.frame(try #require(await tree.find("Discard Voice 3001")))
        try press(tree.element("Discard Voice 3001"))
        #expect(!AccessibilityTree.frame(try #require(await tree.find("Undo: Voice 3001 discarded"))).intersects(button))
    }

    @Test func aWhileLaterTheLineIsGone() async throws {
        let state = await VoiceLibraryTests.state(localClient(await Self.studio())), tree = page(state, undoFor: .milliseconds(50))
        try press(await tree.find("Discard Voice 3001"))
        #expect(await eventually { waiting(state).count == 2 && state.voicesPage.discarded.isEmpty })
        #expect(await eventually { tree.element("Undo: Voice 3001 discarded") == nil } && tree.element("Play Voice 3001") == nil)
    }

    @Test func allOfThemComeBackTogether() async throws {
        let server = await Self.studio(), state = await VoiceLibraryTests.state(localClient(server)), tree = page(state)
        _ = await tree.find("Discard all…")
        await state.discardCandidates(state.voiceLibrary?.candidates ?? [])   // as the question's button does
        #expect(waiting(state).isEmpty)
        try press(await tree.find("Undo: 3 new voices discarded"))
        #expect(await tree.find("Play Voice 3003") != nil)
        #expect(await eventually { waiting(state).count == 3 && state.voicesPage.discarded.isEmpty })
        #expect(await server.calls(Self.list) <= 5)   // once at the start, by the page, and after each of the two
    }

    /// One that is back already is no reason to stop. One that the Studio can't bring back is: the line stays for the others.
    @Test func whatIsLeftCanBeTriedAgain() async throws {
        let server = await Self.studio(["a", "b", "c", "d"], busy: "c"), state = await VoiceLibraryTests.state(localClient(server))
        let all = state.voiceLibrary?.candidates ?? []
        await state.discardCandidates(Array(all.dropFirst()))
        state.voicesPage.discarded[0].candidates = all   // the first was never discarded
        await state.undoDiscard(state.voicesPage.discarded[0])
        #expect(state.alert == "Not now." && state.voicesPage.discarded.map(\.title) == ["2 new voices discarded"])
        #expect(state.voicesPage.discarded.first?.isGoing == false && waiting(state) == ["a", "b"])
    }

    /// An older service has no such route.
    @Test func anOlderServiceCantUndo() async throws {
        let server = await Self.studio(undoes: false), state = await VoiceLibraryTests.state(localClient(server)), tree = page(state)
        try press(await tree.find("Discard Voice 3001"))
        try press(await tree.find("Undo: Voice 3001 discarded"))
        #expect(await eventually { state.alert == VoiceUndo.needsUpdate })
        #expect(await eventually { state.voicesPage.discarded.isEmpty } && waiting(state).count == 2)
    }

    @Test func anotherStudioHasNothingToUndo() async throws {
        let state = await VoiceLibraryTests.state(localClient(await Self.studio()))
        await state.discardCandidate(try VoiceLibraryTests.candidate(state))
        #expect(state.voicesPage.discarded.map(\.title) == ["Voice 3001 discarded"])
        state.adopt(localClient(StubServer()))
        #expect(state.voicesPage.discarded.isEmpty)
    }
}
