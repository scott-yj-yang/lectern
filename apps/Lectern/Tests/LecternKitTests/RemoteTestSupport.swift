import AVFoundation
import Foundation
@testable import LecternKit

/// Shared helpers for the remote-access suites. Every key store here lives in a temp folder: tests never
/// touch the real ~/Library/Application Support/Lectern/remote.key.

/// Where this run's tests keep their files: one folder in the temporary directory, removed when the run ends.
enum TestFolder {
    static let url: URL = {
        atexit { try? FileManager.default.removeItem(at: TestFolder.url) }
        return FileManager.default.temporaryDirectory.appending(path: "lectern-tests-\(UUID().uuidString)")
    }()
}

/// A new, created folder in the run's own. A test needn't remove it.
func tempDir() -> URL {
    let url = TestFolder.url.appending(path: UUID().uuidString)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The `lectern-upload-*` zips named `name` in the temporary directory (the one an upload is sending). By `glob`: the
/// directory may hold a great many folders.
func uploadZips(named name: String) -> [URL] {
    var found = glob_t()
    defer { globfree(&found) }
    glob(FileManager.default.temporaryDirectory.appending(path: "lectern-upload-*").appending(path: name).path, 0, nil, &found)
    return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { URL(filePath: String(cString: $0)) } }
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

/// Ten minutes of silence, for a test whose player has to play on for as long as the machine takes: real time goes by
/// while other suites hold the main actor (over 20 s on a CI runner). What has started again is in its first `half`.
/// Lossless, so small (40 kB) and quick to write, once for all.
enum LongSilence {
    static let seconds = 600.0
    static let half = seconds / 2
    static let audio = try! lossless(sampleRate: 8_000, channels: 1, noise: 0, silence: Int(seconds))
}

/// A stream's worth: noise nobody hears (-72 dB), about 115 kB a second, so that one piece of a stream is four and a half
/// seconds; then five minutes of silence, next to nothing.
let noiseThenSilence: Data = try! lossless(sampleRate: 96_000, channels: 2, noise: 14, silence: 300)

/// Apple Lossless in an .m4a: so many seconds of faint noise, then of silence.
private func lossless(sampleRate: Double, channels: Int, noise: Int, silence: Int) throws -> Data {
    let url = tempDir().appending(path: "lossless.m4a")
    do {
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: sampleRate,
                                                              AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: 16])
        let frames = Int(sampleRate)
        let second = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        second.frameLength = second.frameCapacity
        for channel in 0..<channels { for i in 0..<frames { second.floatChannelData![channel][i] = .random(in: -1...1) / 4096 } }
        for _ in 0..<noise { try file.write(from: second) }
        for channel in 0..<channels { second.floatChannelData![channel].update(repeating: 0, count: frames) }
        for _ in 0..<silence { try file.write(from: second) }
        file.close()
    }
    return try Data(contentsOf: url)
}

/// Every client a test makes with a transport of its own is made by one of these (the compiler prefers them to the app's, whose
/// `folder` would be a default): what it fetches goes to a folder of its own, not to the one the app and the other tests use.
extension APIClient {
    init(baseURL: URL, token: TokenProvider, transport: @escaping HTTPTransport) {
        self.init(baseURL: baseURL, token: token, folder: tempDir(), transport: transport)
    }

    init(baseURL: URL, tokenURL: URL, transport: @escaping HTTPTransport) {
        self.init(baseURL: baseURL, tokenURL: tokenURL, folder: tempDir(), transport: transport)
    }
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

/// A file's or folder's POSIX mode (0o600, 0o700, …).
func perms(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

/// Polls `condition` every 10 ms until it holds or `seconds` pass; whether it held (no fixed sleeps in tests).
/// The limit is long because the clock runs while a test is only waiting for its turn: every test starts at once, and on
/// a small CI runner most of them end only when the whole run does (about 20 s). Only a wait that fails takes this long.
func eventually(within seconds: Double = 60, isolation: isolated (any Actor)? = #isolation,
                _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    var looks = 0
    // At least 100 looks: other suites can hold the main actor for seconds, and a wait that never had its turn isn't over.
    while ContinuousClock.now < deadline || looks < 100 {
        if await condition() { return true }
        looks += 1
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

extension AppState {
    /// The player holds `source`, paused at its start, however the app would have chosen it.
    func hold(_ source: AudioSource, item: AudioPlayer.Item) async throws {
        let request = newPlaybackRequest()
        try await load(source, item: item, title: "Ch. 1", autoplay: false, marksReading: false, request: request)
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

// MARK: - Download helpers (a Studio serving book b_off1, and a download manager on a temp store)

/// What the Studio serves as a chapter's audio in the download tests: deterministic bytes that differ per render job.
enum OfflineStudio {
    static func audio(_ job: String, size: Int = 300_000) -> Data {
        let seed = job.utf8.reduce(0) { $0 &+ Int($1) }
        let round = Data((0..<256).map { UInt8(truncatingIfNeeded: $0 &+ seed) })   // the bytes repeat after 256
        var audio = Data(capacity: size + round.count)
        while audio.count < size { audio.append(round) }
        return audio.prefix(size)
    }
}

/// Book b_off1 as `stubOfflineStudio` lists it: `offlineBook` with a cover, from an EPUB.
func offlineStudioBook(rendered: [String: String] = ["s01": "j_1", "s02": "j_1"],
                       durationS: [String: Double] = [:]) -> Book {
    var book = offlineBook(rendered: rendered, durationS: durationS)
    book.hasCover = true
    book.source = "epub"
    return book
}

/// A value as the Studio's JSON text (for `StubServer.on(_:json:)` and `Reply.json`).
func jsonText(_ value: some Encodable) throws -> String { String(decoding: try encoded(value), as: UTF8.self) }

/// A chapter's reading (`offlineReading`) as the Studio's JSON text.
func readingJSON(_ sid: String, _ job: String, timing: ReadingTiming = .words, durationS: Double = 2) throws -> String {
    try jsonText(offlineReading(sid, jobID: job, timing: timing, durationS: durationS))
}

/// Registers book b_off1 on `server`: the book (`offlineStudioBook`), its cover, sections s01–s03, the page of s01 (the
/// other pages are 404), the stored EPUB (`tinyEPUB`, ranged), and for each rendered section its reading and its audio
/// (`OfflineStudio.audio`, ranged).
func stubOfflineStudio(_ server: StubServer, rendered: [String: String] = ["s01": "j_1", "s02": "j_1"],
                       timing: ReadingTiming = .words, audioSize: Int = 300_000) async throws {
    let book = "/studio/books/b_off1"
    await server.on("GET \(book)", json: try jsonText(offlineStudioBook(rendered: rendered)))
    await server.on("GET \(book)/cover", bytes: Data([0x89, 0x50, 0x4e, 0x47]), contentType: "image/png")
    for sid in ["s01", "s02", "s03"] {
        await server.on("GET \(book)/sections/\(sid)", json: #"{"id":"\#(sid)","title":"\#(sid)","paragraphs":[]}"#)
    }
    await server.on("GET \(book)/pages/s01", bytes: Data(#"<p data-pid="p1">One.</p>"#.utf8), contentType: "text/html",
                    headers: ["X-Epub-Path": "OEBPS/ch1.xhtml", "Content-Location": "\(book)/epub/OEBPS/ch1.xhtml"])
    await server.on("GET \(book)/source", ranged: try tinyEPUB(), contentType: "application/epub+zip")
    for (sid, job) in rendered {
        await server.on("GET \(book)/sections/\(sid)/reading", json: try readingJSON(sid, job, timing: timing))
        await server.on("GET \(book)/chapters/\(sid)/audio", ranged: OfflineStudio.audio(job, size: audioSize),
                        contentType: "audio/mp4")
    }
}

/// A store under `tempDir()` and a download manager on it that talks to `server` (or `client`), in 100 kB chunks: a
/// 300 kB chapter is three.
@MainActor func offlineDownloads(_ server: StubServer, client: APIClient? = nil,
                                 chunk: Int64 = 100_000) -> (DownloadManager, OfflineStore) {
    let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
    return (DownloadManager(store: store, client: client ?? remoteClient(server), chunk: chunk), store)
}

/// A remote client that awaits `after(request)` once the stub has answered and before the answer reaches the caller: a
/// step the test takes at an exact point of a transfer, not racing it.
func steppedClient(_ server: StubServer, after: @escaping @Sendable (URLRequest) async -> Void) -> APIClient {
    APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
              transport: { request in
                  let reply = try await server.handle(request)
                  await after(request)
                  return reply
              })
}

/// A remote AppState whose offline base is a temp folder holding b_off1 (s01 stored, j_1) and its library item. Its
/// client is `client` when given (it must be for https://studio.example.ts.net, the store's server), else
/// `remoteClient(server)`.
@MainActor func offlineAppState(_ server: StubServer = StubServer(), client: APIClient? = nil) throws -> (AppState, OfflineStore) {
    let base = tempDir()
    let store = OfflineStore(baseURL: URL(string: "https://studio.example.ts.net")!, base: base)  // remoteClient's
    try store.write(encoded(offlineBook(rendered: ["s01": "j_1"])), "book.json", bookID: "b_off1")
    try store.write(Data(#"{"id":"s01","title":"s01","paragraphs":[]}"#.utf8), "sections/s01.json", bookID: "b_off1")
    try store.write(OfflineStudio.audio("j_1"), "chapters/s01.m4a", bookID: "b_off1")
    try store.write(encoded(offlineReading("s01", jobID: "j_1")), "chapters/s01.reading.json", bookID: "b_off1")
    try store.write(Data(#"<p data-pid="p1">One.</p>"#.utf8), "pages/s01.html", bookID: "b_off1")
    try store.write(Data("body{}".utf8), "source/OEBPS/css/style.css", bookID: "b_off1")
    try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1,
                                           pages: ["s01": "OEBPS/ch1.xhtml"],
                                           chapters: ["s01": OfflineChapter(jobId: "j_1", bytes: 300_000, durationS: 2,
                                                                            timing: .words, downloadedAt: 1)]))
    try store.saveLibrary(LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "Offline")]))
    return (AppState(client: client ?? remoteClient(server), readerMemory: ReaderMemory(defaults: nil), offlineBase: base), store)
}

/// The store's `queue.json`, read with the manager's own coder.
func savedQueue(_ store: OfflineStore) throws -> DownloadQueueFile {
    try DownloadQueueFile.decoded(from: Data(contentsOf: store.root.appending(path: "queue.json")))
}

/// Every `*.part` file, `*.part` folder and staged chapter (`*.next.m4a`) under the store.
func leftovers(_ store: OfflineStore) -> [String] {
    (FileManager.default.enumerator(atPath: store.root.path)?.allObjects as? [String] ?? [])
        .filter { $0.hasSuffix(".part") || $0.hasSuffix(".next.m4a") }
}
