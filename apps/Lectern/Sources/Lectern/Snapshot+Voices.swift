import LecternKit
import AppKit
import SwiftUI

extension Snapshot {
    /// The Voices page: listening and comparing, new voices coming in, its sheets, the smallest window, another Mac, nothing
    /// there yet; and the voice menus of a Chinese book.
    static func voiceShots(state: AppState, window: NSWindow, suffix: String, to dir: URL, shot: (String, Double) async -> Void) async {
        let (library, size, page) = (state.voiceLibrary, window.frame.size, state.page)
        state.goVoices()
        state.voicesPage.language = .chinese
        state.voiceLibrary?.candidates = []
        if let voice = library?.voices.first(where: { $0.band == .middle }) {
            await state.playSample(voice: voice, language: .chinese)
            state.player.seek(to: 3)
        }
        await shot("voices", 1.2)
        state.stopPlayback()
        // New voices coming in; two ticked.
        state.voiceLibrary = library
        for voice in library?.voices.prefix(2) ?? [] { state.voicesPage.ticks.toggle(voice.id) }
        state.jobs[PreviewData.voicesJob.id] = PreviewData.voicesJob
        window.setContentSize(NSSize(width: 1000, height: 600))
        await shot("voices-candidates-small", 1.2)
        window.setContentSize(size)
        await shot("voices-candidates", 1.2)
        state.voicesPage.sheet = .new(.chinese)
        await sheetShot(of: window, to: dir.appendingPathComponent("voices-new-\(suffix).png"))
        state.voicesPage.sheet = nil
        await sheetCloses(on: window)
        // Rendering meanwhile: the render has stepped aside.
        let (jobs, status) = (state.jobs, state.status)
        state.status?.job = PreviewData.voicesJob
        for job in jobs.values where job.kind == .render && job.status == .running {
            state.jobs[job.id]?.status = .paused
            state.jobs[job.id]?.pauseReason = .take
            state.jobs[job.id]?.message = "Paused while new voices are made"
        }
        state.goRendering()
        await shot("voices-rendering", 1.2)
        // One that hasn't begun, and nothing else in the queue.
        let queue = state.queue
        if let next = state.liveQueue.jobs.first(where: { $0.job.status == .queued }) { state.queue?.jobs = [next] }
        await shot("voices-next-up", 1.2)
        // The queue paused meanwhile, in the smallest window that shows the waiting books.
        state.queue = queue
        state.queue?.held = true
        for var job in state.jobs.values where job.pauseReason == .take {
            (job.status, job.pauseReason, job.message) = (.queued, .held, nil)
            state.jobs[job.id] = job
        }
        window.setContentSize(NSSize(width: 1000, height: 1300))
        await shot("voices-queue-paused", 1.2)
        window.setContentSize(size)
        state.queue = queue
        (state.jobs, state.status) = (jobs, status)
        state.jobs[PreviewData.voicesJob.id] = nil
        state.voicesPage = VoicesPageState()
        state.page = page

        host(NewVoicesSheet(language: .chinese, method: .qwen, description: "Calm and clear, like a museum guide.").environment(state),
             to: dir.appendingPathComponent("voices-new-described-\(suffix).png"))
        if let new = library?.candidates.first {
            host(VoiceNameSheet(keep: new, in: state).environment(state), to: dir.appendingPathComponent("voices-keep-\(suffix).png"))
        }
        let small = CGSize(width: 788, height: 560)   // what the smallest window leaves it
        let remote = PreviewData.appState(remote: true)
        var made = PreviewData.voicesJob
        made.status = .done   // a batch to listen to there, and to decide on at the Studio
        remote.jobs[made.id] = made
        host(VoicesPage().environment(remote), size: small, to: dir.appendingPathComponent("voices-remote-\(suffix).png"))
        let empty = PreviewData.appState()
        empty.voiceLibrary = VoiceLibrary(canDesign: .init(drama: true, qwen: true))
        host(VoicesPage().environment(empty), size: small, to: dir.appendingPathComponent("voices-empty-\(suffix).png"))
        // Enough voices for the filter; two compared over a service that can't have them say the same words.
        let many = PreviewData.appState(), voices = many.voiceLibrary?.voices ?? []
        many.voiceLibrary?.voices = voices.map { voice in
            var old = voice
            old.shortSample = nil
            return old
        } + (1...5).map { StudioVoice(id: "more\($0)", name: ["Alder", "Basalt", "Cedar (evening)", "Ember", "雪松 (柔和)"][$0 - 1], language: .chinese,
                                      band: .middle, made: .drama, removable: true) }
        many.voicesPage.language = .chinese
        for id in ["drama3-chinese-linden", "drama3-narrator"] { many.voicesPage.ticks.toggle(id) }
        host(VoicesPage().environment(many), size: small, to: dir.appendingPathComponent("voices-compare-\(suffix).png"))
        // One just kept, one just discarded, two being compared; the sidebar with new ones that wait.
        let decided = PreviewData.appState()
        decided.jobs[made.id] = made
        host(LibrarySidebar(importAction: {}).environment(decided), size: CGSize(width: 230, height: 420),
             to: dir.appendingPathComponent("voices-sidebar-\(suffix).png"))
        PreviewData.keptAndDiscarded(in: decided)
        decided.voicesPage.language = .english
        let pair = Array((decided.voiceLibrary?.voices ?? []).prefix(2))
        for voice in pair { decided.voicesPage.ticks.toggle(voice.id) }
        if pair.count == 2 { await decided.compareVoices(pair[0], pair[1], language: .english) }
        host(VoicesPage().environment(decided), size: CGSize(width: 788, height: 1120), to: dir.appendingPathComponent("voices-decided-\(suffix).png"))
        // A job that broke off, and one that waits; the menu bar panel while voices are made.
        let broken = PreviewData.appState()
        var failed = PreviewData.voicesJob
        (failed.status, failed.message) = (.failed, "RuntimeError: the model gave no audio")
        broken.jobs[failed.id] = failed
        host(VoicesPage().environment(broken), size: small, to: dir.appendingPathComponent("voices-failed-\(suffix).png"))
        let making = PreviewData.appState()
        making.jobs = [PreviewData.voicesJob.id: PreviewData.voicesJob]
        making.status?.job = PreviewData.voicesJob
        making.status?.zotero.active = false
        host(PanelView().environment(making), to: dir.appendingPathComponent("voices-panel-\(suffix).png"))
        host(ServiceDetails().environment(making), to: dir.appendingPathComponent("voices-service-\(suffix).png"))
        // A search with a batch under way: what it finds comes first.
        many.jobs[PreviewData.voicesJob.id] = PreviewData.voicesJob
        many.voicesPage.query = "Linden"
        host(VoicesPage().environment(many), size: small, to: dir.appendingPathComponent("voices-find-\(suffix).png"))
        // Made with the command line, before there was a job: under your voices.
        let earlier = PreviewData.appState()
        earlier.voiceLibrary?.voices.removeAll { $0.language == .english }
        earlier.voiceLibrary?.candidates += (1...3).map {
            VoiceCandidate(id: "d300\($0)", language: .english, method: .drama, seed: 3000 + $0, band: $0 == 2 ? .higher : .lower, pace: 150,
                           paceUnit: .wpm, seconds: 19, madeAt: Double($0))
        }
        host(VoicesPage().environment(earlier), size: CGSize(width: 788, height: 900), to: dir.appendingPathComponent("voices-earlier-\(suffix).png"))
        host(VoiceMenuGallery(state: state).environment(state), to: dir.appendingPathComponent("voices-menu-\(suffix).png"))
        let live = PreviewData.appState()
        if let i = live.books.firstIndex(where: { $0.id == PreviewData.bookID }) { live.books[i].textLanguage = .chinese }
        host(LiveVoiceList(bookID: PreviewData.bookID) {}.environment(live), to: dir.appendingPathComponent("voices-live-menu-\(suffix).png"))
    }
}

/// The voice of a Chinese book: an English one chosen, with its note, and the open list.
private struct VoiceMenuGallery: View {
    var state: AppState

    var body: some View {
        let voice = "drama3-2008", items = VoiceField.items(state, language: .chinese, current: voice)
        HStack(alignment: .top, spacing: 24) {
            VoiceField(voice: .constant(voice), language: .chinese).frame(width: 292)
            MenuFieldPopover("Voice", list: MenuFieldList(items: items, selection: voice, at: "drama3-chinese-linden"), items: items, selection: voice,
                             width: 292, choose: { _ in }, close: {}) { VoiceField.play($0, state: state, language: .chinese) }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.15)))
        }
        .padding(20)
    }
}
