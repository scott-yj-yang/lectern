import AppKit
import Testing

/// Turns for the tests that have the focus in a text field: for a whole test (`.typing`), or for a part of one.
@Suite @MainActor struct TypingTurnTests {
    /// A test that waits long for something else keeps the others waiting only while it has the focus: in a window it made
    /// before, which records an issue without a turn.
    @Test func aPartOfATestCanTakeATurn() async {
        let (window, field) = (CoverableWindow.make(), NSTextField())
        window.contentView?.addSubview(field)
        await Typing.turn {
            #expect(window.makeFirstResponder(field))
            _ = window.makeFirstResponder(nil)
        }
        #expect(!Typing.isMyTurn)
    }

    @Test func oneTurnAtATime() async {
        let (inTurn, most) = (Locked(0), Locked(0))
        await withTaskGroup { group in
            for _ in 0..<5 {
                group.addTask {
                    await Typing.turn {
                        let now = inTurn.withLock { $0 += 1; return $0 }
                        most.withLock { $0 = max($0, now) }
                        for _ in 0..<5 { await Task.yield() }
                        inTurn.withLock { $0 -= 1 }
                    }
                }
            }
        }
        #expect(most.value == 1)
    }
}
