import SwiftUI

/// The last batch, over all voices while there is something to decide on: how far the job is, each with ▶, Keep… and
/// Discard, and what wasn't usable. Another Mac can listen.
struct CandidateList: View {
    @Environment(AppState.self) private var state
    var list: NewVoiceList

    @State private var showsRejected = false

    var body: some View {
        let running = state.voicesJobs, failed = state.failedVoicesJob
        if !list.isEmpty || !running.isEmpty || failed != nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VoicesHeading("New voices")
                    ChangedOnTheStudio()
                }
                if let failed { FailedVoicesRow(job: failed) }
                ForEach(running) { VoicesJobRow(job: $0, isBehind: $0.id != running.first?.id) }
                if !list.fresh.isEmpty { VoicesCard(list.fresh) { CandidateOrUndo(candidate: $0) } }
                if !list.rejected.isEmpty {
                    DisclosureRow(list.rejectedTitle, isOpen: $showsRejected)
                    if showsRejected { reasons(list.rejected) }
                }
            }
            .padding(.bottom, 20)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("New voices")
        }
    }

    private func reasons(_ candidates: [VoiceCandidate]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(candidates) { candidate in
                Text("\(candidate.title), \(candidate.language.title): \(candidate.reason ?? "not usable")")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 18)
        .padding(.bottom, 4)
    }
}

/// New voices from before the last batch, or made with the command line: under your voices, in groups like theirs. There can
/// be a hundred.
struct EarlierVoices: View {
    @Environment(AppState.self) private var state
    var candidates: [VoiceCandidate]
    /// Until you open or close it yourself.
    var opens: Bool
    var first: VoiceLanguage

    @State private var isOpen: Bool?
    @State private var isAsking = false
    @State private var isGoing = false

    var body: some View {
        let shown = isOpen ?? opens
        let waiting = candidates.filter { state.voicesPage.discard(of: $0.id) == nil }
        HStack(spacing: 8) {
            DisclosureRow("New voices made earlier", count: waiting.count, isOpen: Binding(get: { shown }, set: { isOpen = $0 }))
            if shown {
                ChangedOnTheStudio()
                if state.controls.voiceChanges, waiting.count > 1 { discardAll(waiting) }
            }
        }
        .padding(.bottom, 8)
        if shown { CandidateGroups(candidates: candidates, first: first) }
    }

    private func discardAll(_ candidates: [VoiceCandidate]) -> some View {
        Button("Discard all…") { isAsking = true }
            .buttonStyle(SecondaryActionStyle())
            .disabled(isGoing)
            .accessibilityHint("The \(candidates.count) made earlier")
            .confirmationDialog("Discard \(candidates.count) new voices?", isPresented: $isAsking) {
                Button("Discard \(candidates.count) voices", role: .destructive) {
                    isGoing = true
                    Task {
                        await state.discardCandidates(candidates)
                        isGoing = false
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Those made earlier leave this list. Their recordings stay on the Studio.")
            }
    }
}

/// New voices under headings, as the voices are. The page builds every row it has, so a long list comes in parts.
struct CandidateGroups: View {
    /// In debug 154 rows take 0.1 s.
    static let part = 100

    var candidates: [VoiceCandidate]
    var first: VoiceLanguage

    @State private var shown = part

    var body: some View {
        ForEach(VoiceGroups.first(shown, of: VoiceGroups.make(candidates, first: first))) { group in
            VStack(alignment: .leading, spacing: 8) {
                VoicesHeading("\(group.language.title), \(group.title.lowercased())")
                VoicesCard(group.candidates) { CandidateOrUndo(candidate: $0) }
            }
            .padding(.bottom, 20)
        }
        let more = min(Self.part, candidates.count - shown)
        if more > 0 {
            Button("Show \(more) more") { shown += Self.part }.buttonStyle(SecondaryActionStyle()).padding(.bottom, 20)
        }
    }
}

/// Said beside new voices on another Mac, where they have no buttons.
private struct ChangedOnTheStudio: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if !state.controls.voiceChanges {
            Text("Keep or discard them on the Studio.").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
        }
    }
}

/// The job that makes voices: which one it is at, how long it still takes, and Cancel.
private struct VoicesJobRow: View {
    @Environment(AppState.self) private var state
    var job: JobSummary
    /// Another one goes first.
    var isBehind: Bool

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Making voices").font(.system(size: 13, weight: .semibold))
                    Text(VoiceText.progress(job, isBehind: isBehind)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if job.status == .running { Text(Format.eta(job.etaS)).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize() }
                }
                ProgressBar(fraction: job.progress, color: job.status == .running ? Tint.blue : .gray, height: 6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Making voices")
            .accessibilityValue([VoiceText.progress(job, isBehind: isBehind), Format.percent(job.progress),
                                 job.status == .running ? Format.eta(job.etaS) : ""].filter { !$0.isEmpty }.joined(separator: ", "))
            if job.status == .paused {
                Button("Resume") { Task { await state.resume(job) } }.buttonStyle(SecondaryActionStyle())
            }
            Button("Cancel") { Task { await state.cancel(job) } }
                .buttonStyle(SecondaryActionStyle())
                .help("Stop here. The voices made so far stay.")
                .accessibilityLabel("Cancel making voices")
        }
        .styleCardSurface()
    }
}

/// A job that broke off. The voices it made are listed; it can go on with the others.
private struct FailedVoicesRow: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(VoiceText.progress(job)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(VoiceText.whatWentWrong(job.message)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Resume") { Task { await state.resume(job) } }
                .buttonStyle(SecondaryActionStyle())
                .accessibilityLabel("Resume making voices")
            Button("Dismiss") { state.dismiss(job) }
                .buttonStyle(SecondaryActionStyle())
        }
        .styleCardSurface()
    }
}

/// Its row or, just discarded, the line that says so, as high: nothing moves.
private struct CandidateOrUndo: View {
    @Environment(AppState.self) private var state
    var candidate: VoiceCandidate

    var body: some View {
        if let discarded = state.voicesPage.discard(of: candidate.id) { DiscardedLine(discarded) } else { CandidateRow(candidate: candidate) }
    }
}

private struct CandidateRow: View {
    @Environment(AppState.self) private var state
    var candidate: VoiceCandidate
    /// Discard is on its way: a second click has nothing left to discard.
    @State private var isGoing = false

    var body: some View {
        HStack(spacing: 10) {
            SampleButton(.new(candidate))
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.title).font(.system(size: 13, weight: .semibold))
                Text(VoiceText.line(candidate)).font(.system(size: 12)).foregroundStyle(.secondary).help(VoiceText.line(candidate))
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if state.sampleState(AppState.item(candidate)) == .playing { VoiceLevel() }
            if state.controls.voiceChanges {
                Button("Keep…") { state.voicesPage.sheet = .keep(candidate) }
                    .buttonStyle(SecondaryActionStyle())
                    .accessibilityLabel("Keep \(candidate.title)")
                Button("Discard") {
                    isGoing = true
                    Task {
                        await state.discardCandidate(candidate)
                        isGoing = false
                    }
                }
                .buttonStyle(SecondaryActionStyle())
                .disabled(isGoing)
                .help("Takes it off the list. Its recording stays on the Studio.")
                .accessibilityLabel("Discard \(candidate.title)")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: VoiceRow.height)
    }
}
