import SwiftUI

/// A book's download state as a chip: "Downloaded", "Partly downloaded", "Updating…", "Update available".
struct DownloadBadgeChip: View {
    var badge: DownloadBadge

    var body: some View {
        Label(badge.title, systemImage: Self.icon(badge))
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(Self.color(badge))
            .background(Capsule().fill(Self.color(badge).opacity(0.14)))
            .fixedSize()
            .help(help)
            .accessibilityLabel(badge.title)
    }

    /// The badge's symbol and color (also the cover grid's download badge).
    static func icon(_ badge: DownloadBadge) -> String {
        switch badge {
        case .downloaded: return "arrow.down.circle.fill"
        case .partly: return "arrow.down.circle.dotted"
        case .updating: return "arrow.triangle.2.circlepath"
        case .updateAvailable: return "exclamationmark.arrow.circlepath"
        }
    }

    static func color(_ badge: DownloadBadge) -> Color {
        switch badge {
        case .downloaded: return Tint.green
        case .partly: return Color(hex: 0x40C8E0)
        case .updating: return Tint.blue
        case .updateAvailable: return Tint.orange
        }
    }

    private var help: String {
        switch badge {
        case .downloaded: return "Stored on this Mac: reads and plays without the Studio"
        case .partly(let have, let rendered): return "\(have) of \(rendered) rendered chapters are stored on this Mac"
        case .updating: return "Downloading"
        case .updateAvailable(let n): return "\(n) chapter\(n == 1 ? "" : "s") re-rendered on the Studio since the download"
        }
    }
}

/// One rendered chapter's download: the arrow to download it, a progress ring while it comes, its size once stored, and
/// "Update available" when the Studio has a newer render.
struct ChapterDownloadButton: View {
    @Environment(AppState.self) private var state
    var bookID: String
    var section: BookSection

    var body: some View {
        if section.rendered == nil {
            EmptyView()
        } else {
            switch state.chapterDownloads[AppState.readingKey(bookID, section.id)] {
            case nil:
                Button { fetch() } label: { Image(systemName: "arrow.down.circle") }
                    .buttonStyle(.borderless)
                    .disabled(state.isOffline)
                    .help("Download this chapter for offline listening")
                    .accessibilityLabel("Download \(section.displayTitle)")
            case .queued?:
                Image(systemName: "clock").foregroundStyle(.secondary)
                    .help("Waiting to download").accessibilityLabel("Waiting to download")
            case .downloading(let fraction)?:
                ProgressRing(fraction: fraction)
                    .help("Downloading \(Format.percent(fraction))")
                    .accessibilityLabel("Downloading \(Format.percent(fraction))")
            case .downloaded(let bytes)?:
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.green)
                    Text(Format.bytes(bytes)).font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
                }
                .help("Stored on this Mac")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Downloaded, \(Format.bytes(bytes))")
            case .updateAvailable?:
                Button { fetch() } label: {
                    Label("Update available", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10.5, weight: .medium)).lineLimit(1)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Tint.orange)
                .disabled(state.isOffline)
                .help("The Studio re-rendered this chapter; download the new audio")
            }
        }
    }

    private func fetch() { state.downloads?.downloadChapters([section.id], bookID: bookID) }
}

/// A small ring that fills as a download comes in.
struct ProgressRing: View {
    var fraction: Double
    var size: CGFloat = 14

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.15), lineWidth: 2)
            Circle().trim(from: 0, to: max(0.03, min(1, fraction)))
                .stroke(Tint.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

/// Tune, Render and Rendering need the Studio: offline they say so.
struct NeedsStudioView: View {
    var body: some View {
        ContentUnavailableView("Needs the Studio", systemImage: "network.slash",
                               description: Text("This works while the Studio is reachable."))
    }
}
