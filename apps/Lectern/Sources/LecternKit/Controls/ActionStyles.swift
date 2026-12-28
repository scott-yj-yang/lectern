import SwiftUI

// The Studio's buttons: the one main action, the quiet ones, the round symbol-only ones, and play.

/// A control drawn as if it were hovered, pressed or focused, for the snapshot gallery, which has no pointer and no
/// keyboard. Nothing sets it in the app.
package struct ControlPose: Sendable, Equatable {
    package var hovered: Bool
    package var pressed: Bool
    package var focused: Bool
    /// As under Reduce Motion, which the gallery can't turn on.
    package var still: Bool
    /// In a `ChoiceBar` or a `StepField` (−, value, +), the index of the part that is hovered or pressed.
    package var segment: Int?
    /// In a `StepField`, what is being typed.
    package var text: String?

    package init(hovered: Bool = false, pressed: Bool = false, focused: Bool = false, still: Bool = false, segment: Int? = nil,
                 text: String? = nil) {
        self.hovered = hovered
        self.pressed = pressed
        self.focused = focused
        self.still = still
        self.segment = segment
        self.text = text
    }
}

extension EnvironmentValues {
    @Entry package var controlPose = ControlPose()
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

    /// How much black lies over the blue. An overlay, not `.brightness`: a layer filter is not drawn into snapshots.
    /// Even at rest it is darkened, since white on `Tint.blue` itself is only 3.6:1; measured in the gallery, white on
    /// these is 4.6, 5.5 and 7.1:1.
    nonisolated static func shade(_ look: ActionLook) -> Double {
        switch look {
        case .normal: 0.14
        case .hover: 0.24
        case .pressed: 0.36
        }
    }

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
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(.black.opacity(Self.shade(look))))
                }
        }
    }
}

/// A quiet fill: everything beside the main action.
public struct SecondaryActionStyle: ButtonStyle {
    public static let height: CGFloat = 28
    public let height: CGFloat

    private let padding: CGFloat

    /// Never lower than 28 pt.
    public init(height: CGFloat = Self.height, padding: CGFloat = 12) {
        self.height = max(height, Self.height)
        self.padding = padding
    }

    public func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, shape: RoundedRectangle(cornerRadius: 8, style: .continuous)) { look in
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, padding)
                .frame(height: height)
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

    private let pressed: (() -> Void)?

    /// Never smaller than 28 pt. `pressed`: the button went down (a popover's button has to know, see `PopoverPress`).
    public init(size: CGFloat = 32, pressed: (() -> Void)? = nil) {
        self.size = max(size, 28)
        self.pressed = pressed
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
        .onChange(of: configuration.isPressed) { if configuration.isPressed { pressed?() } }
    }
}

/// Play and pause: a filled circle in the text's colour with the symbol cut out of it, the first thing one sees.
public struct PlayActionStyle: ButtonStyle {
    public let size: CGFloat
    private let cutout: Color

    /// `cutout`: the colour behind the button, which the symbol shows. Never smaller than 28 pt.
    public init(size: CGFloat = 40, cutout: Color = Color(nsColor: .windowBackgroundColor)) {
        self.size = max(size, 28)
        self.cutout = cutout
    }

    public func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, shape: Circle()) { look in
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: (size * 0.42).rounded(), weight: .bold))
                .frame(width: size, height: size)
                .foregroundStyle(cutout)
                .background {
                    Circle().fill(.primary)
                        .overlay(Circle().fill(cutout.opacity(look == .pressed ? 0.36 : look == .hover ? 0.2 : 0)))
                }
        }
    }
}

enum ActionLook: Equatable { case normal, hover, pressed }

/// What the button styles share: hover, press, disabled, focus and the whole shape as the target.
struct ActionBody<S: InsettableShape, Content: View>: View {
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
