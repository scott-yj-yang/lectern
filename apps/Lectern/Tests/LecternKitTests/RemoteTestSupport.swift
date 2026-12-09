import AVFoundation
import Foundation
@testable import LecternKit

/// Shared helpers for the remote-access suites. Every key store here lives in a temp folder: tests never
/// touch the real ~/Library/Application Support/Lectern/remote.key.

/// A new, created folder `lectern-test-<UUID>` under the temporary directory.
func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "lectern-test-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs `body` with a fresh, empty UserDefaults suite, then deletes it. The only place a test makes a suite:
/// `HermeticDefaultsTests` fails otherwise. The suite name is an absolute path inside a temp folder, so the plist
/// is written there and never under ~/Library/Preferences (cfprefsd writes a named suite late, after any cleanup,
/// and `removePersistentDomain` queues one more write, so a named suite always left a file behind).
func withTestDefaults<R>(folder: URL = tempDir(), _ body: (UserDefaults) throws -> R) rethrows -> R {
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(UserDefaults(suiteName: folder.appending(path: "defaults").path)!)
}

/// A key store under `tempDir()`, holding `key` when it is non-nil.
func remoteKeyStore(_ key: String? = "k-123") -> RemoteKeyStore {
    let store = RemoteKeyStore(url: tempDir().appending(path: "Lectern").appending(path: "remote.key"))
    if let key { try? store.save(key) }
    return store
}

/// AAC in an .m4a, written with AVAudioFile (no fixture file, no ffmpeg). The file is closed before it is read:
/// AVAudioFile writes the moov atom on close, so reading it while open gives an unplayable file. `amplitude` 0: silence,
/// for tests whose player plays it (nothing to hear from the test run).
func m4a(seconds: Double = 2, amplitude: Float = 0.2) throws -> Data {
    let url = tempDir().appending(path: "tone.m4a")
    let frames = AVAudioFrameCount(44_100 * seconds)
    do {
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                              AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = amplitude * sin(Float(i) * 0.05) }
        try file.write(from: buffer)
        file.close()
    }
    return try Data(contentsOf: url)
}

func remoteClient(_ server: StubServer, key: String = "k-123",
                  base: String = "https://studio.example.ts.net") -> APIClient {
    APIClient(baseURL: URL(string: base)!, token: .remoteKey(remoteKeyStore(key)),
              transport: { try await server.handle($0) })
}

/// A remote client whose requests to `path` wait for `gate` (an answer on its way back while the app switches).
func gatedClient(_ server: StubServer, holding path: String, gate: RequestGate) -> APIClient {
    APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
              transport: { request in
                  if request.url?.path == path { await gate.hold() }
                  return try await server.handle(request)
              })
}

func localClient(_ server: StubServer) -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!,
              tokenURL: tempDir().appending(path: "api.token"),
              transport: { try await server.handle($0) })
}

func bodyJSON(_ request: URLRequest?) -> [String: Any]? {
    guard let data = request?.httpBody else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

/// An NSLock box for state shared with @Sendable closures in tests.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&stored)
    }
}

/// Polls `condition` every 10 ms until it holds or `seconds` pass; whether it held (no fixed sleeps in tests).
func eventually(within seconds: Double = 5, isolation: isolated (any Actor)? = #isolation,
                _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Holds requests until `open()`: an answer already on its way back while the test changes something.
actor RequestGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// How many requests are being held now.
    var held: Int { waiting.count }

    func hold() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for w in waiting { w.resume() }
        waiting = []
    }
}

// MARK: - Offline store helpers

/// A book `id` with sections s01, s02 and s03; those in `rendered` (section id → render job id) carry a rendered chapter.
func offlineBook(id: String = "b_off1", rendered: [String: String], durationS: [String: Double] = [:]) -> Book {
    let sections = ["s01", "s02", "s03"].enumerated().map { i, sid in
        BookSection(id: sid, index: i, label: "\(i + 1)", title: "Chapter \(i + 1)", kind: .chapter, include: true,
                    words: 100, estAudioS: 60,
                    rendered: rendered[sid].map {
                        RenderedChapter(file: "/Studio/x.m4a", durationS: durationS[sid] ?? 2, finishedAt: 0, jobId: $0)
                    })
    }
    return Book(id: id, title: "Offline", author: "A", sections: sections)
}

/// A chapter's reading: one segment, its audio route under book b_off1.
func offlineReading(_ sid: String, jobID: String, timing: ReadingTiming = .words, durationS: Double = 2) -> SectionReading {
    SectionReading(sectionId: sid, rendered: true,
                   audio: ReadingAudio(file: "/Studio/x.m4a", url: "/studio/books/b_off1/chapters/\(sid)/audio",
                                       durationS: durationS, jobId: jobID),
                   timing: timing,
                   segments: [TakeSegment(paragraphId: "p1", startS: 0, endS: 2, text: "Hello there.", cues: [])])
}

func encoded(_ value: some Encodable) throws -> Data { try StudioJSON.encoder().encode(value) }

/// A minimal EPUB: META-INF/container.xml, OEBPS/ch1.xhtml and OEBPS/css/style.css, zipped with ditto.
func tinyEPUB() throws -> Data {
    let dir = tempDir().appending(path: "epub")
    let fm = FileManager.default
    try fm.createDirectory(at: dir.appending(path: "META-INF"), withIntermediateDirectories: true)
    try fm.createDirectory(at: dir.appending(path: "OEBPS/css"), withIntermediateDirectories: true)
    try Data(#"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#.utf8)
        .write(to: dir.appending(path: "META-INF/container.xml"))
    try Data("<html><body><p>Hi</p></body></html>".utf8).write(to: dir.appending(path: "OEBPS/ch1.xhtml"))
    try Data("body{}".utf8).write(to: dir.appending(path: "OEBPS/css/style.css"))
    let zip = tempDir().appending(path: "tiny.epub")
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = ["-c", "-k", "--sequesterRsrc", dir.path, zip.path]
    try ditto.run(); ditto.waitUntilExit()
    return try Data(contentsOf: zip)
}
