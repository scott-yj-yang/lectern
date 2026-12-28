import SwiftUI

/// A heading that shows and hides what stands under it: the whole row is the button.
public struct DisclosureRow: View {
    private let title: String
    private let count: Int?
    @Binding private var isOpen: Bool

    /// `count`: how many things it hides.
    public init(_ title: String, count: Int? = nil, isOpen: Binding<Bool>) {
        self.title = title
        self.count = count
        _isOpen = isOpen
    }

    public var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                DisclosureChevron(isOpen: isOpen)
                Text(title).font(.system(size: 12.5, weight: .medium))
                if let count { Text("\(count)").font(.system(size: 12)).monospacedDigit() }
            }
        }
        .buttonStyle(DisclosureStyle())
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(isOpen ? "Shown" : "Hidden")
    }
}

/// The arrow of something that opens: down when it is open.
struct DisclosureChevron: View {
    var isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .frame(width: 12)
    }
}

/// A row that opens something, 28 pt high. The tint under the pointer reaches 8 pt past it on both sides, like
/// `SwitchRow`'s.
struct DisclosureStyle: ButtonStyle {
    /// As wide as there is room, or only as its label.
    var isWide = true
    private let outset: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ActionBody(configuration: configuration, shape: shape) { look in
            configuration.label
                .foregroundStyle(look == .normal ? .secondary : .primary)
                .padding(.horizontal, outset)
                .frame(maxWidth: isWide ? .infinity : nil, minHeight: 28, alignment: .leading)
                .background(shape.fill(.primary.opacity(look == .pressed ? 0.12 : look == .hover ? 0.06 : 0)))
        }
        .padding(.horizontal, -outset)
    }
}
