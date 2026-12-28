import SwiftUI

/// A heading that shows and hides what stands under it: the whole row is the button. The tint under the pointer reaches
/// 8 pt past the row on both sides, like `SwitchRow`'s.
public struct DisclosureRow: View {
    private static let outset: CGFloat = 8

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
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12)
                Text(title).font(.system(size: 12.5, weight: .medium))
                if let count { Text("\(count)").font(.system(size: 12)).monospacedDigit() }
            }
        }
        .buttonStyle(RowStyle())
        .padding(.horizontal, -Self.outset)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(isOpen ? "Shown" : "Hidden")
    }

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ActionBody(configuration: configuration, shape: shape) { look in
                configuration.label
                    .foregroundStyle(look == .normal ? .secondary : .primary)
                    .padding(.horizontal, DisclosureRow.outset)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .background(shape.fill(.primary.opacity(look == .pressed ? 0.12 : look == .hover ? 0.06 : 0)))
            }
        }
    }
}
