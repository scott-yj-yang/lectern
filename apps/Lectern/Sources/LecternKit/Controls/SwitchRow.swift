import SwiftUI

/// A setting that is on or off: the whole row switches it, except the ⓘ. Its text stands where the row's frame begins;
/// the tint under the pointer reaches 8 pt past it on both sides.
public struct SwitchRow: View {
    private static let outset: CGFloat = 8

    private let title: String
    private let detail: String?
    private let info: String?
    @Binding private var isOn: Bool

    @Environment(\.isEnabled) private var isEnabled

    /// `info` is for the ⓘ after the title.
    public init(title: String, detail: String? = nil, info: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.info = info
        _isOn = isOn
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: info == nil ? 2 : -3) {
                HStack(spacing: 2) {
                    words(Text(title).font(.system(size: 13)))
                    // Also in a row that is off, when one wants to know why.
                    if let info { InfoButton(text: info, about: title).environment(\.isEnabled, true) }
                }
                if let detail { words(Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)) }
            }
            Spacer(minLength: 0)
            words(SwitchMark(isOn: isOn))
        }
        .padding(.vertical, detail == nil ? 2 : 5)
        .frame(minHeight: 32)
        .padding(.horizontal, Self.outset)
        .background {
            Button { isOn.toggle() } label: { Color.clear }
                .buttonStyle(RowStyle())
                .accessibilityLabel(title)
                .accessibilityValue(isOn ? "On" : "Off")
                .accessibilityHint(detail ?? "")
                .accessibilityAddTraits(.isToggle)
        }
        .padding(.horizontal, -Self.outset)
    }

    /// Drawn over the row's button, which takes the clicks and speaks for them.
    private func words(_ view: some View) -> some View {
        view.opacity(isEnabled ? 1 : 0.4).allowsHitTesting(false).accessibilityHidden(true)
    }

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ActionBody(configuration: configuration, shape: shape) { look in
                shape.fill(.primary.opacity(look == .pressed ? 0.12 : look == .hover ? 0.06 : 0))
            }
        }
    }
}

/// The switch itself, only drawn. The native one goes grey in a window that isn't in front, on and off alike.
private struct SwitchMark: View {
    var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule(style: .circular)
            .fill(isOn ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.22)))
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
            }
            .frame(width: 34, height: 20)
            .compositingGroup()   // dimmed as one: the track doesn't show through the knob
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isOn)
    }
}
