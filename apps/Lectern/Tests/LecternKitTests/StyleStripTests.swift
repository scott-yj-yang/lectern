import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// What the queue says of how each book will be read.
@Suite("The settings of a queued book")
@MainActor
struct StyleStripTests {
    private func job(_ settings: StyleSettings?, take: JobTake? = nil, kind: JobKind = .render, status: JobStatus = .queued) -> JobSummary {
        JobSummary(id: "j", kind: kind, bookId: "b", bookTitle: "Steep Trails", author: "John Muir", status: status, phase: nil, phases: [:],
                   progress: 0, createdAt: 0, settings: settings, fromTake: take)
    }

    private func style(_ expressiveness: Int = 35, direction: String = "", advanced: AdvancedSettings = AdvancedSettings()) -> StyleSettings {
        StyleSettings(voice: "drama3-narrator", expressiveness: expressiveness, direction: direction, advanced: advanced)
    }

    private func parts(_ job: JobSummary, compact: Bool = false, cueTypes: [CueTypeChoice] = CueTypeChoice.timingDefaults) -> [StylePart] {
        StyleStripModel.parts(job, voiceName: { StyleText.voice($0, in: StyleCardTests.voices) }, compact: compact, cueTypes: cueTypes)
    }

    private func texts(_ job: JobSummary, compact: Bool = false) -> [String] { parts(job, compact: compact).map(\.text) }

    private func text(_ kind: StylePart.Kind, _ job: JobSummary) -> String? { parts(job).first { $0.kind == kind }?.text }

    // MARK: The parts

    @Test func aJobSaysAllItIsReadWith() throws {
        let job = try decodeFixture(RenderQueue.self, "queue").jobs[0].job
        #expect(parts(job).map(\.kind) == [.voice, .level, .direction, .pauses, .titles, .cues, .take])
        #expect(texts(job) == ["Narrator", "Natural, 55", "“Calm and unhurried, like a ranger telling a story by the…”",
                               "Pauses: paragraphs 0.75 s, sentences 0.8 s", "Chapter titles read aloud", "All cue types",
                               "From “Warm, slower”"])
        #expect(texts(job, compact: true) == ["Narrator", "Natural, 55", "“Calm and unhurried, like a ranger telling a story by the…”"])
    }

    /// Nothing is said that the job didn't say.
    @Test func anOlderClientsJobSaysLess() throws {
        func texts(_ settings: String) throws -> [String] {
            self.texts(try StudioJSON.decode(JobSummary.self, from: Data(#"{"id": "j", "kind": "render", "settings": \#(settings)}"#.utf8)))
        }
        #expect(try texts(#"{"voice": "my-voice", "expressiveness": 55, "direction": ""}"#) == ["Scott", "Natural, 55"])
        #expect(try texts(#"{"voice": "my-voice", "expressiveness": 0}"#) == ["Scott", "Plain read"])
        #expect(try texts(#"{"voice": "my-voice", "direction": "Calm."}"#) == ["Scott", "“Calm.”"])
        #expect(try texts(#"{"voice": "my-voice", "advanced": {"paragraph_pause_s": 1.5}}"#) == ["Scott", "Pauses: paragraphs 1.5 s"])
        #expect(try texts(#"{"voice": "my-voice", "advanced": {"sentence_pause_s": 0.6}}"#) == ["Scott", "Pauses: sentences 0.6 s"])
        #expect(try texts(#"{"voice": "my-voice", "advanced": {"allowed_kinds": ["span"]}}"#) == ["Scott", "Cues: pace"])
        #expect(try texts("{}") == [])
    }

    @Test func aCalibrationAndAJobWithoutSettingsSayNothing() throws {
        #expect(parts(job(style(), kind: .calibrate)).isEmpty)
        #expect(parts(job(nil, take: JobTake(id: "t", name: "Warm"))).isEmpty)
        #expect(parts(try decodeFixture(RenderQueue.self, "queue").jobs[2].job).isEmpty)
    }

    /// Live updates and a trip through JSON leave it as it is; so do a pause, a failure and the end.
    @Test func itStaysTheSameWhileTheJobGoesOn() throws {
        let queue = try decodeFixture(RenderQueue.self, "queue")
        for entry in queue.jobs {
            let before = parts(entry.job)
            for status in [JobStatus.running, .paused, .waiting] {
                var live = try StudioJSON.decode(JobSummary.self, from: StudioJSON.encode(entry.job))
                live.status = status
                let after = try #require(queue.updating(with: [live.id: live]).jobs.first { $0.id == entry.id })
                #expect(after.job.status == status && parts(after.job) == before)
            }
            for status in [JobStatus.failed, .done, .cancelled] {
                var ended = entry.job
                ended.status = status
                #expect(parts(ended) == before)
            }
        }
    }

    @Test func whichCuesItMayHave() {
        func cues(_ kinds: [String]?, _ expressiveness: Int = 35, _ choices: [CueTypeChoice] = CueTypeChoice.timingDefaults) -> String? {
            parts(job(style(expressiveness, advanced: AdvancedSettings(allowedKinds: kinds))), cueTypes: choices).first { $0.kind == .cues }?.text
        }
        #expect(cues(nil) == "All cue types")
        #expect(cues(["point", "span"]) == "All cue types")     // all there are to choose from
        #expect(cues(["point"]) == "Cues: pauses")
        #expect(cues([]) == "No cues" && cues(["line"]) == "No cues")
        #expect(cues(nil, 0) == "No cues" && cues(["point"], 0) == "No cues")
        #expect(cues(nil, 35, []) == "No cues")
        let three = [CueTypeChoice(kind: "line", title: "Tone lines", help: "")] + CueTypeChoice.timingDefaults
        #expect(cues(["line", "span"], 35, three) == "Cues: tone lines, pace")
    }

    @Test func whetherTitlesAreRead() {
        #expect(text(.titles, job(style())) == "Chapter titles read aloud")
        #expect(text(.titles, job(style(advanced: AdvancedSettings(readTitles: false)))) == "Chapter titles not read")
    }

    @Test func whichTakeItIsFrom() {
        func take(_ take: JobTake?) -> String? { text(.take, job(style(), take: take)) }
        #expect(take(JobTake(id: "t", name: "Warm, slower")) == "From “Warm, slower”")
        #expect(take(JobTake(id: "t", name: "Take 4")) == "From Take 4")
        #expect(take(JobTake(id: "t", name: "Take five")) == "From “Take five”")
        #expect(take(JobTake(id: "t", name: nil)) == "From a deleted take")
        #expect(take(nil) == nil)
    }

    /// VoiceOver reads these instead of the pills.
    @Test func everyPartExplainsItselfInASentence() throws {
        let job = try decodeFixture(RenderQueue.self, "queue").jobs[0].job
        #expect(parts(job).map(\.help) == [
            "Narrator reads it.",
            "Its expressiveness is 55 of 100: Natural.",
            "It follows your direction: “Calm and unhurried, like a ranger telling a story by the…”",
            "It pauses for 0.75 s between paragraphs and 0.8 s between sentences.",
            "Each chapter's title is read aloud before its text.",
            "Every type of cue may be used.",
            "Its style comes from your take “Warm, slower”.",
        ])
        let other = self.job(style(0, advanced: AdvancedSettings(readTitles: false)), take: JobTake(id: "t", name: "Take 4"))
        #expect(parts(other).map(\.help) == [
            "Narrator reads it.",
            "It is a plain read, without expression.",
            "It pauses for 0.75 s between paragraphs and 0.6 s between sentences.",
            "The chapters' titles are not read.",
            "No cues are used.",
            "Its style comes from your Take 4.",
        ])
        let last = self.job(style(advanced: AdvancedSettings(allowedKinds: ["point"])), take: JobTake(id: "t", name: nil))
        #expect(parts(last).suffix(2).map(\.help) == ["Only these types of cue may be used: pauses.",
                                                      "Its style comes from a take that has been deleted."])
    }

    /// The direction is for the cues, and a plain read has none.
    @Test func aPlainReadDoesNotFollowTheDirection() {
        let plain = parts(job(style(0, direction: "Calm.")))
        #expect(plain.first { $0.kind == .direction } == StylePart(kind: .direction, text: "“Calm.”",
                                                                  help: "A plain read doesn't follow your direction: “Calm.”"))
    }

    // MARK: The direction's cut

    @Test(arguments: [
        ("", nil),
        (" \n ", nil),
        (" Calm\nand\t slow. ", "“Calm and slow.”"),
        // 60 characters stay, 61 don't.
        ("Read it calmly and slowly, as if there were all day for this", "“Read it calmly and slowly, as if there were all day for this”"),
        ("Read it calmly and slowly, as if there were all day for this.", "“Read it calmly and slowly, as if there were all day for…”"),
        ("Read it calmly and slowly, as if there were all day for this one", "“Read it calmly and slowly, as if there were all day for this…”"),
    ] as [(String, String?)])
    func aLongDirectionIsCutBetweenWords(_ direction: String, _ expected: String?) {
        #expect(text(.direction, job(style(direction: direction))) == expected)
    }

    /// Chinese has no spaces, and an emoji is one character of many parts.
    @Test func aDirectionWithoutSpacesIsCutBetweenCharacters() {
        func cut(_ direction: String) -> String? { text(.direction, job(style(direction: direction))) }
        let chinese = String(repeating: "平静而缓慢地读", count: 9)
        #expect(chinese.count == 63 && cut(chinese) == "“\(chinese.prefix(60))…”")
        #expect(cut("慢 " + chinese) == "“慢 \(chinese.prefix(58))…”")          // one early space is no place to cut
        let family = "👨‍👩‍👧‍👦"
        let edge = String(repeating: "a", count: 59) + family
        #expect(cut(edge) == "“\(edge)”")
        #expect(cut(edge + family) == "“\(edge)…”")
    }

    // MARK: On the page

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    @Test func voiceOverHearsOneSentenceForEachPart() async throws {
        let state = PreviewData.appState()
        let job = try decodeFixture(RenderQueue.self, "queue").jobs[0].job
        let tree = AccessibilityTree(StyleStrip(job: job).environment(state), width: 700)
        let parts = StyleStripModel.parts(job, voiceName: state.voiceName, compact: false)
        for part in parts {
            let element = try #require(await tree.find(part.help))
            #expect(AccessibilityTree.help(element).flatMap(\.nilIfEmpty) == (part.kind == .direction ? "Shows all of it" : nil))
        }
        #expect(tree.count == parts.count + 1)     // and the strip they are in
    }

    /// Beside "Plain read" the direction looks as if it counted: its tooltip says that it doesn't.
    @Test func aPlainReadSaysThatItsDirectionIsNotFollowed() async throws {
        let plain = job(style(0, direction: "Calm."))
        let direction = try #require(parts(plain).first { $0.kind == .direction })
        let tree = AccessibilityTree(StyleStrip(job: plain).environment(PreviewData.appState()), width: 700)
        #expect(direction.help == "A plain read doesn't follow your direction: “Calm.”")
        #expect(AccessibilityTree.help(try #require(await tree.find(direction.help))) == direction.help)
    }

    @Test func aWaitingBookOpensItsSettings() async throws {
        let state = PreviewData.appState()
        state.page = .rendering
        let page = AccessibilityTree(RenderingView().environment(state), width: 1100, height: 1400)
        let job = try #require(state.liveQueue.upNext.first?.job)
        let parts = StyleStripModel.parts(job, voiceName: state.voiceName, compact: false)
        let pauses = try #require(parts.first { $0.kind == .pauses }).help, last = try #require(parts.last).help
        #expect(state.liveQueue.upNext.count == 3)

        let show = try #require(await page.find("Show settings for \(job.displayTitle)"))
        #expect(AccessibilityTree.value(show) == StyleStripModel.line(StyleStripModel.parts(job, voiceName: state.voiceName, compact: true)))
        let shown = page.count
        press(show)
        #expect(await page.holds(show, "Hide settings for \(job.displayTitle)"))   // the same button: it keeps the focus
        #expect(await eventually { page.count == shown + parts.count + 1 })
        #expect(page.says(pauses) && page.says(last))
        #expect(page.element("Move \(job.displayTitle) down") != nil)

        // The queue goes on; the row stays open.
        var live = job
        live.status = .paused
        live.pauseReason = .user
        state.merge(live)
        #expect(await page.holds(show, "Hide settings for \(job.displayTitle)"))
        press(show)
        #expect(await page.holds(show, "Show settings for \(job.displayTitle)"))
    }

    @Test func openSettingsAreForgottenWithTheWindow() {
        let state = PreviewData.appState()
        state.openQueueSettings = ["j"]
        state.goLibrary()
        state.goRendering()
        #expect(state.openQueueSettings == ["j"])
        state.studioClosed()
        #expect(state.openQueueSettings.isEmpty)
    }

    @Test func aCalibrationHasNoSettingsToShow() async throws {
        let state = PreviewData.appState()
        var calibration = JobSummary(id: "j_cal", kind: .calibrate, bookId: nil, bookTitle: "", author: nil, status: .queued, phase: nil,
                                     phases: [:], progress: 0, createdAt: 9e9, settings: .defaults())
        calibration.queuePos = 9
        state.jobs[calibration.id] = calibration
        state.queue?.jobs.append(QueuedJob(job: calibration, position: 9, words: 0))
        let page = AccessibilityTree(RenderingView().environment(state), width: 1100, height: 1400)
        #expect(await page.find("Move Cue calibration up") != nil)
        #expect(page.element("Show settings for Cue calibration") == nil)
    }

    /// The strip has the voice and the level: the lines around it don't.
    @Test func nothingIsSaidTwice() async throws {
        let state = PreviewData.appState(tab: .render)
        let job = PreviewData.renderJob
        let voice = state.voiceName(try #require(job.settings).voice)
        let now = AccessibilityTree(RenderingView().environment(state), width: 1100, height: 1400)
        #expect(await eventually { now.says("John Muir · 12 chapters") })
        #expect(now.element("\(voice) reads it.") != nil)
        let progress = AccessibilityTree(RenderView(book: PreviewData.book).environment(state), width: 1000, height: 700)
        #expect(await progress.find("\(voice) reads it.") != nil)
        #expect(!progress.says("your direction ·") && !progress.says("\(voice) ·"))
    }

    /// A pill wider than the page is not cut off: its text goes on in a second line.
    @Test func aPillTooWideForTheRowWraps() {
        func height(_ width: CGFloat) -> CGFloat {
            let text = Text("“Calm and unhurried, like a ranger telling a story by the…”").font(.system(size: 12))
            return NSHostingView(rootView: FlowLayout { text }.frame(width: width)).fittingSize.height
        }
        #expect(height(260) > height(600) * 1.8)
    }

    /// A window asks its page for the least it needs. Pills broken at every letter would need more than any screen has, and
    /// push the page out of its window.
    @Test func theProgressOfARenderFitsTheSmallestWindow() {
        let state = PreviewData.appState(tab: .render)
        let page = NSHostingController(rootView: RenderView(book: PreviewData.book).environment(state))
        #expect(page.sizeThatFits(in: .zero).height <= 600 - 52)       // the window's least height, without its toolbar
    }
}
