import LecternKit
import AppKit
import SwiftUI

extension Snapshot {
    /// The Voices page: listening and comparing, new voices coming in, its sheets, the smallest window, another Mac, nothing
    /// there yet; and the voice menu of a Chinese book.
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
        state.jobs[PreviewData.voicesJob.id] = nil
        state.voicesPage = VoicesPageState()
        state.page = page

        host(NewVoicesSheet(language: .chinese, method: .qwen, description: "Calm and clear, like a museum guide.").environment(state),
             to: dir.appendingPathComponent("voices-new-described-\(suffix).png"))
        if let new = library?.candidates.first {
            host(VoiceNameSheet(keep: new, in: state).environment(state), to: dir.appendingPathComponent("voices-keep-\(suffix).png"))
        }
        let small = CGSize(width: 788, height: 560)   // what the smallest window leaves it
        host(VoicesPage().environment(PreviewData.appState(remote: true)), size: small, to: dir.appendingPathComponent("voices-remote-\(suffix).png"))
        let empty = PreviewData.appState()
        empty.voiceLibrary = VoiceLibrary(canDesign: .init(drama: true, qwen: true))
        host(VoicesPage().environment(empty), size: small, to: dir.appendingPathComponent("voices-empty-\(suffix).png"))
        host(VoiceMenuGallery(state: state).environment(state), to: dir.appendingPathComponent("voices-menu-\(suffix).png"))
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
