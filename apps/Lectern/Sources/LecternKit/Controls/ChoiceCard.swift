import SwiftUI

// A large option with a title and a line of detail, for a choice between a few things that need a word of explanation.

/// How something that is chosen or not (a card, a pill) is drawn: the chosen one has a tick and semibold text beside the
/// accent.
struct ChosenLook: Equatable {
    var showsTick: Bool
    var weight: Font.Weight
    /// How much of the accent lies over the surface.
    var accent: Double
    /// And of the text's colour over that, under the pointer.
    var shade: Double

    init(chosen: Bool, look: ActionLook = .normal) {
        showsTick = chosen
        weight = chosen ? .semibold : .regular
        accent = chosen ? 0.10 : 0
        shade = switch look {
        case .normal: 0
        case .hover: 0.05
        case .pressed: 0.12
        }
    }
}

/// The tick of a chosen card or pill.
struct ChosenTick: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Tint.blue)
            .accessibilityHidden(true)
    }
}

/// What a card that can be chosen is drawn on.
struct CardSurface: View {
    var isSelected: Bool
    var look: ActionLook
    var radius: CGFloat = 10

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let chosen = ChosenLook(chosen: isSelected, look: look)
        shape.fill(Color(nsColor: .controlBackgroundColor))
        shape.fill(Tint.blue.opacity(chosen.accent))
        shape.fill(.primary.opacity(chosen.shade))
        shape.strokeBorder(isSelected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.14)), lineWidth: isSelected ? 1.5 : 1)
    }
}

/// Put `choiceCards(_:)` round the cards of one choice.
public struct ChoiceCard: View {
    private let title: String
    private let detail: String?
    private let symbol: String?
    private let isSelected: Bool
    private let action: () -> Void
    private var drawing: AnyView?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `drawing` stands over the title: a picture of what the card does.
    init(title: String, isSelected: Bool, action: @escaping () -> Void, @ViewBuilder drawing: () -> some View) {
        self.init(title: title, isSelected: isSelected, action: action)
        self.drawing = AnyView(drawing().accessibilityHidden(true))
    }

    public init(title: String, detail: String? = nil, symbol: String? = nil, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18) }
                VStack(alignment: .leading, spacing: 2) {
                    if let drawing { drawing.padding(.bottom, 6) }
                    // The semibold width is always reserved, so choosing a card doesn't wrap its title.
                    Text(title).fontWeight(.semibold).hidden()
                        .overlay(alignment: .topLeading) { Text(title).fontWeight(ChosenLook(chosen: isSelected).weight) }
                        .font(.system(size: 13))
                    if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(CardStyle(isSelected: isSelected, isCentred: detail == nil && drawing == nil, hasDrawing: drawing != nil))
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isSelected)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .preference(key: ChosenCard.self, value: isSelected ? title : nil)
    }

    private struct CardStyle: ButtonStyle {
        var isSelected: Bool
        var isCentred: Bool
        /// The tick is beside it, and the title has the whole width under both.
        var hasDrawing: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            ActionBody(configuration: configuration, shape: shape) { look in
                configuration.label
                    .padding(.leading, 12)
                    .padding(.trailing, hasDrawing ? 10 : 32)   // the tick's
                    .padding(.vertical, 11)
                    // As tall as the tallest card beside it, their titles on one line.
                    .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity, alignment: isCentred ? .leading : .topLeading)
                    .foregroundStyle(.primary)
                    .overlay(alignment: .topTrailing) {
                        if ChosenLook(chosen: isSelected).showsTick { ChosenTick().font(.system(size: 15)).padding(10).transition(.opacity) }
                    }
                    .background { CardSurface(isSelected: isSelected, look: look) }
            }
        }
    }
}

/// The title of the chosen card, for `choiceCards(_:)`.
struct ChosenCard: PreferenceKey {
    static var defaultValue: String? { nil }
    static func reduce(value: inout String?, nextValue: () -> String?) { value = value ?? nextValue() }
}

private struct ChoiceCards: ViewModifier {
    var label: String
    @State private var chosen: String?

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onPreferenceChange(ChosenCard.self) { chosen = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityValue(chosen ?? "")
    }
}

extension View {
    /// Round the row or column of `ChoiceCard`s that make one choice: VoiceOver says what is chosen and which card it is,
    /// and cards side by side are equally tall.
    public func choiceCards(_ label: String) -> some View { modifier(ChoiceCards(label: label)) }
}
