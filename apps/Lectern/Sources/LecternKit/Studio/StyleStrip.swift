import SwiftUI

// How a render is read, wherever it is listed: what the job says of its style, and nothing it doesn't say.

/// One thing about how a book is read: "Natural, 35".
public struct StylePart: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable { case voice, level, direction, pauses, titles, cues, take }
    public var kind: Kind
    public var text: String
    /// The same as a sentence: the tooltip, and what VoiceOver reads.
    public var help: String
    public var id: Kind { kind }
}

public enum StyleStripModel {
    static let directionLimit = 60

    /// Whether the job says that it is a plain read, which follows no direction and has no cues.
    static func isPlain(_ job: JobSummary) -> Bool {
        !job.unsaid.contains(.expressiveness) && (job.settings?.expressiveness ?? 35) <= 0
    }

    /// `compact`: the voice, the level and the direction. `cueTypes`: the ones there are to choose from.
    public static func parts(_ job: JobSummary, voiceName: (String) -> String, compact: Bool,
                             cueTypes: [CueTypeChoice] = CueTypeChoice.timingDefaults) -> [StylePart] {
        guard job.kind != .calibrate, let settings = job.settings else { return [] }
        func says(_ field: StyleField) -> Bool { !job.unsaid.contains(field) }
        let isPlain = isPlain(job)
        var parts: [StylePart] = []

        if says(.voice) {
            let name = voiceName(settings.voice)
            parts.append(StylePart(kind: .voice, text: name, help: "\(name) reads it."))
        }
        if says(.expressiveness) {
            parts.append(StylePart(kind: .level, text: StyleText.level(settings),
                                   help: isPlain ? "It is a plain read, without expression."
                                       : "Its expressiveness is \(settings.expressiveness) of 100: \(settings.level.title)."))
        }
        if let direction = StyleText.direction(settings, cutAt: directionLimit) {
            parts.append(StylePart(kind: .direction, text: direction,
                                   help: "\(isPlain ? "A plain read doesn't follow" : "It follows") your direction: \(direction)"))
        }
        if compact { return parts }

        let advanced = settings.advanced
        if says(.paragraphPause) || says(.sentencePause) {
            let pauses = StyleText.pauses(advanced, paragraphs: says(.paragraphPause), sentences: says(.sentencePause))
            let lengths = [says(.paragraphPause) ? "\(StepFormat.seconds.text(advanced.paragraphPauseS)) between paragraphs" : nil,
                           says(.sentencePause) ? "\(StepFormat.seconds.text(advanced.sentencePauseS)) between sentences" : nil]
            parts.append(StylePart(kind: .pauses, text: "Pauses: \(pauses.lowercased())",
                                   help: "It pauses for \(lengths.compactMap { $0 }.joined(separator: " and "))."))
        }
        if says(.readTitles) {
            parts.append(StylePart(kind: .titles, text: "Chapter titles \(StyleText.titles(advanced).lowercased())",
                                   help: advanced.readTitles ? "Each chapter's title is read aloud before its text."
                                       : "The chapters' titles are not read."))
        }
        if says(.cueTypes) { parts.append(cues(advanced, isPlain: isPlain, choices: cueTypes)) }
        if let take = job.fromTake { parts.append(source(take)) }
        return parts
    }

    /// "Narrator · Natural, 35 · “Calm and unhurried.”"
    static func line(_ parts: [StylePart]) -> String { parts.map(\.text).joined(separator: " · ") }

    private static func cues(_ advanced: AdvancedSettings, isPlain: Bool, choices: [CueTypeChoice]) -> StylePart {
        let names = StyleText.cueTypes(advanced, isPlain: isPlain, choices: choices).lowercased()
        switch names {
        case "none": return StylePart(kind: .cues, text: "No cues", help: "No cues are used.")
        case "all": return StylePart(kind: .cues, text: "All cue types", help: "Every type of cue may be used.")
        default: return StylePart(kind: .cues, text: "Cues: \(names)", help: "Only these types of cue may be used: \(names).")
        }
    }

    private static func source(_ take: JobTake) -> StylePart {
        guard let name = take.name else {
            return StylePart(kind: .take, text: "From a deleted take", help: "Its style comes from a take that has been deleted.")
        }
        // The service calls a take without a name "Take 4", as `Take.displayName` does.
        let title = name.wholeMatch(of: /Take \d+/) != nil ? name : "“\(name)”"
        return StylePart(kind: .take, text: "From \(title)", help: "Its style comes from your \(title == name ? "" : "take ")\(title).")
    }
}

/// How a render is read, as pills that wrap. Only the direction opens something: all of its text.
struct StyleStrip: View {
    @Environment(AppState.self) private var state
    var job: JobSummary

    var body: some View {
        let parts = StyleStripModel.parts(job, voiceName: state.voiceName, compact: false,
                                          cueTypes: state.palette?.cueTypeChoices ?? CueTypeChoice.timingDefaults)
        if let settings = job.settings, !parts.isEmpty {
            FlowLayout(spacing: 6, lineSpacing: 4) {
                ForEach(parts) { part in
                    if part.kind == .direction {
                        DirectionPill(part: part, direction: settings.direction, isUsed: !StyleStripModel.isPlain(job))
                    } else {
                        StylePill(part: part, level: settings.level)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("How it is read")
        }
    }
}

/// A label, not a button: it has no surface of its own to press.
private struct StylePill: View {
    var part: StylePart
    var level: ExpressivenessLevel

    var body: some View {
        HStack(spacing: 5) {
            if part.kind == .level {
                SpeechGlyph(level: level, height: 10)
            } else {
                Image(systemName: symbol).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Text(part.text).font(.system(size: 12)).lineLimit(part.kind == .voice ? 1 : nil)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .frame(minHeight: 24)
        .overlay(Capsule(style: .circular).strokeBorder(.primary.opacity(0.14), lineWidth: 1))
        .frame(minHeight: SecondaryActionStyle.height)      // every line as high as the direction's
        .help(part.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(part.help)
    }

    private var symbol: String {
        switch part.kind {
        case .voice: "person.wave.2"
        case .level, .direction: ""     // drawn by themselves
        case .pauses: "pause"
        case .titles: "textformat"
        case .cues: "sparkles"
        case .take: "waveform"
        }
    }
}

/// The direction's start; a click shows all of it.
private struct DirectionPill: View {
    var part: StylePart
    var direction: String
    /// A plain read doesn't follow it, which nothing else beside it says.
    var isUsed: Bool

    @State private var isOpen = false
    @State private var press = PopoverPress()

    var body: some View {
        Button { isOpen = press.opens() } label: {
            HStack(spacing: 6) {
                Text(part.text).multilineTextAlignment(.leading)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(PillStyle { press.begin(isOpen: isOpen, at: ProcessInfo.processInfo.systemUptime) })
        .onChange(of: isOpen) { if !isOpen { press.closed(at: ProcessInfo.processInfo.systemUptime) } }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { DirectionText(direction: direction) }
        .help(isUsed ? "Shows all of it" : part.help)
        .accessibilityLabel(part.help)
    }

    private struct PillStyle: ButtonStyle {
        var pressed: () -> Void

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ActionBody(configuration: configuration, shape: shape) { look in
                configuration.label
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minHeight: SecondaryActionStyle.height)
                    .foregroundStyle(.primary)
                    .background(shape.fill(.primary.opacity(look == .pressed ? 0.20 : look == .hover ? 0.14 : 0.08)))
            }
            .onChange(of: configuration.isPressed) { if configuration.isPressed { pressed() } }
        }
    }
}

/// What the direction's popover holds: the whole text, to read and to copy.
package struct DirectionText: View {
    private let direction: String

    package init(direction: String) { self.direction = direction }

    package var body: some View {
        ScrollView {
            Text(direction.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 12.5))
                .lineSpacing(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .frame(width: 320)
        .frame(maxHeight: 300)
        .fixedSize(horizontal: false, vertical: true)
    }
}
