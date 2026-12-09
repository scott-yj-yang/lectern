import Foundation
import Testing
@testable import LecternKit

@Suite("Remote key and connection") struct RemoteKeyTests {
    @Test func theKeyIsSavedPrivatelyAndNeverDescribed() throws {
        let dir = tempDir().appending(path: "Lectern")
        let store = RemoteKeyStore(url: dir.appending(path: "remote.key"))
        try store.save("  k-123\n")
        #expect(store.read() == "k-123")
        let fm = FileManager.default
        #expect(try fm.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
        #expect(!String(describing: store).contains("k-123"))
        try store.remove(); #expect(store.read() == nil)
        #expect(RemoteKeyStore.defaultURL.path.hasSuffix("Library/Application Support/Lectern/remote.key"))
    }

    @Test func aRemoteClientSendsTheKeyInTheHeaderOnly() async throws {
        let server = StubServer(); try await server.on("GET /studio/status", fixture: "status_remote")
        let store = remoteKeyStore("k-123")
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(store),
                               transport: { try await server.handle($0) })
        _ = try await client.status()
        let req = try #require(await server.last)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer k-123")
        #expect(req.url?.absoluteString == "https://studio.example.ts.net/studio/status")
        #expect(client.isRemote && client.tokenURL == store.url)
        try store.save("k-456"); _ = try await client.status()                          // rotated: next request
        #expect(await server.last?.value(forHTTPHeaderField: "Authorization") == "Bearer k-456")
    }

    @Test func settingsRoundTripAndFallBackToThisMac() {
        withTestDefaults { d in
            var s = ConnectionSettings.load(d)
            #expect(s.mode == .thisMac && s.baseURL.absoluteString == "http://127.0.0.1:8000")
            s.mode = .anotherMac; s.remoteAddress = URL(string: "https://studio.example.ts.net"); s.save(d)
            #expect(ConnectionSettings.load(d) == s && ConnectionSettings.load(d).baseURL == s.remoteAddress)
            d.removeObject(forKey: ConnectionSettings.remoteAddressKey)
            #expect(ConnectionSettings.load(d).mode == .thisMac)
        }
    }

    @Test(arguments: [("mac-studio.tail1234.ts.net", "https://mac-studio.tail1234.ts.net"),
                      ("https://Mac-Studio.tail1234.ts.net/", "https://mac-studio.tail1234.ts.net"),
                      ("http://10.0.0.2:8000", "http://10.0.0.2:8000"),
                      ("", nil), ("https://two words.ts.net", nil), ("https://x.ts.net/studio", nil), ("ftp://x.ts.net", nil)])
    func addressesAreNormalized(_ text: String, _ expected: String?) {
        #expect(ConnectionSettings.normalizedAddress(text)?.absoluteString == expected)
    }

    @Test func aMacWithoutALocalServiceOpensConnectionAtFirstLaunch() {
        withTestDefaults { d in
            #expect(ConnectionSettings.needsSetup(d, localTokenExists: false))
            #expect(!ConnectionSettings.needsSetup(d, localTokenExists: true))
            ConnectionSettings.load(d).save(d)
            #expect(!ConnectionSettings.needsSetup(d, localTokenExists: false))
        }
    }

    @Test func theFormSaysWhatIsMissing() {
        let settings = withTestDefaults { ConnectionSettings.load($0) }
        var form = ConnectionForm(settings: settings, hasSavedKey: false)
        #expect(form.problem == nil)
        form.mode = .anotherMac
        #expect(form.problem == "Enter the Studio's address, e.g. https://mac-studio.tailnet.ts.net.")
        form.address = "mac-studio.tail1234.ts.net"
        #expect(form.problem == "Paste the remote key from `lectern remote-key` on the Studio.")
        form.key = "k-123"; #expect(form.problem == nil)
    }
}
