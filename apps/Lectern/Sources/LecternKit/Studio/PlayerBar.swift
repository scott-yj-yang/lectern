import SwiftUI

/// Play/pause, time, waveform scrubber, rate (1× / 1.25× / 1.5×) and the A/B pair you chose:
/// "A Warm, slower ⇄ B Take 3" switches takes at the same word (⌘B).
struct PlayerBar: View {
    @Environment(AppState.self) private var state
    /// The take shown above (played if nothing is loaded yet).
    var take: Take?

    private var player: AudioPlayer { state.player }

    var body: some View {
        HStack(spacing: 14) {
            Button {
                if let take, player.takeID != take.id {
                    Task { await state.play(take: take) }
                } else {
                    player.togglePlay()
                }
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(.primary))
            }
            .buttonStyle(.plain)
            .disabled(player.item == nil && take?.isPlayable != true)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Text(Format.clock(player.currentTime)).monospacedDigit()
            WaveformScrubber(peaks: player.waveform, fraction: fraction) { f in
                if player.duration > 0 { player.seek(to: f * player.duration) }
            }
            .disabled(player.item == nil)
            Text(Format.clock(player.duration > 0 ? player.duration : (take?.durationS ?? 0))).monospacedDigit()

            Menu(rateLabel) {
                ForEach([Float(1), 1.25, 1.5], id: \.self) { r in
                    Button(rateText(r)) { state.player.rate = r }
                }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Playback speed")

            if take != nil || player.takeID != nil { ABControl() }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .controlSize(.small)
        .padding(.horizontal, 20)
        .frame(height: 56)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var fraction: Double {
        player.duration > 0 ? min(1, player.currentTime / player.duration) : 0
    }

    private var rateLabel: String { rateText(player.rate) }

    private func rateText(_ r: Float) -> String {
        r == 1 ? "1×" : (r == 1.5 ? "1.5×" : "1.25×")
    }
}

/// The A/B pair in the player: each side plays its take at the same place as the one playing;
/// ⇄ (⌘B) flips. Without a pair, "Compare…" opens the Takes tab where you choose A and B.
private struct ABControl: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let pair = state.comparedTakes(bookID: state.selectedBookID) {
            HStack(spacing: 2) {
                side(.a, pair.a)
                Button { Task { await state.toggleABSide() } } label: {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("b", modifiers: .command)
                .help("Switch between A and B at the same place in the text (⌘B)")
                .accessibilityLabel("Switch A and B")
                side(.b, pair.b)
            }
            .padding(2)
            .background(Capsule().fill(.primary.opacity(0.07)))
        } else {
            Button {
                state.inspectorTab = .takes
            } label: {
                Label("Compare…", systemImage: "rectangle.on.rectangle")
            }
            .help(state.comparison.isEmpty
                  ? "A/B: mark two takes of the same passage as A and B in Takes"
                  : "A/B: choose the second take in Takes")
        }
    }

    private func side(_ side: ABSide, _ take: Take) -> some View {
        let active = state.player.takeID == take.id
        return Button { Task { await state.switchAB(to: side) } } label: {
            HStack(spacing: 5) {
                ABBadge(side: side, size: 15)
                Text(take.displayName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 96, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(active ? .primary : .secondary)
            .padding(.leading, 3)
            .padding(.trailing, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(active ? Color(nsColor: .controlBackgroundColor) : .clear)
                .shadow(color: .black.opacity(active ? 0.15 : 0), radius: 1, y: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(active ? "\(side.rawValue): \(take.displayName) is loaded" : "Switch to \(side.rawValue) (\(take.displayName)) at the same place")
        .accessibilityLabel("\(side.rawValue): \(take.displayName)\(active ? ", playing" : "")")
    }
}

/// Bars like the mockup's waveform; played part in blue. Click or drag to seek.
struct WaveformScrubber: View {
    var peaks: [Float]
    var fraction: Double
    var seek: (Double) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geo in
            let bars = displayPeaks(count: max(24, Int(geo.size.width / 4)))
            let step = geo.size.width / CGFloat(bars.count)
            Canvas { ctx, size in
                for (i, peak) in bars.enumerated() {
                    let h = max(2, CGFloat(peak) * size.height)
                    let rect = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: max(1, step - 2), height: h)
                    let played = (Double(i) + 0.5) / Double(bars.count) <= fraction
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(played && isEnabled ? Tint.blue : Color.gray.opacity(0.55)))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                seek(min(1, max(0, value.location.x / geo.size.width)))
            })
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(Format.percent(fraction))
        .accessibilityAdjustableAction { direction in
            seek(min(1, max(0, fraction + (direction == .increment ? 0.05 : -0.05))))
        }
    }

    /// Resamples the real envelope; a quiet placeholder shape before audio is loaded.
    private func displayPeaks(count: Int) -> [Float] {
        guard !peaks.isEmpty else {
            return (0..<count).map { i in 0.25 + 0.2 * Float(abs(sin(Double(i) * 0.7) * cos(Double(i) * 0.23))) }
        }
        return (0..<count).map { i in
            let lo = i * peaks.count / count, hi = max(lo + 1, (i + 1) * peaks.count / count)
            return max(0.08, peaks[lo..<min(hi, peaks.count)].max() ?? 0)
        }
    }
}
