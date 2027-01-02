import Foundation
import SwiftUI
import Testing
@testable import LecternKit

/// What the Voices page and the voice menus say, and which voices they show where.
@Suite("The Voices page's words and lists")
struct VoicesModelTests {
    static func voice(_ id: String = "v", _ language: VoiceLanguage = .english, _ band: VoiceBand = .lower, made: VoiceOrigin = .drama,
                      description: String? = nil, defaultFor: [VoiceLanguage] = [], removable: Bool = true,
                      usedBy: [VoiceUse] = []) -> StudioVoice {
        StudioVoice(id: id, name: id.capitalizedFirst, language: language, band: band, made: made, description: description,
                    defaultFor: defaultFor, removable: removable, usedBy: usedBy)
    }

    static func candidate(_ id: String, at madeAt: Double, _ status: VoiceCandidate.Status = .candidate, method: VoiceOrigin = .drama,
                          language: VoiceLanguage = .english, band: VoiceBand = .lower, seed: Int? = nil) -> VoiceCandidate {
        VoiceCandidate(id: id, language: language, method: method, seed: seed, band: band, status: status, madeAt: madeAt)
    }

    static func job(_ id: String, _ status: JobStatus, created: Double) -> JobSummary {
        JobSummary(id: id, kind: .voices, bookId: nil, bookTitle: nil, author: nil, status: status, phase: .voices, phases: [:],
                   progress: 0, createdAt: created, settings: nil)
    }

    // MARK: Words

    @Test func aVoiceInOneLine() {
        #expect(VoiceText.line(Self.voice("a", .chinese)) == "Mandarin, lower pitch, made with Drama 3")
        #expect(VoiceText.line(Self.voice("a", made: .builtin, removable: false)) == "English, lower pitch, comes with Lectern")
        #expect(VoiceText.line(Self.voice("a", made: .builtin)) == "English, lower pitch, added by hand")
        #expect(VoiceText.line(Self.voice("a", .english, .higher, made: .qwen)) == "English, higher pitch, made from a description")
        #expect(VoiceText.line(Self.voice("a", .english, .middle, made: .qwen, description: "Dry and precise."))
                == "English, middle pitch, made from “Dry and precise.”")
        #expect(VoiceText.line(Self.voice("a", .unknown, .unknown, made: .unknown)) == "Another language, pitch not measured yet")
    }

    @Test func aNewVoiceSaysItsPitchAndPace() {
        var new = Self.candidate("c", at: 0, language: .chinese, band: .higher)
        #expect(VoiceText.line(new) == "Mandarin, higher pitch")
        (new.pace, new.paceUnit) = (261.6, .cpm)
        #expect(VoiceText.line(new) == "Mandarin, higher pitch, 262 characters a minute")
        (new.pace, new.paceUnit, new.description) = (164, .wpm, "Dry and precise.")
        #expect(VoiceText.line(new) == "Mandarin, higher pitch, 164 words a minute, from “Dry and precise.”")
    }

    /// To the service it steps aside as for a take; its message says for what.
    @Test func aRenderThatWaitsForNewVoicesSaysSo() throws {
        func words(_ message: String) throws -> String {
            let json = #"{"id":"j_1","kind":"render","status":"paused","pause_reason":"take","message":\#(message)}"#
            return PauseText.describe(try StudioJSON.decode(JobSummary.self, from: Data(json.utf8)))
        }
        #expect(try words(#""Paused while new voices are made""#) == "Paused while new voices are made")
        #expect(try words("null") == "Paused for a sample take")
    }

    /// The service holds it back as for Zotero; its message says when that was somebody hearing voices.
    @Test func aRenderThatWaitsAfterASampleDoesNotNameZotero() throws {
        func words(_ message: String) throws -> String {
            let json = #"{"id":"j_1","kind":"render","status":"waiting","pause_reason":"zotero","message":\#(message)}"#
            return PauseText.describe(try StudioJSON.decode(JobSummary.self, from: Data(json.utf8)))
        }
        #expect(try words(#""Paused for a voice's sample; goes on after a quiet minute""#) == "Paused for a voice's sample; goes on after a quiet minute")
        #expect(try words("null") == "Waiting for a quiet minute in Zotero")
    }

    @Test func whatTheNextRenderWaitsFor() throws {
        var next = try decodeFixture(JobSummary.self, "job-queued")
        func words(_ kind: JobKind, _ status: JobStatus = .running, held: Bool = false) -> String? {
            var now = PreviewData.voicesJob
            (now.kind, now.status, now.pauseReason) = (kind, status, status == .paused ? .user : nil)
            return QueueText.starts(next, after: now, held: held)
        }
        #expect(words(.voices) == "Starts once the new voices are made")
        #expect(words(.take) == "Starts after the sample take")
        #expect(words(.align) == "Starts once a chapter is timed for the reader")
        #expect(words(.render) == "Starts when the render before it finishes")
        #expect(words(.voices, .paused) == "Starts in a moment")   // by you: it goes first only once you resume it
        #expect(words(.voices, held: true) == "Not started yet")
        #expect(QueueText.starts(next, after: next, held: false) == "Starts in a moment")
        next.startedAt = 1   // midway
        #expect(words(.voices) == "Goes on once the new voices are made")
        #expect(words(.take) == "Goes on after the sample take")
        #expect(words(.align) == "Goes on once a chapter is timed for the reader")
        #expect(words(.render) == "Goes on when the render before it finishes")
        #expect(QueueText.starts(next, after: next, held: false) == "Goes on in a moment")
        // One that was stopped, or is under way, says where it is instead.
        #expect(words(.voices, held: true) == nil)
        (next.status, next.pauseReason) = (.paused, .user)
        #expect(words(.voices) == nil)
        next.startedAt = nil
        #expect(words(.voices) == "Not started yet")
        for status in [JobStatus.running, .waiting] {
            next.status = status
            #expect(words(.voices) == nil)
        }
    }

    @Test func whyAVoiceStays() {
        #expect(VoiceText.reasonsToStay(Self.voice()).isEmpty)
        #expect(VoiceText.removal.contains("Zotero"))   // it stops reading with a voice that is gone, and nothing here knows which it has
        #expect(VoiceText.reasonsToStay(Self.voice(made: .builtin, removable: false)) == ["It comes with Lectern"])
        #expect(VoiceText.reasonsToStay(Self.voice(defaultFor: [.english, .chinese], usedBy: [.default]))
                == ["It is the default for English and Mandarin"])
        #expect(VoiceText.reasonsToStay(Self.voice(defaultFor: [.chinese], usedBy: [.render, .default]))
                == ["An unfinished render or take, or a failed render, uses it", "It is the default for Mandarin"])
        #expect(VoiceText.reasonsToStay(Self.voice(usedBy: [.default])) == ["It is the voice Zotero uses by default"])   // the service's own default
        #expect(VoiceText.reasonsToStay(Self.voice(usedBy: [.unknown])) == ["The Studio still uses it"])
    }

    /// The service passes on what its program said.
    @Test func whyABatchBrokeOffInPlainWords() {
        for technical in ["RuntimeError: the model gave no audio", "ValueError: shapes (1, 3) (2,)", "", nil] {
            #expect(VoiceText.whatWentWrong(technical).hasPrefix("The Studio couldn't make the next voice. Press Resume"))
        }
        #expect(VoiceText.whatWentWrong("OSError: [Errno 28] No space left on device: '/x'")
                == "The Studio's disk is full. Free some space there, then press Resume.")
        #expect(VoiceText.whatWentWrong("RuntimeError: [metal] Insufficient Memory").hasPrefix("The Studio ran out of memory."))
        #expect(VoiceText.whatWentWrong("The recording is gone.") == "The recording is gone.")   // said for people
    }

    @Test func theLanguageNoteShowsForAVoiceOfAnotherLanguage() {
        #expect(VoiceText.languageNote(voice: .english, book: .chinese)
                == "This voice was made from English speech. Chinese may sound accented.")
        #expect(VoiceText.languageNote(voice: .chinese, book: .english)
                == "This voice was made from Mandarin speech. English may sound accented.")
        for same in [VoiceLanguage.english, .chinese] { #expect(VoiceText.languageNote(voice: same, book: same) == nil) }
        #expect(VoiceText.languageNote(voice: .unknown, book: .chinese) == nil)   // nothing is claimed of it
    }

    @Test func aSecondJobWaitsForTheFirst() {
        let job = Self.job("b", .queued, created: 20)
        #expect(VoiceText.progress(job) == "Starts in a moment")
        #expect(VoiceText.progress(job, isBehind: true) == "After the voices above")
    }

    // MARK: Names

    @Test func aNewVoiceIsOfferedANameNobodyHas() {
        let new = Self.candidate("zh-d3000", at: 0, seed: 3000)
        let first = VoiceNames.suggestion(for: new, taken: [])
        #expect(!first.isEmpty && first == VoiceNames.suggestion(for: new, taken: ["Linden"]))   // the same each time it is asked
        let second = VoiceNames.suggestion(for: new, taken: [first.uppercased()])
        #expect(second != first && !second.isEmpty)
        // Voices made together get different ones to start with.
        let together = (3000..<3006).map { (seed: Int) in VoiceNames.suggestion(for: Self.candidate("d", at: 0, seed: seed), taken: []) }
        #expect(Set(together).count == 6)
        // Every name taken: still one nobody has.
        let all = VoiceNames.all, more = VoiceNames.suggestion(for: new, taken: all)
        #expect(!all.contains(more) && !more.isEmpty)
    }

    @Test func aNameIsRefusedBeforeTheStudioDoes() {
        #expect(VoiceNames.problem("  Linden ", taken: ["Fern"]) == nil)
        #expect(VoiceNames.problem("", taken: []) == nil && !VoiceNames.isUsable("  ", taken: []))   // empty needs no words
        #expect(VoiceNames.isUsable(String(repeating: "名", count: 60), taken: []))
        #expect(VoiceNames.problem(String(repeating: "a", count: 61), taken: []) == "A name can be at most 60 characters long.")
        #expect(VoiceNames.problem(" fern", taken: ["Fern"]) == "Another voice is called Fern.")
        #expect(!VoiceNames.isUsable("fern", taken: ["Fern"]))
    }

    // MARK: New voices

    @Test func theLastBatchStandsApartFromTheOnesBefore() {
        let candidates = [Self.candidate("new2", at: 30), Self.candidate("bad", at: 25, .rejected), Self.candidate("new1", at: 20),
                          Self.candidate("kept", at: 19, .kept), Self.candidate("old2", at: 9), Self.candidate("oldBad", at: 8, .revoiceFailed),
                          Self.candidate("old1", at: 5), Self.candidate("gone", at: 4, .discarded)]
        let list = NewVoiceList(candidates, jobs: [Self.job("a", .done, created: 2), Self.job("b", .done, created: 10)])
        #expect(list.fresh.map(\.id) == ["new1", "new2"])        // as they came: a new one moves none of them
        #expect(list.earlier.map(\.id) == ["old2", "old1"])      // the newest first
        #expect(list.rejected.map(\.id) == ["bad"])              // of the last batch
        #expect(!list.isEmpty && !list.opensEarlier)
    }

    /// Two jobs at once: the first one's voices don't move away when the second is asked for.
    @Test func voicesOfEveryRunningJobAreNew() {
        let candidates = [Self.candidate("c2", at: 30), Self.candidate("c1", at: 12)]
        let list = NewVoiceList(candidates, jobs: [Self.job("a", .running, created: 10), Self.job("b", .queued, created: 20)])
        #expect(list.fresh.map(\.id) == ["c1", "c2"])
    }

    /// The service says when a voice was made in whole seconds, and when a job was asked for to the microsecond.
    @Test func aVoiceMadeInTheSecondItWasAskedForIsNew() {
        let list = NewVoiceList([Self.candidate("new", at: 1_798_489_208), Self.candidate("old", at: 1_798_489_207)],
                                jobs: [Self.job("a", .done, created: 1_798_489_208.768)])
        #expect(list.fresh.map(\.id) == ["new"] && list.earlier.map(\.id) == ["old"])
    }

    @Test func voicesMadeWithTheCommandLineOpenByThemselvesWhenTheyAreFew() {
        let few = NewVoiceList((1...6).map { Self.candidate("c\($0)", at: Double($0)) } + [Self.candidate("bad", at: 9, .rejected)], jobs: [])
        #expect(few.fresh.isEmpty && few.earlier.count == 6 && few.opensEarlier)
        #expect(few.rejected.isEmpty && few.isEmpty)   // what the command couldn't use it said itself; nothing goes over your voices
        #expect(!NewVoiceList((1...7).map { Self.candidate("c\($0)", at: Double($0)) }, jobs: []).opensEarlier)
    }

    @Test func nothingToChooseFromShowsNothing() {
        #expect(NewVoiceList([Self.candidate("a", at: 1, .kept), Self.candidate("b", at: 2, .discarded), Self.candidate("c", at: 3, .rejected)],
                              jobs: []).isEmpty)
        // All decided on: what wasn't usable is old news too.
        let done = [Self.job("a", .done, created: 1)]
        #expect(NewVoiceList([Self.candidate("a", at: 2, .kept), Self.candidate("b", at: 3, .rejected)], jobs: done).isEmpty)
        // Unless that is all the last batch gave.
        let none = NewVoiceList([Self.candidate("a", at: 2, .rejected), Self.candidate("b", at: 3, .revoiceFailed)], jobs: done)
        #expect(!none.isEmpty && none.rejectedTitle == "None of the last 2 were usable")
    }

    @Test func howManyWerentUsable() {
        func title(_ n: Int) -> String {
            NewVoiceList([Self.candidate("ok", at: 1)] + (0..<n).map { Self.candidate("r\($0)", at: 2, .rejected) },
                         jobs: [Self.job("a", .done, created: 1)]).rejectedTitle
        }
        #expect(title(1) == "1 wasn't usable" && title(3) == "3 weren't usable")
    }

    /// Many made with the command line stand as your voices do: by language, then from lower to higher.
    @Test func newVoicesStandInTheGroupsOfTheVoices() {
        let new = [Self.candidate("a", at: 5, band: .higher), Self.candidate("b", at: 4, language: .chinese), Self.candidate("c", at: 3),
                   Self.candidate("d", at: 2, language: .chinese), Self.candidate("e", at: 1, band: .middle)]
        let lines = { (first: VoiceLanguage) in
            VoiceGroups.make(new, first: first).map { "\($0.language.title), \($0.title): \($0.candidates.map(\.id).joined())" }
        }
        #expect(lines(.english) == ["English, Lower: c", "English, Middle: e", "English, Higher: a", "Mandarin, Lower: bd"])
        #expect(lines(.chinese).first == "Mandarin, Lower: bd")
    }

    // MARK: How long it takes

    @Test func theTimeComesFromTheTakesMadeBefore() {
        // 20 s apart; the pause of an hour between two batches doesn't count.
        let takes = [0.0, 20, 40, 60, 3_660, 3_680].enumerated().map { Self.candidate("d\($0)", at: $1, $0 % 2 == 0 ? .kept : .rejected) }
        #expect(VoiceEstimate.seconds(6, method: .drama, candidates: takes) == 120)
        #expect(VoiceEstimate.text(6, method: .drama, candidates: takes) == "About 2 min")
        #expect(VoiceEstimate.text(1, method: .drama, candidates: takes) == "About 1 min")   // never "20 s"
        // The other method has none yet: what was measured when it was built in.
        #expect(VoiceEstimate.seconds(3, method: .qwen, candidates: takes) == VoiceEstimate.seconds(3, method: .qwen, candidates: []))
        #expect(VoiceEstimate.seconds(3, method: .qwen, candidates: []) > VoiceEstimate.seconds(3, method: .drama, candidates: []))
    }

    // MARK: Ticks and the filter

    @Test func aThirdTickTakesTheFirstOnesPlace() {
        var ticks = VoiceTicks()
        let voices = ["a", "b", "c"].map { Self.voice($0) }
        ticks.toggle("a")
        #expect(ticks.voices(in: voices).map(\.id) == ["a"])
        ticks.toggle("b")
        ticks.toggle("c")
        #expect(ticks.voices(in: voices).map(\.id) == ["b", "c"] && !ticks.contains("a"))
        ticks.toggle("b")
        #expect(ticks.voices(in: voices).map(\.id) == ["c"])
        ticks.toggle("a")
        // c was removed from the Studio: it takes nobody's place any more.
        let left = Array(voices.dropLast())
        #expect(ticks.voices(in: left).map(\.id) == ["a"])
        ticks.toggle("b", among: left)
        #expect(ticks.voices(in: left).map(\.id) == ["a", "b"])
    }

    @Test func theFilterFindsNamesLanguagesPitchesAndDescriptions() {
        let library = VoiceLibrary(voices: [Self.voice("linden", .chinese), Self.voice("harbour", .english, .middle, made: .qwen,
                                                                                       description: "A warm storyteller."),
                                            Self.voice("fern", .chinese, .higher)])
        func found(_ query: String) -> [String] { library.voices(matching: query).map(\.id) }
        #expect(found("") == ["linden", "harbour", "fern"] && found("  ") == found(""))
        #expect(found("LIND") == ["linden"])
        #expect(found("mandarin") == ["linden", "fern"] && found("chinese") == found("mandarin") && found("中文") == found("mandarin"))
        #expect(found("higher") == ["fern"])
        #expect(found("story") == ["harbour"])
        #expect(found("nothing").isEmpty)
    }

    /// A search looks through the new voices too: there can be far more of them than voices.
    @Test func theFilterFindsNewVoicesToo() {
        var described = Self.candidate("q", at: 3, method: .qwen, band: .middle, seed: 4)
        described.description = "A warm storyteller."
        let list = NewVoiceList([Self.candidate("a", at: 1, language: .chinese, seed: 2032), Self.candidate("b", at: 2, seed: 2033), described,
                                 Self.candidate("bad", at: 4, .rejected, seed: 2034)], jobs: [])
        func found(_ query: String) -> [String] { list.matching(query).map(\.id).sorted() }
        #expect(found("2032") == ["a"] && found("mandarin") == ["a"] && found("STORY") == ["q"] && found("lower") == ["a", "b"])
        #expect(found("2034").isEmpty)
    }

    // MARK: The voice menus

    @Test func theMenusPutTheBooksLanguageFirst() {
        let offered = ["b", "linden", "fern", "extra", "a"].map { Voice(id: $0, name: "Drama 3 · \($0.capitalizedFirst) (female)", model: "drama3-bf16") }
        let library = [Self.voice("a", .english, .higher), Self.voice("b"), Self.voice("fern", .chinese, .higher), Self.voice("linden", .chinese),
                       Self.voice("gone", .chinese)]
        func lines(_ first: VoiceLanguage, _ library: [StudioVoice]) -> [String] {
            StyleText.voiceItems(offered, library: library, first: first, current: "a").map {
                [$0.section, $0.title, $0.detail].map { $0 ?? "-" }.joined(separator: " | ")
            }
        }
        #expect(lines(.chinese, library) == [
            "Mandarin | Linden | Mandarin, lower pitch", "Mandarin | Fern | Mandarin, higher pitch",
            "English | B | English, lower pitch", "English | A | English, higher pitch", "Other voices | Extra | -",
        ])
        #expect(lines(.english, library).first == "English | B | English, lower pitch")
        // An older service: as they come. The labels' words for a voice (a gender) are never shown.
        #expect(lines(.english, []) == ["- | B | -", "- | Linden | -", "- | Fern | -", "- | Extra | -", "- | A | -"])
        #expect(StyleText.voiceItems([], library: library, first: .chinese, current: "drama3-narrator").map(\.title) == ["Narrator"])
    }

    @Test func aListCanOpenAtAnotherRow() {
        let items = ["a", "b", "c"].map { MenuFieldItem(value: $0, title: $0) }
        let asUsual = MenuFieldList(items: items, selection: "a")
        #expect(asUsual.highlighted == "a" && asUsual.opening == "a")
        let there = MenuFieldList(items: items, selection: "a", at: "c")
        #expect(there.highlighted == "c" && there.opening == "c" && there.selection == "a")
    }

    // MARK: Chinese books

    @Test func aBookSaysWhichLanguageItsTextIsIn() throws {
        #expect(try decodeFixture(Book.self, "book").textLanguage == .english)
        func language(_ fields: String) throws -> VoiceLanguage {
            try StudioJSON.decode(Book.self, from: Data(#"{"id":"b"\#(fields)}"#.utf8)).textLanguage
        }
        #expect(try language(#","language":"en","text_language":"chinese""#) == .chinese)   // tagged wrong
        // A service from before it: the tag is all there is.
        for tag in ["zh", "zh-CN", "ZH_tw", "zho", "chi", "cmn", "yue"] { #expect(try language(#","language":"\#(tag)""#) == .chinese) }
        for tag in ["en", "fr", "chr", ""] { #expect(try language(#","language":"\#(tag)""#) == .english) }
        #expect(try language(#","language":"zh","text_language":"klingon""#) == .chinese)
        let stored = try StudioJSON.decode(Book.self, from: StudioJSON.encode(Book(id: "b", title: "", author: "", textLanguage: .chinese)))
        #expect(stored.textLanguage == .chinese)   // kept in the offline library
    }

    @Test func aChineseBookStartsWithTheMandarinDefault() {
        var prefs = PreviewData.prefs
        prefs.defaultVoiceChinese = "drama3-linden"
        func voice(_ language: VoiceLanguage, _ prefs: StudioPrefs?) -> String {
            BookStyle.initial(bookID: "b", jobs: [], takes: [], prefs: prefs, language: language).settings.voice
        }
        #expect(voice(.chinese, prefs) == "drama3-linden")
        #expect(voice(.english, prefs) == prefs.defaultVoice)
        for none in ["", nil] {   // none chosen, or a service from before it
            prefs.defaultVoiceChinese = none
            #expect(voice(.chinese, prefs) == prefs.defaultVoice)
        }
        #expect(voice(.chinese, nil) == StyleSettings.defaultVoice)
    }
}

/// The page itself, comparing, and the ways to it.
@Suite("The Voices page", .sounding)
@MainActor
struct VoicesPageTests {
    private static let maker = "POST /studio/voices/drama3-q0001/sample"

    /// The fixture's Studio, where "drama3-q0001" can be heard in Mandarin too, once asked for.
    private static func studio() async throws -> StubServer {
        let server = try await VoiceLibraryTests.studio()
        await server.on("GET /studio/voices/drama3-q0001/sample", bytes: VoiceLibraryTests.wav, contentType: "audio/wav")
        await server.on(maker, json: "{}")
        return server
    }

    private func press(_ element: NSObject?) throws {
        try #require(element).perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private func page(_ state: AppState) -> AccessibilityTree {
        AccessibilityTree(VoicesPage().environment(state), width: 900, height: 1400)
    }

    // MARK: Comparing

    private static let first = AudioPlayer.Item.sample(id: "drama3-2008", language: .chinese)
    private static let second = AudioPlayer.Item.sample(id: "drama3-q0001", language: .chinese)

    private static func comparing() async throws -> (StubServer, AppState) {
        let server = try await studio()
        let state = await VoiceLibraryTests.state(localClient(server))
        await state.compareVoices(try VoiceLibraryTests.voice(state), try VoiceLibraryTests.voice(state, "drama3-q0001"), language: .chinese)
        return (server, state)
    }

    @Test func oneVoiceThenTheOther() async throws {
        let (server, state) = try await Self.comparing()
        defer { state.stopPlayback() }
        #expect(state.player.item == Self.first && state.player.isPlaying)
        // Neither was there: both are before the first one plays, so nothing is waited for between them.
        #expect(await server.calls(Self.maker) == 1)
        #expect(await server.calls("POST /studio/voices/drama3-2008/sample") == 1)
        await state.toggleSample(voice: try VoiceLibraryTests.voice(state), language: .chinese)
        #expect(!state.player.isPlaying)
        await state.toggleSample(voice: try VoiceLibraryTests.voice(state), language: .chinese)   // a pause ends nothing
        state.playbackFinished(Self.first)
        #expect(await eventually { state.player.item == Self.second && state.player.isPlaying })
        #expect(await server.calls(Self.maker) == 1)
        state.playbackFinished(Self.second)
        #expect(state.sampleToFollow == nil && state.pendingPlayback == nil)
    }

    @Test func somethingElsePlayedMeanwhileEndsTheComparison() async throws {
        let (_, state) = try await Self.comparing()
        defer { state.stopPlayback() }
        await state.toggleCandidate(try VoiceLibraryTests.candidate(state))
        await state.playSample(voice: try VoiceLibraryTests.voice(state), language: .chinese)   // the first one again, alone
        state.playbackFinished(Self.first)
        #expect(state.sampleToFollow == nil && state.player.item == Self.first)
    }

    /// The button shows that it plays, from the first click to the second voice's end, and stops it.
    @Test func playBothIsStoppedByASecondPress() async throws {
        let (_, state) = try await Self.comparing()
        defer { state.stopPlayback() }
        let pair = [try VoiceLibraryTests.voice(state), try VoiceLibraryTests.voice(state, "drama3-q0001")]
        #expect(state.isComparing(pair, language: .chinese))
        #expect(!state.isComparing(pair, language: .english) && !state.isComparing(pair.reversed(), language: .chinese))
        state.playbackFinished(Self.first)
        #expect(await eventually { state.player.item == Self.second && state.player.isPlaying } && state.isComparing(pair, language: .chinese))
        await state.playSample(voice: pair[1], language: .chinese)   // the same sample, asked for on its own
        #expect(!state.isComparing(pair, language: .chinese))

        state.voicesPage.language = .chinese
        for voice in pair { state.voicesPage.ticks.toggle(voice.id) }
        let tree = page(state)
        try press(await tree.find("Play Voice 2008, then Harbour"))
        try press(await tree.find("Stop comparing Voice 2008 and Harbour"))
        #expect(await tree.find("Play Voice 2008, then Harbour") != nil)
        #expect(state.nowPlaying == nil && state.sampleToFollow == nil)

        // Stopped once the fetch is under way, and before it has begun: nothing of it is left either way.
        for isUnderWay in [true, false] {
            let playing = Task { await state.compareVoices(pair[0], pair[1], language: .chinese) }
            #expect(await eventually { isUnderWay ? state.sampleToFollow != nil : state.pendingPlayback != nil || state.player.isPlaying })
            state.stopPlayback()
            await playing.value
            #expect(state.sampleToFollow == nil && state.comparedSamples.isEmpty && state.nowPlaying == nil, "\(isUnderWay)")
        }
    }

    private static let mandarin = "/studio/voices/drama3-zh-d3000/sample"

    /// The fixture's Mandarin voice beside an English one, in Mandarin. `reads`: what its short sentences there are.
    private static func comparingLanguages(_ reads: VoiceSampleState?) async throws -> (StubServer, AppState, StudioVoice, StudioVoice) {
        let server = try await studio()
        await server.on("GET \(mandarin)", bytes: VoiceLibraryTests.wav, contentType: "audio/wav")
        await server.on("POST \(mandarin)", json: "{}")
        let state = await VoiceLibraryTests.state(localClient(server))
        let i = try #require(state.voiceLibrary?.voices.firstIndex { $0.id == "drama3-zh-d3000" })
        state.voiceLibrary?.voices[i].shortSample = reads
        return (server, state, try #require(state.voiceLibrary?.voices[i]), try VoiceLibraryTests.voice(state))
    }

    private static func queries(_ server: StubServer) async -> [String?] {
        await server.requests.filter { $0.httpMethod == "GET" && $0.url?.path == mandarin }.map { $0.url?.query }
    }

    /// A voice's own sample is the whole recording it was made from: beside a voice of the other language it says the same
    /// two sentences as that one instead.
    @Test(arguments: [VoiceSampleState.missing, .ready])
    func voicesOfTwoLanguagesReadTheSameWords(_ there: VoiceSampleState) async throws {
        let (server, state, linden, english) = try await Self.comparingLanguages(there)
        defer { state.stopPlayback() }
        #expect(VoiceCompare.note([linden, english], in: .chinese) { $0.name } == nil)
        let short = AudioPlayer.Item.sample(id: linden.id, language: .chinese, short: true)
        await state.compareVoices(linden, english, language: .chinese)
        #expect(state.player.item == short && state.player.isPlaying)
        #expect(await Self.queries(server) == ["language=chinese&short=true"])
        #expect(await server.calls("POST \(Self.mandarin)") == (there == .missing ? 1 : 0))
        if there == .missing {
            let body = bodyJSON(await server.requests.first { $0.httpMethod == "POST" && $0.url?.path == Self.mandarin })
            #expect(body?["language"] as? String == "chinese" && body?["short"] as? Bool == true)
        }
        #expect(try VoiceLibraryTests.voice(state, linden.id).shortSample == .ready)
        // The other one's sample in Mandarin is those two sentences anyway.
        let asked = bodyJSON(await server.requests.first { $0.httpMethod == "POST" && $0.url?.path.contains("drama3-2008") == true })
        #expect(asked?["language"] as? String == "chinese" && asked?["short"] == nil)
        // The row's button is the player's while it plays, and pauses it.
        #expect(state.sampleState(.sample(id: linden.id, language: .chinese)) == .playing)
        await state.toggleSample(voice: linden, language: .chinese)
        #expect(!state.player.isPlaying && state.player.item == short)
        await state.toggleSample(voice: linden, language: .chinese)
        state.playbackFinished(short)
        #expect(await eventually { state.player.item == Self.first && state.player.isPlaying })
        // The other way round, too. Once it is over, the row plays the voice's own sample again.
        await state.compareVoices(english, linden, language: .chinese)
        state.playbackFinished(Self.first)
        #expect(await eventually { state.player.item == short && state.player.duration > 0 })
        state.player.pause()
        state.player.seek(to: state.player.duration)
        await state.toggleSample(voice: linden, language: .chinese)
        #expect(state.player.item == .sample(id: linden.id, language: .chinese) && state.player.isPlaying)
        #expect(await Self.queries(server).last == "language=chinese")
    }

    /// A service from before the short sentences refuses to make them: what it has plays, and the page says what differs.
    @Test func anOlderServiceComparesWithAWord() async throws {
        let (server, state, linden, english) = try await Self.comparingLanguages(nil)
        defer { state.stopPlayback() }
        await state.compareVoices(linden, english, language: .chinese)
        #expect(state.player.item == .sample(id: linden.id, language: .chinese))
        #expect(await Self.queries(server) == ["language=chinese"])
        #expect(await server.calls("POST \(Self.mandarin)") == 0)
        func note(_ voices: [StudioVoice], _ language: VoiceLanguage) -> String? { VoiceCompare.note(voices, in: language) { $0.name } }
        #expect(note([linden, english], .chinese) == "Different words: Linden plays the recording it was made from.")
        #expect(note([linden, english], .english) == nil)   // the English one's are there to be made
        #expect(note([linden, linden], .chinese) == "Each plays the recording it was made from.")
        #expect(note([linden, linden], .english) == nil)
    }

    @Test(arguments: [nil, VoiceSampleState.missing])
    func thePageSaysWhenTwoVoicesReadDifferentWords(short: VoiceSampleState?) async {
        let state = PreviewData.appState()
        state.voicesPage.language = .chinese
        for i in state.voiceLibrary?.voices.indices ?? 0..<0 { state.voiceLibrary?.voices[i].shortSample = short }
        for id in ["drama3-chinese-linden", "drama3-2008"] { state.voicesPage.ticks.toggle(id) }
        let tree = page(state)
        #expect(await tree.find("Play Linden, then Voice 2008") != nil)
        #expect(tree.says("Different words: Linden plays the recording it was made from.") == (short == nil))
    }

    // MARK: The page

    @Test func aVoiceIsOneClickFromBeingHeard() async throws {
        let state = PreviewData.appState()
        state.voicesPage.language = .chinese
        let tree = page(state)
        try press(await tree.find("Play Linden"))
        #expect(await eventually { state.player.item == .sample(id: "drama3-chinese-linden", language: .chinese) })
        #expect(await tree.find("Pause Linden") != nil)
        #expect(tree.says("Mandarin, lower pitch, made with Drama 3"))
        #expect(tree.says("Default for Mandarin") && tree.element("More for Linden") != nil)
    }

    /// Its name is a bigger thing to hit than ▶, and does the same: once more pauses it.
    @Test func aClickOnAVoicesNamePlaysIt() async throws {
        let state = PreviewData.appState()
        state.voicesPage.language = .chinese
        let tree = page(state), sample = AudioPlayer.Item.sample(id: "drama3-chinese-linden", language: .chinese)
        let isName = { (label: String) in label.hasPrefix("Linden") && label.contains("made with Drama 3") }
        try press(await tree.first(where: isName))
        #expect(await eventually { state.sampleState(sample) == .playing })
        try press(tree.element(where: isName))
        #expect(await eventually { state.sampleState(sample) == .paused })
        #expect(tree.controls.contains { isName($0.label) && $0.size.height == VoiceRow.height })
    }

    @Test func tickingTwoOffersToPlayBoth() async throws {
        let state = PreviewData.appState()
        let tree = page(state)
        try press(await tree.find("Compare Fern"))
        #expect(await eventually { tree.says("Tick one more to compare it with Fern.") })
        try press(tree.element("Compare Linden"))
        try press(await tree.find("Play Fern, then Linden"))
        #expect(await eventually { state.player.item == .sample(id: "drama3-chinese-fern", language: .english) })
    }

    /// Another Mac listens and chooses; what changes the Studio's voices is done there.
    @Test(arguments: [false, true])
    func whatAnotherMacCanDo(remote: Bool) async throws {
        let state = PreviewData.appState(remote: remote)
        let tree = page(state)
        #expect(await tree.find("Play Voice 2032") != nil && tree.element("Play Linden") != nil)
        for label in ["New voices…", "Keep Voice 2032", "Discard Voice 2032"] {
            #expect((tree.element(label) != nil) == !remote, "\(label)")
        }
        #expect(tree.says("Keep or discard them on the Studio.") == remote)
    }

    @Test func whatStandsWhereThereAreNoVoices() async throws {
        let state = PreviewData.appState()
        state.voiceLibrary = nil
        let tree = page(state)
        #expect(await eventually { tree.says("Reading the voices…") })
        state.voiceLibraryProblem = AppState.voicesNeedUpdate
        #expect(await eventually { tree.says(AppState.voicesNeedUpdate) } && tree.element("Try again") != nil)
        state.voiceLibrary = VoiceLibrary()
        state.voiceLibraryProblem = nil
        #expect(await eventually { tree.says("No voices yet") })
    }

    /// Enough voices for the filter, a batch coming in, and some made before.
    private func busy() -> AppState {
        let state = PreviewData.appState()
        for i in 0..<6 { state.voiceLibrary?.voices.append(VoicesModelTests.voice("more\(i)")) }
        state.jobs[PreviewData.voicesJob.id] = PreviewData.voicesJob
        state.voiceLibrary?.candidates += (0..<8).map {
            VoicesModelTests.candidate("old\($0)", at: Double($0), language: .chinese, band: $0 < 4 ? .lower : .higher, seed: 4000 + $0)
        }
        return state
    }

    private static func top(_ element: NSObject?) throws -> CGFloat {
        let frame = try #require(element).value(forKey: "accessibilityFrame") as? NSRect
        return try #require(frame).maxY   // on the screen, where up is more
    }

    /// What was looked for comes first: over the new voices it could lie out of sight.
    @Test func aSearchShowsWhatItFindsAndNothingElse() async throws {
        let state = busy(), tree = page(state)
        #expect(await tree.find("Making voices") != nil && tree.element("Play Voice 2032") != nil)
        state.voicesPage.query = "linden"
        #expect(await eventually { tree.element("Making voices") == nil })
        #expect(tree.element("Play Linden") != nil && tree.element("Play Fern") == nil && tree.element("Play Voice 2032") == nil)
        #expect(tree.element("New voices made earlier, 8") == nil)
        // New ones it finds stand under the voices, those made earlier too.
        state.voicesPage.query = "higher"
        #expect(await tree.find("Play Voice 4007") != nil)
        #expect(try Self.top(tree.element("Play Fern")) > Self.top(tree.element("Play Voice 2032")))
        #expect(!tree.says("No voice matches"))
        state.voicesPage.query = "nobody"
        #expect(await eventually { tree.says("No voice matches “nobody”.") })
        state.voicesPage.query = ""
        #expect(await tree.find("Making voices") != nil)
    }

    /// What was made earlier is no news: it stands under your voices, in their order, and goes at once if you like.
    @Test func voicesMadeEarlierStandUnderYoursAndCanGoTogether() async throws {
        let state = busy(), tree = page(state)
        let earlier = try #require(await tree.find("New voices made earlier, 8"))
        #expect(try Self.top(earlier) < Self.top(tree.element("Play Fern")) && Self.top(earlier) < Self.top(tree.element("Play Voice 2032")))
        #expect(tree.element("Play Voice 4000") == nil && tree.element("Discard all…") == nil)
        try press(earlier)
        #expect(await tree.find("Play Voice 4000") != nil && tree.element("Discard all…") != nil)
        #expect(try Self.top(tree.element("Play Voice 4000")) > Self.top(tree.element("Play Voice 4007")))
    }

    @Test func aJobShowsHowFarItIsAndCanBeCancelled() async throws {
        let state = PreviewData.appState()
        state.voiceLibrary?.candidates = []
        let tree = page(state)
        #expect(await tree.find("Play Linden") != nil && tree.element("Making voices") == nil)
        let job = try decodeFixture(JobSummary.self, "job-voices")
        state.jobs[job.id] = job
        let row = try #require(await tree.find("Making voices"))
        #expect(AccessibilityTree.value(row) == "Voice 3 of 12, 16%" && tree.element("Cancel making voices") != nil)
        state.jobs[job.id]?.etaS = 190   // from the service, once a voice is made
        #expect(await eventually { AccessibilityTree.value(row) == "Voice 3 of 12, 16%, ≈ 3 min left" })
    }

    /// The service keeps the numbers of a job that broke off, to go on with: it is there to resume until you are done with it.
    @Test func aJobThatBrokeOffCanGoOn() async throws {
        let state = PreviewData.appState()
        state.voiceLibrary?.candidates = []
        var job = PreviewData.voicesJob
        (job.status, job.message) = (.failed, "RuntimeError: the model gave no audio")
        state.jobs[job.id] = job
        let tree = page(state)
        #expect(await tree.find("Resume making voices") != nil && tree.says("Stopped with an error, 3 of 9 made"))
        #expect(tree.says("The Studio couldn't make the next voice. Press Resume to try again.") && !tree.says("RuntimeError"))
        #expect(tree.element("About what went wrong") == nil)
        // A newer job is what counts then.
        var next = PreviewData.voicesJob
        (next.id, next.status, next.createdAt) = ("later", .done, job.createdAt + 1)
        state.jobs[next.id] = next
        #expect(await eventually { tree.element("Resume making voices") == nil })
        state.jobs[next.id] = nil
        try press(await tree.find("Dismiss"))
        #expect(await eventually { tree.element("Resume making voices") == nil })
    }

    /// The Rendering page: a render that comes after them says so, and new voices are no render, with no settings of one.
    @Test func theQueueWhileVoicesAreMade() async throws {
        let state = PreviewData.appState(), making = PreviewData.voicesJob
        var render = PreviewData.renderJob
        (render.status, render.pauseReason, render.message) = (.paused, .take, "Paused while new voices are made")
        state.jobs[making.id] = making
        state.jobs[render.id] = render
        state.status?.job = making
        #expect(StyleStripModel.parts(making, voiceName: { $0 }, compact: false).isEmpty)
        #expect(!RenderQueue.derived(from: Array(state.jobs.values)).jobs.contains { $0.id == making.id })
        #expect(RenderHistory.entries([making]).isEmpty)
        let tree = AccessibilityTree(RenderingView().environment(state), width: 1000, height: 1400)
        #expect(await eventually { tree.says("Paused while new voices are made") })
        #expect(!tree.says("New voices") && !tree.says("Voice 4 of 9"))
        // The queue paused and resumed meanwhile, or Resume pressed on it: the service calls it queued again, without a word.
        let place = try #require(render.current)
        #expect(tree.says("Narrating \(place)"))
        (render.status, render.pauseReason, render.message) = (.queued, nil, nil)
        state.jobs[render.id] = render
        #expect(await eventually { tree.says("Goes on once the new voices are made") })
        #expect(tree.says("NEXT UP") && tree.says("Waiting") && !tree.says("Narrating"))
        // Stopped by Pause Queue it says where, as one you paused does.
        state.queue?.held = true
        #expect(await eventually { tree.says("Narrating \(place)") && tree.says("this render goes on when you resume the queue") })
        render.pauseReason = .held   // as the service says it of one that had begun
        state.jobs[render.id] = render
        #expect(await eventually { tree.says("STOPPED") && !tree.says("NEXT UP") })
    }

    /// As the service tells of a render that hasn't begun: at its first phase from the start.
    @Test func aRenderBehindNewVoicesHasNotBegun() async throws {
        let state = PreviewData.appState(), making = PreviewData.voicesJob
        var render = try decodeFixture(JobSummary.self, "job-queued")
        state.jobs = [making.id: making, render.id: render]
        state.status?.job = making
        state.queue = RenderQueue(jobs: [QueuedJob(job: render, position: 1, words: 58_120)])
        let tree = AccessibilityTree(RenderingView().environment(state), width: 1000, height: 1400)
        #expect(await eventually { tree.says("Starts once the new voices are made") })
        #expect(tree.says("NEXT UP") && tree.says("Waiting") && !tree.says("Reading the book") && !tree.says("Extract"))
        (render.status, render.pauseReason) = (.paused, .user)
        state.jobs[render.id] = render
        #expect(await eventually { tree.says("Not started yet") } && !tree.says("Reading the book"))
        (render.status, render.pauseReason, render.startedAt) = (.running, nil, render.createdAt + 60)
        state.jobs[render.id] = render
        #expect(await eventually { tree.says("Reading the book") && tree.says("Extract") })
    }

    /// Pause Queue stops renders only: the page and the button say what goes on.
    @Test func aPausedQueueStillMakesVoices() async throws {
        let state = PreviewData.appState()
        let tree = AccessibilityTree(RenderingView().environment(state), width: 1000, height: 1400)
        let pause = try #require(await tree.find("Pause Queue"))
        #expect(AccessibilityTree.help(pause)?.contains("sample takes and new voices are still made") == true)
        state.queue?.held = true
        #expect(await eventually { tree.says("sample takes and new voices are still made") })
    }

    /// Dismiss is for good, also once the app is opened again or has been at another Studio.
    @Test func aDismissedJobStaysDismissed() {
        var broken = PreviewData.voicesJob
        broken.status = .failed
        withTestDefaults { defaults in
            @MainActor func open(_ address: String = "http://127.0.0.1:8000") -> AppState {
                let state = AppState(client: Self.client(address), gpuSource: FixedGPUSource(values: []),
                                     readerMemory: ReaderMemory(defaults: nil), defaults: defaults)
                state.jobs[broken.id] = broken
                return state
            }
            let state = open()
            #expect(state.failedVoicesJob == broken)
            state.dismiss(broken)
            #expect(state.failedVoicesJob == nil)
            let again = open()
            #expect(again.failedVoicesJob == nil)
            // Another Studio has jobs of its own; back at this one nothing has changed.
            again.adopt(Self.client("http://127.0.0.1:8001"))
            again.jobs[broken.id] = broken
            #expect(again.failedVoicesJob == broken)
            again.keepDismissals(for: [broken])
            again.adopt(Self.client("http://127.0.0.1:8000"))
            again.jobs[broken.id] = broken
            #expect(again.failedVoicesJob == nil)
            // Resumed (from another Mac, say) it is no longer over. When it breaks off again, it says so.
            var resumed = broken
            resumed.status = .running
            again.merge(resumed)
            again.merge(broken)
            #expect(again.failedVoicesJob == broken && open().failedVoicesJob == broken)
            // One the Studio no longer lists isn't kept in mind.
            again.dismiss(broken)
            again.keepDismissals(for: [])
            #expect(open().failedVoicesJob == broken)
        }
    }

    /// The jobs read at the start say which ones are still there.
    @Test func theJobsReadAtTheStartKeepOrDropADismissal() async throws {
        let server = StubServer()
        await server.on("GET /studio/jobs", json: #"{"jobs":[{"id":"j_1","kind":"voices","status":"failed","created_at":1}]}"#)
        let state = AppState(client: localClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.voicesPage.dismissedJobs = ["j_0", "j_1"]
        await state.loadStudioData()
        #expect(state.voicesPage.dismissedJobs == ["j_1"] && state.jobs["j_1"] != nil && state.failedVoicesJob == nil)
    }

    private static func client(_ address: String) -> APIClient {
        APIClient(baseURL: URL(string: address)!, tokenURL: URL(fileURLWithPath: "/nonexistent"), transport: { _ in throw URLError(.cannotConnectToHost) })
    }

    /// What is typed in New voices… would be gone with the page: an import that ends doesn't open its book over it.
    @Test func anImportLeavesTheSheetOpen() async {
        let server = StubServer()
        await server.on("POST /studio/books", json: #"{"id":"b_new","title":"New","author":"","sections":[]}"#)
        let state = AppState(client: localClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.goVoices(making: .chinese)
        await state.importBook(at: URL(fileURLWithPath: "/tmp/new.epub"))
        #expect(state.book(id: "b_new") != nil && state.page == .voices && state.voicesPage.sheet == .new(.chinese))
        state.voicesPage.sheet = nil
        await state.importBook(at: URL(fileURLWithPath: "/tmp/new.epub"))
        #expect(state.page == .book && state.selectedBookID == "b_new")
    }

    /// The menu bar panel shows whatever job runs: new voices are no book, and have no chapter to play.
    @Test func thePanelShowsNewVoicesAsNoBook() async throws {
        let state = PreviewData.appState()
        state.jobs = [PreviewData.voicesJob.id: PreviewData.voicesJob]
        state.status?.job = PreviewData.voicesJob
        let tree = AccessibilityTree(AudiobookCard {}.environment(state), width: 340)
        #expect(await tree.find("Open Studio") != nil && tree.says("Voice 4 of 9"))
        #expect(tree.element("▶ Play") == nil)
    }

    /// The 8-bit narrator has a model of its own: what playing it costs is said before, until its sample is made.
    @Test func aSampleThatLoadsAnotherModelSaysSo() async throws {
        let state = PreviewData.appState()
        state.goVoices()
        let about = "About Narrator (8-bit, faster)'s sample"
        let index = try #require(state.voiceLibrary?.voices.firstIndex { $0.id == "drama3-narrator-int8" })
        state.voiceLibrary?.voices[index].samples = ["english": .missing, "chinese": .ready]
        state.voicesPage.language = .english
        let tree = AccessibilityTree(VoicesPage().environment(state), width: 800, height: 900)
        #expect(await eventually { tree.element(about) != nil })
        #expect(tree.leaves.map(AccessibilityTree.label).filter { $0.hasPrefix("About ") && $0.hasSuffix("'s sample") } == [about])   // the others share the default's model
        state.voiceLibrary?.voices[index].samples["english"] = .ready
        #expect(await eventually { tree.element(about) == nil })
        state.voicesPage.language = .chinese
        state.voiceLibrary?.voices[index].samples["chinese"] = .missing
        #expect(await eventually { tree.element(about) != nil })
        state.status?.models.loaded.append(LoadedModel(key: "drama3-int8", residentGb: 1, idleS: 0, unloadsInS: nil, pinned: false))
        #expect(await eventually { tree.element(about) == nil })
    }

    /// The panel's heading says what goes on, in the sidebar's words.
    @Test func thePanelsHeadingIsNotReadyWhileItWorks() async throws {
        let state = PreviewData.appState()
        state.jobs = [PreviewData.voicesJob.id: PreviewData.voicesJob]
        state.status?.job = PreviewData.voicesJob
        state.status?.zotero.active = false
        let tree = AccessibilityTree(PanelHeader().environment(state), width: 340)
        #expect(await eventually { tree.says("Making voices") } && !tree.says("Ready"))
        #expect(state.serviceSummary.text == "Making voices")
        func report(_ status: JobStatus) {   // as `handle` takes the service's word
            state.status?.job?.status = status
            state.jobs[PreviewData.voicesJob.id]?.status = status
        }
        report(.paused)
        #expect(await eventually { tree.says("Ready") })
        func doing(_ kind: JobKind) -> String? {
            var job = PreviewData.voicesJob
            job.kind = kind
            return PanelHeader.doing(job)
        }
        #expect([.render, .take, .align, .calibrate, .unknown].map(doing)
                == ["Rendering", "Making a sample take", "Timing a chapter for the reader", "Calibrating cues", nil])
        report(.running)
        state.status?.zotero.active = true   // goes first
        #expect(await eventually { tree.says("Reading for Zotero") })
    }

    // MARK: Ways to it

    @Test func theSidebarAndThePlayerLeadThere() async {
        let state = PreviewData.appState()
        state.sidebarSelection = .voices
        #expect(state.page == .voices && state.sidebarSelection == .voices)
        state.goHome()
        state.player.showPreview(item: .sample(id: "drama3-2008", language: .chinese), title: "", duration: 9, at: 0, playing: true)
        #expect(state.canReturnToPlaying)
        await state.returnToPlaying()
        #expect(state.page == .voices && state.voicesPage.language == .chinese)   // where its row shows it playing
        state.goHome()
        state.player.showPreview(item: .sample(id: "c_chinese_drama_2032", language: .english), title: "", duration: 9, at: 0, playing: true)
        await state.returnToPlaying()
        #expect(state.page == .voices && state.voicesPage.language == .chinese)
    }

    /// A voice for the open book is what one comes for: it is heard in the book's language, until you choose the other one.
    @Test func samplesStartInTheOpenBooksLanguage() throws {
        let state = PreviewData.appState()
        let chinese = try #require(state.books.firstIndex { $0.id == PreviewData.walkBook.id })
        state.books[chinese].textLanguage = .chinese
        state.goVoices()
        #expect(state.voicesPage.language == .english)
        state.selectedBookID = PreviewData.walkBook.id
        state.goVoices()
        #expect(state.voicesPage.language == .chinese)
        state.chooseSamples(in: .english)
        state.goHome()
        state.goVoices()
        #expect(state.voicesPage.language == .english)   // the same book: what you chose
        state.selectedBookID = PreviewData.bookID
        state.goVoices()
        state.selectedBookID = PreviewData.walkBook.id
        state.goVoices()
        #expect(state.voicesPage.language == .chinese)
    }

    @Test func withNoBookOpenSamplesStartInTheLanguageChosenLast() {
        withTestDefaults { defaults in
            @MainActor func open() -> AppState {
                let state = AppState(client: Self.client("http://127.0.0.1:8000"), gpuSource: FixedGPUSource(values: []),
                                     readerMemory: ReaderMemory(defaults: nil), defaults: defaults)
                state.goVoices()
                return state
            }
            let state = open()
            #expect(state.voicesPage.language == .english)
            state.chooseSamples(in: .chinese)
            #expect(open().voicesPage.language == .chinese)
        }
    }

    @Test func anotherStudioStartsThePageAfresh() {
        let state = PreviewData.appState()
        state.goVoices(making: .chinese)
        #expect(state.page == .voices && state.voicesPage.sheet == .new(.chinese) && state.voicesPage.language == .chinese)
        state.voicesPage.ticks.toggle("drama3-narrator")
        state.choosingLiveVoice = LiveVoiceChoice(bookID: PreviewData.bookID)
        state.adopt(localClient(StubServer()))
        #expect(state.voicesPage == VoicesPageState() && state.choosingLiveVoice == nil)
    }

    /// The last batch's that nobody has decided on.
    @Test func theSidebarCountsTheNewVoicesThatWait() {
        let state = busy()
        #expect(state.newVoicesWaiting == 2)   // not the one that wasn't usable, nor the 8 from before
        state.voiceLibrary?.candidates[0].status = .kept
        state.voiceLibrary?.candidates[1].status = .discarded
        #expect(state.newVoicesWaiting == 0)
        state.voiceLibrary = nil
        #expect(state.newVoicesWaiting == 0)
    }

    // MARK: A book's voice

    @Test func aVoiceForTheOpenBookLeavesTheRestOfItsStyle() async throws {
        let state = PreviewData.appState(), id = PreviewData.bookID
        let (style, take) = (state.bookStyle(id).settings, state.tuneDraft(id))
        let linden = try VoiceLibraryTests.voice(state, "drama3-chinese-linden")
        await state.useVoice(linden, forBook: id)
        #expect(state.voice(ofBook: id) == linden.id && state.bookStyle(id).source == .custom)
        #expect(state.bookStyle(id).settings.direction == style.direction && state.bookStyle(id).settings.expressiveness == style.expressiveness)
        #expect(state.tuneDraft(id).voice == linden.id && state.tuneDraft(id).direction == take.direction)
    }

    /// Nothing is guessed while the book's style isn't known: its direction would be lost.
    @Test func aBookWhoseStyleIsntKnownKeepsWaitingForIt() async throws {
        let state = PreviewData.unreadStyleState(), id = try #require(state.selectedBookID)
        await state.useVoice(try VoiceLibraryTests.voice(state, "drama3-chinese-linden"), forBook: id)
        #expect(!state.styleIsKnown(id) && state.voice(ofBook: id) == nil)
    }

    /// The book's voice is one voice: the Read page reads with it too, also when it was reading in another.
    @Test func aVoiceForTheOpenBookAlsoReadsItLive() async throws {
        let state = PreviewData.appState(status: PreviewData.idleStatus, tab: .read), id = PreviewData.bookID
        defer { state.stopPlayback() }
        await state.openReaderSection("s09", bookID: id)
        await state.setLiveVoice("drama3-2008", bookID: id)
        await state.playLive(try #require(state.readerDocument(bookID: id, sectionID: "s09")), from: SentenceRef(segment: 1, sentence: 3))
        #expect(state.live?.requestedVoice == "drama3-2008")
        await state.useVoice(try VoiceLibraryTests.voice(state, "drama3-chinese-linden"), forBook: id)
        #expect(state.liveVoice(bookID: id) == "drama3-chinese-linden" && state.live?.requestedVoice == "drama3-chinese-linden")
        // One that can't read live changes nothing there.
        let kokoro = VoicesModelTests.voice("small")
        state.voices.append(Voice(id: kokoro.id, name: kokoro.name, model: "small-model"))
        await state.useVoice(kokoro, forBook: id)
        #expect(state.voice(ofBook: id) == "small" && state.liveVoice(bookID: id) == "drama3-chinese-linden")
        // Removed since: the service would refuse it, so the book's own voice reads.
        state.voices.removeAll { $0.id == "drama3-chinese-linden" }
        #expect(state.liveVoice(bookID: id) == nil)
        state.voices = []   // not read yet: nothing is known of it
        #expect(state.liveVoice(bookID: id) == "drama3-chinese-linden")
    }

    /// Nobody pressed play: paused, it stays paused, and goes on in that voice once somebody does.
    @Test func aVoiceForABookWhoseReadingIsPausedLeavesItPaused() async throws {
        let state = PreviewData.appState(status: PreviewData.idleStatus, tab: .read), id = PreviewData.bookID
        defer { state.stopPlayback() }
        await state.openReaderSection("s09", bookID: id)
        await state.playLive(try #require(state.readerDocument(bookID: id, sectionID: "s09")), from: SentenceRef(segment: 1, sentence: 3))
        await state.playOrPause()
        let place = try #require(state.livePlace(bookID: id)?.sentence), item = state.player.item
        await state.useVoice(try VoiceLibraryTests.voice(state, "drama3-chinese-linden"), forBook: id)
        #expect(!state.player.isPlaying && state.playButton == .paused && state.player.item == item)
        #expect(state.livePlace(bookID: id)?.sentence == place && state.live?.voice == "drama3-chinese-linden")   // the player names it
        await state.playOrPause()
        #expect(state.player.isPlaying && !state.player.isStarved && state.live?.requestedVoice == "drama3-chinese-linden")
        #expect(state.livePlace(bookID: id)?.sentence == place)
    }

    /// As the service chooses it (`LiveReader.book_voice`): the newest render or take, whichever, else the default.
    @Test func theVoiceABookIsReadLiveWithByItself() throws {
        let state = PreviewData.appState(), id = PreviewData.bookID, i = try #require(state.books.firstIndex { $0.id == id })
        func own() -> [String?] { [state.ownLiveVoice(id)?.voice, state.ownLiveVoice(id)?.isDefault.description] }
        func item() -> [String?] { [LiveVoiceList.items(state, bookID: id)[0].title, LiveVoiceList.items(state, bookID: id)[0].detail] }
        state.books[i].textLanguage = .chinese
        (state.jobs, state.takes) = ([:], [id: []])
        #expect(own() == ["drama3-chinese-linden", "true"] && item() == ["The book's voice: Linden", "The default for Mandarin"])
        var take = try #require(PreviewData.appState().takes(for: id).first)
        (take.settings.voice, take.createdAt) = ("drama3-2008", 10)
        state.takes[id] = [take]
        #expect(own() == ["drama3-2008", "false"] && item() == ["The book's voice: Voice 2008", "As in its last render or take"])
        var render = VoicesModelTests.job("r", .cancelled, created: 20)
        (render.kind, render.bookId, render.settings) = (.render, id, .defaults(voice: "drama3-chinese-fern"))
        state.jobs["r"] = render
        #expect(own() == ["drama3-chinese-fern", "false"])
        state.voices.removeAll { $0.id == "drama3-chinese-fern" }   // removed since
        #expect(own() == ["drama3-2008", "false"])
        state.takes[id] = nil   // not read yet: nothing is guessed
        #expect(own() == [nil, nil] && item() == ["The book's voice", "Its last render's or take's, else the default"])
    }

    @Test func aChineseBookIsReadWithTheMandarinDefault() throws {
        let state = PreviewData.appState(), id = PreviewData.walkBook.id
        state.jobs = [:]
        state.prefs?.defaultVoiceChinese = "drama3-chinese-linden"
        #expect(state.voice(ofBook: id) == "drama3-narrator")
        let i = try #require(state.books.firstIndex { $0.id == id })
        state.books[i].textLanguage = .chinese
        #expect(state.voice(ofBook: id) == "drama3-chinese-linden" && state.tuneDraft(id).voice == "drama3-chinese-linden")
        #expect(state.defaultStyle(id)?.settings.voice == "drama3-chinese-linden")
    }

    private func field(_ state: AppState, _ voice: String, inSheet: Bool = false) -> AccessibilityTree {
        AccessibilityTree(VoiceField(voice: .constant(voice), language: .chinese, makeVoices: inSheet ? nil : {}).environment(state), width: 320)
    }

    @Test func aVoiceOfAnotherLanguageComesWithAWarningAndAWayOut() async throws {
        let state = PreviewData.appState()
        let note = "This voice was made from English speech. Chinese may sound accented."
        let english = field(state, "drama3-narrator")
        #expect(await english.find("See Mandarin voices") != nil && english.says(note))
        #expect(await !field(state, "drama3-chinese-linden").says(note))
        // None yet: some can be made, but not from another Mac, and not by leaving a sheet.
        state.voiceLibrary?.voices.removeAll { $0.language == .chinese }
        let none = field(state, "drama3-narrator")
        #expect(await none.find("Make Mandarin voices…") != nil && none.element("See Mandarin voices") == nil)
        let sheet = field(state, "drama3-narrator", inSheet: true)
        #expect(await eventually { sheet.says(note) } && sheet.element("Make Mandarin voices…") == nil)
        let other = PreviewData.appState(remote: true)
        other.voiceLibrary = state.voiceLibrary
        let remote = field(other, "drama3-narrator")
        #expect(await eventually { remote.says(note) } && remote.element("Make Mandarin voices…") == nil)
    }

    // MARK: The sheets

    @Test func whatIsAskedFor() {
        func request(_ method: VoiceOrigin) -> NewVoices {
            NewVoicesSheet.request(language: .chinese, method: method, count: 4, description: " Calm and clear.\n")
        }
        #expect(request(.drama) == NewVoices(language: .chinese, method: .drama, count: 4))   // what was typed under the other isn't sent
        #expect(request(.qwen) == NewVoices(language: .chinese, method: .qwen, count: 4, descriptions: ["Calm and clear."]))
        let both = VoiceLibrary.Methods(drama: true, qwen: true)
        #expect(NewVoicesSheet.canMake(.drama, can: both, description: "") && !NewVoicesSheet.canMake(.qwen, can: both, description: " \n"))
        #expect(NewVoicesSheet.canMake(.qwen, can: both, description: "Calm."))
        #expect(!NewVoicesSheet.canMake(.qwen, can: .init(drama: true), description: "Calm.") && !NewVoicesSheet.canMake(.drama, can: .init(), description: ""))
        let long = String(repeating: "a", count: 501)
        #expect(!NewVoicesSheet.canMake(.qwen, can: both, description: long) && NewVoicesSheet.canMake(.drama, can: both, description: long))
        #expect(NewVoicesSheet.canMake(.qwen, can: both, description: String(long.dropFirst())))
    }

    /// The window's banner lies behind the sheet: why it didn't work is said over what was typed.
    @Test func aRefusalIsSaidInTheSheet() async throws {
        let server = try await Self.studio()
        await server.on("POST /studio/voices/make", status: 409, json: #"{"error":{"message":"Drama 3 isn't installed.","code":"model_missing"}}"#)
        let state = await VoiceLibraryTests.state(localClient(server))
        state.alert = "An older one"
        let sheet = AccessibilityTree(NewVoicesSheet(language: .chinese).environment(state), width: 480, height: 500)
        try press(await sheet.find("Make 6 voices"))
        #expect(await eventually { sheet.says("Drama 3 isn't installed.") })
        #expect(state.alert == "An older one")
        let body = bodyJSON(await server.requests.first { $0.url?.path.hasSuffix("/make") == true })
        #expect(body?["language"] as? String == "chinese" && body?["method"] as? String == "drama" && body?["count"] as? Int == 6)
    }

    @Test func keepingOffersAName() async throws {
        let server = try await Self.studio(), route = "POST /studio/voices/candidates/zh-d3001/keep"
        await server.on(route, json: #"{"id":"drama3-zh-d3001","name":"x","language":"chinese"}"#)
        let state = await VoiceLibraryTests.state(localClient(server))
        let candidate = try VoiceLibraryTests.candidate(state)
        let sheet = AccessibilityTree(VoiceNameSheet(keep: candidate, in: state).environment(state), width: 380, height: 300)
        try press(await sheet.find("Keep"))
        #expect(await eventually { await server.calls(route) == 1 })
        let name = bodyJSON(await server.requests.first { $0.url?.path.hasSuffix("/keep") == true })?["name"] as? String
        #expect(name == VoiceNames.suggestion(for: candidate, taken: ["Voice 2008", "Linden", "Harbour"]))
    }

    /// The page's list is read again while the sheet still shows, and has the new voice in it: that is no other voice.
    @Test func aVoiceJustKeptIsNoReasonToWarn() async throws {
        let server = try await Self.studio(), gate = RequestGate()
        let state = await VoiceLibraryTests.state(gatedClient(server, holding: "/v1/audio/voices", gate: gate))
        let candidate = try VoiceLibraryTests.candidate(state)
        let name = VoiceNames.suggestion(for: candidate, taken: state.voiceLibrary?.names() ?? [])
        await server.on("POST /studio/voices/candidates/\(candidate.id)/keep", json: #"{"id":"kept","name":"\#(name)","language":"chinese"}"#)
        await server.on("GET /studio/voices", json: #"{"voices":[{"id":"kept","name":"\#(name)","language":"chinese"}]}"#)
        let sheet = AccessibilityTree(VoicesPageSheet(sheet: .keep(candidate)).environment(state), width: 380, height: 300)
        try press(await sheet.find("Keep"))
        #expect(await eventually { await gate.held == 1 } && state.voiceLibrary?.names() == [name])
        #expect(await !eventually(within: 0.3) { sheet.says("Another voice is called") })
        #expect(sheet.says("Keep Voice 3001"))
        await gate.open()
        #expect(await eventually { state.voices.count == 5 })
        #expect(!sheet.says("Another voice is called"))
    }

    // MARK: The level

    @Test func theLevelFollowsTheEnvelope() {
        let envelope: [Float] = [0, 0.5, 1, 0.5, 0, 0.9]
        #expect(VoiceLevel.bars(envelope, at: 2.0 / 6) == [0.2, 0.5, 1, 0.5, 0.2])
        #expect(VoiceLevel.bars(envelope, at: 0) == [0.2, 0.2, 0.2, 0.5, 1])
        #expect(VoiceLevel.bars([], at: 0.5) == VoiceLevel.still && VoiceLevel.bars(envelope, at: .nan) == VoiceLevel.still)
    }
}

/// Where the keyboard is on the page and in its sheets.
@Suite("The Voices page's keyboard", .typing)
@MainActor
struct VoicesPageTypingTests {
    /// The focus is where you go on: in the description once that is chosen, and in no field before it.
    @Test func describingAVoiceStartsInTheDescription() async throws {
        let window = TypingWindow(NewVoicesSheet(language: .chinese).environment(PreviewData.appState()))
        let tree = try AccessibilityTree(of: window.window)
        #expect(await window.edit("6"))   // How many
        for _ in 0..<2 {   // also when it is chosen already
            try #require(await tree.find("Describe a voice")).perform(NSSelectorFromString("accessibilityPerformPress"))
            try #require(await eventually(within: 5) { window.settle(); return window.editor?.string != "6" && window.editor != nil })
            window.type("Warm")
            #expect(window.editor?.string == "Warm")
            #expect(tree.element("Make 6 voices") != nil)
            // Back from another field, one goes on after what is there.
            #expect(await window.edit("6"))
            try #require(await tree.find("Describe a voice")).perform(NSSelectorFromString("accessibilityPerformPress"))
            try #require(await eventually(within: 5) { window.settle(); return window.editor?.string == "Warm" })
            window.type("th")
            #expect(window.editor?.string == "Warmth")
            window.editor?.selectAll(nil)
            window.editor?.deleteBackward(nil)
            #expect(await window.edit("6"))
            window.editor?.selectAll(nil)
        }
    }

    // MARK: The voice of a chapter read live

    /// Chapter 7 of a Chinese book, read live, and the player's list of voices open.
    private func readingLive(closed: @escaping () -> Void) async throws -> (AppState, AccessibilityTree) {
        let state = PreviewData.appState(status: PreviewData.idleStatus, tab: .read), id = PreviewData.bookID
        let i = try #require(state.books.firstIndex { $0.id == id })
        state.books[i].textLanguage = .chinese
        await state.openReaderSection("s09", bookID: id)
        let document = try #require(state.readerDocument(bookID: id, sectionID: "s09"))
        await state.playLive(document, from: SentenceRef(segment: 1, sentence: 3))
        state.choosingLiveVoice = LiveVoiceChoice(bookID: id)
        return (state, AccessibilityTree(LiveVoiceList(bookID: id, close: closed).environment(state), width: 420, height: 500))
    }

    private func press(_ element: NSObject?) throws {
        try #require(element).perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private static let note = "This voice was made from English speech. Chinese may sound accented."

    @Test func theLiveListSaysWhatEachVoiceIs() async throws {
        let (state, list) = try await readingLive {}
        defer { state.stopPlayback() }
        // The voice of its last render, an English one, reads this Chinese book: that is said without a choice made.
        let own = try #require(await list.find("The book's voice: Narrator (BF16)"))
        #expect(AccessibilityTree.isSelected(own) && list.says(Self.note) && list.element("See Mandarin voices") != nil)
        #expect(AccessibilityTree.value(try #require(list.element("Linden"))) == "Mandarin, lower pitch")
        #expect(list.element("Play Linden") != nil && list.element("Play Voice 2008") != nil)
        #expect(LiveVoiceList.items(state, bookID: PreviewData.bookID).map(\.section).prefix(2) == [nil, "Mandarin"])
        state.voices = []   // not read yet: the book's own is there all the same
        #expect(LiveVoiceList.items(state, bookID: PreviewData.bookID).map(\.title) == ["The book's voice"])
        // None in Mandarin yet: they are made from here.
        let (first, open) = try await readingLive {}
        defer { first.stopPlayback() }
        first.voiceLibrary?.voices.removeAll { $0.language == .chinese }
        #expect(await open.find("Make Mandarin voices…") != nil)
    }

    /// A sample ends live reading, as anything else that is played: choosing a voice goes on where it was.
    @Test func hearingAVoiceFirstLosesNoPlace() async throws {
        var closed = 0
        let (state, list) = try await readingLive { closed += 1 }
        defer { state.stopPlayback() }
        let id = PreviewData.bookID, item = state.player.item
        let sentence = try #require(state.livePlace(bookID: id)?.sentence)
        try press(await list.find("Play Linden"))
        #expect(await eventually { state.player.item == .sample(id: "drama3-chinese-linden", language: .chinese) })
        #expect(state.live == nil && PlaybackControls.voiceBook(choosing: state.choosingLiveVoice, live: nil) == id)   // the list stays
        try press(list.element("Linden"))
        #expect(await eventually { state.live?.requestedVoice == "drama3-chinese-linden" })
        #expect(state.player.item == item && state.livePlace(bookID: id)?.sentence == sentence && closed == 1)
        // Heard, and the one it had is kept: it reads on, too.
        try press(list.element("Play Fern"))
        #expect(await eventually { state.live == nil })
        try press(list.element("Linden"))
        #expect(await eventually { state.livePlace(bookID: id)?.sentence == sentence } && closed == 2)
    }

    /// Paused before that sample, it comes back paused.
    @Test func aPausedReadingComesBackPausedAfterASample() async throws {
        let (state, list) = try await readingLive {}
        defer { state.stopPlayback() }
        let id = PreviewData.bookID, item = state.player.item
        await state.playOrPause()
        let sentence = try #require(state.livePlace(bookID: id)?.sentence)
        try press(await list.find("Play Linden"))
        #expect(await eventually { state.player.item != item && state.player.isPlaying })
        try press(list.element("Linden"))
        #expect(await eventually { state.live?.requestedVoice == "drama3-chinese-linden" })
        #expect(state.player.item == item && !state.player.isPlaying && state.livePlace(bookID: id)?.sentence == sentence)
    }

    @Test func aVoiceOfAnotherLanguageLeavesTheListOpenWithItsNote() async throws {
        var closed = 0
        let (state, list) = try await readingLive { closed += 1 }
        defer { state.stopPlayback() }
        try press(await list.find("Voice 2008"))
        #expect(await eventually { state.live?.requestedVoice == "drama3-2008" } && list.says(Self.note) && closed == 0)
        try press(list.element("See Mandarin voices"))
        #expect(await list.find("Linden") != nil)
        try press(list.element("Voice 2008"))   // it is to be this one
        #expect(closed == 1)
        try press(list.element("Linden"))
        #expect(await eventually { !list.says(Self.note) } && closed == 2)
        #expect(state.liveVoice(bookID: PreviewData.bookID) == "drama3-chinese-linden")
    }

    @Test func aClickAnywhereInTheFilterStartsTyping() async throws {
        let state = PreviewData.appState()
        for i in 0..<6 { state.voiceLibrary?.voices.append(VoicesModelTests.voice("more\(i)")) }
        let window = TypingWindow(VoicesPage().environment(state))
        let field = try #require(window.window.views.compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Find a voice" })
        let text = field.convert(field.bounds, to: nil)
        for point in [NSPoint(x: text.minX - 14, y: text.midY), NSPoint(x: text.midX, y: text.maxY + 4), NSPoint(x: text.midX, y: text.minY - 4)] {
            window.leave()
            #expect(window.editor == nil)
            window.click(point)
            try #require(await eventually(within: 5) { window.settle(); return window.editor != nil }, "\(point) beside \(text)")
        }
        window.type("lind")
        #expect(await eventually { window.editor?.string == "lind" })
    }
}
