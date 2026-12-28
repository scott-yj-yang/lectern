import Foundation
import Testing
@testable import LecternKit

/// The icon-state strip at the bottom of the approved menu bar mockup.
@Suite("Menu bar icon states")
struct MenuBarLabelTests {

    private func status(_ name: String = "status_idle", mutate: (inout StudioStatus) -> Void = { _ in }) throws -> StudioStatus {
        var s = try decodeFixture(StudioStatus.self, name)
        mutate(&s)
        return s
    }

    private func job(phase: JobPhase, status: JobStatus = .running, reason: PauseReason? = nil, progress: Double) throws -> JobSummary {
        var j = try decodeFixture(JobSummary.self, "job")
        j.phase = phase
        j.status = status
        j.pauseReason = reason
        j.progress = progress
        return j
    }

    @Test func nothingInMemoryIsADimmedWaveform() throws {
        let m = MenuBarLabelModel(status: try status(), connection: .live)
        #expect(m.symbols == ["waveform"])
        #expect(m.text == nil)
        #expect(m.dimmed)
    }

    @Test func drama3LoadedShowsWholeGigabytes() throws {
        let s = try status("status") { $0.job = nil; $0.models.busy = nil }
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.symbols == ["waveform"])
        #expect(m.text == "72 GB")
        #expect(m.dimmed == false)
    }

    @Test func enrichingShowsSparkles() throws {
        let s = try status("status") { $0.job = try? self.job(phase: .enrich, progress: 0.12) }
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.symbols == ["sparkles"])
        #expect(m.text == "12%")
    }

    @Test func narratingShowsWaveformAndPercent() throws {
        let s = try status("status")
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.symbols == ["waveform"])
        #expect(m.text == "41%")
        #expect(m.dimmed == false)
    }

    @Test func zoteroPauseShowsBookAndPause() throws {
        let s = try status("status") { $0.job = try? self.job(phase: .narrate, status: .paused, reason: .zotero, progress: 0.41) }
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.symbols == ["book", "pause.fill"])
        #expect(m.text == "41%")
    }

    @Test func waitingForZoteroHoldOffAlsoShowsBook() throws {
        let s = try status("status") { $0.job = try? self.job(phase: .enrich, status: .waiting, reason: .zotero, progress: 0.05) }
        #expect(MenuBarLabelModel(status: s, connection: .live).symbols == ["book", "pause.fill"])
    }

    /// Somebody heard a voice's sample: the render waits, and nobody is reading.
    @Test func waitingAfterAVoicesSampleIsAPlainPause() throws {
        let s = try status("status") {
            $0.job = try? self.job(phase: .enrich, status: .waiting, reason: .zotero, progress: 0.41)
            $0.job?.message = "Paused for a voice's sample; goes on after a quiet minute"
        }
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.symbols == ["pause.circle"] && m.accessibilityLabel == "Lectern, 41%")
        #expect(s.job?.isHeldForZotero == false)
    }

    @Test func finishedJobFallsBackToMemoryState() throws {
        let s = try status("status") { $0.job = try? self.job(phase: .package, status: .done, progress: 1.0); $0.models.busy = nil }
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.text == "72 GB")
    }

    @Test func loadingShowsHourglass() throws {
        let s = try status { $0.models.busy = "load:drama3-bf16" }
        let m = MenuBarLabelModel(status: s, connection: .live)
        #expect(m.symbols == ["hourglass"])
    }

    @Test func serviceDownShowsSpeakerSlash() {
        let m = MenuBarLabelModel(status: nil, connection: .unreachable("Connection refused"))
        #expect(m.symbols == ["speaker.slash"])
        #expect(m.text == nil)
        #expect(m.dimmed == false)
    }
}
