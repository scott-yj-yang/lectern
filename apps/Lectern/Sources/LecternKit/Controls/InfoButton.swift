import SwiftUI

/// ⓘ: a click shows a few words of help.
public struct InfoButton: View {
    private let text: String
    private let about: String?

    @State private var isOpen = false
    @State private var press = PopoverPress()

    /// `about`: what it explains, for VoiceOver ("About Read chapter titles").
    public init(text: String, about: String? = nil) {
        self.text = text
        self.about = about
    }

    public var body: some View {
        Button { isOpen = press.opens() } label: { Image(systemName: "info.circle") }
            .buttonStyle(InfoStyle { press.begin(isOpen: isOpen, at: ProcessInfo.processInfo.systemUptime) })
            .onChange(of: isOpen) { if !isOpen { press.closed(at: ProcessInfo.processInfo.systemUptime) } }
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { InfoText(text: text) }
            .accessibilityLabel(about.map { "About \($0)" } ?? "More information")
    }

    private struct InfoStyle: ButtonStyle {
        var pressed: () -> Void

        func makeBody(configuration: Configuration) -> some View {
            ActionBody(configuration: configuration, shape: Circle()) { look in
                configuration.label
                    .font(.system(size: 13))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(look == .normal ? .secondary : .primary)
                    .background(Circle().fill(.primary.opacity(look == .pressed ? 0.18 : look == .hover ? 0.09 : 0)))
            }
            .onChange(of: configuration.isPressed) { if configuration.isPressed { pressed() } }
        }
    }
}

/// What the ⓘ's popover holds.
package struct InfoText: View {
    private let text: String

    package init(text: String) { self.text = text }

    package var body: some View {
        Text(text)
            .font(.system(size: 12.5))
            .lineSpacing(2)
            .frame(width: 250, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
    }
}
