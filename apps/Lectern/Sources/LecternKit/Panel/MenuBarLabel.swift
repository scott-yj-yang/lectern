import AppKit
import SwiftUI

/// What the menu bar item shows (the icon-state strip of the approved mockup):
/// nothing loaded = dimmed `waveform` · Drama 3 loaded = `waveform` "72 GB" · enriching =
/// `sparkles` "12%" · narrating = `waveform` "41%" · paused for Zotero = `book` `pause.fill` "41%" ·
/// paused by you, with Pause or Pause Queue = `pause.circle` "Paused".
public struct MenuBarLabelModel: Hashable, Sendable {
    public var symbols: [String]
    public var text: String?
    public var dimmed: Bool
    /// What VoiceOver says for `text`, when that is too short to be understood.
    public var spoken: String?

    public init(symbols: [String], text: String? = nil, dimmed: Bool = false, spoken: String? = nil) {
        self.symbols = symbols
        self.text = text
        self.dimmed = dimmed
        self.spoken = spoken
    }

    public init(status: StudioStatus?, connection: ConnectionState) {
        self.init(status: status, connection: connection, job: CurrentJob.pick(reported: status?.job, jobs: [:]))
    }

    /// `job`: the current one (`AppState.currentJob`).
    public init(status: StudioStatus?, connection: ConnectionState, job: JobSummary?) {
        if case .unreachable = connection {
            self.init(symbols: ["speaker.slash"])
            return
        }
        guard let status else {
            self.init(symbols: ["waveform"], dimmed: true)
            return
        }
        if let job, job.status.isActive {
            let percent = Format.percent(job.progress)
            if job.isPausedByUser {
                self.init(symbols: ["pause.circle"], text: "Paused", spoken: "render paused by you at \(percent)")
            } else if job.pauseReason == .held {
                self.init(symbols: ["pause.circle"], text: "Paused", spoken: "render queue paused")
            } else if job.isHeldForZotero {
                self.init(symbols: ["book", "pause.fill"], text: percent)
            } else if job.status == .paused || job.status == .waiting {
                self.init(symbols: ["pause.circle"], text: percent)
            } else if job.phase == .enrich {
                self.init(symbols: ["sparkles"], text: percent)
            } else {
                self.init(symbols: ["waveform"], text: percent)
            }
            return
        }
        if status.isLoadingModel {
            self.init(symbols: ["hourglass"])
        } else if !status.models.loaded.isEmpty {
            self.init(symbols: ["waveform"], text: Format.gbWhole(status.residentGb))
        } else {
            self.init(symbols: ["waveform"], dimmed: true)
        }
    }

    public var accessibilityLabel: String {
        var parts = ["Lectern"]
        if symbols == ["speaker.slash"] { parts.append("service not running") }
        if symbols.contains("book") { parts.append("audiobook paused while you read in Zotero") }
        if let text = spoken ?? text { parts.append(text) }
        return parts.joined(separator: ", ")
    }
}

/// The status item's label: one template image with the symbols and the text drawn in.
/// (A SwiftUI `Text` with inline symbols became a lone attachment character in the button title,
/// which the menu bar never drew — the icon was blank while idle.) The system tints template
/// images for light/dark menu bars; the idle state is the same image at 45 % alpha.
public struct MenuBarLabel: View {
    var model: MenuBarLabelModel

    public init(model: MenuBarLabelModel) {
        self.model = model
    }

    public var body: some View {
        Image(nsImage: MenuBarIcon.image(for: model))
            .renderingMode(.template)
            .accessibilityLabel(model.accessibilityLabel)
    }
}

/// Draws a `MenuBarLabelModel` into a template `NSImage` (eager bitmap, 2× scale, 18 pt high).
@MainActor
public enum MenuBarIcon {
    static let height: CGFloat = 18
    static let scale: CGFloat = 2
    private static var cache: [MenuBarLabelModel: NSImage] = [:]

    public static func image(for model: MenuBarLabelModel) -> NSImage {
        if let hit = cache[model] { return hit }
        let image = render(model)
        if cache.count > 64 { cache.removeAll() }
        cache[model] = image
        return image
    }

    private static func render(_ model: MenuBarLabelModel) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let symbols = model.symbols.compactMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        let text = model.text.map { NSAttributedString(string: $0, attributes: [.font: font, .foregroundColor: NSColor.black]) }
        let gap: CGFloat = 2, textGap: CGFloat = 4
        var width = symbols.reduce(0) { $0 + $1.size.width } + gap * CGFloat(max(0, symbols.count - 1))
        if let text { width += textGap + ceil(text.size().width) }
        width = max(ceil(width), 14)
        let size = NSSize(width: width, height: height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return NSImage(size: size) }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let alpha: CGFloat = model.dimmed ? 0.45 : 1
        var x: CGFloat = 0
        for symbol in symbols {
            let r = NSRect(x: x, y: (height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)
            symbol.draw(in: r, from: .zero, operation: .sourceOver, fraction: alpha)
            x += symbol.size.width + gap
        }
        if let text {
            x += textGap - (symbols.isEmpty ? 0 : gap)
            let t = text.size()
            NSGraphicsContext.current?.cgContext.setAlpha(alpha)
            text.draw(at: NSPoint(x: x, y: (height - t.height) / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }
}

#Preview("Menu bar label states") {
    VStack(alignment: .leading, spacing: 10) {
        MenuBarLabel(model: MenuBarLabelModel(symbols: ["waveform"], dimmed: true))
        MenuBarLabel(model: MenuBarLabelModel(symbols: ["waveform"], text: "72 GB"))
        MenuBarLabel(model: MenuBarLabelModel(symbols: ["sparkles"], text: "12%"))
        MenuBarLabel(model: MenuBarLabelModel(symbols: ["waveform"], text: "41%"))
        MenuBarLabel(model: MenuBarLabelModel(symbols: ["book", "pause.fill"], text: "41%"))
        MenuBarLabel(model: MenuBarLabelModel(symbols: ["speaker.slash"]))
    }
    .padding()
}
