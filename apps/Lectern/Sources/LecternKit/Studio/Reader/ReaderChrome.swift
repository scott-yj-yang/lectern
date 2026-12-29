import SwiftUI

// What stands round the text on the Read page, and when it steps back: the library's sidebar beside the page, and the
// toolbar over it.

/// The library's sidebar goes away while you read, and comes back as it was.
struct SidebarMemory {
    /// How it was before reading; nil: not reading, or the sidebar was left as it is.
    private var before: NavigationSplitViewVisibility?
    private var isReading = false
    /// What it was changed to here, until the window has said how it stands.
    private var asked: NavigationSplitViewVisibility?

    /// The page showing now is the Read page, or isn't. What the sidebar, now `current`, is to be. One you opened by hand while
    /// reading stays, there and after; `keepOpen` leaves the sidebar alone.
    mutating func entered(reading: Bool, current: NavigationSplitViewVisibility, keepOpen: Bool) -> NavigationSplitViewVisibility {
        guard reading != isReading else { return current }
        isReading = reading
        if reading {
            before = keepOpen ? nil : current
            return keepOpen ? current : changes(current, to: .detailOnly)
        }
        defer { before = nil }
        return current == .detailOnly ? changes(current, to: before ?? current) : current
    }

    /// *Keep library open*, switched while you read: what the sidebar is to be now.
    mutating func keeps(open: Bool, current: NavigationSplitViewVisibility) -> NavigationSplitViewVisibility {
        guard isReading else { return current }
        before = open ? nil : current
        return changes(current, to: open ? .all : .detailOnly)
    }

    /// The window says how the sidebar stands: you opened or closed it. After a change made here it says so too, some time
    /// later, and may first speak of the change before that one (Read, another page and Read again, quickly): not your doing.
    mutating func told(_ shown: NavigationSplitViewVisibility) -> NavigationSplitViewVisibility {
        defer { asked = nil }
        return asked ?? shown
    }

    private mutating func changes(_ current: NavigationSplitViewVisibility, to next: NavigationSplitViewVisibility) -> NavigationSplitViewVisibility {
        if next != current { asked = next }
        return next
    }
}

enum ReaderChrome {
    /// How long the pointer rests until the toolbar goes.
    static let patience: Duration = .seconds(2.5)

    /// Whether the toolbar over the text shows. It goes only while something plays and the pointer has rested (`idle`), when
    /// nothing needs it. `offersAction`: it has *Play this chapter* or *Tune this passage*. `fades`: the reader lets it.
    static func showsToolbar(playing: Bool, idle: Bool, pointerInside: Bool, popoverOpen: Bool, drawerOpen: Bool, focusInside: Bool,
                             reduceMotion: Bool, voiceOver: Bool, offersAction: Bool = false, fades: Bool = true) -> Bool {
        !playing || !idle || pointerInside || popoverOpen || drawerOpen || focusInside || reduceMotion || voiceOver || offersAction || !fades
    }
}

/// Whether the pointer has rested over the page.
@MainActor @Observable
final class PointerIdle {
    private(set) var isIdle = false
    @ObservationIgnored private let rest: PointerRest

    init(_ rest: PointerRest = PointerRest(limit: ReaderChrome.patience)) { self.rest = rest }

    /// The page heard of the pointer: it moved, or the text moved under it.
    func moved() {
        if rest.isPointing(), isIdle { isIdle = false }
    }

    /// Returns once it has rested, from now on when it hasn't moved yet. For a task that starts again as it moves.
    func rests() async {
        guard !isIdle else { return }
        _ = rest.isPointing()
        guard await rest.rested() else { return }
        rest.letGo()
        isIdle = true
    }
}

/// Lies over the page while a menu is open over it. AppKit closes the menu on a click beside it and gives the page that click
/// too, which would play from the sentence there or turn the page. The menu may be gone before the click comes, so this stays
/// a moment longer.
struct MenuClickShield: View {
    var isMenuOpen: Bool
    var close: () -> Void
    @State private var lingers = false

    var body: some View {
        ZStack {
            if isMenuOpen || lingers {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: isMenuOpen, initial: true) { if isMenuOpen { lingers = true } }
        .task(id: isMenuOpen) {
            guard !isMenuOpen, (try? await Task.sleep(for: .seconds(0.3))) != nil else { return }
            lingers = false
        }
    }
}
