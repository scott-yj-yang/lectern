import SwiftUI

// A segmented choice with icon and label: the Studio's own, easier to see and to hit than the native segmented picker.

public struct ChoiceItem<Value: Hashable>: Identifiable {
    public var value: Value
    public var title: String
    public var symbol: String?
    public var help: String?
    public var isEnabled: Bool
    public var id: Value { value }

    public init(value: Value, title: String, symbol: String? = nil, help: String? = nil, isEnabled: Bool = true) {
        self.value = value
        self.title = title
        self.symbol = symbol
        self.help = help
        self.isEnabled = isEnabled
    }
}

/// The height of a segment (the clickable shape).
public enum ChoiceBarSize: Sendable {
    case compact, regular

    public var height: CGFloat { self == .compact ? 28 : 32 }
}

/// Where the ← → keys go.
public enum ChoiceStep {
    /// The enabled item `by` places after `value` (before it when negative), counting enabled items only; nil past
    /// either end, for no step and for a value that isn't in the list.
    public static func next<V: Hashable>(from value: V, in items: [ChoiceItem<V>], by: Int) -> V? {
        guard by != 0, let start = items.firstIndex(where: { $0.value == value }) else { return nil }
        let after = by > 0 ? Array(items[(start + 1)...]) : items[..<start].reversed()
        let enabled = after.filter(\.isEnabled)
        return enabled.count >= abs(by) ? enabled[abs(by) - 1].value : nil
    }
}

/// How one segment is drawn. The selected one is told apart by a raised fill and semibold text, not by colour.
struct ChoiceSegmentLook: Equatable {
    enum Fill: Equatable { case clear, hover, pressed, raised }

    var fill: Fill
    var isSemibold: Bool
    var opacity: Double

    init(selected: Bool, hovered: Bool, pressed: Bool, enabled: Bool) {
        if selected {
            fill = .raised
        } else if enabled, pressed {
            fill = .pressed
        } else if enabled, hovered {
            fill = .hover
        } else {
            fill = .clear
        }
        isSemibold = selected
        opacity = enabled ? 1 : 0.4
    }
}

public struct ChoiceBar<Value: Hashable>: View {
    private let label: String
    @Binding private var selection: Value
    private let items: [ChoiceItem<Value>]
    private let size: ChoiceBarSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlPose) private var pose
    @Namespace private var pill

    public init(_ label: String, selection: Binding<Value>, items: [ChoiceItem<Value>], size: ChoiceBarSize = .regular) {
        self.label = label
        _selection = selection
        self.items = items
        self.size = size
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                Button { selection = item.value } label: { content(item) }
                    .buttonStyle(SegmentStyle(selected: item.value == selection, height: size.height,
                                              pill: pill, pose: pose, title: item.title))
                    .focusable(false)  // the bar is one stop for the keyboard; ← → move inside it
                    .disabled(!item.isEnabled)
                    .optionalHelp(item.help)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(item.value == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule(style: .circular).fill(.primary.opacity(0.07)))
        .overlay { if pose.focused { FocusRing(shape: Capsule(style: .circular)) } }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection)
        .fixedSize()
        .contentShape(.focusEffect, Capsule(style: .circular))
        .focusable(interactions: .activate)
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue(items.first { $0.value == selection }?.title ?? "")
    }

    private func move(_ by: Int) -> KeyPress.Result {
        guard isEnabled, let value = ChoiceStep.next(from: selection, in: items, by: by) else { return .ignored }
        selection = value
        return .handled
    }

    private func content(_ item: ChoiceItem<Value>) -> some View {
        HStack(spacing: 5) {
            if let symbol = item.symbol { Image(systemName: symbol).imageScale(.medium).accessibilityHidden(true) }
            // The semibold width is always reserved, so choosing a segment doesn't move its neighbours.
            Text(item.title).fontWeight(.semibold).hidden()
                .overlay { Text(item.title).fontWeight(item.value == selection ? .semibold : .regular) }
        }
        .font(.system(size: size == .compact ? 12.5 : 13))
        .lineLimit(1)
    }

    private struct SegmentStyle: ButtonStyle {
        var selected: Bool
        var height: CGFloat
        var pill: Namespace.ID
        var pose: ControlPose
        var title: String

        func makeBody(configuration: Configuration) -> some View {
            Segment(style: self, configuration: configuration)
        }
    }

    private struct Segment: View {
        var style: SegmentStyle
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let posed = style.pose.segment == style.title
            let look = ChoiceSegmentLook(selected: style.selected, hovered: hovering || (posed && style.pose.hovered),
                                         pressed: configuration.isPressed || (posed && style.pose.pressed),
                                         enabled: isEnabled)
            configuration.label
                .padding(.horizontal, 11)
                .frame(height: style.height)
                .foregroundStyle(style.selected || look.fill != .clear ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .opacity(look.opacity)
                .background { background(look.fill) }
                .contentShape(Capsule(style: .circular))
                .onHover { hovering = $0 }
        }

        @ViewBuilder private func background(_ fill: ChoiceSegmentLook.Fill) -> some View {
            switch fill {
            case .clear: EmptyView()
            case .hover: Capsule(style: .circular).fill(.primary.opacity(0.08))
            case .pressed: Capsule(style: .circular).fill(.primary.opacity(0.15))
            case .raised:
                Capsule(style: .circular)
                    .fill(scheme == .dark ? Color.white.opacity(0.22) : Color.white)
                    .overlay(Capsule(style: .circular).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.18), radius: 1.5, y: 1)
                    .matchedGeometryEffect(id: "selection", in: style.pill)
            }
        }
    }
}

private extension View {
    @ViewBuilder func optionalHelp(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}
