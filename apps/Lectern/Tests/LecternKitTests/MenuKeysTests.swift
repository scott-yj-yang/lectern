import AppKit
import Testing
@testable import LecternKit

/// A ⌘ key finds the menus' items as they are now (why: `MenuKeys`).
@Suite("Menu keys")
@MainActor
struct MenuKeysTests {
    private final class Filler: NSObject, NSMenuDelegate {
        var fills = 0
        func menuNeedsUpdate(_ menu: NSMenu) { fills += 1 }
    }

    @Test func aCommandKeyBringsTheMenusUpToDate() {
        let (bar, menu, filler) = (NSMenu(), NSMenu(title: "Playback"), Filler())
        menu.delegate = filler
        let item = NSMenuItem()
        item.submenu = menu
        bar.items = [NSMenuItem(), item]
        let window = CoverableWindow.make()
        func press(_ modifiers: NSEvent.ModifierFlags, held: Bool = false) {
            NSApplication.shared.sendEvent(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: window.windowNumber, context: nil,
                characters: "p", charactersIgnoringModifiers: "p", isARepeat: held, keyCode: 35)!)
        }
        var keys: MenuKeys? = MenuKeys { bar }
        press(.command)
        #expect(filler.fills == 1)
        for _ in 0..<3 { press(.command, held: true) }
        #expect(filler.fills == 1)
        press([])
        #expect(filler.fills == 1)
        press([.option, .command])
        #expect(filler.fills == 2)
        _ = keys
        keys = nil
        press(.command)
        #expect(filler.fills == 2)
    }
}
