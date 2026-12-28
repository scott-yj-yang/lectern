import AppKit
import SwiftUI

/// The pointer over the text of the Read page. What it is on shows as long as you point: a click that starts the voice
/// lets go of it, and so does a pointer left where it is while the voice reads. The next movement brings it back.
/// (The Original page's script does the same.)
@MainActor
final class PointerRest {
    /// The Mac's one pointer.
    static let mouse = PointerRest()

    private let limit: Duration
    private let place: () -> CGPoint
    private var last: (place: CGPoint, since: ContinuousClock.Instant)?
    private var isLetGo = false

    /// `limit`: how long it rests until what it is on is let go. `place`: where it is on the screen.
    init(limit: Duration = .seconds(2), place: @escaping () -> CGPoint = { NSEvent.mouseLocation }) {
        self.limit = limit
        self.place = place
    }

    /// Whether what the pointer is on shows. A view asks when it hears of the pointer, which it also does when the text
    /// scrolls under one that hasn't moved.
    func isPointing() -> Bool {
        let now = place()
        if now != last?.place { (last, isLetGo) = ((now, .now), false) }
        return !isLetGo
    }

    /// Nothing shows until it moves.
    func letGo() {
        _ = isPointing()
        isLetGo = true
    }

    /// Returns once it has rested for `limit`. False: cancelled.
    func rested() async -> Bool {
        while !Task.isCancelled {
            guard let last else { return false }
            let left = limit - last.since.duration(to: .now)
            if left <= .zero { return true }
            try? await Task.sleep(for: left)
        }
        return false
    }
}

extension View {
    /// Keeps `target` at what the pointer is on (`find`, for a point of this view), nil while nothing of it shows: the pointer
    /// is elsewhere, or was let go. `playing`: the voice reads now, so a pointer that rests is let go.
    func pointing<Target: Equatable>(_ pointer: PointerRest, at target: Binding<Target?>, playing: Bool,
                                     find: @escaping (CGPoint) -> Target?) -> some View {
        onContinuousHover { phase in
            let found: Target? = switch phase {
            case .active(let point): pointer.isPointing() ? find(point) : nil
            case .ended: nil
            }
            if found != target.wrappedValue { target.wrappedValue = found }
        }
        .task(id: playing && target.wrappedValue != nil) {
            guard playing, target.wrappedValue != nil, await pointer.rested() else { return }
            pointer.letGo()
            target.wrappedValue = nil
        }
    }
}
