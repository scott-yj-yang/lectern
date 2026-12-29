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

    /// In a test that has `.typing`, say. In a line of its own: a turn that waits for itself keeps no other test waiting.
    @Test func aTurnInsideATurnIsTheSameTurn() async {
        let (line, isInside) = (Typing.Turns(), Locked(false))
        Task { await Typing.turn(in: line) { await Typing.turn(in: line) { isInside.withLock { $0 = Typing.isMyTurn } } } }
        #expect(await eventually(within: 3) { isInside.value }, "a turn inside a turn waits for itself")
    }

    /// The rest of its test is still to come, and may take long; after a whole test nothing does.
    @Test func aPartOfATestGoesAheadOfWholeTests() async {
        let (line, order) = (Typing.Turns(), Locked<[String]>([]))
        await line.take(ahead: false)
        for (name, ahead) in [("a test", false), ("another", false), ("a part", true)] {
            let before = await line.waiting.count
            Task {
                await line.take(ahead: ahead)
                order.withLock { $0.append(name) }
                await line.pass()
            }
            #expect(await eventually { await line.waiting.count == before + 1 })
        }
        await line.pass()
        #expect(await eventually { order.value.count == 3 })
        #expect(order.value == ["a part", "a test", "another"])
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
