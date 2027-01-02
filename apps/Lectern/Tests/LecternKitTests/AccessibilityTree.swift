import AppKit
import SwiftUI
import Testing

/// A view in a window nobody sees, with the accessibility elements SwiftUI makes of it: what VoiceOver finds there. An
/// element lives as long as the view behind it, so the same element before and after a change is the same control: a
/// focused one keeps the focus.
@MainActor
final class AccessibilityTree {
    private let window: NSWindow
    private let host: NSView

    init(_ view: some View, width: CGFloat = 1000, height: CGFloat = 200) {
        Self.ask()
        host = NSHostingView(rootView: view.frame(width: width))
        window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: width, height: height), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    /// What another test window shows (a `TypingWindow`'s, say).
    init(of window: NSWindow) throws {
        Self.ask()
        self.window = window
        host = try #require(window.contentView)
    }

    /// SwiftUI builds the elements once something asks for them as VoiceOver does.
    private static func ask() {
        let app = NSApplication.shared
        let ask = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if app.responds(to: ask) { _ = app.perform(ask, with: NSNumber(value: true), with: "AXEnhancedUserInterface") }
    }

    /// How many elements there are.
    var count: Int {
        host.layoutSubtreeIfNeeded()
        return all(under: host).count
    }

    /// The first element with one of these labels (a menu's is its title).
    func element(_ labels: String...) -> NSObject? {
        element { labels.contains($0) }
    }

    /// The first element whose label is like this.
    func element(where matches: (String) -> Bool) -> NSObject? {
        host.layoutSubtreeIfNeeded()
        return first(under: host) { matches(Self.label($0)) }
    }

    /// Every AppKit view in it.
    var views: [NSView] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        host.layoutSubtreeIfNeeded()
        return all(host)
    }

    /// The element once it is there: a change of state reaches the view a moment later.
    func find(_ labels: String...) async -> NSObject? {
        var found: NSObject?
        _ = await eventually { [self] in
            found = element { labels.contains($0) }
            return found != nil
        }
        return found
    }

    /// The first element whose label is like this, once it is there.
    func first(where matches: (String) -> Bool) async -> NSObject? {
        var found: NSObject?
        _ = await eventually { [self] in
            found = element(where: matches)
            return found != nil
        }
        return found
    }

    /// The first plain text that is this, once it is there.
    func text(_ text: String) async -> NSObject? {
        var found: NSObject?
        _ = await eventually { [self] in
            host.layoutSubtreeIfNeeded()
            found = first(under: host) { Self.value($0) == text }
            return found != nil
        }
        return found
    }

    /// What can be pressed there now, but for the parts of scroll bars: each one's label and size.
    var controls: [(label: String, size: CGSize)] {
        host.layoutSubtreeIfNeeded()
        let roles = [NSAccessibility.Role.button, .link, .menuButton, .popUpButton, .checkBox].map(\.rawValue)
        func role(_ element: NSObject) -> String { Self.text(element, "accessibilityRole") ?? "" }
        let bars = Set(all(under: host).filter { role($0) == NSAccessibility.Role.scrollBar.rawValue }.flatMap(all(under:)))
        return all(under: host).filter { roles.contains(role($0)) && !bars.contains($0) }.map { (Self.label($0), Self.frame($0).size) }
    }

    /// Whether some text there contains this now.
    func says(_ text: String) -> Bool {
        host.layoutSubtreeIfNeeded()
        return all(under: host).contains { Self.label($0).contains(text) || Self.value($0)?.contains(text) == true }
    }

    /// Every label and every text there now.
    var texts: [String] {
        host.layoutSubtreeIfNeeded()
        return all(under: host).flatMap { [Self.label($0), Self.value($0) ?? ""] }.filter { !$0.isEmpty }
    }

    /// The names of the text fields; one without a name is "".
    var textFields: [String] {
        host.layoutSubtreeIfNeeded()
        return all(under: host).filter { Self.text($0, "accessibilityRole") == NSAccessibility.Role.textField.rawValue }.map(Self.label)
    }

    /// Whether an element held from before is still there, and says this now. Another one may have the label too, so
    /// looking for the label again doesn't tell.
    func holds(_ element: NSObject, _ label: String) async -> Bool {
        await eventually { [self] in
            host.layoutSubtreeIfNeeded()
            return Self.label(element) == label && all(under: host).contains { $0 === element }
        }
    }

    /// What is there, for a failure's message: kind, role and label of each element, the `held` one marked.
    func outline(_ held: NSObject) -> String {
        host.layoutSubtreeIfNeeded()
        let elements = all(under: host)
        let lines = elements.map { "\($0 === held ? "HELD " : "")\(type(of: $0)) \(Self.text($0, "accessibilityRole") ?? "-") \"\(Self.label($0))\"" }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return "\(elements.count) elements, the held one \"\(Self.label(held))\", Reduce Motion \(still):\n" + lines.joined(separator: "\n")
    }

    static func label(_ element: NSObject) -> String {
        [text(element, "accessibilityLabel"), text(element, "accessibilityTitle")].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    static func value(_ element: NSObject) -> String? {
        text(element, "accessibilityValue") ?? text(element, "accessibilityValueDescription")
    }

    /// Its tooltip, which VoiceOver reads as a hint.
    static func help(_ element: NSObject) -> String? { text(element, "accessibilityHelp") }

    /// Where it is on the screen.
    static func frame(_ element: NSObject) -> CGRect {
        element.responds(to: NSSelectorFromString("accessibilityFrame")) ? element.value(forKey: "accessibilityFrame") as? CGRect ?? .zero : .zero
    }

    /// An element as it is drawn, or its top `height` points: 0xRRGGBB for each pixel, four to a point, so that thin letters
    /// have pixels of their full colour.
    func drawing(of element: NSObject, height: CGFloat? = nil) throws -> (colors: [UInt32], commonest: UInt32) {
        var area = host.convert(window.convertFromScreen(Self.frame(element)), from: nil).integral
        if let height {
            if !host.isFlipped { area.origin.y = area.maxY - height }
            area.size.height = height
        }
        host.layoutSubtreeIfNeeded()
        let (wide, high) = (Int(area.width) * 4, Int(area.height) * 4)
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4,
                                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB))
        image.size = area.size
        host.cacheDisplay(in: area, to: image)
        var (colors, counts): ([UInt32], [UInt32: Int]) = ([], [:])
        let bytes = try #require(image.bitmapData)
        for y in 0..<high {
            for x in 0..<wide {
                let pixel = bytes + y * image.bytesPerRow + x * 4
                let color = UInt32(pixel[0]) << 16 | UInt32(pixel[1]) << 8 | UInt32(pixel[2])
                colors.append(color)
                counts[color, default: 0] += 1
            }
        }
        return (colors, try #require(counts.max { $0.value < $1.value }?.key))
    }

    static func isEnabled(_ element: NSObject) -> Bool {
        element.responds(to: NSSelectorFromString("isAccessibilityEnabled")) && element.value(forKey: "accessibilityEnabled") as? Bool == true
    }

    static func isSelected(_ element: NSObject) -> Bool {
        element.responds(to: NSSelectorFromString("isAccessibilitySelected")) && element.value(forKey: "accessibilitySelected") as? Bool == true
    }

    private static func text(_ element: NSObject, _ name: String) -> String? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector), let value = element.perform(selector)?.takeUnretainedValue() else { return nil }
        return (value as? NSAttributedString)?.string ?? value as? String
    }

    /// The first of `all` that is like this, looking no further than that: a page of text after it would take long.
    private func first(under element: NSObject, where matches: (NSObject) -> Bool) -> NSObject? {
        for child in Self.children(of: element) {
            if matches(child) { return child }
            if let found = first(under: child, where: matches) { return found }
        }
        return nil
    }

    private func all(under element: NSObject) -> [NSObject] {
        Self.children(of: element).flatMap { [$0] + all(under: $0) }
    }

    /// The buttons and texts, not asked what is in them: that takes a paragraph as long as its label.
    var leaves: [NSObject] {
        let roles = [NSAccessibility.Role.button, .staticText].map(\.rawValue)
        func leaves(_ element: NSObject) -> [NSObject] {
            Self.children(of: element).flatMap { roles.contains(Self.text($0, "accessibilityRole") ?? "") ? [$0] : leaves($0) }
        }
        host.layoutSubtreeIfNeeded()
        return leaves(host)
    }

    private static func children(of element: NSObject) -> [NSObject] {
        let selector = NSSelectorFromString("accessibilityChildren")
        guard element.responds(to: selector) else { return [] }
        return element.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
    }
}
