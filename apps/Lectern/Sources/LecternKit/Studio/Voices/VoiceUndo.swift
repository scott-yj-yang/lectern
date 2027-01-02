import SwiftUI

// Undo for Discard: where a new voice stood there is a line with Undo, for a while.

/// New voices discarded at once: one by its own Discard, or all those made earlier.
struct DiscardedVoices: Equatable, Identifiable, Sendable {
    /// As they were: these come back.
    var candidates: [VoiceCandidate]
    /// With Discard all…: one line for all of them, under your voices.
    var isAll: Bool
    /// Undo is on its way.
    var isGoing = false

    var id: String { (isAll ? "all:" : "one:") + (candidates.first?.id ?? "") }

    /// "Voice 3001 discarded", "154 new voices discarded"
    var title: String { (candidates.count == 1 ? candidates[0].title : "\(candidates.count) new voices") + " discarded" }
}

extension VoicesPageState {
    /// Those whose line stands in their own place.
    var discardedInPlace: [VoiceCandidate] { discarded.filter { !$0.isAll }.flatMap(\.candidates) }

    func discard(of id: String) -> DiscardedVoices? { discarded.first { !$0.isAll && $0.candidates.contains { $0.id == id } } }
}

enum VoiceUndo {
    /// Said over a service from before Undo.
    static let needsUpdate = "This Lectern service can't undo a discard. Update Lectern on the Mac it runs on, then restart the service. "
        + "The recording is still on the Studio."
}

extension AppState {
    /// Puts them back as they were. One that is back already is no reason to stop; at anything else it stops, an alert says
    /// why, and the line stays for those that are left, unless the service can't do it at all.
    func undoDiscard(_ discarded: DiscardedVoices) async {
        guard let i = voicesPage.discarded.firstIndex(where: { $0.id == discarded.id }), !voicesPage.discarded[i].isGoing else { return }
        voicesPage.discarded[i].isGoing = true
        let generation = connectionGeneration
        var left = voicesPage.discarded[i].candidates
        do {
            while let next = left.first {
                do { try await fromService { try await $0.restoreCandidate(id: next.id) } } catch APIClientError.http(409, _) {}
                // At once, so that its row takes the line's place: the list is read again after the last one.
                if let at = voiceLibrary?.candidates.firstIndex(where: { $0.id == next.id }) { voiceLibrary?.candidates[at] = next }
                left.removeFirst()
            }
        } catch {
            if case APIClientError.http(404, let why) = error { left = why == VoiceUndo.needsUpdate ? [] : Array(left.dropFirst()) }
            report(error)
        }
        guard generation == connectionGeneration else { return }   // another Studio's page
        if let now = voicesPage.discarded.firstIndex(where: { $0.id == discarded.id }) {
            if left.isEmpty { voicesPage.discarded.remove(at: now) } else {
                (voicesPage.discarded[now].candidates, voicesPage.discarded[now].isGoing) = (left, false)
            }
        }
        await loadVoiceLibrary()
    }
}

/// "Voice 3001 discarded", and Undo beside it: not where Discard was, or a double-click there would take it back.
struct DiscardedLine: View {
    @Environment(AppState.self) private var state
    var discarded: DiscardedVoices

    init(_ discarded: DiscardedVoices) { self.discarded = discarded }

    var body: some View {
        HStack(spacing: 10) {
            Text(discarded.title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            Button("Undo") { Task { await state.undoDiscard(discarded) } }
                .buttonStyle(SecondaryActionStyle())
                .disabled(discarded.isGoing)
                .accessibilityLabel("Undo: \(discarded.title)")
            Spacer(minLength: 0)
        }
        .padding(.leading, 10 + 32 + 10)   // under the names of the voices around it
        .padding(.trailing, 10)
        .frame(height: VoiceRow.height)
    }
}

/// The lines go a while after the last Discard; not under the pointer, where the rows below would move up as you click.
struct DiscardedLinesGo: ViewModifier {
    @Environment(AppState.self) private var state
    var after: Duration

    @State private var isPointerThere = false

    private struct Clock: Equatable {
        var lines: [String]
        var isHeld: Bool
    }

    func body(content: Content) -> some View {
        let lines = state.voicesPage.discarded
        content
            .onHover { isPointerThere = $0 }
            .task(id: Clock(lines: lines.map(\.id), isHeld: isPointerThere || lines.contains(where: \.isGoing))) {
                guard !lines.isEmpty, !isPointerThere, !lines.contains(where: \.isGoing),
                      (try? await Task.sleep(for: after)) != nil else { return }
                state.voicesPage.discarded = []
            }
    }
}
