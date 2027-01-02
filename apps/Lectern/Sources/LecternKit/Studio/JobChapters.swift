import SwiftUI

/// A render's chapters in two columns, on Rendering and on a book's Render page: finished (▶, failed paragraphs), being
/// read, still to come. A long title goes on in the next line.
struct JobChapterGrid: View {
    /// nil: there is no book to play from.
    var bookID: String?
    var chapters: [ChapterProgress]

    var body: some View {
        let column = GridItem(.flexible(), spacing: 12, alignment: .top)
        LazyVGrid(columns: [column, column], alignment: .leading, spacing: 0) {
            ForEach(chapters) { JobChapterRow(bookID: bookID, chapter: $0) }
        }
    }
}

private struct JobChapterRow: View {
    @Environment(AppState.self) private var state
    var bookID: String?
    var chapter: ChapterProgress

    var body: some View {
        HStack(spacing: 0) {
            words
            if chapter.status == .done, let bookID { play(bookID) }     // the others' titles have its room
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .frame(minHeight: 28)
        .accessibilityElement(children: .contain)
    }

    private var words: some View {
        HStack(spacing: 7) {
            symbol.font(.system(size: 11)).frame(width: 14)
            Text(chapter.listTitle).lineLimit(3).foregroundStyle(chapter.status == .pending ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .help(chapter.listTitle)   // it may still be cut off
            if chapter.failedUnits > 0 {
                let failed = "\(chapter.failedUnits) paragraph\(chapter.failedUnits == 1 ? "" : "s") failed the speech check"
                Label("\(chapter.failedUnits)", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Tint.orange)
                    .help(([failed] + ChapterStateText.issueLines(chapter.issues)).joined(separator: "\n"))
                    .accessibilityLabel(failed)
            }
            Spacer(minLength: 6)
            switch chapter.status {
            case .done:
                Text(chapter.durationS.map(Format.clock) ?? "").foregroundStyle(.secondary)
            case .running:
                ProgressBar(fraction: chapter.progress, height: 4).frame(width: 46)
                Text(Format.percent(chapter.progress)).foregroundStyle(Tint.blue)
            default:
                Text("—").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: some View {
        switch chapter.status {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(AnyShapeStyle(Tint.green)).accessibilityLabel("Finished")
        case .running: Image(systemName: "circle.lefthalf.filled").foregroundStyle(AnyShapeStyle(Tint.blue)).accessibilityLabel("Being read")
        default: Image(systemName: "circle").foregroundStyle(AnyShapeStyle(.secondary)).accessibilityLabel("Still to come")
        }
    }

    private func play(_ bookID: String) -> some View {
        let isPlaying = state.player.item == .chapter(bookID: bookID, sectionID: chapter.sectionId) && state.player.isPlaying
        return Button {
            Task { await state.toggleChapter(bookID: bookID, sectionID: chapter.sectionId, title: chapter.title) }
        } label: {
            Label("\(isPlaying ? "Pause" : "Play") \(chapter.listTitle)", systemImage: isPlaying ? "pause.fill" : "play.fill")
        }
        .buttonStyle(IconActionStyle(size: 28))
        .help(isPlaying ? "Pause" : "Play this chapter")
    }
}
