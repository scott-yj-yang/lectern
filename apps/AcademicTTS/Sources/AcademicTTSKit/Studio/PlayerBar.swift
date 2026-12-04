import SwiftUI

/// Play/pause, time, waveform scrubber, rate (1× / 1.25× / 1.5×) and the A/B toggle that swaps
/// to the other take at the same place in the text.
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

            if let partner = partnerTake {
                Button("A/B ⇄ Take \(partner.number)") { Task { await state.toggleAB() } }
                    .help("Switch to Take \(partner.number) at the same place in the text")
            } else {
                Button("A/B ⇄") {}.disabled(true).help("Play another take first to compare")
            }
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

    private var partnerTake: Take? {
        guard let id = state.abPartnerID, id != state.selectedTakeID else { return nil }
        return state.takes(for: state.selectedBookID).first { $0.id == id && $0.isPlayable }
    }

    private var rateLabel: String { rateText(player.rate) }

    private func rateText(_ r: Float) -> String {
        r == 1 ? "1×" : (r == 1.5 ? "1.5×" : "1.25×")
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
