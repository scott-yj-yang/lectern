import AppKit

/// Keeps the keys of the app's menus true. In a scratch app on macOS 27 (never the active app, so it may not hold for
/// one in use) SwiftUI brought a menu's items up to date only as the menu opened, and a key found an item as it was then:
/// still off, or holding a key it had given up since. So the menus are brought up to date as a ⌘ key goes down, before
/// AppKit looks for its item.
@MainActor
public final class MenuKeys {
    private var monitor: Any?

    public convenience init() { self.init { NSApp.mainMenu } }

    init(_ bar: @escaping @MainActor () -> NSMenu?) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Held down, a key repeats many times a second: once is enough.
            if event.modifierFlags.contains(.command), !event.isARepeat { MainActor.assumeIsolated { Self.fill(bar()) } }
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
