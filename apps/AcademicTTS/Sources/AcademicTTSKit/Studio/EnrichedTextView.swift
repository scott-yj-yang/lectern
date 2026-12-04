import SwiftUI

/// The take's text with cue pills; the paragraph under the player's time is highlighted and
/// scrolled into view; clicking a paragraph plays from there.
struct EnrichedTextView: View {
    var take: Take
    var mode: TextMode
    var playingIndex: Int?
    var onTapSegment: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(take.segments.enumerated()), id: \.offset) { i, segment in
                        CueText(attributed: CueLayout.attributed(segment: segment, index: i, mode: mode,
                                                                 highlighted: i == playingIndex))
                            .frame(maxWidth: 720, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { onTapSegment(i) }
                            .help("Play from this paragraph")
                            .id(i)
                    }
                    if playingIndex != nil, take.segments.count > 1 {
                        Text("The highlighted paragraph is playing now")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: playingIndex) { _, index in
                guard let index else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }
}

/// Custom text attributes the renderer reads (SwiftUI `Text` can't carry AttributedString keys).
struct PillMark: TextAttribute { var style: CueStyle }
struct NowMark: TextAttribute {}
struct SpanMark: TextAttribute {}

/// Draws an AttributedString from `CueLayout`, with rounded cue pills, span tint and the
/// playing-paragraph highlight.
struct CueText: View {
    var attributed: AttributedString

    var body: some View {
        text
            .lineSpacing(9)
            .textRenderer(CueTextRenderer())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var text: Text {
        var result = Text("")
        for run in attributed.runs {
            var piece = Text(AttributedString(attributed[run.range]))
            if let pill = run[CuePillKey.self], pill.style != .spanLabel {
                piece = piece.customAttribute(PillMark(style: pill.style))
            }
            if run[SpanCueKey.self] != nil { piece = piece.customAttribute(SpanMark()) }
            if run[NowPlayingKey.self] == true { piece = piece.customAttribute(NowMark()) }
            result = Text("\(result)\(piece)")
        }
        return result
    }
}

struct CueTextRenderer: TextRenderer {
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        // Backgrounds first (highlight, span tint, pills), then the glyphs on top.
        for line in layout {
            for run in line {
                let rect = run.typographicBounds.rect
                if run[NowMark.self] != nil {
                    ctx.fill(Path(roundedRect: rect.insetBy(dx: -2, dy: -3), cornerRadius: 4),
                             with: .color(.primary.opacity(0.07)))
                }
                if run[SpanMark.self] != nil {
                    ctx.fill(Path(roundedRect: rect.insetBy(dx: 0, dy: -1), cornerRadius: 2), with: .color(Tint.blue.opacity(0.16)))
                }
                if let pill = run[PillMark.self] {
                    let background: Color = pill.style == .pause ? .primary.opacity(0.1) : pill.style.tint.opacity(0.22)
                    ctx.fill(Path(roundedRect: rect.insetBy(dx: 0, dy: -1), cornerRadius: 5), with: .color(background))
                }
            }
        }
        for line in layout {
            for run in line { ctx.draw(run) }
        }
    }
}

#Preview("Enriched text") {
    EnrichedTextView(take: PreviewData.takes[0], mode: .cues, playingIndex: 1, onTapSegment: { _ in })
        .frame(width: 640, height: 520)
}
