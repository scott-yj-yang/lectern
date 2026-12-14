import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Connect (Settings › Connection)") struct ConnectionApplyTests {
    private let studio = URL(string: "https://mac-studio.example.ts.net")!

    private func form(_ mode: ConnectionMode, address: String = "https://mac-studio.example.ts.net", key: String = "",
                      saved: Bool = false) -> ConnectionForm {
        var f = ConnectionForm(settings: ConnectionSettings(mode: mode), hasSavedKey: saved)
        f.address = address; f.key = key
        return f
    }

    @Test func connectingToAnotherMacSavesTheKeyThenTheSettingsThenConnects() {
        let store = RemoteKeyStore(url: tempDir().appending(path: "Lectern/remote.key"))
        withTestDefaults { defaults in
            let state = AppState(client: localClient(StubServer()), preview: true, remoteKeyStore: store)
            let error = ConnectionApply.run(form: form(.anotherMac, key: " abc \n"), localURL: nil, defaults: defaults, state: state)
            #expect(error == nil)
            #expect(store.read() == "abc")
            #expect(ConnectionSettings.load(defaults).mode == .anotherMac)
            #expect(ConnectionSettings.load(defaults).remoteAddress == studio)
            #expect(state.client.isRemote && state.client.baseURL == studio)
            #expect(state.remoteKeyStore.url == store.url)
            #expect(state.client.tokenProvider.read() == "abc")
        }
    }

    @Test func aSavedKeyIsKeptWhenNoneIsTyped() {
        let store = remoteKeyStore("old")
        withTestDefaults { defaults in
            let state = AppState(client: localClient(StubServer()), preview: true, remoteKeyStore: store)
            #expect(ConnectionApply.run(form: form(.anotherMac, saved: true), localURL: nil, defaults: defaults, state: state) == nil)
            #expect(store.read() == "old" && state.client.isRemote)
        }
    }

    @Test func aKeyThatCantBeSavedLeavesTheSettingsAndTheClientAlone() throws {
        let blocker = tempDir().appending(path: "file")
        try Data("x".utf8).write(to: blocker)
        let store = RemoteKeyStore(url: blocker.appending(path: "Lectern/remote.key"))   // a folder can't be made under a file
        withTestDefaults { defaults in
            let local = localClient(StubServer())
            let state = AppState(client: local, preview: true, remoteKeyStore: store)
            let error = ConnectionApply.run(form: form(.anotherMac, key: "abc"), localURL: nil, defaults: defaults, state: state)
            #expect(error == "The remote key couldn't be saved on this Mac.")
            #expect(defaults.string(forKey: ConnectionSettings.modeKey) == nil)
            #expect(!state.client.isRemote && state.client.baseURL == local.baseURL)
            #expect(state.connectionGeneration == 0)
        }
    }

    @Test func aFormWithAProblemChangesNothing() {
        withTestDefaults { defaults in
            let state = AppState(client: localClient(StubServer()), preview: true, remoteKeyStore: remoteKeyStore(nil))
            #expect(ConnectionApply.run(form: form(.anotherMac, address: "", key: "abc"), localURL: nil, defaults: defaults, state: state) != nil)
            #expect(defaults.string(forKey: ConnectionSettings.modeKey) == nil && !state.client.isRemote)
        }
    }

    @Test func switchingBackToThisMacUsesTheLocalAddressAndKeepsTheKey() {
        let store = remoteKeyStore("keep")
        withTestDefaults { defaults in
            let state = AppState(client: remoteClient(StubServer()), preview: true, remoteKeyStore: store)
            let local = URL(string: "http://127.0.0.1:8123")!
            #expect(ConnectionApply.run(form: form(.thisMac), localURL: local, defaults: defaults, state: state) == nil)
            #expect(!state.client.isRemote && state.client.baseURL == local)
            #expect(ConnectionSettings.load(defaults).mode == .thisMac && ConnectionSettings.load(defaults).localURL == local)
            #expect(store.read() == "keep")
            // And back to the Studio with the saved key: nothing typed.
            #expect(ConnectionApply.run(form: form(.anotherMac, saved: true), localURL: nil, defaults: defaults, state: state) == nil)
            #expect(state.client.isRemote && state.connectionGeneration == 2)
        }
    }
}
