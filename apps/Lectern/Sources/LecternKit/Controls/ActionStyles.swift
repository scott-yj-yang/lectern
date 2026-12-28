import SwiftUI

// The Studio's three buttons: the one main action, the quiet ones, and the round symbol-only ones.

/// A control drawn as if it were hovered, pressed or focused, for the snapshot gallery, which has no pointer and no
/// keyboard. Nothing sets it in the app.
public struct ControlPose: Sendable, Equatable {
    public var hovered: Bool
    public var pressed: Bool
    public var focused: Bool
    /// In a `ChoiceBar`, the title of the segment that is hovered or pressed.
    public var segment: String?

    public init(hovered: Bool = false, pressed: Bool = false, focused: Bool = false, segment: String? = nil) {
        self.hovered = hovered
        self.pressed = pressed
        self.focused = focused
        self.segment = segment
    }
}

extension EnvironmentValues {
    @Entry public var controlPose = ControlPose()
}

/// The keyboard focus ring as the gallery draws it (in the app the system draws its own).
struct FocusRing<S: InsettableShape>: View {
    var shape: S
    var body: some View {
        shape.inset(by: -2).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
            .allowsHitTesting(false)
    }
}

/// Blue and filled: the one thing a page is for.
public struct PrimaryActionStyle: ButtonStyle {
    public static let height: CGFloat = 34

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, shape: RoundedRectangle(cornerRadius: 9, style: .continuous)) { look in
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: Self.height)
                .foregroundStyle(.white)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tint.blue)
                        .brightness(look == .pressed ? -0.14 : look == .hover ? 0.07 : 0)
                }
        }
    }
}

/// A quiet fill: everything beside the main action.
public struct SecondaryActionStyle: ButtonStyle {
    public static let height: CGFloat = 28

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, shape: RoundedRectangle(cornerRadius: 8, style: .continuous)) { look in
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: Self.height)
                .foregroundStyle(.primary)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.primary.opacity(look == .pressed ? 0.20 : look == .hover ? 0.14 : 0.08))
                }
        }
    }
}

/// A symbol on its own, round under the pointer. The label should carry a title (`Label`) for VoiceOver.
public struct IconActionStyle: ButtonStyle {
    public let size: CGFloat

    /// Never smaller than 28 pt.
    public init(size: CGFloat = 32) {
        self.size = max(size, 28)
    }

    public func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, shape: Circle()) { look in
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: (size * 0.47).rounded(), weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(.primary)
                .background(Circle().fill(.primary.opacity(look == .pressed ? 0.18 : look == .hover ? 0.09 : 0)))
        }
    }
}

enum ActionLook: Equatable { case normal, hover, pressed }

/// What the three styles share: hover, press, disabled, focus and the whole shape as the target.
private struct ActionBody<S: InsettableShape, Content: View>: View {
    var configuration: ButtonStyleConfiguration
    var shape: S
    @ViewBuilder var content: (ActionLook) -> Content

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlPose) private var pose

    var body: some View {
        content(look)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape([.interaction, .focusEffect], shape)
            .overlay { if pose.focused { FocusRing(shape: shape) } }
            .onHover { hovering = $0 }
    }

    private var look: ActionLook {
        guard isEnabled else { return .normal }
        if configuration.isPressed || pose.pressed { return .pressed }
        return hovering || pose.hovered ? .hover : .normal
    }
}
