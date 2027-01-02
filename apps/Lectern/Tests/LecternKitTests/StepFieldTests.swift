import AppKit
import SwiftUI
import Testing
@testable import LecternKit

@Suite struct StepFormatTests {
    @Test func seconds() {
        #expect(StepFormat.seconds.text(0.75) == "0.75 s")
        #expect(StepFormat.seconds.text(0.8) == "0.8 s")
        #expect(StepFormat.seconds.text(1) == "1 s")
        #expect(StepFormat.seconds.text(0) == "0 s")
        #expect(StepFormat.seconds.text(90) == "90 s")
        #expect(StepFormat.seconds.text(0.1 + 0.2) == "0.3 s")
    }

    @Test func minutes() {
        #expect(StepFormat.minutes.text(300) == "5 min")
        #expect(StepFormat.minutes.text(90) == "1 min 30 s")
        #expect(StepFormat.minutes.text(45) == "45 s")
        #expect(StepFormat.minutes.text(0) == "0 s")
        #expect(StepFormat.minutes.text(3_600) == "60 min")
        #expect(StepFormat.minutes.text(119.7) == "2 min")
    }

    @Test func pointsAndPlain() {
        #expect(StepFormat.points.text(12) == "12 pt")
        #expect(StepFormat.points.text(12.5) == "12.5 pt")
        #expect(StepFormat.plain.text(1.25) == "1.25")
        #expect(StepFormat.plain.text(100) == "100")
        #expect(StepFormat.plain.text(-0.001) == "0")
    }

    @Test(arguments: [StepFormat.seconds, .minutes])
    func readsTimesInEitherUnit(_ format: StepFormat) {
        #expect(format.parse("0,75 s") == 0.75)
        #expect(format.parse("0.75 s") == 0.75)
        #expect(format.parse("90 s") == 90)
        #expect(format.parse("90s") == 90)
        #expect(format.parse("1 min 30 s") == 90)
        #expect(format.parse("1min30") == 90)
        #expect(format.parse(" 1 MIN ") == 60)
        #expect(format.parse("1.5 min") == 90)
        #expect(format.parse("5 minutes") == 300)
        #expect(format.parse("2 sec") == 2)
    }

    /// The unit the field shows is the one meant when none is typed.
    @Test func aNumberAloneIsInTheFieldsUnit() {
        #expect(StepFormat.seconds.parse("0.75") == 0.75)
        #expect(StepFormat.seconds.parse("0,75") == 0.75)
        #expect(StepFormat.seconds.parse(".5") == 0.5)
        #expect(StepFormat.minutes.parse("5") == 300)
        #expect(StepFormat.points.parse("14") == 14)
        #expect(StepFormat.points.parse("14 pt") == 14)
        #expect(StepFormat.points.parse("12,5pt") == 12.5)
        #expect(StepFormat.plain.parse("1.25") == 1.25)
        #expect(StepFormat.plain.parse("-3") == -3)
    }

    @Test(arguments: [StepFormat.seconds, .minutes, .points, .plain])
    func nonsenseIsNil(_ format: StepFormat) {
        let tooLarge = String(repeating: "9", count: 400)   // for a Double
        for text in ["", "  ", "abc", "s", "min", "1.2.3", "1,000.5", "5 apples", "s 5", "1 s 2 s", "nan", "inf", "1e3", "0x10", "--1", "٣",
                     tooLarge, "-" + tooLarge] {
            #expect(format.parse(text) == nil, "\(text)")
        }
    }

    @Test func anotherKindOfUnitIsNonsense() {
        #expect(StepFormat.seconds.parse("5 pt") == nil)
        #expect(StepFormat.points.parse("5 s") == nil)
        #expect(StepFormat.plain.parse("5 pt") == nil)
    }

    @Test(arguments: [StepFormat.seconds, .minutes, .points, .plain])
    func readsWhatItShows(_ format: StepFormat) {
        for value in [0.0, 1, 45, 60, 90, 600, 3_585] { #expect(format.parse(format.text(value)) == value) }
    }

    @Test func parsingInARangeClamps() {
        #expect(StepFormat.seconds.parse("9", in: 0.2...3) == 3)
        #expect(StepFormat.seconds.parse("0", in: 0.2...3) == 0.2)
        #expect(StepFormat.seconds.parse("-1 s", in: 0.2...3) == 0.2)
        #expect(StepFormat.minutes.parse("999 min", in: 0...3_600) == 3_600)
        #expect(StepFormat.seconds.parse("1", in: 0.2...3) == 1)
        #expect(StepFormat.seconds.parse("later", in: 0.2...3) == nil)
    }
}

@Suite struct StepScaleTests {
    private let pause = StepScale(range: 0.2...3, step: 0.25)

    @Test func landsExactlyOnMultiplesOfTheStep() {
        #expect(pause.next(from: 0.75, by: 1) == 1)
        #expect(pause.next(from: 1, by: -1) == 0.75)
        var value = 0.2
        let fine = StepScale(range: 0.2...3, step: 0.05)
        var seen: [String] = []
        for _ in 0..<56 {
            value = fine.next(from: value, by: 1)
            seen.append("\(value)")
        }
        #expect(seen.prefix(4) == ["0.25", "0.3", "0.35", "0.4"])
        #expect(seen.allSatisfy { $0.count <= 4 })
        #expect(value == 3)
        for _ in 0..<56 { value = fine.next(from: value, by: -1) }
        #expect(value == 0.2)
    }

    @Test func aValueBetweenStepsGoesToTheNextOneThatWay() {
        #expect(pause.next(from: 0.8, by: 1) == 1)
        #expect(pause.next(from: 0.8, by: -1) == 0.75)
        #expect(pause.next(from: 0.75 + 1e-12, by: 1) == 1)   // as good as on it
        #expect(pause.next(from: 0.75 - 1e-12, by: -1) == 0.5)
    }

    @Test func stopsAtTheEnds() {
        #expect(pause.next(from: 2.9, by: 1) == 3)
        #expect(pause.next(from: 3, by: 1) == 3)
        #expect(pause.next(from: 0.25, by: -1) == 0.2)
        #expect(pause.next(from: 9, by: -1) == 3)   // an old value outside the range
        #expect(!pause.canStep(from: 3, by: 1))
        #expect(!pause.canStep(from: 9, by: 1))
        #expect(!pause.canStep(from: 0.2, by: -1))
        #expect(pause.canStep(from: 0.2, by: 1))
        #expect(pause.canStep(from: 9, by: -1))
    }

    @Test func wholeSteps() {
        let holdOff = StepScale(range: 0...3_600, step: 15)
        #expect(holdOff.next(from: 60, by: 1) == 75)
        #expect(holdOff.next(from: 70, by: -1) == 60)
        #expect(holdOff.next(from: 0, by: -1) == 0)
    }

    // MARK: Typing

    private func typed(_ text: String?, over value: Double = 0.75, _ format: StepFormat = .seconds) -> Double {
        StepScale(range: 0.2...3, step: 0.05).value(typed: text, format: format, over: value)
    }

    @Test func takesWhatIsTypedInsideTheRange() {
        #expect(typed("0.77") == 0.77)   // typing is exact: only the buttons go by steps
        #expect(typed("0,5 s") == 0.5)
        #expect(typed("12") == 3)
    }

    @Test func nonsenseKeepsTheOldValue() {
        #expect(typed("soon") == 0.75)
        #expect(typed("") == 0.75)
        #expect(typed(nil) == 0.75)
    }

    /// The text may be rounder than the value: leaving the field untouched mustn't change it.
    @Test func untouchedTextKeepsTheValueExactly() {
        #expect(StepFormat.seconds.text(0.123_456) == "0.12 s")
        #expect(typed("0.12 s", over: 0.123_456) == 0.123_456)
    }
}

@Suite struct HoldRepeatTests {
    @Test func waitsThenRepeatsThenGoesFaster() {
        let delays = (0..<20).map { HoldRepeat.delay(after: $0) }
        #expect(delays[0] == .milliseconds(400))
        #expect(delays[1] == .milliseconds(100))
        #expect(delays[9] == .milliseconds(100))
        #expect(delays[10] == .milliseconds(50))
        #expect(delays[19] == .milliseconds(50))
    }

    @Test func aClickIsOneStepAndAHoldOnlyItsRepeats() {
        var hold = HoldRepeat()
        hold.begin()
        let click = hold.release()
        #expect(click)   // the button's own action steps
        hold.begin()
        hold.repeated()
        hold.repeated()
        let afterHold = hold.release()
        #expect(!afterHold)   // letting go after a hold adds nothing
        let next = hold.release()
        #expect(next)
    }
}

/// A value whose binding holds a copy of it, as one built in a view's `body` from a record does.
@MainActor @Observable private final class Copied {
    var pause = 0.75
    var writes: [Double] = []
}

@Suite @MainActor struct StepsWhileHeldTests {
    private struct Held: View {
        var model: Copied
        @State private var hold = HoldRepeat()

        var body: some View {
            let now = model.pause
            Color.clear.modifier(StepsWhileHeld(isPressed: .constant(true), hold: $hold) {
                model.pause = now + 0.25
                model.writes.append(now + 0.25)
            })
        }
    }

    /// Each step starts from the value as it is by then, not from the one the button was pressed at.
    @Test func everyStepStartsFromTheLastOne() async {
        let model = Copied()
        let window = TypingWindow(Held(model: model))
        #expect(await eventually { model.writes.count >= 4 })
        #expect(model.writes.prefix(4) == [1, 1.25, 1.5, 1.75])
        window.window.contentView = nil
    }
}

@MainActor @Observable private final class Shelf {
    var book = "A"
    var pauses = ["A": 0.75, "B": 0.75]
}

/// A field that goes on to another book while something is half typed.
@Suite(.typing) @MainActor struct StepFieldSwitchTests {
    private struct Page: View {
        var shelf: Shelf
        var hasID: Bool

        var body: some View {
            let book = shelf.book
            let field = StepField("Pause", value: Binding { shelf.pauses[book]! } set: { shelf.pauses[book] = $0 },
                                  in: 0.2...3, step: 0.25, format: .seconds)
            if hasID { field.id(shelf.book) } else { field }
        }
    }

    private let shelf = Shelf()

    /// With an id the number lands on the book it was typed for, whether the other book's value is the same or not.
    @Test(arguments: [0.75, 1.5])
    func withAnIDItStaysWithItsBook(_ other: Double) async {
        shelf.pauses["B"] = other
        let window = TypingWindow(Page(shelf: shelf, hasID: true))
        #expect(await window.edit())
        window.type("2")
        shelf.book = "B"
        window.settle()
        window.leave()
        #expect(shelf.pauses == ["A": 2, "B": other])
    }

    @Test func withoutAnIDAnotherValueDropsIt() async {
        shelf.pauses["B"] = 1.5
        let window = TypingWindow(Page(shelf: shelf, hasID: false))
        #expect(await window.edit())
        window.type("2")
        shelf.book = "B"
        window.settle()
        window.leave()
        #expect(shelf.pauses == ["A": 0.75, "B": 1.5])
    }

    @Test(arguments: [true, false])
    func whatWasTypedStaysWithItsBookWhenTheFocusLeavesFirst(_ hasID: Bool) async {
        let window = TypingWindow(Page(shelf: shelf, hasID: hasID))
        #expect(await window.edit())
        window.type("2")
        window.leave()
        shelf.book = "B"
        window.settle()
        #expect(shelf.pauses == ["A": 2, "B": 0.75])
    }
}

@MainActor @Observable private final class Model {
    var isOpen = true
    var pause = 0.75
    var writes = 0
}

@Suite(.typing) @MainActor struct StepFieldKeysTests {
    private let model = Model()

    private func field() -> some View {
        StepField("Pause between sentences", value: Binding { [model] in model.pause } set: { [model] in
            model.pause = $0
            model.writes += 1
        }, in: 0.2...3, step: 0.25, format: .seconds)
    }

    @Test func returnTakesWhatIsTyped() async {
        let window = TypingWindow(field())
        #expect(await window.edit())
        window.type("2,5")
        #expect(model.pause == 0.75)   // not before
        window.press(.enter)
        #expect(model.pause == 2.5)
        #expect(window.editor == nil)   // Space plays again
    }

    @Test func leavingTakesWhatIsTyped() async {
        let window = TypingWindow(field())
        #expect(await window.edit())
        window.type("9")
        window.leave()
        #expect(model.pause == 3)
    }

    @Test func escapeRestores() async {
        let window = TypingWindow(field())
        #expect(await window.edit())
        window.type("2")
        window.press(.escape)
        #expect(window.editor == nil)
        #expect(model.pause == 0.75)
        #expect(model.writes == 0)
    }

    @Test func nonsenseRestores() async {
        let window = TypingWindow(field())
        #expect(await window.edit())
        window.type("soon")
        window.press(.enter)
        #expect(model.writes == 0)
        #expect(await window.edit())
        #expect(window.editor?.string == "0.75 s")
    }

    @Test func theArrowKeysStepFromWhatIsTyped() async {
        let window = TypingWindow(field())
        #expect(await window.edit())
        window.press(.up)
        #expect(model.pause == 1)
        #expect(window.editor?.string == "1 s")
        window.editor?.selectAll(nil)
        window.type("2.1")
        window.press(.down)
        #expect(model.pause == 2)
        window.leave()
        #expect(model.pause == 2)
    }

    /// The value became another one meanwhile (another book's, say): what is half typed was meant for the old one.
    @Test func aValueThatChangesDropsWhatIsHalfTyped() async {
        let window = TypingWindow(field())
        #expect(await window.edit())
        window.type("2")
        model.pause = 1.5
        window.settle()
        #expect(window.editor?.string == "1.5 s")
        window.leave()
        #expect(model.pause == 1.5)
    }

    @Test func voiceOverHearsOneAdjustableElement() async throws {
        let tree = AccessibilityTree(field())
        let element = try #require(await tree.find("Pause between sentences"))
        #expect(AccessibilityTree.value(element) == "0.75 s")
        element.perform(NSSelectorFromString("accessibilityPerformIncrement"))
        #expect(model.pause == 1)
        element.perform(NSSelectorFromString("accessibilityPerformDecrement"))
        #expect(model.pause == 0.75)
        #expect(tree.count == 1)
    }
}

/// A button leaves the focus in the field, so it takes what is half typed there before it reads the value.
@Suite(.typing) @MainActor struct TypedNumberTests {
    private let model = Model()

    private var window: TypingWindow {
        TypingWindow(StepField("Paragraph pause", value: Binding(get: { model.pause }, set: { model.pause = $0; model.writes += 1 }),
                               in: 0.2...3, step: 0.05, format: .seconds))
    }

    @Test func aHalfTypedNumberIsTakenOnce() async {
        let window = window
        #expect(await window.edit())
        window.type("1.5")
        #expect(model.pause == 0.75)
        TypedNumber.take()
        #expect(model.pause == 1.5)   // at once: the button reads it next
        window.settle()
        TypedNumber.take()
        window.leave()
        #expect(model.pause == 1.5 && model.writes == 1)
    }

    private struct Details: View {
        var model: Model

        var body: some View {
            if model.isOpen {
                StepField("Paragraph pause", value: Binding { model.pause } set: { model.pause = $0; model.writes += 1 },
                          in: 0.2...3, step: 0.05, format: .seconds)
            }
        }
    }

    /// Details closed, another tab: the number is taken once, and not again by the next button.
    @Test func aFieldThatGoesTakesItsNumberAlong() async {
        let window = TypingWindow(Details(model: model))
        #expect(await window.edit())
        window.type("1.5")
        model.isOpen = false
        window.settle()
        #expect(model.pause == 1.5 && model.writes == 1)
        TypedNumber.take()
        #expect(model.pause == 1.5 && model.writes == 1)
    }

    @Test(arguments: ["soon", ""])
    func aFieldThatGoesWithoutANumberWritesNothing(_ text: String) async {
        let window = TypingWindow(Details(model: model))
        #expect(await window.edit())
        window.type(text)
        model.isOpen = false
        window.settle()
        TypedNumber.take()
        #expect(model.pause == 0.75 && model.writes == 0)
    }
}

/// The same in Tune, whose numbers belong to a book.
@Suite("A number half typed in Tune", .typing) @MainActor struct TuneTypedNumberTests {
    private let state = PreviewData.appState(tab: .tune)
    private let book = PreviewData.book

    private struct Page: View {
        var state: AppState

        var body: some View {
            if let book = state.selectedBook { InspectorView(book: book).environment(state) }
        }
    }

    private func pause(_ id: String) -> Double { state.tuneDraft(id).advanced.paragraphPauseS }

    /// Typed 1.5 as the paragraph pause.
    private func typed() async -> TypingWindow {
        state.tuneDetailsExpanded = true
        let window = TypingWindow(Page(state: state))
        #expect(await window.edit("0.75 s"))
        window.type("1.5")
        #expect(window.editor?.string == "1.5" && pause(book.id) == 0.75)
        return window
    }

    @Test func theTakesTabUsesIt() async {
        let window = await typed()
        state.inspectorTab = .takes   // ⌘↩ generates there too
        window.settle()
        #expect(pause(book.id) == 1.5)
    }

    @Test func closingDetailsKeepsIt() async {
        let window = await typed()
        state.tuneDetailsExpanded = false
        window.settle()
        #expect(pause(book.id) == 1.5)
    }

    @Test func anotherBookDoesNotGetIt() async {
        let other = PreviewData.secondBook.id, before = state.tuneDraft(other)
        let window = await typed()
        state.selectedBookID = other
        window.settle()
        #expect(pause(book.id) == 1.5)
        #expect(state.tuneDraft(other) == before)
    }

    /// Deleted, or another service's now: its style isn't known any more, and a number doesn't make it so.
    @Test func aBookThatIsGoneIsLeftAlone() async {
        let window = await typed()
        state.adopt(APIClient(baseURL: URL(string: "https://another.example.ts.net")!, token: state.client.tokenProvider))
        window.settle()
        #expect(!state.tuneDraftIsKnown(book.id) && pause(book.id) == 0.75)
    }
}
