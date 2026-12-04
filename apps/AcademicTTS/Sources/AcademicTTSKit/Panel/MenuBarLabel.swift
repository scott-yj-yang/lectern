import AppKit
import SwiftUI

/// What the menu bar item shows (the icon-state strip of the approved mockup):
/// nothing loaded = dimmed `waveform` · Drama 3 loaded = `waveform` "72 GB" · enriching =
/// `sparkles` "12%" · narrating = `waveform` "41%" · paused for Zotero = `book` `pause.fill` "41%".
public struct MenuBarLabelModel: Equatable, Sendable {
    public var symbols: [String]
    public var text: String?
    public var dimmed: Bool

    public init(symbols: [String], text: String? = nil, dimmed: Bool = false) {
        self.symbols = symbols
        self.text = text
        self.dimmed = dimmed
    }

    public init(status: StudioStatus?, connection: ConnectionState) {
        if case .unreachable = connection {
            self.init(symbols: ["speaker.slash"])
            return
        }
        guard let status else {
            self.init(symbols: ["waveform"], dimmed: true)
            return
        }
        if let job = status.job, job.status.isActive {
            let percent = Format.percent(job.progress)
            if job.isHeldForZotero {
                self.init(symbols: ["book", "pause.fill"], text: percent)
            } else if job.status == .paused {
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
        var parts = ["Academic TTS"]
        if symbols == ["speaker.slash"] { parts.append("service not running") }
        if symbols.contains("book") { parts.append("audiobook paused while you read in Zotero") }
        if let text { parts.append(text) }
        return parts.joined(separator: ", ")
    }
}

/// The status item's label. One `Text` with inline symbols renders reliably in the menu bar.
public struct MenuBarLabel: View {
    var model: MenuBarLabelModel

    public init(model: MenuBarLabelModel) {
        self.model = model
    }

    public var body: some View {
        content.accessibilityLabel(model.accessibilityLabel)
    }

    private var content: Text {
        var text = Text("")
        for (i, name) in model.symbols.enumerated() {
            let image = model.dimmed ? Image(nsImage: Self.dimmed(name)) : Image(systemName: name)
            text = i == 0 ? Text(image) : Text("\(text)\u{2009}\(image)")
        }
        if let label = model.text { text = Text("\(text) \(label)") }
        return text
    }

    /// A template symbol drawn at 45% alpha (the menu bar's "appears disabled" look).
    @MainActor static func dimmed(_ name: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return NSImage()
        }
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.45)
            return true
        }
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
