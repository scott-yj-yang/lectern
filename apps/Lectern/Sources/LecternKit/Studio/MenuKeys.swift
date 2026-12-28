import AppKit

/// Keeps the keys of the app's menus true. SwiftUI (macOS 27) brings a menu's items up to date only as it opens, so a key
/// would find an item as it was then: still off, or holding a key it has given up since. Here the menus are brought up
/// to date as a ⌘ key goes down, before AppKit looks for its item.
@MainActor
public final class MenuKeys {
    private var monitor: Any?

    public convenience init() { self.init { NSApp.mainMenu } }

    init(_ bar: @escaping @MainActor () -> NSMenu?) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command) { MainActor.assumeIsolated { Self.fill(bar()) } }
            return event
        }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Asks as AppKit does when a menu is about to open.
    private static func fill(_ bar: NSMenu?) {
        for menu in bar?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
    }
}
