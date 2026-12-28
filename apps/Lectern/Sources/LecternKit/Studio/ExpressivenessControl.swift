import SwiftUI

// Expressiveness: a level to pick, and the number inside it for fine tuning.

extension ExpressivenessLevel {
    /// The number its card stands for.
    public var preset: Int {
        switch self {
        case .monotone: 10
        case .natural: 35
        case .lively, .theatrical: 75
        }
    }

    /// The number after its card was chosen: a number already in the level stays.
    public func expressiveness(from value: Int) -> Int {
        ExpressivenessLevel(expressiveness: value) == self ? value : preset
    }
}

extension AdvancedSettings {
    private static let kinds = ["line", "point", "span"]

    /// Whether the LLM may add cues of this type.
    public func allows(_ kind: String) -> Bool { allowedKinds?.contains(kind) ?? true }

    public mutating func allow(_ kind: String, _ on: Bool) {
        let allowed = Self.kinds.filter { $0 == kind ? on : allows($0) }
        allowedKinds = allowed == Self.kinds ? nil : allowed
    }
}

/// Three levels over a fine slider with its number. Fits the 262 pt of Tune's narrowest inspector.
struct ExpressivenessControl: View {
    @Binding var value: Int
    /// What the level does with the cues there are, for the ⓘ.
    var info: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = ExpressivenessLevel(expressiveness: value)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                InspectorLabel("Expressiveness")
                InfoButton(text: info, about: "Expressiveness")
            }
            .frame(height: 16)   // the ⓘ is taller than the line it stands in
            HStack(spacing: 6) {
                ForEach(ExpressivenessLevel.onSlider, id: \.self) { item in
                    LevelCard(level: item, isSelected: item == level) { value = item.expressiveness(from: value) }
                }
            }
            .choiceCards("Expressiveness level")
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: level)
            HStack(spacing: 10) {
                FineSlider(value: $value, spoken: "\(value), \(level.title)")
                Text("\(value)")
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .frame(width: 26, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .padding(.top, 2)
            Text(Self.says(value))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One line, so that dragging through the levels moves nothing below it.
    static func says(_ value: Int) -> String {
        guard value > 0 else { return "A plain read, without your direction." }
        switch ExpressivenessLevel(expressiveness: value) {
        case .monotone: return "Even, with a rare short pause."
        case .natural: return "Pauses where the thought turns."
        case .lively, .theatrical: return "More pauses, a few phrases slower."
        }
    }
}

/// The native slider, which is lower than 28 pt: the space above and below it takes the pointer as well.
private struct FineSlider: View {
    @Binding var value: Int
    var spoken: String

    var body: some View {
        Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }), in: 0...100)
            .controlSize(.regular)
            .labelsHidden()
            .frame(height: 28)
            .background {
                GeometryReader { box in
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value = Self.value(at: $0.location.x, width: box.size.width) })
                }
            }
            .accessibilityLabel("Expressiveness")
            .accessibilityValue(spoken)
    }

    /// The knob's middle stops half its width before the ends.
    static func value(at x: CGFloat, width: CGFloat, knob: CGFloat = 20) -> Int {
        guard width > knob else { return 0 }
        return Int((min(1, max(0, (x - knob / 2) / (width - knob))) * 100).rounded())
    }
}

/// A level: how speech looks at it, and its name. Narrower than a `ChoiceCard`.
private struct LevelCard: View {
    var level: ExpressivenessLevel
    var isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                SpeechGlyph(level: level)
                Text(level.title).fontWeight(.semibold).hidden()
                    .overlay { Text(level.title).fontWeight(ChosenLook(chosen: isSelected).weight) }
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(LevelStyle(isSelected: isSelected))
        .accessibilityLabel(level.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .preference(key: ChosenCard.self, value: isSelected ? level.title : nil)
    }

    private struct LevelStyle: ButtonStyle {
        var isSelected: Bool

        func makeBody(configuration: Configuration) -> some View {
            ActionBody(configuration: configuration, shape: RoundedRectangle(cornerRadius: 9, style: .continuous)) { look in
                configuration.label
                    .padding(.horizontal, 7)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(.primary)
                    .overlay(alignment: .topTrailing) {
                        if ChosenLook(chosen: isSelected).showsTick { ChosenTick().font(.system(size: 13)).padding(5).transition(.opacity) }
                    }
                    .background { CardSurface(isSelected: isSelected, look: look, radius: 9) }
            }
        }
    }
}

/// Speech with its pauses: what the levels change is the timing.
struct SpeechGlyph: View {
    var level: ExpressivenessLevel
    var height: CGFloat = 14

    /// How many bars stand together between the pauses.
    private var phrases: [Int] {
        switch level {
        case .monotone: [10]
        case .natural: [5, 4]
        case .lively, .theatrical: [3, 3, 2]
        }
    }

    var body: some View {
        let heights = [0.45, 0.8, 1, 0.65, 0.4, 0.75, 1, 0.55, 0.85, 0.5]
        HStack(spacing: height * 0.42) {
            ForEach(Array(phrases.enumerated()), id: \.offset) { i, count in
                let start = phrases[..<i].reduce(0, +)
                HStack(spacing: height * 0.13) {
                    ForEach(start..<(start + count), id: \.self) { bar in
                        Capsule().frame(width: height * 0.13, height: height * heights[bar % heights.count])
                    }
                }
            }
        }
        .frame(height: height)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}
