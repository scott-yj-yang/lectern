import SwiftUI

// A number between − and +: big buttons that repeat while held, and a value one can type.

/// How a number is shown and read. Not the locale's way: a point is shown, a point or a comma is read.
public enum StepFormat: Sendable, Equatable {
    /// "0.75 s"
    case seconds
    /// The value is in seconds: "5 min", "1 min 30 s".
    case minutes
    /// "12 pt"
    case points
    /// "1.25"
    case plain

    /// At most two decimals.
    public func text(_ value: Double) -> String {
        switch self {
        case .seconds: return Self.number(value) + " s"
        case .minutes:
            let seconds = value.rounded()
            guard seconds >= 60 else { return Self.number(seconds) + " s" }
            let minutes = (seconds / 60).rounded(.down), rest = seconds - minutes * 60
            return Self.number(minutes) + " min" + (rest > 0 ? " \(Self.number(rest)) s" : "")
        case .points: return Self.number(value) + " pt"
        case .plain: return Self.number(value)
        }
    }

    /// The number in what was typed, in the value's unit; nil for nonsense. A number alone is in the unit the field shows:
    /// minutes for `minutes`.
    public func parse(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacing(",", with: ".")
        guard let typed = text.wholeMatch(of: /([+\-−]?)(.*)/) else { return nil }
        guard let size = amount(String(typed.output.2)), size.isFinite else { return nil }
        return typed.output.1.isEmpty || typed.output.1 == "+" ? size : -size
    }

    /// The same, brought into a range.
    public func parse(_ text: String, in range: ClosedRange<Double>) -> Double? { parse(text).map(range.clamp) }

    private func amount(_ text: String) -> Double? {
        switch self {
        case .seconds, .minutes:
            let time = /(?:([0-9.]+)\s*(?:minutes?|mins?|m))?\s*(?:([0-9.]+)\s*(seconds?|secs?|s)?)?/
            guard let found = text.wholeMatch(of: time)?.output, found.1 != nil || found.2 != nil else { return nil }
            var total = 0.0
            if let minutes = found.1 {
                guard let minutes = Double(minutes) else { return nil }
                total = minutes * 60
            }
            if let rest = found.2 {
                guard let rest = Double(rest) else { return nil }
                total += self == .minutes && found.1 == nil && found.3 == nil ? rest * 60 : rest
            }
            return total
        case .points:
            return text.wholeMatch(of: /([0-9.]+)\s*(?:points?|pts?)?/).flatMap { Double($0.output.1) }
        case .plain:
            return text.wholeMatch(of: /[0-9.]+/).flatMap { Double($0.output) }
        }
    }

    /// 0.75 → "0.75", 0.80 → "0.8", 1 → "1".
    private static func number(_ value: Double) -> String {
        let text = String(format: "%.2f", value).replacing(/\.?0+$/, with: "")
        return text == "-0" ? "0" : text
    }

    /// As wide as a value gets, so + stays under the pointer while the value changes.
    var widest: String {
        switch self {
        case .seconds: "00.00 s"
        case .minutes: "00 min 00 s"
        case .points: "000 pt"
        case .plain: "000.00"
        }
    }
}

private extension ClosedRange<Double> {
    func clamp(_ value: Double) -> Double { Swift.min(upperBound, Swift.max(lowerBound, value)) }
}

/// Where the buttons and typing take the value.
struct StepScale: Equatable {
    var range: ClosedRange<Double>
    var step: Double

    /// The next multiple of the step in that direction, or the range's end.
    func next(from value: Double, by steps: Int) -> Double {
        guard step > 0, steps != 0 else { return value }
        let at = value / step
        // Sums of 0.05 are never quite on a step: near enough counts as on it.
        let isOnStep = abs(at - at.rounded()) < 1e-6
        let from = isOnStep ? at.rounded() : at.rounded(steps > 0 ? .down : .up)
        let next = (from + Double(steps)) * step
        return range.clamp((next * 1e6).rounded() / 1e6)
    }

    func canStep(from value: Double, by steps: Int) -> Bool {
        steps > 0 ? value < range.upperBound : value > range.lowerBound
    }

    /// The value after typing: nonsense, and text nobody changed (it may be rounder than the value), leave it as it was.
    func value(typed text: String?, format: StepFormat, over value: Double) -> Double {
        guard let text, text != format.text(value) else { return value }
        return format.parse(text, in: range) ?? value
    }
}

/// A button that is held steps again and again; one that is clicked steps once, by its own action.
struct HoldRepeat {
    private var repeats = 0

    /// How long to wait for the next step after this many.
    static func delay(after repeats: Int) -> Duration {
        switch repeats {
        case 0: .milliseconds(400)
        case ..<10: .milliseconds(100)
        default: .milliseconds(50)
        }
    }

    mutating func begin() { repeats = 0 }
    mutating func repeated() { repeats += 1 }

    /// The button's action: whether it steps, which it doesn't when letting go of a button that stepped while held.
    mutating func release() -> Bool {
        defer { repeats = 0 }
        return repeats == 0
    }
}

/// What is half typed in a field, for those who need it before the field hands it over by itself.
@MainActor
final class HalfTyped {
    private var field: UUID?
    private var commit: () -> Void = {}

    func take() { commit() }

    /// One at a time: there is one focus.
    func isTyped(in id: UUID, commit: @escaping () -> Void) { (field, self.commit) = (id, commit) }

    func isDone(in id: UUID) {
        guard field == id else { return }
        (field, commit) = (nil, {})
    }
}

/// The number half typed in a `StepField`, which takes it when it loses the focus. A click on a button, or its shortcut,
/// leaves the focus where it is: a button that uses such a value takes the number first.
@MainActor
enum TypedNumber {
    fileprivate static let half = HalfTyped()

    static func take() { half.take() }
}

/// What is half typed is taken when the field goes. Give it an `.id` where the same field goes on to show another thing's
/// value (another book's), and a binding that keeps writing to its own: the number stays with what it was typed for.
/// Without the `.id` it would go along whenever both values are the same.
public struct StepField: View {
    private static let height: CGFloat = 32

    private let label: String
    @Binding private var value: Double
    private let scale: StepScale
    private let format: StepFormat

    /// What is being typed; nil shows the value.
    @State private var draft: String?
    @State private var id = UUID()
    @FocusState private var isEditing: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlPose) private var pose

    public init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, format: StepFormat) {
        self.label = label
        _value = value
        scale = StepScale(range: range, step: step)
        self.format = format
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let typed = typed
        HStack(spacing: 0) {
            StepButton(symbol: "minus", height: Self.height, isPosed: pose.segment == 0) { step(-1) }
                .disabled(!scale.canStep(from: typed, by: -1))
            number
            StepButton(symbol: "plus", height: Self.height, isPosed: pose.segment == 2) { step(1) }
                .disabled(!scale.canStep(from: typed, by: 1))
        }
        .background { shape.fill(.primary.opacity(isEnabled ? 0.08 : 0.04)) }
        .clipShape(shape)
        .overlay { if isEditing || pose.focused { FocusRing(shape: shape) } }   // a plain text field has none
        .fixedSize()
        .onChange(of: isEditing) { if !isEditing { commit() } }
        .onChange(of: value) { draft = nil }
        .onChange(of: draft) { if draft == nil { TypedNumber.half.isDone(in: id) } else { TypedNumber.half.isTyped(in: id, commit: commit) } }
        .onDisappear {
            commit()
            TypedNumber.half.isDone(in: id)
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(format.text(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private var number: some View {
        Text(format.widest).hidden()
            .overlay {
                TextField(label, text: Binding(get: { draft ?? pose.text ?? format.text(value) }, set: { draft = $0 }))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .multilineTextAlignment(.center)
                    .focused($isEditing)
                    .onSubmit { isEditing = false }
                    .onKeyPress(.upArrow) { key(1) }
                    .onKeyPress(.downArrow) { key(-1) }
                    .onKeyPress(.escape) {
                        draft = nil
                        isEditing = false
                        return .handled
                    }
            }
            .font(.system(size: 13).monospacedDigit())
            .padding(.horizontal, 6)
            .frame(height: Self.height - 4)
            .opacity(isEnabled ? 1 : 0.4)
            .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .textBackgroundColor)) }
            // The first click, anywhere on it, selects the whole value: typing replaces it. The next one is the text field's.
            .overlay {
                if !isEditing {
                    Color.clear.contentShape(Rectangle()).onTapGesture { isEditing = true }.pointerStyle(.horizontalText)
                }
            }
    }

    private func key(_ steps: Int) -> KeyPress.Result {
        step(steps)
        return .handled
    }

    /// The value as it would be if the typing ended now.
    private var typed: Double { scale.value(typed: draft, format: format, over: value) }

    private func commit() { set(typed) }

    private func step(_ steps: Int) {
        guard isEnabled else { return }
        set(scale.next(from: typed, by: steps))   // written once: a binding just written still reads as before
    }

    private func set(_ new: Double) {
        draft = nil
        if new != value { value = new }
    }
}

private struct StepButton: View {
    var symbol: String
    var height: CGFloat
    var isPosed: Bool
    var step: () -> Void

    @State private var hold = HoldRepeat()
    @State private var isPressed = false
    @Environment(\.controlPose) private var pose

    var body: some View {
        Button { if hold.release() { step() } } label: { Image(systemName: symbol) }
            .buttonStyle(StepStyle(height: height, isPressed: $isPressed))
            .environment(\.controlPose, isPosed ? ControlPose(hovered: pose.hovered, pressed: pose.pressed) : ControlPose())
            .focusable(false)   // the value is one stop for the keyboard; ↑ ↓ step in it
            .modifier(StepsWhileHeld(isPressed: $isPressed, hold: $hold, step: step))
    }

    private struct StepStyle: ButtonStyle {
        var height: CGFloat
        @Binding var isPressed: Bool

        func makeBody(configuration: Configuration) -> some View {
            ActionBody(configuration: configuration, shape: Rectangle()) { look in
                configuration.label
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: height, height: height)
                    .foregroundStyle(.primary)
                    .background(.primary.opacity(look == .pressed ? 0.18 : look == .hover ? 0.09 : 0))
            }
            .onChange(of: configuration.isPressed) { isPressed = configuration.isPressed }
        }
    }
}

/// Steps again and again while a button is down.
struct StepsWhileHeld: ViewModifier {
    @Binding var isPressed: Bool
    @Binding var hold: HoldRepeat
    var step: () -> Void

    /// The steps so far. Each is taken in an update of its own, by the `step` of that moment: the one from when the button
    /// went down may only know the value as it was then.
    @State private var steps = 0
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .task(id: isPressed) {
                guard isPressed else { return }
                hold.begin()
                var repeats = 0
                while (try? await Task.sleep(for: HoldRepeat.delay(after: repeats))) != nil {
                    steps += 1
                    hold.repeated()
                    repeats += 1
                }
            }
            .onChange(of: steps) { step() }
            .onChange(of: isEnabled) {
                guard !isEnabled else { return }
                // Held to the end of the range: letting go is no click of a button that is off.
                isPressed = false
                hold.begin()
            }
    }
}
