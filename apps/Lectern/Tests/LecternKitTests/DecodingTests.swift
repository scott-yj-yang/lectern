import Foundation
import Testing
@testable import LecternKit

/// Every fixture is a copy of an example in the plan's API contract; field names are binding.
@Suite("Decoding the Studio API contract")
struct DecodingTests {

    @Test func statusWithRunningRender() throws {
        let s = try decodeFixture(StudioStatus.self, "status")
        #expect(s.service.up)
        #expect(s.service.uptimeS == 812)
        #expect(s.service.version == "0.2.0")
        #expect(s.models.loaded.count == 1)
        #expect(s.models.loaded[0].key == "drama3-bf16")
        #expect(s.models.loaded[0].residentGb == 72.7)
        #expect(s.models.loaded[0].idleS == 120)
        #expect(s.models.loaded[0].unloadsInS == 1680)
        #expect(s.models.loaded[0].pinned == false)
        #expect(s.models.busy == "synth:drama3-narrator")
        #expect(s.memory.totalGb == 137.4)
        #expect(s.memory.availableGb == 41.0)
        #expect(s.memory.pressure == "normal")
        #expect(s.memory.drama3Gb == 72.7)
        #expect(s.memory.llmGb == 0.0)
        #expect(s.llm.model == "qwen3.8-27b-mlx")
        #expect(s.llm.identifier == "atts-enricher")
        #expect(s.llm.loaded == false)
        #expect(s.llm.reachable == true)
        #expect(s.zotero.active == false)
        #expect(s.zotero.lastRequestSAgo == 840)
        #expect(s.zotero.queued == 0)
        #expect(s.policy.idleUnloadS == 1800)
        #expect(s.policy.pinned == false)
        let job = try #require(s.job)
        #expect(job.id == "j_20261204_0941_ab12")
        #expect(job.status == .running)
        #expect(job.phase == .narrate)
    }

    @Test func remoteStatusSaysWhoIsCallingAndTheGPU() throws {
        let s = try decodeFixture(StudioStatus.self, "status_remote")
        #expect(s.caller == .remote && s.gpuPercent == 87.5)
        let old = try decodeFixture(StudioStatus.self, "status_idle")
        #expect(old.caller == nil && old.gpuPercent == nil)
    }

    @Test func idleStatusHasNulls() throws {
        let s = try decodeFixture(StudioStatus.self, "status_idle")
        #expect(s.job == nil)
        #expect(s.models.busy == nil)
        #expect(s.models.loaded.isEmpty)
        #expect(s.zotero.lastRequestSAgo == nil)
        #expect(s.policy.idleUnloadS == 0)
        #expect(s.llm.reachable == false)
    }

    @Test func renderJobSummary() throws {
        let job = try decodeFixture(JobSummary.self, "job")
        #expect(job.kind == .render)
        #expect(job.bookId == "b_ab12cd34")
        #expect(job.bookTitle == "The Yosemite")
        #expect(job.author == "John Muir")
        #expect(job.pauseReason == nil)
        #expect(job.message == nil)
        #expect(job.phases["narrate"] == PhaseProgress(done: 412, total: 1004))
        #expect(job.orderedPhases.map(\.name) == ["extract", "enrich", "narrate", "package"])
        #expect(job.progress == 0.41)
        #expect(job.current == "Ch. 6 · The Forest Trees in General")
        #expect(job.etaS == 8100)
        #expect(job.audioDoneS == 9600)
        #expect(job.audioTotalS == 23400)
        #expect(job.createdAt == 1796391660)
        #expect(job.startedAt == 1796391662.5)
        #expect(job.finishedAt == nil)
        #expect(job.settings?.voice == "drama3-narrator")
        #expect(job.settings?.expressiveness == 55)
        #expect(job.settings?.advanced.paragraphPauseS == 0.75)
        #expect(job.settings?.advanced.readTitles == true)
        #expect(job.settings?.advanced.allowedKinds == nil)
        #expect(job.takeId == nil)
        #expect(job.output?.folder == nil)
        #expect(job.output?.m4b == nil)
        #expect(job.chapters.count == 7)
        #expect(job.chapters[0].sectionId == "s03")
        #expect(job.chapters[0].title == "Chapter 1. The Approach to the Valley")
        #expect(job.chapters[0].status == .done)
        #expect(job.chapters[0].durationS == 4262)
        #expect(job.chapters[5].status == .running)
        #expect(job.chapters[5].durationS == nil)
        #expect(job.chapters[6].status == .pending)
        #expect(job.events.count == 3)
        #expect(job.events[1].text == "Paused 7 min: you were reading in Zotero")
    }

    @Test func pausedTakeJobIgnoresUnknownFields() throws {
        let job = try decodeFixture(JobSummary.self, "job_paused_take")
        #expect(job.kind == .take)
        #expect(job.status == .paused)
        #expect(job.pauseReason == .zotero)
        #expect(job.phase == .enrich)
        #expect(job.orderedPhases.map(\.name) == ["enrich", "narrate", "package"])
        #expect(job.etaS == nil)
        #expect(job.startedAt == nil)
        #expect(job.takeId == "t_0005")
        #expect(job.settings?.advanced.allowedKinds == ["line", "point", "span"])
    }

    @Test func jobsListIncludingBooklessCalibration() throws {
        let list = try decodeFixture(JobsResponse.self, "jobs")
        #expect(list.jobs.count == 2)
        #expect(list.jobs[0].status == .done)
        #expect(list.jobs[0].output?.m4b == "/Users/scottyang/Audiobooks/John Muir – The Yosemite/The Yosemite.m4b")
        let cal = list.jobs[1]
        #expect(cal.kind == .calibrate)
        #expect(cal.status == .queued)
        #expect(cal.bookId == nil)
        #expect(cal.phase == nil)
        #expect(cal.settings == nil)
        #expect(cal.output == nil)
        #expect(cal.orderedPhases.isEmpty)
    }

    @Test func unknownEnumValuesDoNotBreakDecoding() throws {
        let json = #"{"id":"j","kind":"remix","status":"exploded","pause_reason":"coffee","phase":"mastering","phases":{},"progress":0,"created_at":0,"chapters":[{"section_id":"s1","title":"x","status":"weird","progress":0}],"events":[]}"#
        let job = try StudioJSON.decode(JobSummary.self, from: Data(json.utf8))
        #expect(job.kind == .unknown)
        #expect(job.status == .unknown)
        #expect(job.pauseReason == .unknown)
        #expect(job.phase == .unknown)
        #expect(job.chapters[0].status == .unknown)
    }

    @Test func llmUnavailablePauseReason() throws {
        let json = #"{"id":"j","kind":"render","status":"paused","pause_reason":"llm_unavailable","message":"LM Studio is not running","phases":{},"progress":0.1,"created_at":0,"chapters":[],"events":[]}"#
        let job = try StudioJSON.decode(JobSummary.self, from: Data(json.utf8))
        #expect(job.pauseReason == .llmUnavailable)
        #expect(job.message == "LM Studio is not running")
    }

    @Test func book() throws {
        let b = try decodeFixture(Book.self, "book")
        #expect(b.id == "b_ab12cd34")
        #expect(b.title == "The Yosemite")
        #expect(b.author == "John Muir")
        #expect(b.language == "en")
        #expect(b.source == "epub")
        #expect(b.addedAt == 1796385600)
        #expect(b.hasCover)
        #expect(b.status == .tuning)
        #expect(b.wordsIncluded == 60584)
        #expect(b.estAudioS == 23450)
        #expect(b.sections.count == 6)
        let header = b.sections[0]
        #expect(header.id == "s02")
        #expect(header.kind == .front)
        #expect(header.include == false)
        #expect(header.reason == "front matter")
        let ch1 = b.sections[1]
        #expect(ch1.index == 3)
        #expect(ch1.label == "Chapter 1")
        #expect(ch1.title == "The Approach to the Valley")
        #expect(ch1.kind == .chapter)
        #expect(ch1.reason == nil)
        #expect(ch1.words == 10936)
        #expect(ch1.estAudioS == 4233)
        #expect(b.sections[3].kind == .appendix)
        #expect(b.sections[4].reason == "table")
        #expect(b.sections[5].kind == .back)
        #expect(b.output.m4b == nil)
    }

    @Test func booksList() throws {
        let list = try decodeFixture(BooksResponse.self, "books")
        #expect(list.books.map(\.id) == ["b_ab12cd34", "b_9f31e0c2"])
        #expect(list.books[0].status == .done)
        #expect(list.books[0].output.folder == "/Users/scottyang/Audiobooks/John Muir – The Yosemite")
        #expect(list.books[1].source == "pdf")
        #expect(list.books[1].hasCover == false)
        #expect(list.books[1].status == .new)
    }

    @Test func take() throws {
        let t = try decodeFixture(Take.self, "take")
        #expect(t.id == "t_0004")
        #expect(t.bookId == "b_ab12cd34")
        #expect(t.number == 4)
        #expect(t.status == "done")
        #expect(t.favorite == false)
        #expect(t.settings.expressiveness == 55)
        #expect(t.passage.sectionId == "s05")
        #expect(t.passage.start == 0)
        #expect(t.passage.end == 3)
        #expect(t.passage.words == 146)
        #expect(t.durationS == 62.1)
        #expect(t.audioUrl == "/studio/takes/t_0004/audio")
        #expect(t.segments.count == 3)
        let s1 = t.segments[0]
        #expect(s1.paragraphId == "s05.p001")
        #expect(s1.startS == 0)
        #expect(s1.endS == 24.6)
        #expect(s1.text.hasPrefix("Few Yosemite visitors"))
        #expect(s1.cues[0] == CueMark(kind: .line, name: "with quiet wonder", start: 0, end: 0))
        #expect(s1.cues[1] == CueMark(kind: .point, name: "pause", start: 301, end: 301))
        #expect(t.segments[1].cues[1] == CueMark(kind: .span, name: "emphasis", start: 195, end: 215))
        let checks = try #require(t.checks)
        #expect(checks.fidelityOk)
        #expect(checks.cues == 6)
        #expect(checks.cuesPer1000 == 41.1)
        #expect(checks.wer == 0.04)
        #expect(checks.droppedEdits == 1)
        #expect(checks.failedUnits == 0)
    }

    @Test func takesListWithFailedTake() throws {
        let list = try decodeFixture(TakesResponse.self, "takes")
        #expect(list.takes.count == 2)
        #expect(list.takes[0].favorite)
        #expect(list.takes[0].checks?.wer == nil)
        #expect(list.takes[0].settings.advanced.allowedKinds == ["point", "span"])
        let failed = list.takes[1]
        #expect(failed.status == "failed")
        #expect(failed.durationS == nil)
        #expect(failed.audioUrl == nil)
        #expect(failed.checks == nil)
        #expect(failed.segments.isEmpty)
    }

    @Test func passages() throws {
        let list = try decodeFixture(PassagesResponse.self, "passages")
        #expect(list.passages.count == 3)
        #expect(list.passages[0] == Passage(sectionId: "s05", start: 0, end: 1, title: "Ch. 3 · A Ride on an Avalanche", words: 468))
    }

    @Test func sectionText() throws {
        let s = try decodeFixture(SectionText.self, "section")
        #expect(s.id == "s05")
        #expect(s.title == "Snow-Storms")
        #expect(s.paragraphs.map(\.kind) == [.heading, .subheading, .text])
        #expect(s.paragraphs[1].text == "A Ride On An Avalanche")
    }

    @Test func paletteAsListOfEntries() throws {
        let p = try decodeFixture(Palette.self, "palette")
        #expect(p.version == 1)
        #expect(p.calibrated)
        #expect(p.point.map(\.name) == ["pause", "long pause", "sighs", "laughs softly"])
        #expect(p.point[1].minLevel == .natural)
        #expect(p.span.map(\.name) == ["emphasis", "slow", "whisper"])
        #expect(p.line.freeForm)
        #expect(p.line.minLevel == .natural)
        #expect(p.line.examples.first == "with quiet wonder")
        let natural = p.allowed(at: .natural)
        #expect(natural.point == ["pause", "long pause"])
        #expect(natural.span == ["emphasis"])
        #expect(natural.line)
        let monotone = p.allowed(at: .monotone)
        #expect(monotone.point == ["pause"])
        #expect(monotone.span.isEmpty)
        #expect(monotone.line == false)
    }

    @Test func paletteAsMapAndBareNames() throws {
        let p = try decodeFixture(Palette.self, "palette_map")
        #expect(p.version == 2)
        #expect(p.calibrated == false)
        #expect(p.point.map(\.name) == ["pause", "long pause"])  // sorted by level, then name
        #expect(p.span.map(\.name) == ["emphasis"])
        #expect(p.span[0].minLevel == .monotone)  // no level given: always allowed
        #expect(p.line.freeForm == false)
        #expect(p.allowed(at: .theatrical).line == false)
    }

    @Test func studioPrefsRoundTrip() throws {
        let prefs = try decodeFixture(StudioPrefs.self, "settings")
        #expect(prefs.batchHoldoffS == 60)
        #expect(prefs.enrichHoldoffS == 300)
        #expect(prefs.outputDir == "~/Audiobooks")
        #expect(prefs.asrCheck)
        #expect(prefs.llmModel == "qwen3.8-27b-mlx")
        #expect(prefs.defaultVoice == "drama3-narrator")
        let json = try #require(String(data: StudioJSON.encode(prefs), encoding: .utf8))
        #expect(json.contains(#""batch_holdoff_s":60"#))
        #expect(json.contains(#""enrich_holdoff_s":300"#))
        #expect(json.contains(#""output_dir":"~\/Audiobooks""#) || json.contains(#""output_dir":"~/Audiobooks""#))
        #expect(json.contains(#""asr_check":true"#))
        #expect(json.contains(#""default_voice":"drama3-narrator""#))
    }

    @Test func voices() throws {
        let v = try decodeFixture(VoicesResponse.self, "offered_voices")
        #expect(v.voices.count == 5)
        #expect(v.voices[0] == Voice(id: "drama3-narrator", name: "Drama 3 · Narrator (BF16)", model: "drama3-bf16"))
    }

    /// The service's own answer (`tests/studio/test_app_fixtures.py` writes it, and fails when a key is lost).
    @Test func theVoiceLibrary() throws {
        let library = try decodeFixture(VoiceLibrary.self, "voices")
        #expect(library.voices.map(\.id) == ["drama3-narrator", "drama3-2008", "drama3-2009", "drama3-2005", "drama3-narrator-int8",
                                             "drama3-zh-d3000", "drama3-q0001"])
        let voices = [0, 1, 5, 6].map { library.voices[$0] }   // two that come with Lectern, a Mandarin one, a described one
        #expect(voices.map(\.name) == ["Drama 3 · Narrator (BF16)", "Drama 3 · Voice 2008 (female)", "Linden", "Harbour"])
        #expect(voices.map(\.language) == [.english, .english, .chinese, .english])
        #expect(voices.map(\.band) == [.unknown, .unknown, .middle, .higher])
        #expect(voices.map(\.f0Hz) == [nil, nil, 170, 230])
        #expect(voices.map(\.made) == [.builtin, .builtin, .drama, .qwen])
        #expect(voices.map(\.description) == [nil, nil, nil, "A bright, quick voice in its twenties"])
        #expect(voices.map(\.defaultFor) == [[.english], [], [.chinese], []])
        #expect(voices.map(\.removable) == [false, false, true, true])
        #expect(voices.map(\.usedBy) == [[.default], [], [.render, .default], []])
        #expect(voices.map { $0.hasSample(in: .english) } == [true, true, false, true])
        #expect(voices.map { $0.hasSample(in: .chinese) } == [false, false, true, false])
        #expect(voices.map(\.shortSample) == [.missing, .missing, .ready, .missing])
        #expect(library.defaults.english == "drama3-narrator" && library.defaults.chinese == "drama3-zh-d3000")
        #expect(library.languages == [.english, .chinese])
        #expect(library.canDesign.drama && !library.canDesign.qwen)

        #expect(library.candidates.map(\.status) == [.candidate, .kept, .candidate, .kept, .revoiceFailed, .rejected, .discarded])
        let new = library.candidates[0], failed = library.candidates[4]
        #expect(new.id == "zh-d3001" && new.language == .chinese && new.method == .drama && new.seed == 3001)
        #expect(new.band == .higher && new.f0Hz == 215 && new.pace == 200 && new.paceUnit == .cpm && new.seconds == 22.5)
        #expect(new.description == nil && new.reason == nil && new.madeAt == 1_798_416_360)
        #expect(failed.method == .qwen && failed.paceUnit == .wpm && failed.reason == "said a word wrong")
        #expect(failed.description == "A bright, quick voice in its twenties")
    }

    /// A newer service's words, and what a voice can lack: nothing blanks the page.
    @Test func anOddVoiceDoesNotBreakTheLibrary() throws {
        let json = #"""
        {"voices": [{"name": "No id"}, {"id": "v1", "language": "klingon", "band": "booming", "made": "magic", "samples": null},
                    {"id": "v2", "name": "", "f0_hz": "high", "default_for": null, "samples": {"english": "cooking"}}],
         "candidates": null, "defaults": {"english": null}}
        """#
        let library = try StudioJSON.decode(VoiceLibrary.self, from: Data(json.utf8))
        #expect(library.voices.map(\.id) == ["v1", "v2"] && library.voices.map(\.name) == ["v1", "v2"])
        #expect(library.voices[0].language == .unknown && library.voices[0].band == .unknown && library.voices[0].made == .unknown)
        #expect(library.voices[1].shortSample == nil)   // a service from before it
        #expect(library.voices[1].f0Hz == nil && !library.voices[1].hasSample(in: .english) && !library.voices[1].removable)
        #expect(library.candidates.isEmpty && library.defaults.english == "" && library.defaults.chinese == "")
        #expect(library.languages.isEmpty && !library.canDesign.drama && !library.canDesign.qwen)
    }

    @Test func voicesJob() throws {
        let job = try decodeFixture(JobSummary.self, "job-voices")
        #expect(job.kind == .voices && job.phase == .voices && job.bookId == nil)
        #expect(job.orderedPhases.map(\.name) == ["voices"] && job.phases["voices"] == PhaseProgress(done: 2, total: 12))
        #expect(job.current == "Voice 3 of 12")
        #expect(job.displayTitle == "New voices" && !job.isQueueKind)
        #expect(abs(job.progress - 2.0 / 12) < 0.001 && job.status == .running && job.etaS == nil && job.settings == nil)
    }

    /// The settings fixture is a service's from before it.
    @Test func theMandarinDefaultVoiceIsNilWhereTheServiceDoesNotKnowIt() throws {
        #expect(try decodeFixture(StudioPrefs.self, "settings").defaultVoiceChinese == nil)
        var fields = try #require(JSONSerialization.jsonObject(with: fixture("settings")) as? [String: Any])
        fields["default_voice_chinese"] = "drama3-zh-d3000"
        let prefs = try StudioJSON.decode(StudioPrefs.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(prefs.defaultVoiceChinese == "drama3-zh-d3000" && prefs.defaultVoice == "drama3-narrator")
        for (value, read) in [("" as Any, String?.some("")), (NSNull(), nil)] {   // none chosen
            fields["default_voice_chinese"] = value
            #expect(try StudioJSON.decode(StudioPrefs.self, from: JSONSerialization.data(withJSONObject: fields)).defaultVoiceChinese == read)
        }
    }

    @Test func styleSettingsEncodeSnakeCaseWithExplicitNull() throws {
        let s = StyleSettings(voice: "drama3-narrator", expressiveness: 35, direction: "Calm.",
                              advanced: AdvancedSettings(paragraphPauseS: 0.75, readTitles: true, allowedKinds: nil))
        let json = try #require(String(data: StudioJSON.encode(s), encoding: .utf8))
        #expect(json == #"{"advanced":{"allowed_kinds":null,"paragraph_pause_s":0.75,"read_titles":true,"sentence_pause_s":0.6},"direction":"Calm.","expressiveness":35,"voice":"drama3-narrator"}"#)
        let back = try StudioJSON.decode(StyleSettings.self, from: Data(json.utf8))
        #expect(back == s)
    }

    @Test func passageEncodesSnakeCase() throws {
        let p = Passage(sectionId: "s05", start: 0, end: 1, title: "Ch. 3 · A Ride on an Avalanche", words: 468)
        let json = try #require(String(data: StudioJSON.encode(p), encoding: .utf8))
        #expect(json.contains(#""section_id":"s05""#))
        #expect(json.contains(#""end":1"#))
    }

    /// The service running today (0.1) has no /studio routes yet; the panel still shows its
    /// real state by mapping /admin/status into the same model.
    @Test func legacyAdminStatusMapsToStudioStatus() throws {
        let legacy = try decodeFixture(LegacyAdminStatus.self, "admin_status_legacy")
        let s = StudioStatus(legacy: legacy)
        #expect(s.service.up)
        #expect(s.service.uptimeS == 812)
        #expect(s.service.version == "legacy")
        #expect(s.models.loaded.map(\.key) == ["drama3-bf16"])
        #expect(s.models.loaded[0].residentGb == 72.7)
        #expect(s.models.busy == nil)
        #expect(s.memory.totalGb == 137.4)
        #expect(s.memory.availableGb == 41.0)
        #expect(s.memory.drama3Gb == 72.7)
        #expect(s.policy.idleUnloadS == 1800)
        #expect(s.llm.reachable == false)
        #expect(s.job == nil)
        #expect(s.isLegacy)
    }

    @Test func libraryItemsCarryTheirChangeTimeAndStaleness() throws {
        let item = try decodeFixture(LibraryItem.self, "library_item_stale")
        #expect(item.updatedAt == 2000 && item.stale)
        let old = try decodeFixture(LibraryInfo.self, "library").items[0]
        #expect(old.updatedAt == nil && !old.stale)
    }
}
