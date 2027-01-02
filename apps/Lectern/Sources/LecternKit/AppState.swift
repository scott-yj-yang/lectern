import AppKit
import Foundation
import Observation

public enum StudioTab: String, CaseIterable, Identifiable, Sendable {
    case chapters = "Chapters", read = "Read", tune = "Tune", render = "Render"
    public var id: String { rawValue }
}

/// How the Tune screen shows a take's text.
public enum TextMode: String, CaseIterable, Identifiable, Sendable {
    case cues = "With cues", plain = "Plain text", changes = "Changes"
    public var id: String { rawValue }
}

/// The Tune inspector's two tabs.
public enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case style = "Style", takes = "Takes"
    public var id: String { rawValue }
}

/// What a book's Render tab shows.
public enum RenderPage: Equatable, Sendable {
    /// The running render's progress while one runs, the setup page otherwise.
    case automatic
    case setup
    /// One render's progress or report (finished ones too).
    case progress(jobID: String)
}

/// What the Studio's detail area shows (the sidebar's selection).
public enum StudioPage: Hashable, Sendable {
    case home, rendering, voices, library
    /// The selected book's tab.
    case book
}

/// A render to start or queue (the Render page, Add to Render Queue).
public struct RenderRequest: Equatable, Sendable {
    public var bookID: String
    public var sections: [String]
    /// nil with `fromTake`: that take's settings.
    public var settings: StyleSettings?
    public var fromTake: String?

    public init(bookID: String, sections: [String], settings: StyleSettings?, fromTake: String?) {
        self.bookID = bookID
        self.sections = sections
        self.settings = settings
        self.fromTake = fromTake
    }
}

/// Which passages the takes library lists.
public enum TakesFilter: String, CaseIterable, Identifiable, Sendable {
    case thisPassage = "This passage", all = "All passages"
    public var id: String { rawValue }
}

/// Everything the panel and the Studio window show; owned by the App. Live updates come from
/// `EventStream`; actions call `APIClient` and fold the answers back in.
@MainActor @Observable
public final class AppState {
    public private(set) var client: APIClient
    @ObservationIgnored private let givenKeyStore: RemoteKeyStore
    /// Where the remote key lives: for a remote client, the file its own token provider reads, otherwise the store
    /// given at init. Nothing is read from it until Settings or a request asks.
    public var remoteKeyStore: RemoteKeyStore {
        client.isRemote ? RemoteKeyStore(url: client.tokenProvider.fileURL) : givenKeyStore
    }
    /// Bumped every time the app switches to another service (`adopt`): a setting changed on the old one is never saved
    /// to the new one.
    public private(set) var connectionGeneration = 0

    // Service
    public var status: StudioStatus?
    public var connection: ConnectionState = .connecting
    /// Shown while one of our own actions runs ("Starting service…").
    public var actionNote: String?
    /// Last error worth showing (cleared by the banner's close button or the next success).
    public var alert: String?
    /// Why the service's status couldn't be read though it answers (a refused key, a 502). Unlike `alert` it is about nothing
    /// else, and stays until a status comes; the last `status` stays too.
    public private(set) var connectionProblem: String?
    /// Why Start Service or Restart Service didn't bring the service up, said beside those buttons wherever they are. It
    /// stays until the service answers as it should, or one of them is pressed again; that it isn't answering, until it
    /// answers at all.
    package var serviceFailure: String?

    // Library
    public var books: [Book] = []
    public var selectedBookID: String?
    /// Home, Rendering, Library or the selected book's tab.
    public var page: StudioPage = .home
    /// Home is showing (the Studio opens on it unless a render runs); otherwise another page.
    public var showsHome: Bool {
        get { page == .home }
        set { page = newValue ? .home : .book }
    }
    public var tab: StudioTab = .chapters
    /// How many books are being imported now (one can be dropped while another imports).
    public var runningImports = 0
    public var importing: Bool { runningImports > 0 }
    /// The drop targets that books are dragged over: the window shows its overlay while there is one.
    var bookDrags: Set<String> = []
    /// The book list has been read from the service at least once since it was reachable (Home
    /// shows "loading" rather than the first-launch page until then).
    public internal(set) var libraryLoaded = false
    public var covers: [String: NSImage] = [:]
    public var sectionTexts: [String: SectionText] = [:]
    public var selectedSectionID: String?

    // Tune
    public var takes: [String: [Take]] = [:]
    public var selectedTakeID: String?
    /// The two takes you chose to compare (A and B, same passage).
    public var comparison = TakeComparison()
    public var inspectorTab: InspectorTab = .style
    public var takesFilter: TakesFilter = .thisPassage
    public var favoritesOnly = false
    public var passages: [String: Passage] = [:]
    /// The passage picker (Choose…) is open.
    public var choosingPassage = false
    /// What the passage picker searches for (kept while the Studio is open).
    public var pickerSearch = ""
    /// Per book: Tune's next take, once changed (`tuneDraft`).
    private var tuneDrafts: [String: StyleSettings] = [:]
    public var tuneDetailsExpanded = false
    public var textMode: TextMode = .cues
    public var palette: Palette?
    public var voices: [Voice] = []

    // Voices page (`Studio/Voices`)
    public var voicesPage = VoicesPageState()
    /// The player's list of voices for live reading, while it is open.
    var choosingLiveVoice: LiveVoiceChoice?
    /// Compare: what plays once the first voice's sample has come to its end, until something else is asked for.
    @ObservationIgnored var sampleToFollow: (after: AudioPlayer.Item, sample: VoiceSample)?
    /// Compare: the two samples, the one that plays and the one that follows or went before; empty once something else is asked for.
    var comparedSamples: [AudioPlayer.Item] = []
    /// The Studio's voices and the new ones to choose from; nil until read.
    public var voiceLibrary: VoiceLibrary?
    /// Why they couldn't be read last (`voicesNeedUpdate`: a service from before the page).
    public internal(set) var voiceLibraryProblem: String?
    /// The reads of `voiceLibrary` so far, and the newest one that has been shown.
    @ObservationIgnored var voiceReads = (asked: 0, shown: 0)
    /// The same for the voice menus' list (`voices`), once a newer one is known to be there.
    @ObservationIgnored var menuReads = (asked: 0, shown: 0)
    @ObservationIgnored var voiceRefreshTask: Task<Void, Never>?

    // Render
    /// Per book: its style, once changed (`bookStyle`).
    private var bookStyles: [String: BookStyle] = [:]
    /// Per book: the custom settings last set, kept while its style is a take.
    private var customStyles: [String: StyleSettings] = [:]
    /// The jobs have been read from this service (a style depends on the renders among them).
    public internal(set) var jobsLoaded = false
    enum StyleRead: Hashable { case jobs, takes(String) }
    /// Failed reads a style waits for, and what each said last: shown until one works or the connection comes back.
    var failedReads: [StyleRead: String] = [:]
    private(set) var prefsFailed = false
    /// What to read again with each status; unlike the marks, kept until it is read.
    private var takesToRetry: Set<String> = []
    private var jobsToRetry = false
    private var paletteToRetry = false
    private var voicesToRetry = false
    private var deletedJobs: Set<String> = []
    public var renderDetailsExpanded = false
    /// Render's style editor (nil: closed).
    public var styleEdit: StyleEdit? {
        didSet {
            // A render of the book that started elsewhere meanwhile doesn't take the page you were setting one up on.
            guard let id = oldValue?.bookID, styleEdit?.bookID != id, renderPage(bookID: id) == .automatic,
                  renderJob(bookID: id)?.status.isActive == true else { return }
            setRenderPage(.setup, bookID: id)
        }
    }
    /// Per book: the sections chosen on Render (defaults until you change them, and again after
    /// you start a render).
    public var renderSelections: [String: SectionSelection] = [:]
    /// Per book: what its Render tab shows (`.automatic` when not set).
    public var renderPages: [String: RenderPage] = [:]
    /// The Render page: books where "Choose chapters" is on (picked, or a box ticked), what each book's list is
    /// searched for, and whether the sections left out on Chapters are shown.
    public var renderChoosing: Set<String> = []
    var chapterSearches: [String: String] = [:]
    public var renderLeftOutExpanded = false
    /// Books whose render was asked for and isn't answered yet: asking again would make the same chapters twice.
    private(set) var startingRenders: Set<String> = []

    // Queue
    /// The Rendering page's waiting renders whose settings are shown, by job id, until the window closes.
    package var openQueueSettings: Set<String> = []
    /// The last `GET /studio/queue` (nil until read, or when the service has no queue route).
    public var queue: RenderQueue?
    /// False when the service answers 404 to `/studio/queue` (older than the render queue).
    public internal(set) var queueSupported = true
    /// The Studio's GPU utilization from its status (the GPU graph's source when the app is remote).
    let statusGPU = StatusGPUSource()
    /// GPU utilization now and over the last 10 minutes.
    public let gpu: GPUMonitor

    // Library page
    /// Search, filters, sort and grouping of the Library page: the collection's preset (`selectCollection`) with the
    /// toolbar's search and sort. Showing other items drops the selected ones it hides; the sort is remembered
    /// (`libraryView`).
    public var libraryQuery = LibraryQuery() {
        didSet {
            if libraryQuery.sort != libraryView.sort { libraryView.sort = libraryQuery.sort }
            if libraryQuery != oldValue { pruneLibrarySelection() }
        }
    }
    /// The sidebar collection the Library shows: All Books when the app starts (not remembered).
    public internal(set) var libraryCollection: LibraryCollection = .all
    /// Grid or list, the sort, the cover size and whether the Apple Books shelf is collapsed: loaded once from
    /// `libraryDefaults`, saved there when they change. Showing fewer items drops the selected ones it hides.
    public var libraryView = LibraryViewSettings() {
        didSet {
            guard libraryView != oldValue else { return }
            var widthOnly = oldValue
            widthOnly.coverWidth = libraryView.coverWidth
            // Anything but the width ends a drag whose end never came (the slider went away mid-drag).
            if coverSizeEditing, libraryView != widthOnly { coverSizeEditing = false }
            if coverSizeEditing {
                libraryViewUnsaved = true
            } else {
                libraryViewUnsaved = false
                libraryView.save(libraryDefaults)
            }
            if libraryQuery.sort != libraryView.sort { libraryQuery.sort = libraryView.sort }
            if libraryView.mode != oldValue.mode || libraryView.appleShelfCollapsed != oldValue.appleShelfCollapsed {
                pruneLibrarySelection()
            }
        }
    }
    /// Where `libraryView` is remembered (nil: in memory only; only the app passes the standard defaults, and a snapshot
    /// run lets go of them: `keepLibraryViewInMemory`), and `DismissedJobs`.
    @ObservationIgnored private(set) var libraryDefaults: UserDefaults?
    /// The cover-size slider is being dragged: `libraryView` is saved when the drag ends (`libraryCoverSizeEditing`),
    /// or at the first change that isn't the width.
    @ObservationIgnored private var coverSizeEditing = false
    /// A change made during the drag, not saved yet.
    @ObservationIgnored private var libraryViewUnsaved = false
    /// Every library item (books and listed Apple Books books) with reading status and tags; nil until loaded
    /// (or from a service older than Apple Books discovery).
    public var libraryInfo: LibraryInfo?
    /// When `libraryInfo` was last fetched (the service rescans Apple Books on its own; the Library fetches again
    /// once this is stale).
    public var libraryFetchedAt: Double?
    /// The last library answer saved for offline by `refreshLibrary`: an answer the same as it isn't written again (the
    /// Library page asks every few seconds while a listed book is in iCloud).
    @ObservationIgnored var librarySavedForOffline: LibraryInfo?
    /// Selected library items (their keys: book ids, or `d_…` for listed books).
    public var librarySelection: Set<String> = []
    /// Listed Apple Books books being opened (imported), by item key: "Preparing…", "Downloading from iCloud…".
    public var importSteps: [String: ImportStep] = [:]
    /// Seconds an import waiting on iCloud lets pass between looks at the library (tests shorten it).
    @ObservationIgnored var importPollInterval = 2.0
    /// Asks this Mac's iCloud to download a listed book (its Apple Books folder, the entry's name). Tests replace it,
    /// so they never touch the real Apple Books folder or `brctl`.
    @ObservationIgnored var requestLocalICloudDownload: @Sendable (_ folder: String, _ name: String) throws -> Void = { folder, name in
        try ICloudDownload.request(folder: folder, name: name)
    }
    /// New Tag… or Manage Tags… (the Studio window shows the sheet while set).
    public var tagSheet: TagSheet?
    /// Books "Add to Render Queue…" was chosen for (the sheet shows while set).
    public var queueSheetBookIDs: [String]?
    /// Books "Delete…" was chosen for (the confirmation shows while set).
    public var deletingBookIDs: [String]?
    /// Browse on Studio is open (its sheet shows while set), at a book's folder or the top.
    public var browsing: BrowseRequest?
    /// Where Browse on Studio downloads go (`~/Downloads/Lectern`; tests give a temp folder).
    @ObservationIgnored var browseDownloadsFolder: URL = DownloadsFolder.defaultURL
    /// Shows downloaded files in Finder. Tests replace it, so they never open Finder.
    @ObservationIgnored var revealFiles: @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }

    // Read
    /// Rendered chapters as the Read page plays them, by "book/section".
    public var readings: [String: SectionReading] = [:]
    /// Why a rendered chapter can't be played (409: its narrated files are gone), by "book/section".
    public var readingProblems: [String: String] = [:]
    /// Why a chapter's text couldn't be had, by "book/section", until it is asked for again.
    package var sectionProblems: [String: String] = [:]
    /// Per book: the chapter and look the Read page shows (saved in `readerMemory`).
    public internal(set) var readerPlaces: [String: ReaderPlace] = [:]
    /// The looks the books had before *Use for all books*, while Undo is offered.
    var readerLooksBefore: ReaderLooksBefore?
    /// The Read page follows the voice (scrolling yourself stops it).
    public var readerFollow = ReaderFollow()
    /// Sentences selected on the Read page's text (Tune this passage makes them the passage).
    public var readerSelection: ReaderSelection?
    @ObservationIgnored public let readerMemory: ReaderMemory
    /// The chapter the Read page played last: at its end playback goes on to the next one.
    var readerItem: AudioPlayer.Item?
    /// Whether it, and what it goes on to, marks the book Reading (`playingMarksReading`).
    @ObservationIgnored var readerMarksReading = true
    /// The chapter (`readingKey`) in which your place goes with the voice: it was started on the Read page, or that page has
    /// gone along with the voice in it since. One you only listen to, from a list, leaves your place alone.
    var readAlongChapter: String?
    /// The render the Read page loaded into the player (nil once anything else is loaded): a click in another render of
    /// the same chapter (its reading refreshed while the old one played) loads that render instead of seeking, and the
    /// highlight there is found through `document`, whose times are the audio's. One whose file plays without its text has
    /// no segments there, and its `audio` is what the book lists (`isLoaded`).
    @ObservationIgnored var readerRender: (item: AudioPlayer.Item, audio: ReadingAudio, document: ReaderDocument)? { didSet { staleRender = nil } }
    /// The chapter loaded, once the Studio was seen to have another render of it: a stream then has no more than its buffer,
    /// and a file is the old one. Its reload is on its way, or comes when it is to play again (`reloadToPlay`): it was
    /// called off, nobody answered, or nothing played.
    @ObservationIgnored var staleRender: (document: ReaderDocument, isReloading: Bool)?
    /// At a chapter's end, go on into the next one (the reader's ⋯ menu; saved in `readerMemory`).
    public internal(set) var readerContinues = true
    /// The chapter ("book/section") that played to its end, until another one starts or it plays again: Play starts it
    /// again, and "Next: …" shows over its page unless the next one is coming (`nextOffered`).
    public internal(set) var readerEnded: String?
    /// The Read page shows the book's contents (its toolbar's first button, ⌘T): over the text, or beside it when they are kept.
    public var readerShowsContents = false
    /// The rest of the reader's ⋯ menu, saved in `readerMemory`.
    public internal(set) var readerKeepsContents = false
    public internal(set) var readerKeepsLibrary = false
    public internal(set) var readerFadesToolbar = true
    /// Pages: the chapter ("book/section") to open at its last page (you turned back into it).
    @ObservationIgnored var readerOpensAtEnd: String?
    /// Chapters already asked to be aligned this session (asked once).
    @ObservationIgnored var alignAsked: Set<String> = []
    /// Align jobs we started, to the reading they time.
    @ObservationIgnored var alignJobs: [String: String] = [:]
    /// The chapter read live (live-reading round): its pieces, what has come and what is on its way.
    public var live: LiveSession?
    /// Requests for the live session's pieces, by piece.
    @ObservationIgnored var liveRequests: [Int: Task<Void, Never>] = [:]
    /// Bumped when a live session ends: answers to an older one are dropped.
    @ObservationIgnored var liveGeneration = 0
    /// The next chapter's first piece, read ahead near a live chapter's end ("document#piece").
    @ObservationIgnored var liveAhead: [String: LiveAudio] = [:]

    // Jobs and settings
    public var jobs: [String: JobSummary] = [:]
    public var prefs: StudioPrefs? { didSet { settingsEditors.allObjects.forEach { $0.settle() } } }
    @ObservationIgnored let settingsEditors = NSHashTable<SettingsEditor>.weakObjects()
    /// What the Settings window shows: set it, then open the window. Left alone, that is the category used last.
    public var settingsCategory: SettingsCategory = .voice
    /// The settings saved from here, in the order they were answered (`changePref`, `takePrefs`).
    @ObservationIgnored var savedChanges: [PrefChange] = []
    /// Runs `lectern start`, `stop` or `restart`, and the seconds between two looks for the service after it (tests
    /// replace both).
    @ObservationIgnored var serviceCommand: (ServiceCommand) async throws -> String = { try await ServiceControl.run($0) }
    @ObservationIgnored var serviceStartTime = 2.0
    /// Seconds the service gets to scan the Apple Books folder before the library is read again (tests shorten it).
    @ObservationIgnored var discoveryScanTime = 3.0

    public let player = AudioPlayer()
    /// A click whose audio isn't loaded yet (`nowPlaying` shows it as loading).
    var pendingPlayback: PendingPlayback?
    /// Bumped by every click to play and every stop: an answer for an older one plays nothing.
    @ObservationIgnored var playbackRequest = 0
    /// The Studio making or sending the voice's sample last asked for. It makes one at a time, so one that nobody waits for
    /// any more is cancelled, as live reading's requests are.
    @ObservationIgnored var sampleRequest: Task<URL, any Error>?

    // Offline library (remote only)
    /// The downloaded books of the Studio connected now (nil: this Mac's service, or no base given). Paths only until
    /// `start()` resumes the downloads.
    public private(set) var offline: OfflineStore?
    /// Downloads into `offline` (nil with it).
    public private(set) var downloads: DownloadManager?
    /// "Work Offline": the Library and the Read page use the store even while the Studio answers. Switch it with
    /// `setWorkOffline(_:)`, which also stops or starts the live updates.
    public var workOffline = false
    /// Per stored book, its badge in the Library.
    public internal(set) var downloadBadges: [String: DownloadBadge] = [:]
    /// Per chapter ("book/section"), whether it is stored, waiting or downloading.
    public internal(set) var chapterDownloads: [String: ChapterDownload] = [:]
    /// Everything the store holds for this Studio.
    public internal(set) var downloadsTotalBytes: Int64 = 0
    /// Where the offline stores live (`OfflineStore.defaultBase` in the running app; nil: none).
    @ObservationIgnored let offlineBase: URL?
    /// What the store holds, before the downloads under way are laid over it (`chapterDownloads`, `downloadBadges`).
    @ObservationIgnored var storedChapterDownloads: [String: ChapterDownload] = [:]
    @ObservationIgnored var storedDownloadBadges: [String: DownloadBadge] = [:]
    /// The store's library is what shows (`enterOffline`), until the Studio answers again (`leftOffline`).
    @ObservationIgnored var offlineShown = false
    /// A flush of the changes made offline is under way (`flushPending`).
    @ObservationIgnored var flushingPending = false
    /// Managers let go by a switch whose cancelled job may still be ending (`installOffline`); each leaves once idle.
    @ObservationIgnored var retiringDownloads: [DownloadManager] = []
    /// Going offline moved the selection off a book that isn't stored (`book`) onto `shown`: `book` is selected again
    /// once the Studio lists it, unless you chose another meanwhile.
    @ObservationIgnored var selectionBeforeOffline: (book: String, shown: String?)?

    /// Demo and snapshots: the time relative dates are shown against ("Today 9:37 PM").
    public var fixedNow: Date?
    public var now: Date { fixedNow ?? Date() }

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    /// The live updates `start()` listens to: the service's events (tests give a stream that touches no network).
    @ObservationIgnored var liveUpdates: (APIClient) -> AsyncStream<StreamUpdate> = { EventStream(client: $0).updates() }
    @ObservationIgnored var loadedStudioData = false
    /// How often that was undone: a load that began before the last time may have missed something.
    @ObservationIgnored private var studioDataLosses = 0
    @ObservationIgnored var studioDataTask: Task<Void, Never>?
    @ObservationIgnored var takesRetryTask: Task<Void, Never>?
    /// Takes' audio downloaded to temp files, by take id.
    @ObservationIgnored var audioFiles: [String: URL] = [:]
    @ObservationIgnored let isPreview: Bool
    /// Whether this Mac has the service, for tests and pictures; nil: look (`canRunService`).
    package var serviceInstalled: Bool?
    /// The window just opened on Home: switch to Rendering if the jobs that arrive show a render.
    @ObservationIgnored private var awaitingLanding = false
    /// The Studio window is open.
    private(set) var studioIsOpen = false
    /// That window, once it is there (`studioIsSeen`).
    @ObservationIgnored weak var studioWindow: NSWindow?
    /// The window about to open shows what is playing, not its landing page.
    @ObservationIgnored private var opensAtPlaying = false
    @ObservationIgnored private var queueRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var pendingBookReloads: Set<String> = []
    @ObservationIgnored private var bookReloadTask: Task<Void, Never>?

    /// `gpuSource`: where GPU utilization is read (unless given: IOKit, or the Studio's status for a remote client;
    /// nothing in previews);
    /// `gpuHistory`: samples to start with (demo).
    /// `readerMemory`: where the Read page keeps your place (UserDefaults unless given; memory
    /// only in previews).
    /// `offlineBase`: where a remote client's downloads are stored (nil: no offline library; only the running app
    /// passes `OfflineStore.defaultBase`).
    /// `defaults`: where the Library's view settings and dismissed jobs are remembered (nil: in memory only; only the
    /// running app passes `.standard`, so no test or preview writes to this Mac's preferences).
    public init(client: APIClient = APIClient(), preview: Bool = false, gpuSource: (any GPUUtilizationSource)? = nil,
                gpuHistory: [Double] = [], readerMemory: ReaderMemory? = nil,
                remoteKeyStore: RemoteKeyStore = .standard, offlineBase: URL? = nil, defaults: UserDefaults? = nil) {
        self.client = client
        self.givenKeyStore = remoteKeyStore
        self.isPreview = preview
        if preview { serviceCommand = { _ in throw ServiceControlError(message: Self.demoLeavesServiceAlone) } }
        self.offlineBase = offlineBase
        self.gpu = GPUMonitor(source: gpuSource ?? (preview ? FixedGPUSource(values: []) : Self.gpuSource(for: client, statusGPU: statusGPU)),
                              history: gpuHistory)
        self.readerMemory = readerMemory ?? ReaderMemory(defaults: preview ? nil : .standard)
        self.libraryDefaults = defaults
        voicesPage.dismissedJobs = DismissedJobs.load(defaults, at: client.baseURL)
        let view = LibraryViewSettings.load(defaults)
        libraryView = view
        libraryQuery = LibraryQuery(sort: view.sort)
        readerContinues = self.readerMemory.continuesToNextChapter
        readerKeepsContents = self.readerMemory.keepsContentsOpen
        readerShowsContents = readerKeepsContents
        readerKeepsLibrary = self.readerMemory.keepsLibraryOpen
        readerFadesToolbar = self.readerMemory.fadesToolbar
        player.rate = self.readerMemory.rate
        player.onRateChange = { [weak self] rate in self?.readerMemory.rate = rate }
        player.onPause = { [weak self] in self?.keepPlaceOfVoice() }
        player.onFinish = { [weak self] item in self?.playbackFinished(item) }
        player.onPieceEnded = { [weak self] item, piece in self?.livePieceEnded(item, piece: piece) }
        player.onFailed = { [weak self] item, error in self?.playbackFailed(item, error: error) }
        installOffline(for: client)
    }

    /// Said of a button that would touch the real service, its key or its log, from a demo.
    nonisolated static let demoLeavesServiceAlone = "This is a demo: it leaves the service on this Mac alone."

    // MARK: - Live updates

    public func start() { start(saysConnecting: true) }

    /// `saysConnecting` false: the service was asked just now, and what it said stands until these updates know better.
    private func start(saysConnecting: Bool) {
        guard !isPreview, streamTask == nil else { return }
        gpu.start()
        downloads?.resume()   // the first read of the offline store
        let stream = liveUpdates(client)
        streamTask = Task { [weak self] in
            for await update in stream {
                // Cancelled by `stop()`: an update already handed over belongs to the service left behind.
                guard let self, !Task.isCancelled else { return }
                if !saysConnecting, case .connection(.connecting) = update { continue }
                self.handle(update)
            }
        }
    }

    public func stop() {
        streamTask?.cancel()
        streamTask = nil
    }

    /// Points the app at another service URL on this Mac (Settings) and reconnects.
    public func reconnect(baseURL: URL) {
        connect(client: APIClient(baseURL: baseURL))
    }

    /// Takes another service's client and forgets everything read from the old one (books, jobs, settings, readings,
    /// live reading, temp audio), cancelling its loads, so nothing from one Studio shows up in (or is saved to) the
    /// other. `connect(client:)` stops and restarts the stream around this.
    func adopt(_ client: APIClient) {
        stopPlayback()
        for task in [studioDataTask, queueRefreshTask, bookReloadTask] { task?.cancel() }
        studioDataTask = nil
        queueRefreshTask = nil
        bookReloadTask = nil
        pendingBookReloads = []
        // A new key for the same Studio: what was typed for its books is as good as before.
        let isSameStudio = ConnectionSettings.normalizedAddress(client.baseURL.absoluteString)
            == ConnectionSettings.normalizedAddress(self.client.baseURL.absoluteString)
        self.client = client

        status = nil
        prefs = nil
        voices = []
        voiceLibrary = nil
        voiceLibraryProblem = nil
        voicesPage = VoicesPageState()
        voicesPage.dismissedJobs = DismissedJobs.load(libraryDefaults, at: client.baseURL)
        choosingLiveVoice = nil
        voiceRefreshTask?.cancel()
        voiceRefreshTask = nil
        palette = nil
        alert = nil
        connectionProblem = nil
        serviceFailure = nil

        books = []
        covers = [:]
        sectionTexts = [:]
        selectedBookID = nil
        selectedSectionID = nil
        libraryLoaded = false
        if page == .book { page = .home }

        takes = [:]
        selectedTakeID = nil
        passages = [:]
        comparison = TakeComparison()
        if !isSameStudio {
            tuneDrafts = [:]   // their voices and takes may exist only there
            bookStyles = [:]
            customStyles = [:]
        }
        styleEdit = nil
        jobsLoaded = false
        failedReads = [:]
        prefsFailed = false
        takesToRetry = []
        jobsToRetry = false
        paletteToRetry = false
        voicesToRetry = false
        deletedJobs = []
        takesRetryTask?.cancel()
        takesRetryTask = nil
        renderSelections = [:]
        renderPages = [:]
        renderChoosing = []
        startingRenders = []
        chapterSearches = [:]
        openQueueSettings = []

        jobs = [:]
        queue = nil
        queueSupported = true
        libraryInfo = nil
        libraryFetchedAt = nil
        librarySavedForOffline = nil
        librarySelection = []
        libraryCollection = .all   // its tags (or "Downloaded") may not be the new one's
        libraryQuery = LibraryCollection.all.query(base: libraryQuery)
        importSteps = [:]
        tagSheet = nil
        queueSheetBookIDs = nil
        deletingBookIDs = nil
        browsing = nil

        readings = [:]
        (readingProblems, sectionProblems) = ([:], [:])
        readerItem = nil
        readerRender = nil
        readerEnded = nil
        readerSelection = nil
        readerOpensAtEnd = nil
        alignAsked = []
        alignJobs = [:]
        liveAhead = [:]
        for file in audioFiles.values { try? FileManager.default.removeItem(at: file) }
        audioFiles = [:]

        connectionGeneration += 1
        connection = .connecting
        loadedStudioData = false
        statusGPU.update(nil)
        if !isPreview { gpu.setSource(Self.gpuSource(for: client, statusGPU: statusGPU)) }
        workOffline = false
        offlineShown = false
        selectionBeforeOffline = nil
        installOffline(for: client)
    }

    /// Puts in place the offline store and download manager of `client` (`offlineParts(for:)`; `init` and `adopt`). The
    /// old manager stops: its running job is cancelled and its queue stays saved for when that Studio is back. A store
    /// that a stopped manager may still be writing (the same Studio again, right away or after another) gets its new
    /// manager once every such one has let go of its files (one manager per store): held then if Work Offline is on,
    /// else resumed if the app has started.
    func installOffline(for client: APIClient) {
        if let previous = downloads {
            previous.stop()
            retiringDownloads.append(previous)
            Task {
                await previous.idle()
                retiringDownloads.removeAll { $0 === previous }
            }
        }
        let parts = offlineParts(for: client)
        offline = parts?.store
        downloads = nil
        storedChapterDownloads = [:]
        storedDownloadBadges = [:]
        chapterDownloads = [:]
        downloadBadges = [:]
        downloadsTotalBytes = 0
        guard let parts else { return }
        let writing = retiringDownloads.filter { $0.store.root == parts.store.root }
        guard !writing.isEmpty else { return use(parts.downloads) }
        let generation = connectionGeneration
        Task {
            for manager in writing { await manager.idle() }
            guard generation == connectionGeneration else { return }   // switched again meanwhile
            use(parts.downloads)
            if workOffline { parts.downloads.pause() } else if streamTask != nil { parts.downloads.resume() }
        }
    }

    private func use(_ manager: DownloadManager) {
        downloads = manager
        follow(manager)
    }

    /// Sends a request to the service connected now. Its answer (or error) is handed back only if that service is
    /// still the one connected when it comes; after a switch (`adopt`) it is dropped as a `CancellationError`, which
    /// `report` and `try?` pass over. Every request whose answer is written into the state goes through here.
    func fromService<T>(_ request: (APIClient) async throws -> T) async throws -> T {
        let generation = connectionGeneration
        let result: Result<T, any Error>
        do { result = .success(try await request(client)) } catch { result = .failure(error) }
        guard generation == connectionGeneration else { throw CancellationError() }
        return try result.get()
    }

    package func handle(_ update: StreamUpdate) {
        switch update {
        case .connection(let state):
            if case .unreachable = connection, state.isReachable {
                failedReads = [:]
                prefsFailed = false
            }
            let isBack = !connection.isReachable && state.isReachable
            connection = state
            if isBack, !offlineShown { refreshLoadedReading() }   // else `leftOffline` does
            if case .unreachable = state {
                status = nil
                connectionProblem = nil
                statusGPU.update(nil)
                forgetStudioData()        // reload books and jobs once it is back
            }
            if isOffline, !offlineShown {
                enterOffline()            // a remote app without its Studio: the stored books
            } else if offlineShown, !isOffline, state.isReachable {
                leftOffline()
            } else if state.isReachable, !isOffline, isRemote {
                Task { await flushPending() }   // changes an earlier run left queued (nothing to do when none)
                downloads?.retryStalled()       // a download a lost request stopped while the app stayed online
            }
        case .problem(let message):
            if isRemote, message == ConnectionCopy.studioStopped { connectionProblem = message }   // still away: offline goes on
            if !connection.isReachable { handle(.connection(.polling)) }  // it answered
            connectionProblem = message
            clearServiceFailure()
            if isOffline {
                status = nil
                statusGPU.update(nil)
                if !offlineShown { enterOffline() }   // the Studio is awake, its service stopped
            } else if alert != message {
                alert = message
            }
        case .event(.status(let s)):
            if case .unreachable = connection { handle(.connection(.polling)) }   // it answered
            if !isOffline { downloads?.retryStalled() }   // the stream may stay up while one download request failed
            if let old = status, s.service.uptimeS + 1 < old.service.uptimeS { forgetStudioData() }  // restarted
            status = s
            connectionProblem = nil
            if offlineShown, !isOffline { leftOffline() }   // its service runs again
            clearServiceFailure()
            statusGPU.update(s.gpuPercent)
            if let job = s.job { merge(job) }
            retryTakes()
            let retries = jobsToRetry || prefs == nil || paletteToRetry || voicesToRetry
            if !s.isLegacy && (!loadedStudioData || retries) && studioDataTask == nil && !isOffline {
                // Retried on every status until it succeeds (the service may still be starting). With the library
                // read, only what is missing is asked for again.
                studioDataTask = Task {
                    let losses = studioDataLosses
                    if loadedStudioData {
                        if jobsToRetry || prefs == nil { await loadJobsAndPrefs() }
                        if paletteToRetry { await loadPalette() }
                        if voicesToRetry { await loadVoiceMenus() }
                    } else if await loadStudioData(), losses == studioDataLosses, !Task.isCancelled {
                        loadedStudioData = true   // a connection lost on the way may have cost the palette or the voices
                    }
                    guard !Task.isCancelled else { return }   // `adopt` moved on to another service
                    studioDataTask = nil
                }
            }
        case .event(.job(let job)):
            merge(job)
        }
    }

    /// Everything is read again with the next status, whatever a load under way brings.
    private func forgetStudioData() {
        loadedStudioData = false
        studioDataLosses += 1
    }

    public func merge(_ job: JobSummary) {
        guard !deletedJobs.contains(job.id) else { return }
        let previous = jobs[job.id]
        jobs[job.id] = job
        if status?.job?.id == job.id { status?.job = job }
        if let previous, previous.status != job.status, !job.status.isActive, job.status != .unknown {
            let generation = connectionGeneration
            Task { if generation == connectionGeneration { await jobFinished(job) } }
        }
        if job.kind == .render, let bookID = job.bookId {
            // Chapters it just finished: the Read page can play them now.
            let before = Set(previous?.chapters.filter { $0.status == .done }.map(\.sectionId) ?? [])
            let done = job.chapters.filter { $0.status == .done && !before.contains($0.sectionId) }.map(\.sectionId)
            if previous != nil, !done.isEmpty { refreshReadings(bookID: bookID, sectionIDs: done) }
        }
        if job.kind == .voices { voicesJobChanged(job, from: previous) }
        guard job.isQueueKind else { return }
        // A new render, one that started, stopped or finished, or a chapter done: the queue and
        // the book's chapter states change.
        let finishedChapters = { (j: JobSummary?) in j?.chapters.filter { $0.status == .done }.count ?? 0 }
        if previous == nil || previous?.status != job.status || previous?.pauseReason != job.pauseReason
            || finishedChapters(job) > finishedChapters(previous) {
            scheduleQueueRefresh()
            if let bookID = job.bookId, job.kind == .render { scheduleBookReload(bookID) }
            settleLanding()
        }
    }

    private func jobFinished(_ job: JobSummary) async {
        guard let bookID = job.bookId else { return }
        alignFinished(job, bookID: bookID)
        switch job.kind {
        case .take:
            await loadTakes(bookID: bookID)
            // Shown when it reads the passage still chosen (you may have picked another meanwhile).
            if job.status == .done, let take = takes(for: bookID).first(where: { $0.id == job.takeId }),
               passages[bookID].map({ $0.key == take.passage.key }) ?? true {
                selectTake(take)
            }
            if job.status == .failed { alert = job.message ?? "The take failed." }
        case .render:
            await reloadBook(id: bookID)  // its rendered chapters (the selection you may be editing stays)
            if job.status == .failed { alert = job.message ?? "The render failed." }
        default:
            break
        }
    }

    /// Books, palette, voices, Studio settings and jobs (once the Studio API answers). Returns
    /// whether the library loaded (otherwise the next status reads it all again).
    @discardableResult
    public func loadStudioData() async -> Bool {
        let generation = connectionGeneration
        async let booksTask: Bool = refreshBooks()
        async let paletteTask: Void = loadPalette()
        async let voicesTask: Void = loadVoiceMenus()
        async let jobsTask: Void = loadJobsAndPrefs()
        Task { await loadVoiceLibrary() }   // on its own: nothing here waits for it
        let loaded = await booksTask
        _ = await (paletteTask, voicesTask, jobsTask)
        // Another service now (`adopt`): answers from the old one are dropped.
        guard generation == connectionGeneration else { return false }
        await refreshQueue()
        guard generation == connectionGeneration else { return false }
        settleLanding()
        if loaded { awaitingLanding = false }
        return loaded
    }

    private func loadPalette() async {
        guard let retry = await read({ try await $0.palette() }, store: { palette = $0 }) else { return }
        paletteToRetry = retry
    }

    /// `voices`, for the menus. A failed read leaves what is there. Of reads that overlap (a voice kept or renamed meanwhile)
    /// the last one asked for counts.
    func loadVoiceMenus() async {
        menuReads.asked += 1
        let asked = menuReads.asked
        guard let retry = await read({ try await $0.voices() }, store: {
            guard asked > menuReads.shown else { return }
            menuReads.shown = asked
            voices = $0
        }) else { return }
        if asked == menuReads.asked { voicesToRetry = retry }
    }

    /// Whether what couldn't be read is to be read again with the next status, without a word: not from a service that
    /// doesn't have it (404). nil: its answer no longer counts.
    private func read<T>(_ request: (APIClient) async throws -> T, store: (T) -> Void) async -> Bool? {
        do {
            store(try await fromService(request))
            return false
        } catch is CancellationError {
            return nil
        } catch APIClientError.http(404, _) {
            return false
        } catch {
            return Task.isCancelled ? nil : true
        }
    }

    /// The jobs and the Studio settings, stored as soon as they arrive (the library takes longer): a book's style
    /// is worked out from them. The settings go in first, so the default voice is there when the jobs count as read.
    private func loadJobsAndPrefs() async {
        let generation = connectionGeneration
        let known = savedChanges.count
        async let prefsTask = try? client.prefs()
        async let jobsTask = client.jobs()
        let prefsRead = await prefsTask
        guard generation == connectionGeneration else { return }
        if let p = prefsRead { takePrefs(p, knowing: known) }
        if !Task.isCancelled { prefsFailed = prefs == nil }
        do {
            let list = try await jobsTask
            guard generation == connectionGeneration else { return }
            // The list wins over what was kept from before a reconnect (jobs may have finished, been
            // cancelled or re-saved while the app wasn't listening).
            for job in list where !deletedJobs.contains(job.id) { jobs[job.id] = job }
            keepDismissals(for: list)
            jobsLoaded = true
            failedReads[.jobs] = nil
            jobsToRetry = false
        } catch {
            guard generation == connectionGeneration, !Task.isCancelled else { return }
            jobsToRetry = true
            await reportRead(error, of: .jobs)
        }
    }

    /// A read that goes on being retried says what is wrong once, and again when it is something else. An unreachable
    /// service is always passed on, unless it was this answer alone that got lost: then the library isn't read again, only
    /// this list, with the next status.
    private func reportRead(_ error: any Error, of read: StyleRead) async {
        let why = message(error)
        let isNew = failedReads.updateValue(why, forKey: read) != why
        if case APIClientError.unreachable? = error as? APIClientError {
            if await !answersStatus() { report(error) }
        } else if isNew {
            report(error)
        }
    }

    /// Asks for the status, to see whether the service is there. An answer with an error is one; so is a switch to another.
    private func answersStatus() async -> Bool {
        do { _ = try await fromService { try await $0.status() } } catch APIClientError.unreachable { return false } catch {}
        return true
    }

    public func refreshStatus() async {
        do {
            let s = try await fromService { try await $0.status() }
            handle(.event(.status(s)))
            if !connection.isReachable { connection = .polling }
        } catch {
            report(error)
        }
    }

    // MARK: - Derived

    public var selectedBook: Book? { books.first { $0.id == selectedBookID } }

    public var serviceUp: Bool { connection.isReachable && status?.service.up == true }

    /// The service answers as it should. One from before the Studio, or that refuses its status, needs a restart.
    private var isServing: Bool { status?.service.up == true && connectionProblem == nil && status?.isLegacy == false }

    /// The service answered, be it with an error or as one from before the Studio.
    private func clearServiceFailure() {
        if isServing || serviceFailure == ConnectionCopy.stillNotAnswering { serviceFailure = nil }
    }

    /// The job the menu bar, the panel and Home show (`CurrentJob`).
    public var currentJob: JobSummary? { CurrentJob.pick(reported: status?.job, jobs: jobs) }

    public func takes(for bookID: String?) -> [Take] {
        guard let bookID else { return [] }
        return takes[bookID] ?? []
    }

    public var selectedTake: Take? {
        takes(for: selectedBookID).first { $0.id == selectedTakeID }
    }

    /// The take the Tune text shows: the selected one when it reads the current passage, else
    /// the newest take of the current passage; nil when that passage has no takes yet.
    public func shownTake(bookID: String) -> Take? {
        let all = takes(for: bookID)
        guard let key = passages[bookID]?.key else {
            return all.first { $0.id == selectedTakeID } ?? all.first(where: \.isPlayable)
        }
        if let selected = all.first(where: { $0.id == selectedTakeID }), selected.passage.key == key { return selected }
        let ofPassage = all.filter { $0.passage.key == key }
        return ofPassage.first(where: \.isPlayable) ?? ofPassage.first
    }

    /// The takes on the A and B sides, when both are listed and playable.
    public func comparedTakes(bookID: String?) -> (a: Take, b: Take)? {
        let all = takes(for: bookID)
        guard let a = all.first(where: { $0.id == comparison.a && $0.isPlayable }),
              let b = all.first(where: { $0.id == comparison.b && $0.isPlayable }) else { return nil }
        return (a, b)
    }

    public func activeTakeJob(bookID: String?) -> JobSummary? {
        jobs.values.filter { $0.kind == .take && $0.bookId == bookID && $0.status.isActive }
            .max { $0.createdAt < $1.createdAt }
    }

    /// The book's running render (one under way before one stopped by "Pause Queue", one you
    /// paused, then one queued behind them), else its most recent one.
    public func renderJob(bookID: String?) -> JobSummary? {
        let renders = jobs.values.filter { $0.kind == .render && $0.bookId == bookID }
        func underWay(_ j: JobSummary) -> Int {
            if j.isUnderWay { return 3 }
            if j.pauseReason == .held { return 2 }
            return j.isPausedByUser ? 1 : 0
        }
        return renders.filter { $0.status.isActive }.max { (underWay($0), $0.createdAt) < (underWay($1), $1.createdAt) }
            ?? renders.max { $0.createdAt < $1.createdAt }
    }

    public func book(id: String?) -> Book? { books.first { $0.id == id } }

    public var nextTakeNumber: Int { (takes(for: selectedBookID).map(\.number).max() ?? 0) + 1 }

    /// The number of the take a job is generating (the service lists it while it runs).
    public func takeNumber(for job: JobSummary) -> Int {
        takes(for: job.bookId).first { $0.id == job.takeId }?.number ?? nextTakeNumber
    }

    /// The take a job is generating, if the service already lists it.
    public func take(for job: JobSummary) -> Take? {
        takes(for: job.bookId).first { $0.id == job.takeId }
    }

    // MARK: - Library

    /// Offline, the stored books (`enterOffline`).
    @discardableResult
    public func refreshBooks() async -> Bool {
        if isOffline {
            if let offline { showStoredLibrary(offline) }
            return true
        }
        let generation = connectionGeneration
        do {
            let fresh = try await fromService { try await $0.books() }
            guard !isOffline else { return false }   // gone offline meanwhile: the stored books stay
            books = fresh
            libraryLoaded = true
            await refreshLibrary()
            guard generation == connectionGeneration else { return false }
            if let before = selectionBeforeOffline {   // the book you had before going offline, if you kept the one shown
                selectionBeforeOffline = nil
                if selectedBookID == before.shown, book(id: before.book) != nil { selectedBookID = before.book }
            }
            if selectedBookID == nil || book(id: selectedBookID) == nil { selectedBookID = books.first?.id }
            for b in books where b.hasCover && covers[b.id] == nil { Task { await loadCover(bookID: b.id) } }
            refreshDownloadState()   // stale chapters are known now
            if let id = selectedBookID { await selectBook(id) }
            return true
        } catch {
            report(error)
            return false
        }
    }

    public func goHome() { go(.home) }
    public func goRendering() { go(.rendering) }
    public func goVoices() {
        startVoicesPage()
        go(.voices)
    }
    public func goLibrary() { go(.library) }

    private func go(_ page: StudioPage) {
        awaitingLanding = false
        self.page = page
    }

    /// The Studio window opened: Rendering while a render runs or waits, else Home. When the jobs
    /// aren't known yet, it switches to Rendering once they arrive (unless you moved on).
    public func openLandingPage() {
        page = StudioLanding.opensOnRendering(jobs: Array(jobs.values), queue: queue) ? .rendering : .home
        awaitingLanding = page == .home && !loadedStudioData
    }

    /// The Studio window opened: at what is playing when that was asked for, else on its landing page.
    public func studioOpened() {
        studioIsOpen = true
        if opensAtPlaying { opensAtPlaying = false } else { openLandingPage() }
    }

    public func studioClosed() {
        studioIsOpen = false
        openQueueSettings = []
        styleEdit = nil
    }

    /// The menu bar panel's now-playing row: the Studio at what is playing. `openWindow` brings the window up.
    public func showPlayingInStudio(_ openWindow: () -> Void) async {
        opensAtPlaying = !studioIsOpen   // first: the window may appear before `openWindow` returns
        openWindow()
        await returnToPlaying()
    }

    private func settleLanding() {
        guard awaitingLanding, page == .home,
              StudioLanding.opensOnRendering(jobs: Array(jobs.values), queue: queue) else { return }
        page = .rendering
        awaitingLanding = false
    }

    /// Opens a book on a tab (Home, the sidebar, the Go menu); nil keeps the current tab.
    public func open(bookID: String, tab: StudioTab? = nil) async {
        go(.book)
        if let tab { self.tab = tab }
        markOpened(bookID: bookID)
        await selectBook(bookID)
    }

    // MARK: - Library items: reading status, tags, Apple Books

    /// Every library item, with reading status and tags. A service from before Apple Books discovery has no
    /// `/studio/library`: then `libraryInfo` stays nil and the Library shows the books alone. Once a book is stored for
    /// offline the library is saved with it; offline that saved copy is read, with only the stored books in it.
    public func refreshLibrary() async {
        guard !isPreview else { return }
        if isOffline {
            if let offline { libraryInfo = storedLibraryInfo(offline) }
            return
        }
        if let info = try? await fromService({ try await $0.library() }) {
            if let offline, !offline.bookIDs().isEmpty, info != librarySavedForOffline {
                do {
                    try offline.saveLibrary(info)
                    librarySavedForOffline = info
                } catch {
                    Self.offlineLog.error("the library wasn't saved for offline: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
            guard !isOffline else { return }       // gone offline meanwhile: the stored library stays
            if info != libraryInfo { libraryInfo = info }   // an unchanged answer redraws nothing
            libraryFetchedAt = Date().timeIntervalSince1970
        }
    }

    /// Fetches the library again when the copy here is older than `maxAge` seconds (the Library page asks while
    /// it shows, so books added to Apple Books appear without a relaunch).
    public func refreshLibraryIfStale(maxAge: Double) async {
        if let at = libraryFetchedAt, Date().timeIntervalSince1970 - at < maxAge { return }
        await refreshLibrary()
    }

    // MARK: - Library page: collections, what shows, the selection

    /// The Library's rows for `query`: offline, or with the "Downloaded" filter, only the stored books.
    public func libraryRows(query: LibraryQuery) -> [LibraryRow] {
        let stored = Set(downloadBadges.keys)
        return LibraryModel.rows(items: libraryInfo?.items ?? [], books: books, jobs: Array(jobs.values),
                                 queue: liveQueue, takes: takes, query: query,
                                 downloaded: isOffline || query.downloaded ? stored : nil)
    }

    /// What the Library lists: the collection, narrowed by the search (the grid leaves out a collapsed shelf:
    /// `libraryView.shown`).
    public var libraryRows: [LibraryRow] { libraryRows(query: libraryQuery) }

    /// How many items the collection holds before the search narrows it (the header's "3 of 12").
    public var libraryCollectionTotal: Int {
        var query = libraryQuery
        query.search = ""
        return libraryRows(query: query).count
    }

    /// The sidebar's collections: the fixed ones (offline, none made of render states), "Downloaded" when the app is
    /// remote, then the owner's tags.
    public var libraryCollections: [LibraryCollection] {
        LibraryCollection.list(tags: libraryInfo?.tags ?? [], remote: isRemote, offline: isOffline)
    }

    /// The sidebar's counts: what the Library lists for each collection before a search narrows it (the header's
    /// total); offline, only the stored books.
    public var libraryCollectionCounts: [LibraryCollection: Int] {
        var base = libraryQuery
        base.search = ""
        return LibraryCollection.counts(of: libraryCollections, rows: libraryRows(query: LibraryQuery()), query: base,
                                        downloaded: Set(downloadBadges.keys))
    }

    /// Opens the Library on a sidebar collection, keeping the search and the sort. Selected items the collection
    /// hides leave the selection.
    public func selectCollection(_ collection: LibraryCollection) {
        showCollection(collection)
        goLibrary()
    }

    /// The collection the Library shows, without opening the page.
    func showCollection(_ collection: LibraryCollection) {
        libraryCollection = collection
        libraryQuery = collection.query(base: libraryQuery)
    }

    /// "Show All Books" (when nothing matches): every item, the search cleared; the sort and grouping stay.
    public func showAllLibraryBooks() {
        libraryQuery.search = ""
        selectCollection(.all)
    }

    /// From now on the Library's view settings change in memory only: a snapshot run (`--snapshot`) switches the view to
    /// draw each one, and must not overwrite the one you chose.
    public func keepLibraryViewInMemory() {
        libraryDefaults = nil
    }

    /// The cover-size slider's drag began or ended: each width shows as it changes, and the settings are saved once,
    /// when the drag ends (not at every step).
    public func libraryCoverSizeEditing(_ editing: Bool) {
        coverSizeEditing = editing
        guard !editing, libraryViewUnsaved else { return }
        libraryViewUnsaved = false
        libraryView.save(libraryDefaults)
    }

    /// Drops selected items the Library no longer shows (another collection or search, the other view, the Apple
    /// Books shelf collapsed), so no action reaches a hidden book.
    func pruneLibrarySelection() {
        guard !librarySelection.isEmpty else { return }
        let kept = LibraryGridSelection.pruned(librarySelection, shown: libraryView.shown(libraryRows))
        if kept != librarySelection { librarySelection = kept }
    }

    /// The library item of a book in the Studio.
    public func libraryItem(bookID: String) -> LibraryItem? {
        libraryInfo?.items.first { !$0.isListed && ($0.bookId ?? $0.key) == bookID }
    }

    /// Puts items the service answered with into the list (by key).
    func applyLibraryItems(_ changed: [LibraryItem]) {
        guard var info = libraryInfo else { return }
        for item in changed {
            if let i = info.items.firstIndex(where: { $0.key == item.key }) { info.items[i] = item } else { info.items.append(item) }
        }
        info.tags = Self.tags(of: info.items)
        libraryInfo = info
    }

    /// The tags these items carry, each once (case aside), sorted.
    static func tags(of items: [LibraryItem]) -> [String] {
        var tags: [String] = []
        for tag in items.flatMap(\.tags) where !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            tags.append(tag)
        }
        return tags.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Stamps "last opened" (Library › Recently Opened); quietly, as it is only bookkeeping.
    private func markOpened(bookID: String) {
        guard libraryInfo != nil, !isPreview, !isOffline else { return }
        Task {
            if let item = try? await fromService({ try await $0.markOpened(bookID) }) { applyLibraryItems([item]) }
        }
    }

    /// The only automatic status change: playback starting in the Read tab moves a book with no status, or To
    /// read, to Reading.
    public func markPlaybackStarted(bookID: String) async {
        guard libraryInfo != nil else { return }
        guard let next = LibraryModel.statusOnPlay(libraryItem(bookID: bookID)?.status) else { return }
        await setReadingStatus(next, keys: [bookID])   // offline it is queued like any other change
    }

    /// The library items with these keys (books and listed books).
    public func libraryItems(keys: [String]) -> [LibraryItem] {
        let byKey = Dictionary((libraryInfo?.items ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        return keys.compactMap { key in byKey[key] ?? book(id: key).map(LibraryItem.init(book:)) }
    }

    /// Sets (nil: clears) the reading status of one item, or of several in one request.
    public func setReadingStatus(_ status: ReadingStatus?, keys: [String]) async {
        guard !keys.isEmpty else { return }
        if isPreview { return previewChange(keys) { $0.status = status } }
        if isOffline { return recordOffline(keys) { item in
            item.status = status
            return PendingChange(key: item.key, setsStatus: true, status: status, tags: nil, changedAt: 0)
        } }
        do {
            if keys.count == 1 {
                applyLibraryItems([try await fromService { try await $0.setStatus(keys[0], status) }])
            } else {
                applyLibraryItems(try await fromService { try await $0.batchLibrary(keys: keys, status: .some(status), addTags: [], removeTags: []) })
            }
        } catch {
            report(error)
        }
    }

    /// The Tags menu's checkmark: a tag every item has comes off them all; otherwise it goes on them all.
    public func toggleTag(_ tag: String, keys: [String]) async {
        let all = LibraryModel.tagState(tag, in: libraryItems(keys: keys)) == .everyItem
        await changeTags(add: all ? [] : [tag], remove: all ? [tag] : [], keys: keys)
    }

    public func changeTags(add: [String], remove: [String], keys: [String]) async {
        guard !keys.isEmpty, !(add.isEmpty && remove.isEmpty) else { return }
        if isPreview {
            return previewChange(keys) { item in
                item.tags.removeAll { t in remove.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }
                for tag in add where !item.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { item.tags.append(tag) }
            }
        }
        if isOffline { return recordOffline(keys) { item in
            item.tags.removeAll { t in remove.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }
            for tag in add where !item.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { item.tags.append(tag) }
            return PendingChange(key: item.key, setsStatus: false, status: nil, tags: item.tags, changedAt: 0)
        } }
        do {
            applyLibraryItems(try await fromService { try await $0.batchLibrary(keys: keys, status: .none, addTags: add, removeTags: remove) })
        } catch {
            report(error)
        }
    }

    public func renameTag(from old: String, to new: String) async {
        do {
            _ = try await fromService { try await $0.renameTag(from: old, to: new) }
            await refreshLibrary()
        } catch {
            report(error)
        }
    }

    public func deleteTag(_ name: String) async {
        do {
            _ = try await fromService { try await $0.deleteTag(name) }
            await refreshLibrary()
        } catch {
            report(error)
        }
    }

    /// Remove for listed books: hidden from the library (Apple Books keeps them; Settings › Library › Show again).
    public func removeListed(keys: [String]) async {
        for key in keys {
            do { try await fromService { try await $0.removeDiscovered(key) } } catch { report(error) }
            librarySelection.remove(key)
        }
        await refreshLibrary()
    }

    /// Settings › Library: Show again. Returns why it didn't work, for its row.
    public func showRemovedListed() async -> String? {
        do {
            _ = try await fromService { try await $0.unhideDiscovered() }
            await refreshLibrary()
            return nil
        } catch {
            return rowMessage(error)
        }
    }

    /// Settings › Library: Scan now. Returns why it didn't work, for its row.
    public func scanAppleBooks() async -> String? {
        do {
            try await fromService { try await $0.scanAppleBooks() }
            await refreshLibrary()
            return nil
        } catch {
            return rowMessage(error)
        }
    }

    /// Opens a library item on a tab (nil: where its book would open), importing a listed book first.
    public func openItem(_ item: LibraryItem, tab: StudioTab? = nil) async {
        guard let id = await ensureImported(item) else { return }
        await open(bookID: id, tab: tab ?? book(id: id)?.suggestedTab)
    }

    /// A listed book's cover, read by the service from Apple Books (rows ask as they appear).
    public func loadLibraryCover(_ item: LibraryItem) async {
        guard item.isListed, item.hasCover, covers[item.key] == nil, !isPreview,
              let data = try? await fromService({ try await $0.discoveredCoverData(item.key) }), let image = NSImage(data: data)
        else { return }
        covers[item.key] = image
    }

    private func previewChange(_ keys: [String], _ change: (inout LibraryItem) -> Void) {
        applyLibraryItems(libraryItems(keys: keys).map { var item = $0; change(&item); return item })
    }

    /// The book id of a library item, importing a listed Apple Books book first (every way of opening one comes
    /// through here). nil when it couldn't be opened (the reason is in `importSteps` and the banner).
    public func ensureImported(_ item: LibraryItem) async -> String? {
        if !item.isListed { return item.bookId ?? item.key }
        if let step = importSteps[item.key], step == .preparing || step == .downloading { return nil }  // already opening
        let client = self.client
        let folder = prefs?.appleBooksDir ?? StudioPrefs.defaultAppleBooksDir
        let remote = isRemote
        let generation = connectionGeneration
        let requestLocal = requestLocalICloudDownload
        let importer = DiscoveredImporter(
            importEntry: { key in try await client.importDiscovered(key) },
            requestDownload: { item in
                // Remotely the book is in the Studio's iCloud: the Studio asks for it (this Mac's folder isn't it).
                if remote { _ = try await client.requestDiscoveredDownload(item.key) }
                else { try requestLocal(folder, item.name ?? item.title) }
            },
            refresh: { try await client.scanAppleBooks(); return try await client.library().items },
            sleep: { [weak self] seconds in
                try await Task.sleep(for: .seconds(seconds))
                // Another service now: stop waiting on the old one's scans.
                if await self?.connectionGeneration != generation { throw CancellationError() }
            },
            interval: importPollInterval, remote: remote)
        let key = item.key
        importSteps[key] = item.availability == .inIcloud ? .downloading : .preparing
        let result = await importer.run(item) { step in
            await MainActor.run { if generation == self.connectionGeneration { self.importSteps[key] = step } }
        }
        guard generation == connectionGeneration else { return nil }   // another service now: its library is another
        switch result {
        case .success(let book):
            importSteps[key] = nil
            replace(book)
            librarySelection.remove(key)
            if book.hasCover && covers[book.id] == nil { await loadCover(bookID: book.id) }
            await refreshLibrary()
            return generation == connectionGeneration ? book.id : nil   // not opened on another service
        case .failure(let failure):
            importSteps[key] = .failed(failure.message)
            alert = failure.message
            return nil
        }
    }

    /// The Go menu's ⌘1–4: that tab of the book open now (from another page: the one used last).
    public func open(tab: StudioTab) {
        guard let id = page != .book ? (HomeModel.recentBook(books: books, takes: takes, jobs: Array(jobs.values))?.id ?? selectedBookID)
                                     : selectedBookID else { return }
        Task { await open(bookID: id, tab: tab) }
    }

    /// Home's take rows: the take's book on Tune, the take shown.
    public func open(take: Take) async {
        await open(bookID: take.bookId, tab: .tune)
        if let fresh = takes(for: take.bookId).first(where: { $0.id == take.id }) { selectTake(fresh) } else { selectTake(take) }
    }

    public func selectBook(_ id: String?) async {
        selectedBookID = id
        guard let id else { return }
        let generation = connectionGeneration
        if selectedTakeID.map({ tid in takes(for: id).contains { $0.id == tid } }) != true { selectedTakeID = nil }
        guard !isOffline else { return }   // the stored book as it is; its takes and passages need the Studio
        async let detail: Void = reloadBook(id: id)
        async let takesLoad: Void = loadTakes(bookID: id)
        _ = await (detail, takesLoad)
        if passages[id] == nil, generation == connectionGeneration {
            if let take = selectedTake ?? takes(for: id).first {
                passages[id] = take.passage
            } else if let suggestion = try? await fromService({ try await $0.passages(bookID: id, mode: .suggest) }).first {
                passages[id] = suggestion
            }
        }
    }

    public func reloadBook(id: String) async {
        do {
            replace(try await fromService { try await $0.book(id: id) })
            if offline?.manifest(bookID: id) != nil { refreshDownloadState(bookID: id) }   // its renders may have changed
        } catch {
            report(error)
        }
    }

    private func replace(_ book: Book) {
        if let i = books.firstIndex(where: { $0.id == book.id }) { books[i] = book } else { books.append(book) }
    }

    /// Offline, from the store.
    public func loadCover(bookID: String) async {
        if isOffline {
            if let image = offline?.cover(bookID: bookID).flatMap(NSImage.init(data:)) { covers[bookID] = image }
            return
        }
        guard let data = try? await fromService({ try await $0.coverData(bookID: bookID) }), let image = NSImage(data: data)
        else { return }
        covers[bookID] = image
    }

    /// A sheet or a question is open over the Studio's pages: what ends on its own meanwhile leaves the page behind it as it is.
    private var showsSheet: Bool {
        styleEdit != nil || queueSheetBookIDs != nil || tagSheet != nil || browsing != nil || deletingBookIDs != nil
            || voicesPage.sheet != nil
    }

    /// Imports a book and shows it, unless a sheet is open.
    public func importBook(at url: URL) async {
        let ext = url.pathExtension.lowercased()
        guard ext == "epub" || ext == "pdf" else {
            alert = "Only EPUB and PDF files can be imported."
            return
        }
        runningImports += 1
        defer { runningImports -= 1 }
        let generation = connectionGeneration
        do {
            // From another Mac the Studio can't read this Mac's files: the book is sent instead.
            let book = isRemote ? try await uploadBook(at: url) : try await client.importBook(path: url.path)
            guard generation == connectionGeneration else { return }   // another service now
            replace(book)
            if book.hasCover { await loadCover(bookID: book.id) }
            guard generation == connectionGeneration, !showsSheet else { return }
            await open(bookID: book.id, tab: .chapters)
        } catch {
            report(error)
        }
    }

    /// Imports books one after another, into the Studio they were chosen for.
    func importBooks(at urls: [URL]) async {
        let generation = connectionGeneration
        for url in urls where generation == connectionGeneration { await importBook(at: url) }
    }

    public func deleteBook(_ id: String) async {
        do {
            try await fromService { try await $0.deleteBook(id: id) }
            // Its audio goes, loading or loaded (before its takes go: they say whose a take is).
            let loaded = player.item?.chapter?.bookID == id || takes(for: id).contains { $0.id == player.takeID }
            if pendingPlayback?.bookID == id { supersedePlayback() }
            if loaded { unloadPlayer() }
            books.removeAll { $0.id == id }
            takes[id] = nil
            renderSelections[id] = nil
            renderChoosing.remove(id)
            renderPages[id] = nil
            chapterSearches[id] = nil
            tuneDrafts[id] = nil
            bookStyles[id] = nil
            customStyles[id] = nil
            if styleEdit?.bookID == id { styleEdit = nil }
            failedReads[.takes(id)] = nil
            takesToRetry.remove(id)
            deletedJobs.formUnion(jobs.values.filter { $0.bookId == id }.map(\.id))
            deletedJobs.formUnion(queue?.jobs.filter { $0.job.bookId == id }.map(\.id) ?? [])
            // A book's id is its file's hash: its renders must not give the same file its old style back.
            jobs = jobs.filter { $0.value.bookId != id }
            readerMemory.forget(bookID: id)
            readerPlaces[id] = nil
            librarySelection.remove(id)
            if selectedBookID == id {
                selectedBookID = books.first?.id
                if page == .book { page = .home }
            }
            scheduleQueueRefresh()  // its renders are gone
        } catch {
            report(error)
        }
    }

    /// Deletes books one after another (after you confirmed). Another Studio connected meanwhile may have the same files.
    public func deleteBooks(_ ids: [String]) async {
        let generation = connectionGeneration
        for id in ids where generation == connectionGeneration { await deleteBook(id) }
    }

    /// "Add to Render Queue…" for these books: loads their takes (for the style) and shows the sheet.
    public func requestQueue(bookIDs: [String]) {
        guard !bookIDs.isEmpty else { return }
        queueSheetBookIDs = bookIDs
        guard !isPreview else { return }
        let generation = connectionGeneration
        Task { for id in bookIDs where generation == connectionGeneration && takes[id] == nil { await loadTakes(bookID: id) } }
    }

    /// "Delete…" for these books: shows the confirmation.
    public func requestDelete(bookIDs: [String]) {
        guard !bookIDs.isEmpty else { return }
        deletingBookIDs = bookIDs
    }

    public func setIncluded(_ section: BookSection, _ include: Bool) async {
        guard let bookID = selectedBookID, let bi = books.firstIndex(where: { $0.id == bookID }),
              let si = books[bi].sections.firstIndex(where: { $0.id == section.id }) else { return }
        books[bi].sections[si].include = include  // optimistic
        do {
            replace(try await fromService { try await $0.setIncluded(bookID: bookID, [section.id: include]) })
        } catch {
            // Found again: the list may have changed meanwhile (or be another service's after a switch).
            if let bi = books.firstIndex(where: { $0.id == bookID }),
               let si = books[bi].sections.firstIndex(where: { $0.id == section.id }) {
                books[bi].sections[si].include = !include
            }
            report(error)
        }
    }

    public func sectionText(bookID: String, sectionID: String) -> SectionText? {
        sectionTexts["\(bookID)/\(sectionID)"]
    }

    /// Offline, from the store.
    public func loadSection(bookID: String, sectionID: String) async {
        guard !isPreview, sectionText(bookID: bookID, sectionID: sectionID) == nil else { return }
        if isOffline {
            if let text = offline?.sectionText(bookID: bookID, sectionID: sectionID) { sectionTexts["\(bookID)/\(sectionID)"] = text }
            return
        }
        let key = Self.readingKey(bookID, sectionID)
        if sectionProblems[key] != nil { sectionProblems[key] = nil }
        do {
            sectionTexts[key] = try await fromService { try await $0.section(bookID: bookID, sectionID: sectionID) }
        } catch {
            report(error)
            if !(error is CancellationError) { sectionProblems[key] = message(error) }
        }
    }

    /// Every included chapter's text, for the passage picker's search over the whole book (all 21
    /// chapters of The Yosemite come in ~40 ms: bench/picker_search.py). Stops at the first error.
    public func loadIncludedSections(bookID: String) async {
        guard !isPreview, let book = book(id: bookID) else { return }
        for section in book.includedSections where sectionText(bookID: bookID, sectionID: section.id) == nil {
            do {
                sectionTexts["\(bookID)/\(section.id)"] = try await fromService { try await $0.section(bookID: bookID, sectionID: section.id) }
            } catch {
                report(error)
                return
            }
        }
    }

    // MARK: - Tune

    public func loadTakes(bookID: String) async {
        do {
            let list = try await fromService { try await $0.takes(bookID: bookID) }.sorted { $0.number > $1.number }
            takes[bookID] = list
            failedReads[.takes(bookID)] = nil
            takesToRetry.remove(bookID)
            if bookID == selectedBookID {
                if selectedTakeID == nil { selectedTakeID = list.first { $0.isPlayable }?.id }
                for id in [comparison.a, comparison.b].compactMap({ $0 }) where !list.contains(where: { $0.id == id }) {
                    comparison.remove(id)
                }
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            takesToRetry.insert(bookID)
            await reportRead(error, of: .takes(bookID))
        }
    }

    /// With each status: takes that failed to read are read again, and so are the open book's if nothing has
    /// asked for them.
    private func retryTakes() {
        guard takesRetryTask == nil, !isOffline else { return }
        var ids = takesToRetry
        if page == .book, let id = selectedBookID { ids.insert(id) }
        ids = ids.filter { takes[$0] == nil && book(id: $0) != nil }
        guard !ids.isEmpty else { return }
        takesRetryTask = Task {
            for id in ids.sorted() where !Task.isCancelled { await loadTakes(bookID: id) }
            if !Task.isCancelled { takesRetryTask = nil }
        }
    }

    /// Takes of every book (Home's recent takes); books already loaded are skipped.
    public func loadAllTakes() async {
        guard !isPreview else { return }
        for book in books where takes[book.id] == nil { await loadTakes(bookID: book.id) }
    }

    /// Shows a take's text and makes its passage the one the next take reads.
    public func selectTake(_ take: Take) {
        selectedTakeID = take.id
        passages[take.bookId] = take.passage
    }

    public func surpriseMe() async {
        guard let id = selectedBookID else { return }
        do {
            if let p = try await fromService({ try await $0.passages(bookID: id, mode: .random) }).first { passages[id] = p }
        } catch {
            report(error)
        }
    }

    public func generateTake() async {
        guard let bookID = selectedBookID, let passage = passages[bookID], tuneDraftIsKnown(bookID) else { return }
        let settings = tuneDraft(bookID)
        guard hasVoice(settings) else { return }
        do {
            merge(try await fromService { try await $0.createTake(bookID: bookID, passage: passage, settings: settings) })
        } catch {
            report(error)
        }
    }

    public func setFavorite(_ take: Take, _ favorite: Bool) async {
        update(take) { $0.favorite = favorite }  // optimistic
        do {
            replace(try await fromService { try await $0.setFavorite(takeID: take.id, favorite) })
        } catch {
            update(take) { $0.favorite = take.favorite }
            report(error)
        }
    }

    /// Names a take; empty gives it back its "Take N" label.
    public func renameTake(_ take: Take, to name: String?) async {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = trimmed?.isEmpty == false ? trimmed : nil
        update(take) { $0.name = newName }  // optimistic
        do {
            replace(try await fromService { try await $0.renameTake(takeID: take.id, name: newName) })
        } catch {
            update(take) { $0.name = take.name }
            report(error)
        }
    }

    /// Removes a take and its audio (after you confirmed).
    public func deleteTake(_ take: Take) async {
        do {
            _ = try await fromService { try await $0.deleteTake(takeID: take.id) }
        } catch {
            report(error)
            return
        }
        takes[take.bookId]?.removeAll { $0.id == take.id }
        comparison.remove(take.id)
        if pendingPlayback?.item == .take(take.id) { supersedePlayback() }
        if player.takeID == take.id { unloadPlayer() }
        if selectedTakeID == take.id { selectedTakeID = nil }
        if let file = audioFiles.removeValue(forKey: take.id) { try? FileManager.default.removeItem(at: file) }
    }

    private func update(_ take: Take, _ change: (inout Take) -> Void) {
        guard let i = takes[take.bookId]?.firstIndex(where: { $0.id == take.id }) else { return }
        change(&takes[take.bookId]![i])
    }

    private func replace(_ take: Take) {
        guard let i = takes[take.bookId]?.firstIndex(where: { $0.id == take.id }) else { return }
        takes[take.bookId]?[i] = take
    }

    // MARK: - A/B

    /// Adds a take to the comparison or takes it out (`TakeComparison.toggle`).
    public func toggleCompare(_ take: Take) {
        comparison.toggle(take)
        prefetchComparison()
    }

    public func setCompare(_ take: Take, as side: ABSide) {
        comparison.set(take, as: side)
        prefetchComparison()
    }

    /// Plays side A or B at the same place in the text as the take playing now (same word when
    /// both have word timings); keeps playing or paused as it was. Over anything else the side plays from its start.
    public func switchAB(to side: ABSide) async {
        guard let target = comparison.id(for: side).flatMap(take(id:)), target.isPlayable, comparedTakeID != target.id else { return }
        let source = player.takeID.flatMap { current in takes(for: target.bookId).first { $0.id == current } }
        let sameText = source?.passage.key == target.passage.key
        let position = sameText ? source.map { ABMapping.time(in: target, from: $0, at: player.playbackTime()) } ?? 0 : 0
        let playing = pendingPlayback?.autoplay ?? player.isPlaying
        await play(take: target, at: position, autoplay: playing || source == nil || !sameText)
    }

    /// Whether ⌘B switches: one of the two compared takes is in the player, or both are in sight, on their book's Tune page.
    var canSwitchAB: Bool {
        if let now = nowPlaying, comparedPair(for: now) != nil { return true }
        return page == .book && tab == .tune && !isOffline && comparedTakes(bookID: selectedBookID) != nil
    }

    /// ⌘B: to the other side of the one playing (A when neither is).
    public func toggleABSide() async {
        let playing = comparedTakeID.flatMap { comparison.side(of: $0) }
        await switchAB(to: playing?.other ?? .a)
    }

    /// The take asked for or loaded.
    private var comparedTakeID: String? {
        if case .take(let id)? = pendingPlayback?.item { return id }
        return player.takeID
    }

    /// Downloads both compared takes so switching is instant (on this Mac: another Mac streams them).
    private func prefetchComparison() {
        guard !isPreview, !isRemote else { return }
        for id in [comparison.a, comparison.b].compactMap({ $0 }) where audioFiles[id] == nil {
            guard let take = takes(for: selectedBookID).first(where: { $0.id == id }), let path = take.audioUrl else { continue }
            Task {
                if let file = try? await fromService({ try await $0.downloadAudio(path: path) }) { audioFiles[id] = file }
            }
        }
    }

    /// Loads a take's settings into the inspector (for its book's next take).
    public func adoptSettings(of take: Take) {
        tuneDrafts[take.bookId] = take.settings
    }

    /// "Render the book with …": the book's style is this take.
    public func useForWholeBook(_ take: Take) {
        setBookStyle(BookStyle(source: .take(id: take.id), settings: take.settings), bookID: take.bookId)
        setRenderPage(.setup, bookID: take.bookId)
        tab = .render
    }

    // MARK: - Styles

    /// The book's style: what you chose, else worked out from what is loaded now. A chosen take that is gone counts
    /// as nothing chosen.
    public func bookStyle(_ bookID: String) -> BookStyle { bookStyle(bookID, initial: initialStyle(bookID)) }

    private func bookStyle(_ bookID: String, initial: BookStyle) -> BookStyle {
        guard let style = bookStyles[bookID] else { return initial }
        if case .take(let id) = style.source, !takes(for: bookID).contains(where: { $0.id == id && $0.isPlayable }) {
            return initial
        }
        return style
    }

    /// The style can be trusted: you chose it, or what it is worked out from has been read. Until then nothing
    /// renders in it and its controls are off.
    public func styleIsKnown(_ bookID: String) -> Bool {
        let initial = initialStyle(bookID)
        return isKnown(bookID, style: bookStyle(bookID, initial: initial), initial: initial)
    }

    /// The same for Tune's next take.
    public func tuneDraftIsKnown(_ bookID: String) -> Bool {
        tuneDrafts[bookID] != nil || initialIsKnown(bookID, initialStyle(bookID))
    }

    private func isKnown(_ bookID: String, style: BookStyle, initial: BookStyle) -> Bool {
        bookStyles[bookID] == style || initialIsKnown(bookID, initial)
    }

    /// The jobs have been read, and a render of the book has settings or its takes have been read too. The default
    /// style, and a render that doesn't say its voice, also need the Studio's settings (the default voice). Reads that
    /// fail leave it unknown: nothing is guessed.
    private func initialIsKnown(_ bookID: String, _ initial: BookStyle) -> Bool {
        guard jobsLoaded else { return false }
        if case .lastRender(let id) = initial.source { return prefs != nil || jobs[id]?.unsaid.contains(.voice) != true }
        return takes[bookID] != nil && (initial.source != .standard || prefs != nil)
    }

    /// All there is to a book's style, for a page that shows it.
    public func styleState(_ bookID: String) -> BookStyleState {
        let initial = initialStyle(bookID)
        let style = bookStyle(bookID, initial: initial)
        return BookStyleState(bookID: bookID, style: style, takes: takes(for: bookID),
                              isKnown: isKnown(bookID, style: style, initial: initial),
                              custom: BookStyle.customSettings(kept: customStyles[bookID], initial: initial, current: style),
                              kept: customStyles[bookID], failure: styleFailure(bookID))
    }

    /// Your own settings are also what Custom comes back to once the style is a take's.
    public func setBookStyle(_ style: BookStyle, bookID: String) {
        bookStyles[bookID] = style
        if style.source == .custom { customStyles[bookID] = style.settings }
    }

    /// What the style editor hands back. What was set under Custom is kept also when a take is used after it.
    func use(_ draft: StyleDraft, bookID: String) {
        if let typed = draft.typed { customStyles[bookID] = typed }
        if let new = draft.result(takes: takes(for: bookID)) { setBookStyle(new, bookID: bookID) }
    }

    /// Something an unknown style waits for couldn't be read.
    func styleFailure(_ bookID: String) -> StyleFailure? {
        if prefs == nil && prefsFailed { return .settings }
        return failedReads[.jobs] ?? failedReads[.takes(bookID)] == nil ? nil : .style
    }

    /// The Studio's default style, for you to choose instead of waiting for the book's. It needs the settings' voice.
    func defaultStyle(_ bookID: String) -> BookStyle? {
        prefs.map { BookStyle(source: .standard, settings: .defaults(voice: $0.defaultVoice(for: textLanguage(bookID)))) }
    }

    /// The language a book's voice should speak.
    func textLanguage(_ bookID: String?) -> VoiceLanguage { book(id: bookID)?.textLanguage ?? .english }

    /// The default style for the book's renders.
    func useDefaultStyle(_ bookID: String) {
        guard let style = defaultStyle(bookID), !styleIsKnown(bookID) else { return }
        setBookStyle(style, bookID: bookID)
    }

    /// The default style for the book's next take in Tune.
    func useDefaultTuneDraft(_ bookID: String) {
        guard let style = defaultStyle(bookID), !tuneDraftIsKnown(bookID) else { return }
        tuneDrafts[bookID] = style.settings
    }

    /// The service refuses a voice it doesn't have.
    private func hasVoice(_ settings: StyleSettings) -> Bool { StyleText.missingVoice(settings.voice, in: voices) == nil }

    /// The style of the book's next take in Tune.
    public func tuneDraft(_ bookID: String) -> StyleSettings { tuneDrafts[bookID] ?? initialStyle(bookID).settings }

    public func setTuneDraft(_ settings: StyleSettings, bookID: String) {
        guard settings != tuneDraft(bookID) else { return }
        tuneDrafts[bookID] = settings
    }

    private func initialStyle(_ bookID: String) -> BookStyle {
        .initial(bookID: bookID, jobs: Array(jobs.values), takes: takes(for: bookID), prefs: prefs, language: textLanguage(bookID))
    }

    // MARK: - Playback

    /// `selects`: the take is also the one Tune shows, with its passage; not where one only listens (Render, Add to Queue).
    public func play(take: Take, at seconds: Double = 0, autoplay: Bool = true, selects: Bool = true) async {
        guard let path = take.audioUrl else { return }
        if selects { selectTake(take) }
        let request = newPlaybackRequest()
        defer { finishPlayback(request) }
        if isPreview {
            player.showPreview(take: take, at: seconds, playing: autoplay)
            return
        }
        do {
            var source = AudioSourcing.take(route: path, remote: isRemote)
            if case .download = source {   // kept in `audioFiles` (the A/B prefetch fills it too): downloaded once
                if let cached = audioFiles[take.id] { source = .file(cached) } else {
                    awaitPlayback(.take(take.id), title: take.displayName, bookID: take.bookId, autoplay: autoplay,
                                  marksReading: true, request: request)
                    let file = try await fromService { try await $0.downloadAudio(path: path) }
                    audioFiles[take.id] = file
                    source = .file(file)
                }
            }
            try await load(source, item: .take(take.id), title: take.displayName, startAt: seconds, autoplay: autoplay,
                           waveform: true, marksReading: true, request: request)
        } catch {
            if request == playbackRequest { report(error) }
        }
    }

    /// Plays a rendered chapter from a list (Chapters, Render, Home) the way the Read page plays it, so it goes on into
    /// the next one; the book's reading status stays as it is. When its reading can't be had (narrated paragraphs gone,
    /// an older service), its audio alone plays.
    public func playChapter(bookID: String, sectionID: String, title: String) async {
        let item = AudioPlayer.Item.chapter(bookID: bookID, sectionID: sectionID)
        let request = newPlaybackRequest()
        defer { finishPlayback(request) }
        let shown = book(id: bookID)?.sections.first { $0.id == sectionID }?.shortTitle ?? title
        awaitPlayback(item, title: shown, bookID: bookID, marksReading: false, readsAlong: false, request: request)
        await loadReading(bookID: bookID, sectionID: sectionID, quiet: true)   // the file plays without it
        guard request == playbackRequest else { return }
        if let reading = reading(bookID: bookID, sectionID: sectionID), reading.isPlayable {
            await startReader(ReaderDocument(bookID: bookID, reading: reading), at: 0, marksReading: false,
                              readsAlong: false, title: title, request: request)
        } else {
            await playChapterFile(bookID: bookID, sectionID: sectionID, title: shown, follow: true, marksReading: false,
                                  readsAlong: false, request: request)
        }
    }

    /// A chapter's audio without its text: streamed from another Mac, downloaded on this one; offline, its stored copy. One
    /// that plays this way already is moved in.
    /// `readsAlong`: as `startedPlaying`'s.
    func playChapterFile(bookID: String, sectionID: String, title: String, at seconds: Double = 0, follow: Bool, marksReading: Bool,
                         readsAlong along: Bool? = nil, request: Int) async {
        let item = AudioPlayer.Item.chapter(bookID: bookID, sectionID: sectionID)
        let route = "/studio/books/\(bookID)/chapters/\(sectionID)/audio"
        let source: AudioSource
        if isOffline {
            guard let file = offline?.chapterAudio(bookID: bookID, sectionID: sectionID) else {
                alert = Self.notDownloaded
                return
            }
            source = .file(file)
        } else {
            guard let online = AudioSourcing.chapter(localFile: nil, route: route, remote: isRemote) else { return }
            source = online
        }
        if follow { readerFollow.follow() }
        if marksReading { Task { await markPlaybackStarted(bookID: bookID) } }
        if isPreview {
            startedPlaying(item, marksReading: marksReading, readsAlong: along)
            player.showPreview(item: item, title: title, duration: 0, at: seconds, playing: true)
            return
        }
        // The render it is now: one that comes while it plays is another.
        let render = isOffline ? nil : book(id: bookID)?.sections.first { $0.id == sectionID }?.rendered
        if let render, player.item == item, staleRender == nil, let loaded = readerRender, loaded.item == item,
           loaded.document.segments.isEmpty, loaded.audio.jobId == render.jobId {
            finishPlayback(request)
            startedPlaying(item, marksReading: marksReading, readsAlong: along)
            player.seek(to: seconds)
            return player.play()
        }
        do {
            if try await load(source, item: item, title: title, startAt: seconds, marksReading: marksReading, request: request) {
                startedPlaying(item, marksReading: marksReading, readsAlong: along)
                if let render {
                    readerRender = (item, ReadingAudio(file: render.file, durationS: render.durationS, jobId: render.jobId),
                                    ReaderDocument(withoutText: sectionID, bookID: bookID))
                }
            }
        } catch {
            if request == playbackRequest { report(error) }
        }
    }

    // MARK: - Jobs

    // MARK: - Render

    /// The sections chosen on Render for a book.
    /// Sections an unfinished render includes are locked out (as the book reports them now).
    public func renderSelection(for book: Book) -> SectionSelection {
        let order = book.sections.map(\.id)
        guard let chosen = renderSelections[book.id] else { return .defaults(for: book) }
        let adapted = chosen.order == order ? chosen : chosen.adapted(to: order)
        let locked = ChapterPickerModel(book: book).lockedIDs
        return adapted.locked == locked ? adapted : adapted.locking(locked)
    }

    public func changeRenderSelection(for book: Book, _ change: (inout SectionSelection) -> Void) {
        var selection = renderSelection(for: book)
        change(&selection)
        renderSelections[book.id] = selection
    }

    public func renderPage(bookID: String) -> RenderPage { renderPages[bookID] ?? .automatic }

    public func setRenderPage(_ page: RenderPage, bookID: String) { renderPages[bookID] = page }

    /// The render whose progress the Render tab shows (nil: the setup page).
    public func renderProgressJob(bookID: String) -> JobSummary? {
        guard styleEdit?.bookID != bookID else { return nil }   // the setup page has the style editor open
        switch renderPage(bookID: bookID) {
        case .automatic:
            guard let job = renderJob(bookID: bookID), job.status.isActive else { return nil }
            return job
        case .setup:
            return nil
        case .progress(let id):
            if let job = jobs[id], job.kind == .render, job.bookId == bookID { return job }
            return renderJob(bookID: bookID)
        }
    }

    /// Starts (or queues) a render of the chosen sections in the book's style, sending them explicitly.
    public func startRender(book: Book) async {
        let sections = renderSelection(for: book).ordered
        let style = bookStyle(book.id)
        guard !sections.isEmpty, styleIsKnown(book.id), hasVoice(style.settings), !startingRenders.contains(book.id) else { return }
        startingRenders.insert(book.id)
        defer { startingRenders.remove(book.id) }   // once its chapters are known to be in a render
        let r = style.request(bookID: book.id, sections: sections)
        do {
            let job = try await fromService { try await $0.startRender(bookID: r.bookID, settings: r.settings, sections: r.sections, fromTake: r.fromTake) }
            merge(job)
            renderSelections[book.id] = nil  // the next setup offers what is still not rendered
            renderChoosing.remove(book.id)
            // The page shows the render just added, also behind another one of the same book.
            setRenderPage(renderJob(bookID: book.id)?.id == job.id ? .automatic : .progress(jobID: job.id), bookID: book.id)
            await reloadBook(id: book.id)  // its sections now show as queued
            await refreshQueue()
        } catch {
            report(error)
        }
    }

    /// Queues one render per request (Add to Render Queue), each with its sections spelled out; none of them on another
    /// Studio connected meanwhile, and nothing more once the Studio is out of reach: each would wait for an answer in turn.
    /// Returns the books queued, and whether the Studio was lost with others still to add.
    @discardableResult
    public func queueRenders(_ requests: [RenderRequest]) async -> (queued: [String], isCutShort: Bool) {
        let generation = connectionGeneration
        let wanted = requests.filter { !$0.sections.isEmpty }
        var queued: [String] = []
        for r in wanted where generation == connectionGeneration {
            do {
                merge(try await fromService { try await $0.startRender(bookID: r.bookID, settings: r.settings, sections: r.sections, fromTake: r.fromTake) })
                renderSelections[r.bookID] = nil
                renderChoosing.remove(r.bookID)
                queued.append(r.bookID)
                await reloadBook(id: r.bookID)
            } catch {
                report(error)
                // The Studio's Mac answered in place of its stopped service.
                if case .http(_, ConnectionCopy.studioStopped)? = error as? APIClientError { return (queued, true) }
            }
            if case .unreachable = connection { return (queued, queued.count < wanted.count) }
        }
        await refreshQueue()
        return (queued, false)
    }

    // MARK: - Queue

    /// The queue as it is now: the service's order and estimates with live job updates; derived
    /// from the jobs when the service has no queue route (or it hasn't answered yet).
    public var liveQueue: RenderQueue {
        let base = queueSupported ? (queue ?? .derived(from: Array(jobs.values))) : .derived(from: Array(jobs.values))
        return base.updating(with: jobs)
    }

    /// A book's status as the Library, the sidebar and Home show it.
    public func libraryStatus(of book: Book) -> LibraryStatus {
        LibraryStatus.of(book, jobs: Array(jobs.values), queue: liveQueue, hasTakes: !takes(for: book.id).isEmpty)
    }

    /// The sidebar's Rendering badge: the running render's percent, else how many wait.
    public var renderingBadge: String? {
        let q = liveQueue
        if let current = q.current, current.job.isUnderWay { return Format.percent(current.job.progress) }
        return q.jobs.isEmpty ? nil : "\(q.jobs.count)"
    }

    /// Reads the queue (quietly: it is refreshed often; a 404 means an older service).
    public func refreshQueue() async {
        guard !isPreview else { return }
        do {
            let fresh = try await fromService { try await $0.queue() }
            queue = fresh
            queueSupported = true
            // Jobs the stream hasn't told us about yet (the stream stays the newer source for the rest, but for the take's
            // name: a take renamed or deleted says nothing of the renders from it on an older service).
            for entry in fresh.jobs where !deletedJobs.contains(entry.id) {
                guard let known = jobs[entry.id] else { jobs[entry.id] = entry.job; continue }
                if known.fromTake != entry.job.fromTake { jobs[entry.id]?.fromTake = entry.job.fromTake }
            }
        } catch APIClientError.http(404, _) {
            queueSupported = false
            queue = nil
        } catch {
            if case APIClientError.unreachable? = error as? APIClientError { report(error) }
        }
    }

    /// Refreshes the queue shortly (job events come in bursts).
    func scheduleQueueRefresh() {
        guard !isPreview, queueRefreshTask == nil else { return }
        queueRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }   // `adopt` moved on to another service
            queueRefreshTask = nil
            await refreshQueue()
        }
    }

    private func scheduleBookReload(_ id: String) {
        guard !isPreview else { return }
        pendingBookReloads.insert(id)
        guard bookReloadTask == nil else { return }
        bookReloadTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let ids = pendingBookReloads
            pendingBookReloads = []
            bookReloadTask = nil
            for id in ids where book(id: id) != nil { await reloadBook(id: id) }
        }
    }

    /// Puts the queue in this order (the full list of job ids). Shown at once; the service's
    /// answer then replaces it.
    public func reorderQueue(_ ids: [String]) async {
        let before = queue
        var q = liveQueue
        let byID = Dictionary(uniqueKeysWithValues: q.jobs.map { ($0.id, $0) })
        q.jobs = ids.compactMap { byID[$0] } + q.jobs.filter { !ids.contains($0.id) }
        for i in q.jobs.indices { q.jobs[i].position = i + 1 }
        queue = q
        guard !isPreview else { return }
        guard queueSupported else {
            queue = before
            alert = "This service can't reorder renders yet (it needs the render queue update)."
            return
        }
        do {
            queue = try await fromService { try await $0.reorderQueue(jobIDs: ids) }
        } catch is CancellationError {
            // Another service now: the old queue isn't put back.
        } catch {
            queue = before
            report(error)
        }
    }

    public enum QueueMove: Sendable {
        case up, down, runNext
        case before(String?)
    }

    public func move(_ id: String, _ move: QueueMove) async {
        let q = liveQueue
        let ids = q.jobs.map(\.id)
        let pinned = q.pinnedIDs
        let order: [String]
        switch move {
        case .up: order = QueueOrder.moveUp(id, in: ids, pinned: pinned)
        case .down: order = QueueOrder.moveDown(id, in: ids, pinned: pinned)
        case .runNext: order = QueueOrder.runNext(id, in: ids, pinned: pinned)
        case .before(let target): order = QueueOrder.move(id, before: target, in: ids, pinned: pinned)
        }
        guard order != ids else { return }
        await reorderQueue(order)
    }

    /// Pause Queue / Resume Queue: the running render stops after its paragraph; nothing new starts.
    public func setQueueHeld(_ held: Bool) async {
        if isPreview {
            var q = liveQueue
            q.held = held
            queue = q
            return
        }
        guard queueSupported else {
            alert = "This service can't pause the whole queue yet (it needs the render queue update)."
            return
        }
        do {
            queue = try await fromService { held ? try await $0.holdQueue() : try await $0.releaseQueue() }
        } catch {
            report(error)
        }
    }

    /// Remove from the queue = cancel the job (after you confirmed).
    public func removeFromQueue(_ job: JobSummary) async {
        await cancel(job)
        await refreshQueue()
    }

    /// Resume All: every render you paused, first in line first; they keep their places.
    public func resumeAll() async {
        for entry in liveQueue.pausedByUser { await resume(entry.job) }
        await refreshQueue()
    }

    public func pause(_ job: JobSummary) async { await control(job) { try await $0.pause(jobID: job.id) } }
    public func resume(_ job: JobSummary) async { await control(job) { try await $0.resume(jobID: job.id) } }
    public func cancel(_ job: JobSummary) async { await control(job) { try await $0.cancel(jobID: job.id) } }

    private func control(_ job: JobSummary, _ action: (APIClient) async throws -> JobSummary) async {
        do {
            merge(try await fromService { try await action($0) })
        } catch {
            report(error)
        }
    }

    // MARK: - Models and service

    public func warmup() async {
        await withNote("Loading Drama 3… (about 15 s)") { try await $0.warmup() }
    }

    public func unloadModels() async {
        await withNote("Releasing memory…") { try await $0.unloadModels() }
    }

    /// How long Drama 3 stays loaded while idle. `alerts` false: why it was refused is returned, for the row it was
    /// chosen in, and there is no alert.
    @discardableResult
    public func setIdlePolicy(seconds: Int, alerts: Bool = true) async -> String? {
        status?.policy.idleUnloadS = seconds  // optimistic
        return await withNote("Saving idle setting…", alerts: alerts) { try await $0.setIdlePolicy(seconds: seconds) }
    }

    /// Runs the command, and waits for the service to answer: 16 s at most after a start, 46 s after a restart. The old
    /// service ends once nothing is open any more, or after 30 s. So the live updates, which have no end of their own, stop
    /// for a restart; audio on its way to Zotero may still take its time. Returns why it doesn't run, or what the command said.
    /// Why it didn't come up is `serviceFailure` too; a command refused while it runs is an alert, as no place offers to start
    /// it then.
    @discardableResult
    public func runService(_ command: ServiceCommand) async -> String? {
        actionNote = command.progressNote
        defer { actionNote = nil }
        serviceFailure = nil
        let generation = connectionGeneration, pausesUpdates = command == .restart && streamTask != nil
        if pausesUpdates { stop() }
        defer { if pausesUpdates, generation == connectionGeneration { start(saysConnecting: false) } }
        var refusal: (any Error)?
        do {
            _ = try await serviceCommand(command)
            alert = nil
        } catch {
            refusal = error
        }
        let isAwaited = command != .stop && refusal == nil
        var answers = false
        for _ in 0..<(isAwaited ? (command == .start ? 8 : 23) : 1) {
            try? await Task.sleep(for: .seconds(command == .stop ? 0.5 : serviceStartTime))
            guard generation == connectionGeneration else { return nil }
            await refreshStatus()
            answers = serviceUp || connectionProblem != nil   // be it with a refusal
            if answers { break }
        }
        guard generation == connectionGeneration else { return nil }
        let why = refusal.map(message) ?? (isAwaited && !answers ? ConnectionCopy.stillNotAnswering : nil)
        if let refusal, command == .stop || serviceUp {
            if isPreview { alert = message(refusal) } else { report(refusal) }   // `report` has nothing to say in a demo
        }
        if command != .stop, !isServing { serviceFailure = why }
        return why
    }

    @discardableResult
    private func withNote(_ note: String, alerts: Bool = true, _ action: (APIClient) async throws -> Void) async -> String? {
        actionNote = note
        defer { actionNote = nil }
        var refusal: String?
        do {
            try await fromService { try await action($0) }
        } catch {
            if alerts { report(error) } else { refusal = rowMessage(error) }
        }
        await refreshStatus()
        return refusal
    }

    // MARK: - Errors

    func report(_ error: any Error) {
        if error is CancellationError || isPreview { return }  // previews have no service
        if case APIClientError.unreachable(let why)? = error as? APIClientError {
            handle(.connection(.unreachable(why)))
            return
        }
        alert = message(error)
    }

    /// What to say in the row that asked, without an alert. That the service doesn't answer is told to the whole app.
    func rowMessage(_ error: any Error) -> String? {
        if error is CancellationError || isPreview { return nil }
        switch error as? APIClientError {
        case .unreachable: report(error)
        case .http(_, ConnectionCopy.studioStopped): break
        default: return message(error)
        }
        return ConnectionCopy.didNotAnswer(remote: isRemote)
    }

    func message(_ error: any Error) -> String {
        if case APIClientError.unreachable? = error as? APIClientError { return ConnectionCopy.unreachable(remote: isRemote) }
        if let failure = error as? ImportFailure { return failure.message }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// The tag sheets the Studio window shows.
public enum TagSheet: Identifiable, Equatable, Sendable {
    /// New Tag… for these items.
    case new([String])
    case manage
    public var id: String {
        switch self {
        case .new(let keys): return "new:" + keys.joined(separator: ",")
        case .manage: return "manage"
        }
    }
}
