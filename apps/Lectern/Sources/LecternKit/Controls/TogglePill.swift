import SwiftUI

/// One of a set of things that are each on or off (the cue types): a tick when on.
public struct TogglePill: View {
    private let title: String
    private let symbol: String?
    @Binding private var isOn: Bool
    private let help: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `symbol` shows while it is off, in the tick's place; an empty circle by default.
    public init(title: String, symbol: String? = nil, isOn: Binding<Bool>, help: String? = nil) {
        self.title = title
        self.symbol = symbol
        _isOn = isOn
        self.help = help
    }

    public var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 5) {
                Group {
                    if isOn { ChosenTick() } else { Image(systemName: symbol ?? "circle").foregroundStyle(.secondary) }
                }
                .frame(width: 16)
                // The semibold width is always reserved, so a pill doesn't push its neighbours.
                Text(title).fontWeight(.semibold).hidden()
                    .overlay { Text(title).fontWeight(ChosenLook(chosen: isOn).weight) }
            }
        }
        .buttonStyle(PillStyle(isOn: isOn))
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isOn)
        .help(help ?? "")
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    private struct PillStyle: ButtonStyle {
        var isOn: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = Capsule(style: .circular)
            ActionBody(configuration: configuration, shape: shape) { look in
                let look = ChosenLook(chosen: isOn, look: look)
                configuration.label
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .padding(.leading, 8)
                    .padding(.trailing, 12)
                    .frame(height: 28)
                    .foregroundStyle(.primary)
                    .background {
                        shape.fill(.primary.opacity(isOn ? 0 : 0.07))
                        shape.fill(Tint.blue.opacity(look.accent))
                        shape.fill(.primary.opacity(look.shade))
                        if isOn { shape.strokeBorder(Tint.blue, lineWidth: 1) }
                    }
            }
        }
    }
}
