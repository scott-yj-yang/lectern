import Foundation

/// A click on the button of an open popover closes it. The popover may already be closing by itself when the button hears
/// of the click, which must not open it again.
struct PopoverPress {
    private static let justNow: TimeInterval = 0.25

    private var closedAt: TimeInterval?
    private var isDown = false
    private var closes = false

    /// The button went down.
    mutating func begin(isOpen: Bool, at time: TimeInterval) {
        isDown = true
        closes = isOpen || closedAt.map { time - $0 < Self.justNow } == true
    }

    mutating func closed(at time: TimeInterval) {
        closedAt = time
        if isDown { closes = true }
    }

    /// The button's action: whether the popover is open after it.
    mutating func opens() -> Bool {
        defer { (isDown, closes) = (false, false) }
        return !closes
    }
}
