import SwiftUI

/// The new voices, over all others while there are any: how far the job is, each with ▶, Keep… and Discard, and what
/// wasn't usable. Another Mac can listen.
struct CandidateList: View {
    @Environment(AppState.self) private var state
    var candidates: [VoiceCandidate]

    /// nil until you open or close it yourself.
    @State private var showsEarlier: Bool?
    @State private var showsRejected = false

    var body: some View {
        let list = NewVoiceList(candidates, jobs: state.jobs.values.filter { $0.kind == .voices })
        let running = state.voicesJobs
        if !list.isEmpty || !running.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VoicesHeading("New voices")
                    if !state.controls.voiceChanges {
                        Text("Keep or discard them on the Studio.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                ForEach(running) { VoicesJobRow(job: $0) }
                rows(list.fresh)
                if !list.earlier.isEmpty {
                    let isOpen = showsEarlier ?? list.opensEarlier
                    DisclosureRow("Made earlier", count: list.earlier.count, isOpen: Binding(get: { isOpen }, set: { showsEarlier = $0 }))
                    if isOpen { rows(list.earlier) }
                }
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

    @ViewBuilder private func rows(_ candidates: [VoiceCandidate]) -> some View {
        if !candidates.isEmpty { VoicesCard(candidates) { CandidateRow(candidate: $0) } }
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

/// The job that makes voices: which one it is at, how long it still takes, and Cancel.
private struct VoicesJobRow: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Making voices").font(.system(size: 13, weight: .semibold))
                    Text(VoiceText.progress(job)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if job.status == .running { Text(Format.eta(job.etaS)).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize() }
                }
                ProgressBar(fraction: job.progress, color: job.status == .running ? Tint.blue : .gray, height: 6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Making voices")
            .accessibilityValue("\(VoiceText.progress(job)), \(Format.percent(job.progress))")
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
                .accessibilityLabel("Discard \(candidate.title)")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: VoiceRow.height)
    }
}
