import AppKit
import SwiftUI

// Shared colors and small views used by the panel and the Studio window.

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// The approved mockups' colors (system blue/purple/orange/green in dark mode).
public enum Tint {
    public static let blue = Color(hex: 0x0A84FF)
    /// Line-style cue pills.
    public static let purple = Color(hex: 0xBF5AF2)
    /// Vocal events / emotion cue pills; "Tuning" badges.
    public static let orange = Color(hex: 0xFF9F0A)
    public static let green = Color(hex: 0x30D158)
    public static let red = Color(hex: 0xFF453A)
    /// "Other" memory in the panel's stacked bar.
    public static let otherMemory = Color(hex: 0xA1A1A8)
}

/// White (light) / dark-gray (dark) rounded card, like the panel mockup's sections.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// "ZOTERO          idle · last sentence 14 min ago"
struct CardLabel: View {
    var title: String
    var detail: String = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.5)
            Spacer(minLength: 8)
            Text(detail).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.bottom, 6)
    }
}

/// Flat rounded button used in the panel ("❚❚ Pause", "Open Studio").
struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(prominent ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.08))))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

/// A book's cover image, or a generated one (green cloth with the title) like the mockups.
public struct BookCover: View {
    /// Width over height: the mockups' 34:46; the Library's cover grid uses 2:3.
    public static let defaultAspect: CGFloat = 34.0 / 46.0

    var title: String
    var image: NSImage?
    var width: CGFloat
    var aspect: CGFloat

    public init(title: String, image: NSImage?, width: CGFloat, aspect: CGFloat = BookCover.defaultAspect) {
        self.title = title
        self.image = image
        self.width = width
        self.aspect = aspect
    }

    public var body: some View {
        let height = width / aspect
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                let cloth = Self.cloth(for: title)
                LinearGradient(colors: [Color(hex: cloth.0), Color(hex: cloth.1)], startPoint: .top, endPoint: .bottom)
                    .overlay {
                        Text(title.uppercased())
                            .font(.custom("Georgia", size: max(5, width * 0.19)).weight(.semibold))
                            .foregroundStyle(Color(hex: 0xE9DFC6))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.5)
                            .padding(width >= 100 ? width * 0.08 : 2)   // a margin on the grid's big covers
                    }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: width > 30 ? 3 : 2, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        .accessibilityHidden(true)
    }
}

extension BookCover {
    /// Cloth colors for generated covers (green like the mockups' Yosemite, then navy, maroon,
    /// brown, slate), picked by a stable hash of the title so a book keeps its color.
    static let cloths: [(UInt32, UInt32)] = [
        (0x2C4A6E, 0x182C45), (0x6E2C33, 0x45181D), (0x5C4A2A, 0x3A2E18), (0x3D4E5C, 0x24303A), (0x2F5D4A, 0x1B3A2E),
    ]

    static func cloth(for title: String) -> (UInt32, UInt32) {
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fff_ffff }
        return cloths[hash % cloths.count]
    }
}

/// Small colored dot + text ("● Ready · Drama 3 in memory").
struct StatusDot: View {
    var color: Color
    var size: CGFloat = 7
    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

/// Puts the app in front (it is a menu bar app, so windows would otherwise open behind others).
@MainActor
public enum AppActivation {
    /// A snapshot run: it never takes the screen or the keyboard from what you are doing.
    public static var staysBehind = false

    public static func bringToFront() {
        guard !staysBehind else { return }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
    }

    /// Back to a menu-bar-only app (no Dock icon) once no regular window is open.
    public static func returnToMenuBarIfNoWindows() {
        let visible = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && $0.canBecomeMain }
        if !visible { NSApp.setActivationPolicy(.accessory) }
    }
}

extension Voice {
    /// What every label of Lectern's own begins with (`voices.toml`, `lectern voices add`).
    private static let ownLabel = "Drama 3 · "

    /// "Drama 3 · Narrator (BF16)" → "Narrator". A name somebody gave the voice is shown as it is, whatever is in it.
    public var shortName: String {
        guard name.hasPrefix(Self.ownLabel) else { return name }
        var s = wholeName
        if let paren = s.range(of: " (") { s = String(s[..<paren.lowerBound]) }
        return s
    }

    /// "Narrator (BF16)", to tell it from another "Narrator".
    var wholeName: String { name.hasPrefix(Self.ownLabel) ? String(name.dropFirst(Self.ownLabel.count)) : name }
}

/// Lays children out left to right and wraps to the next line when the width runs out (check badges in Tune, a render's
/// settings). A child wider than a whole line gets that line's width.
struct FlowLayout: Layout {
    /// A window asks for the least size with no width at all; text broken at every letter would make it taller than the screen.
    private static let narrowestLine: CGFloat = 240

    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = size(of: subviews[index], in: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private func size(of subview: LayoutSubview, in width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified), line = max(width, Self.narrowestLine)
        return ideal.width > line ? subview.sizeThatFits(ProposedViewSize(width: line, height: nil)) : ideal
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = size(of: subviews[index], in: width)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

extension AppState {
    /// "Narrator" for "drama3-narrator" (from /v1/audio/voices when loaded).
    public func voiceName(_ id: String) -> String {
        StyleText.voice(id, in: voices)
    }
}
