import SwiftUI

/// Takes of the selected book, newest first: play, ★ favorite, select to show its text. A take
/// being generated shows its job's progress.
struct TakesList: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            InspectorLabel("Takes")
            let job = state.activeTakeJob(bookID: book.id)
            if let job, state.take(for: job) == nil {
                // The service hasn't listed the new take yet.
                GeneratingRow(number: state.takeNumber(for: job),
                              expressiveness: job.settings?.expressiveness ?? state.draft.expressiveness, job: job)
            }
            let takes = state.takes(for: book.id)
            if takes.isEmpty && job == nil {
                Text("No takes yet. Pick a passage and generate one; try a few levels and compare with A/B.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(takes) { take in
                if let job, job.takeId == take.id {
                    GeneratingRow(number: take.number, expressiveness: take.settings.expressiveness, job: job)
                } else {
                    TakeRow(take: take, selected: take.id == state.selectedTakeID)
                }
            }
        }
    }
}

private struct GeneratingRow: View {
    var number: Int
    var expressiveness: Int
    var job: JobSummary

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text("Take \(number) · Expr \(expressiveness)")
                Text(job.status == .running ? "\(job.phase?.title ?? "Working")… \(Format.percent(job.progress))" : PauseText.describe(job))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

private struct TakeRow: View {
    @Environment(AppState.self) private var state
    var take: Take
    var selected: Bool

    private var isPlaying: Bool { state.player.takeID == take.id && state.player.isPlaying }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if state.player.takeID == take.id { state.player.togglePlay() } else { Task { await state.play(take: take) } }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(selected ? .white : .primary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(selected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.14))))
            }
            .buttonStyle(.plain)
            .disabled(!take.isPlayable)
            .accessibilityLabel(isPlaying ? "Pause Take \(take.number)" : "Play Take \(take.number)")

            VStack(alignment: .leading, spacing: 1) {
                Text("Take \(take.number) · \(take.summary)").lineLimit(1)
                Group {
                    switch take.status {
                    case "done": Text(detail)
                    case "failed": Text("failed").foregroundStyle(Tint.red)
                    default: Text(take.status)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button { Task { await state.setFavorite(take, !take.favorite) } } label: {
                Image(systemName: take.favorite ? "star.fill" : "star")
                    .foregroundStyle(take.favorite ? Tint.orange : .secondary)
            }
            .buttonStyle(.plain)
            .help(take.favorite ? "Remove from favorites" : "Mark as favorite")
            .accessibilityLabel(take.favorite ? "Favorite" : "Not favorite")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Tint.blue.opacity(0.22) : .clear))
        .opacity(take.status == "done" ? 1 : 0.6)
        .contentShape(Rectangle())
        .onTapGesture { state.selectedTakeID = take.id }
        .contextMenu {
            Button("Use These Settings for the Next Take") { state.adoptSettings(of: take) }
            Button("Use Take \(take.number) for the Whole Book") { state.useForWholeBook(take) }
                .disabled(!take.isPlayable)
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let d = take.durationS { parts.append(Format.clock(d)) }
        parts.append(state.voiceName(take.settings.voice))
        if take.favorite { parts.append("★ favorite") }
        return parts.joined(separator: " · ")
    }
}
