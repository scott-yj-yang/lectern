import AppKit
import SwiftUI
import Testing
@testable import LecternKit

private func item(_ value: String, _ title: String? = nil, detail: String? = nil, section: String? = nil,
                  enabled: Bool = true) -> MenuFieldItem<String> {
    MenuFieldItem(value: value, title: title ?? value, detail: detail, section: section, isEnabled: enabled)
}

@Suite struct MenuFieldModelTests {
    private let voices = [
        item("cedar", "Cedar", detail: "Low and warm", section: "English"),
        item("elodie", "Élodie", detail: "Clear", section: "French"),
        item("birch", "Birch", detail: "Low", section: "English"),
        item("mei", "Mei", section: "中文"),
    ]

    private func titles(_ query: String) -> [String?: [String]] {
        Dictionary(uniqueKeysWithValues: MenuFieldModel.rows(voices, query: query).map { ($0.title, $0.items.map(\.title)) })
    }

    @Test func groupsBySectionInTheOrderTheyComeIn() {
        let sections = MenuFieldModel.rows(voices, query: "")
        #expect(sections.map(\.title) == ["English", "French", "中文"])
        #expect(sections.map { $0.items.map(\.value) } == [["cedar", "birch"], ["elodie"], ["mei"]])
    }

    @Test func itemsWithoutASectionAreOneOfTheirOwn() {
        let sections = MenuFieldModel.rows([item("default"), item("a", section: "A"), item("other")], query: "")
        #expect(sections.map(\.title) == [nil, "A"])
        #expect(sections[0].items.map(\.value) == ["default", "other"])
    }

    @Test func matchesTitleAndDetail() {
        #expect(titles("cedar") == ["English": ["Cedar"]])
        #expect(titles("low") == ["English": ["Cedar", "Birch"]])
        #expect(titles("clear") == ["French": ["Élodie"]])
    }

    @Test func ignoresCaseAccentsAndSpacesAround() {
        #expect(titles("CEDAR") == ["English": ["Cedar"]])
        #expect(titles("elodie") == ["French": ["Élodie"]])
        #expect(titles("bìrch") == ["English": ["Birch"]])
        #expect(titles("  mei ") == ["中文": ["Mei"]])
        #expect(titles("   ").count == 3)
    }

    @Test func dropsEmptySections() {
        #expect(MenuFieldModel.rows(voices, query: "e").map(\.title) == ["English", "French", "中文"])
        #expect(MenuFieldModel.rows(voices, query: "birch").map(\.title) == ["English"])
        #expect(MenuFieldModel.rows(voices, query: "zzz").isEmpty)
        #expect(MenuFieldModel.rows([MenuFieldItem<String>](), query: "").isEmpty)
    }

    @Test func keepsDisabledItems() {
        #expect(MenuFieldModel.rows([item("a", enabled: false)], query: "").flatMap(\.items).map(\.isEnabled) == [false])
    }
}

@Suite struct MenuFieldListTests {
    private func list(_ values: [String], disabled: Set<String> = [], selection: String) -> MenuFieldList<String> {
        MenuFieldList(items: values.map { item($0, enabled: !disabled.contains($0)) }, selection: selection)
    }

    // MARK: Opening

    @Test func opensOnTheCurrentValue() {
        #expect(list(["a", "b", "c"], selection: "b").highlighted == "b")
    }

    /// ⏎ straight after opening must never change the value.
    @Test func opensOnNothingWhenTheCurrentValueCannotBeChosen() {
        #expect(list(["a", "b", "c"], disabled: ["b"], selection: "b").highlighted == nil)
        #expect(list(["a", "b", "c"], selection: "gone").highlighted == nil)
    }

    @Test func searchShowsAboveEightItems() {
        let letters = "abcdefghi".map(String.init)
        #expect(!list(Array(letters.prefix(8)), selection: "a").showsSearch)
        #expect(list(letters, selection: "a").showsSearch)
    }

    /// Voices arrive while the list is open: it gets a search field, and keeps the one it has when they become few.
    @Test func theSearchFieldComesAndStays() {
        let letters = "abcdefghi".map { item(String($0)) }
        var long = MenuFieldList(items: letters, selection: "a")
        long.search("b")
        long.update(items: Array(letters.prefix(8)), selection: "a")
        #expect(long.showsSearch)
        #expect(long.query == "b")
        #expect(long.sections.flatMap(\.items).map(\.value) == ["b"])
        var short = MenuFieldList(items: Array(letters.prefix(3)), selection: "a")
        #expect(!short.showsSearch)
        short.update(items: letters, selection: "a")
        #expect(short.showsSearch && !short.openedWithSearch)
    }

    // MARK: ↑ ↓

    @Test func movesOverEnabledRowsAndStopsAtTheEnds() {
        var list = list(["a", "b", "c", "d"], disabled: ["b"], selection: "a")
        list.move(1)
        #expect(list.highlighted == "c")
        list.move(1)
        list.move(1)
        #expect(list.highlighted == "d")
        list.move(-1)
        list.move(-1)
        list.move(-1)
        #expect(list.highlighted == "a")
    }

    @Test func movesAcrossSectionsInTheOrderShown() {
        var list = MenuFieldList(items: [item("a", section: "1"), item("b", section: "2"), item("c", section: "1")], selection: "a")
        list.move(1)
        #expect(list.highlighted == "c")
        list.move(1)
        #expect(list.highlighted == "b")
    }

    @Test func startsFromTheCurrentValueEvenWhenItIsOff() {
        var down = list(["a", "b", "c"], disabled: ["b"], selection: "b")
        down.move(1)
        #expect(down.highlighted == "c")
        var up = list(["a", "b", "c"], disabled: ["b"], selection: "b")
        up.move(-1)
        #expect(up.highlighted == "a")
    }

    @Test func startsAtAnEndWithoutACurrentValue() {
        var down = list(["a", "b", "c"], disabled: ["a"], selection: "")
        down.move(1)
        #expect(down.highlighted == "b")
        var up = list(["a", "b", "c"], selection: "")
        up.move(-1)
        #expect(up.highlighted == "c")
        var off = list(["a"], disabled: ["a"], selection: "")
        off.move(1)
        #expect(off.highlighted == nil)
    }

    // MARK: The search field

    @Test func searchingHighlightsTheFirstMatchThatCanBeChosen() {
        var list = list(["ash", "birch", "beech", "cedar"], disabled: ["birch"], selection: "cedar")
        list.search("b")
        #expect(list.sections.flatMap(\.items).map(\.value) == ["birch", "beech"])
        #expect(list.highlighted == "beech")
        list.search("birch")
        #expect(list.highlighted == nil)
        list.search("zzz")
        #expect(list.sections.isEmpty)
        #expect(list.highlighted == nil)
    }

    @Test func anEmptySearchGoesBackToTheCurrentValue() {
        var list = list(["ash", "birch", "cedar"], selection: "cedar")
        list.search("b")
        list.search("")
        #expect(list.highlighted == "cedar")
        #expect(list.sections.flatMap(\.items).count == 3)
    }

    /// A text field sends its text again when it gets the focus.
    @Test func theSameSearchAgainKeepsTheHighlight() {
        var list = list(["ash", "birch", "beech"], selection: "ash")
        list.search("b")
        list.move(1)
        list.search("b")
        #expect(list.highlighted == "beech")
    }

    // MARK: Typing without a search field

    @Test func typingJumpsToTheTitleThatBeginsWithIt() {
        var list = list(["Monotone", "Natural", "Slightly lively"], selection: "Monotone")
        list.type("n", at: 10)
        #expect(list.highlighted == "Natural")
        #expect(list.sections.flatMap(\.items).count == 3)   // nothing is filtered away
    }

    @Test func lettersTypedTogetherAreOneWord() {
        var list = list(["Birch", "Beech", "Slightly lively", "Slow"], selection: "Birch")
        list.type("b", at: 10)
        #expect(list.highlighted == "Birch")
        list.type("e", at: 10.4)
        #expect(list.highlighted == "Beech")
        list.type("s", at: 12)   // a new word after a pause
        #expect(list.highlighted == "Slightly lively")
        list.type("l", at: 12.3)
        list.type("o", at: 12.6)
        #expect(list.highlighted == "Slow")
    }

    @Test func aMatchInsideCountsWhenNoTitleBeginsWithIt() {
        var list = MenuFieldList(items: [item("a", "Ash", detail: "High"), item("b", "Birch", detail: "Low")], selection: "a")
        list.type("low", at: 1)
        #expect(list.highlighted == "b")
    }

    @Test func typingSkipsWhatIsOffAndStaysWithoutAMatch() {
        var list = list(["Ash", "Birch", "Beech"], disabled: ["Birch"], selection: "Ash")
        list.type("b", at: 1)
        #expect(list.highlighted == "Beech")
        list.type("x", at: 1.2)
        #expect(list.highlighted == "Beech")
    }

    /// Space is part of a word being typed; otherwise it chooses, as in any menu.
    @Test func spaceIsALetterOnlyWhileTyping() {
        var list = list(["Slightly lively", "Slightly slow"], selection: "Slightly lively")
        #expect(!list.isTyping(at: 1))
        for (i, letter) in "slightly".enumerated() { list.type(String(letter), at: 1 + Double(i) / 10) }
        #expect(list.isTyping(at: 2))
        #expect(!list.isTyping(at: 4))
        list.type(" ", at: 2)
        list.type("s", at: 2.2)
        #expect(list.highlighted == "Slightly slow")
    }

    // MARK: The pointer, and items that change while it is open

    @Test func thePointerHighlightsOnlyWhatCanBeChosen() {
        var list = list(["a", "b", "c"], disabled: ["c"], selection: "a")
        list.point(at: "b", pointer: CGPoint(x: 5, y: 39))
        list.point(at: "b", pointer: CGPoint(x: 5, y: 40))
        #expect(list.highlighted == "b")
        list.point(at: "c", pointer: CGPoint(x: 5, y: 70))
        #expect(list.highlighted == "b")
    }

    /// The list opened under a pointer that lies still: ⏎ must not choose what happens to be there.
    @Test func aPointerThatOnlyRestsWhereItOpensIsNotPointing() {
        let still = CGPoint(x: 5, y: 40)
        var opened = list(["a", "b", "c"], selection: "a")
        opened.point(at: "b", pointer: still)
        #expect(opened.highlighted == "a")
        opened.point(at: "b", pointer: still)
        #expect(opened.highlighted == "a")
        opened.point(at: "b", pointer: CGPoint(x: 6, y: 40))
        #expect(opened.highlighted == "b")
        var moved = list(["a", "b", "c"], selection: "a")
        moved.move(1)
        moved.move(1)
        moved.point(at: "a", pointer: still)
        #expect(moved.highlighted == "c")
        #expect(moved.followsKeys)
    }

    /// An arrow key scrolls the list under a pointer that lies still: the row that lands there is not pointed at.
    @Test func theListMovingUnderThePointerIsNotPointing() {
        let still = CGPoint(x: 5, y: 40)
        var list = list(["a", "b", "c", "d"], selection: "a")
        list.point(at: "b", pointer: CGPoint(x: 5, y: 39))
        list.point(at: "b", pointer: still)
        #expect(!list.followsKeys)
        list.move(1)
        #expect(list.followsKeys)
        list.point(at: "d", pointer: still)
        #expect(list.highlighted == "c")
        #expect(list.followsKeys)
        list.point(at: "d", pointer: CGPoint(x: 6, y: 40))
        #expect(list.highlighted == "d")
        list.point(at: "a", pointer: CGPoint(x: 6, y: 40))   // scrolled with the wheel: no key was pressed since
        #expect(list.highlighted == "a")
    }

    @Test func newItemsKeepTheHighlightWhileItIsThere() {
        var list = list(["a", "b", "c"], selection: "a")
        list.move(1)
        list.update(items: [item("a"), item("b", "B"), item("d")], selection: "a")
        #expect(list.highlighted == "b")
        list.update(items: [item("a"), item("d")], selection: "a")
        #expect(list.highlighted == "a")
    }

    @Test func aValueThatChangesWhileItIsOpenIsTheCurrentOne() {
        let items = ["a", "b", "c"].map { item($0) }
        var list = MenuFieldList(items: items, selection: "a")
        list.update(items: items, selection: "c")
        #expect(list.selection == "c")
        #expect(list.highlighted == "a")   // the highlight is the reader's to move
        list.search("b")
        list.search("")
        #expect(list.highlighted == "c")
    }
}

@Suite struct MenuFieldMetricsTests {
    private let short = [item("a", "Ash"), item("b", "Birch", section: "Trees")]
    private let many = (0..<45).map { item("\($0)", "Voice \($0)", detail: "Drama 3") }

    @Test func theListIsNeverNarrowerThanTheField() {
        #expect(MenuFieldMetrics.width(short, field: 290, hasAccessory: false) == 290)
        #expect(MenuFieldMetrics.width(short, field: 0, hasAccessory: false) == MenuFieldMetrics.narrowest)
        #expect(MenuFieldMetrics.width(short, field: 600, hasAccessory: false) == 600)
    }

    @Test func aLongTitleMakesItWiderUpToALimit() {
        let long = [item("a", "Drama 3 · Narrator, low and warm (BF16)")]
        let width = MenuFieldMetrics.width(long, field: 160, hasAccessory: false)
        #expect(width > 200 && width < MenuFieldMetrics.widest)
        #expect(MenuFieldMetrics.width(long, field: 160, hasAccessory: true) == width + MenuFieldMetrics.accessory)
        #expect(MenuFieldMetrics.width([item("a", String(repeating: "long ", count: 40))], field: 160, hasAccessory: false)
            == MenuFieldMetrics.widest)
    }

    @Test func aListThatScrollsLeavesRoomForItsScrollBar() {
        let one = [item("a", "Drama 3 · Narrator, low and warm")]
        let scrolls = one + (0..<45).map { item("\($0)") }
        #expect(MenuFieldMetrics.width(scrolls, field: 160, hasAccessory: false)
            == MenuFieldMetrics.width(one, field: 160, hasAccessory: false) + MenuFieldMetrics.scroller)
    }

    @Test func itIsAsTallAsItsRowsUpToALimit() {
        #expect(MenuFieldMetrics.height(short) == 2 * MenuFieldMetrics.row + MenuFieldMetrics.header + 2 * MenuFieldMetrics.margin)
        #expect(MenuFieldMetrics.height(many) == MenuFieldMetrics.tallest)
    }

    @Test func everyRowIsAtLeast28Points() {
        #expect(MenuFieldMetrics.row >= 28)
        #expect(MenuFieldMetrics.detailRow >= 28)
    }
}

@Suite struct MenuRowLookTests {
    @Test func theCurrentValueHasATickAndTheHighlightAFill() {
        let current = MenuRowLook(selected: true, highlighted: false, pressed: false, enabled: true)
        #expect(current.showsTick && current.weight == .semibold && current.fill == .clear)
        let highlighted = MenuRowLook(selected: false, highlighted: true, pressed: false, enabled: true)
        #expect(!highlighted.showsTick && highlighted.weight == .regular && highlighted.fill == .highlight)
        #expect(MenuRowLook(selected: false, highlighted: true, pressed: true, enabled: true).fill == .pressed)
    }

    @Test func aRowThatIsOffIsDimmedAndDoesNotReact() {
        let off = MenuRowLook(selected: true, highlighted: true, pressed: true, enabled: false)
        #expect(off.fill == .clear && off.showsTick && off.opacity < 1)
    }
}

@Suite struct PopoverPressTests {
    @Test func aClickOpens() {
        var press = PopoverPress()
        press.begin(isOpen: false, at: 10)
        let opens = press.opens()
        #expect(opens)
    }

    @Test func aClickOnTheOpenFieldClosesIt() {
        var press = PopoverPress()
        press.begin(isOpen: true, at: 10)
        let opens = press.opens()
        #expect(!opens)
    }

    /// The popover hears of the click first and closes: the button, however long it is held, doesn't open it again.
    @Test func aClickThatAlreadyClosedItDoesNotOpenItAgain() {
        var press = PopoverPress()
        press.closed(at: 10)
        press.begin(isOpen: false, at: 10.02)
        let sameClick = press.opens()
        #expect(!sameClick)
        press.begin(isOpen: false, at: 11)
        let nextClick = press.opens()
        #expect(nextClick)
    }

    /// Or it closes while the button is down.
    @Test func aClickThatClosesItWhileHeldDoesNotOpenItAgain() {
        var press = PopoverPress()
        press.begin(isOpen: false, at: 10)
        press.closed(at: 10.01)
        let sameClick = press.opens()
        #expect(!sameClick)
        press.closed(at: 20)   // by itself, long before the next click
        press.begin(isOpen: false, at: 25)
        let nextClick = press.opens()
        #expect(nextClick)
    }
}

@MainActor private final class Choices {
    var chosen: [String] = []
    var closed = 0
    var said: [String] = []
}

/// The value and the items, which can change while the list is open.
@MainActor @Observable private final class Source {
    var items: [MenuFieldItem<String>]
    var selection: String

    init(_ items: [MenuFieldItem<String>], selection: String) {
        self.items = items
        self.selection = selection
    }
}

private struct OpenList: View {
    var source: Source
    var choices: Choices

    var body: some View {
        MenuFieldPopover("Voice", list: MenuFieldList(items: source.items, selection: source.selection), items: source.items,
                         selection: source.selection, width: 200, choose: { choices.chosen.append($0) },
                         close: { choices.closed += 1 }, announce: { choices.said.append($0) }) { _ in EmptyView() }
    }
}

/// Hears of the keys nothing in the window took.
private final class Beyond: NSResponder {
    var keys = 0

    override func keyDown(with event: NSEvent) { keys += 1 }
}

private struct Focusable: View {
    @FocusState private var isFocused: Bool

    var body: some View { Color.clear.focusable().focused($isFocused).onAppear { isFocused = true } }
}

/// The open list, without the popover round it (which needs a window on the screen).
@Suite(.typing) @MainActor struct MenuFieldKeysTests {
    private let choices = Choices()

    private func open(_ titles: [String], disabled: Set<String> = [], selection: String) -> TypingWindow {
        open(Source(titles.map { item($0, enabled: !disabled.contains($0)) }, selection: selection))
    }

    private func open(_ source: Source) -> TypingWindow { TypingWindow(OpenList(source: source, choices: choices)) }

    /// Something in the window took the focus by itself.
    private func focuses(_ window: TypingWindow) async -> Bool {
        await eventually { window.window.firstResponder !== window.window }
    }

    @Test func aShortListTakesTheKeysAsItOpens() async {
        let window = open(["Monotone", "Natural", "Slightly lively"], disabled: ["Natural"], selection: "Monotone")
        #expect(await focuses(window))
        window.press(.down, .enter)
        #expect(choices.chosen == ["Slightly lively"])
        window.press(.up, .space)
        #expect(choices.chosen == ["Slightly lively", "Monotone"])
        window.type("sl")
        window.press(.enter)
        #expect(choices.chosen.last == "Slightly lively")
        #expect(choices.closed == 0)
        window.press(.escape)
        #expect(choices.closed == 1)
        #expect(choices.chosen.count == 3)
    }

    @Test func aLongListOpensInItsSearchField() async {
        let trees = ["Ash", "Beech", "Birch", "Cedar", "Douglas fir", "Elm", "Fir", "Hazel", "Juniper", "Larch"]
        let window = open(trees, selection: "Elm")
        #expect(await focuses(window))
        #expect(await window.edit())
        window.press(.enter)
        #expect(choices.chosen == ["Elm"])
        window.type("fir")
        window.press(.enter)
        #expect(choices.chosen.last == "Douglas fir")
        window.press(.down, .enter)
        #expect(choices.chosen.last == "Fir")
        window.type("x")
        window.press(.enter)
        #expect(choices.chosen.count == 3)   // no match, nothing to choose
        window.press(.escape)
        #expect(choices.closed == 1)
    }

    /// Voices arrive or go while the list is open: the keys still work, in the list as in the search field.
    @Test(arguments: [(3, 12), (12, 3), (9, 8)])
    func theKeysStayWhileItsItemsChange(_ before: Int, _ after: Int) async {
        let voices = (1...12).map { item("Voice \($0)") }
        let source = Source(Array(voices.prefix(before)), selection: "Voice 1")
        let window = open(source)
        #expect(await focuses(window))
        if before > MenuFieldModel.searchAbove { #expect(await window.edit()) }
        window.press(.down)
        source.items = Array(voices.prefix(after))
        window.settle()
        window.press(.down, .enter)
        #expect(choices.chosen == ["Voice 3"])
        window.type("voice 2")
        window.press(.enter)
        #expect(choices.chosen.last == "Voice 2")
    }

    /// The keyboard stays in the rows; the search field is there to be used.
    @Test func aListThatGrowsCanBeSearched() async {
        let voices = (1...12).map { item("Voice \($0)") }
        let source = Source(Array(voices.prefix(3)), selection: "Voice 1")
        let window = open(source)
        #expect(await focuses(window))
        source.items = voices
        #expect(await window.edit())
        window.type("12")
        window.press(.enter)
        #expect(choices.chosen == ["Voice 12"])
    }

    @Test func aSearchStaysWhenItsItemsBecomeFew() async {
        let source = Source((1...9).map { item("Voice \($0)") }, selection: "Voice 1")
        let window = open(source)
        #expect(await focuses(window))
        #expect(await window.edit())
        window.type("voice")
        source.items.removeLast()
        window.settle()
        window.type(" 4")
        window.press(.enter)
        #expect(choices.chosen == ["Voice 4"])
        #expect(window.editor?.string == "voice 4")
    }

    /// ⏎ opens the list and chooses in it: held, it must not go on doing both in turn. ↓ goes on moving.
    @Test func aHeldKeyChoosesOrClosesOnce() async {
        let window = open(["Ash", "Birch", "Cedar", "Elm"], selection: "Ash")
        #expect(await focuses(window))
        window.hold(.down, repeats: 1)
        window.hold(.enter, repeats: 3)
        #expect(choices.chosen == ["Cedar"])
        window.hold(.space, repeats: 3)
        #expect(choices.chosen == ["Cedar", "Cedar"])
        window.hold(.escape, repeats: 3)
        #expect(choices.closed == 1)
    }

    /// The field's own keys, which open it. (Not through the field: its popover would show on the screen.)
    @Test func aKeyThatIsHeldGoesDownOnce() async {
        var downs: [KeyEquivalent] = []
        let window = TypingWindow(Focusable().onKeyDown([.return, .downArrow]) {
            downs.append($0)
            return .handled
        })
        let beyond = Beyond()
        window.window.nextResponder = beyond
        defer { window.window.nextResponder = nil }
        #expect(await focuses(window))
        window.hold(.enter, repeats: 3)
        #expect(downs == [.return])
        window.hold(.down, repeats: 3)
        #expect(downs == [.return, .downArrow])
        #expect(beyond.keys == 0)   // a key nobody takes makes the Mac beep
    }

    /// VoiceOver hears where the keys took the highlight: ⏎ chooses nothing that wasn't spoken.
    @Test func whatTheKeysHighlightIsSpoken() async {
        let source = Source([item("a", "Ash", detail: "High"), item("b", "Birch"), item("c", "Cedar", detail: "Low")], selection: "a")
        let window = open(source)
        #expect(await focuses(window))
        window.press(.down)
        #expect(choices.said == ["Birch"])
        window.type("c")
        #expect(choices.said == ["Birch", "Cedar, Low"])
    }

    @Test func whatASearchHighlightsIsSpoken() async {
        let trees = ["Ash", "Beech", "Birch", "Cedar", "Douglas fir", "Elm", "Fir", "Hazel", "Juniper", "Larch"]
        let window = open(trees, selection: "Elm")
        #expect(await focuses(window))
        #expect(await window.edit())
        #expect(choices.said.isEmpty)
        window.type("fi")
        #expect(choices.said == ["Douglas fir"])   // once, not at every letter
        window.type("x")
        #expect(choices.said == ["Douglas fir"])
        window.press(.down)
        #expect(choices.said == ["Douglas fir"])
    }

    @Test func theTickFollowsTheValue() async throws {
        let source = Source([item("a", "Ash"), item("b", "Birch")], selection: "a")
        let tree = AccessibilityTree(OpenList(source: source, choices: choices))
        #expect(AccessibilityTree.isSelected(try #require(await tree.find("Ash"))))
        source.selection = "b"
        #expect(await eventually(within: 5) { tree.element("Birch").map(AccessibilityTree.isSelected) == true })
        #expect(!AccessibilityTree.isSelected(try #require(tree.element("Ash"))))
    }

    /// Pinyin in the search field: the arrow keys, ⏎ and esc choose among its characters, not in the list.
    @Test func anInputMethodKeepsItsKeys() async throws {
        let window = open((1...9).map { "声音\($0)" }, selection: "声音1")
        #expect(await focuses(window))
        #expect(await window.edit())
        let editor = try #require(window.editor as? NSTextView)
        for key in [TypingWindow.Key.down, .enter, .escape] {
            editor.setMarkedText("sheng", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            window.press(key)
        }
        #expect(choices.chosen.isEmpty)
        #expect(choices.closed == 0)
    }

    @Test func voiceOverHearsTheRowsAndWhichOneIsChosen() async throws {
        let items = [item("a", "Ash", detail: "High", section: "Trees"), item("b", "Birch", section: "Trees", enabled: false)]
        let tree = AccessibilityTree(OpenList(source: Source(items, selection: "a"), choices: choices))
        let ash = try #require(await tree.find("Ash"))
        #expect(AccessibilityTree.value(ash) == "High")
        #expect(AccessibilityTree.isSelected(ash))
        let birch = try #require(tree.element("Birch"))
        #expect(!AccessibilityTree.isEnabled(birch))
        #expect(!AccessibilityTree.isSelected(birch))
        #expect(tree.element("Voice") != nil)
    }

    /// A row's own button (a ▶ sample) does its thing: the row isn't chosen and the list stays open.
    @Test func theAccessoryIsNotPartOfTheRow() async throws {
        let items = [item("a", "Ash"), item("b", "Birch", enabled: false)]
        var played: [String] = []
        let tree = AccessibilityTree(MenuFieldPopover("Voice", list: MenuFieldList(items: items, selection: "a"), items: items,
                                                      selection: "a", width: 200,
                                                      choose: { [choices] in choices.chosen.append($0) },
                                                      close: { [choices] in choices.closed += 1 }) { item in
            Button("Play \(item.title)") { played.append(item.value) }
        })
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(await tree.find("Play Ash")).perform(press)
        try #require(tree.element("Play Birch")).perform(press)   // also where the row itself is off
        #expect(played == ["a", "b"])
        #expect(choices.chosen.isEmpty)
        try #require(tree.element("Ash")).perform(press)
        #expect(choices.chosen == ["a"])
        #expect(choices.closed == 0)
    }

    @Test func theFieldSaysItsLabelAndValue() async throws {
        let items = [item("a", "Ash"), item("b", "Birch")]
        let tree = AccessibilityTree(VStack {
            MenuField("Voice", selection: .constant("b"), items: items)
            MenuField("Second voice", selection: .constant(""), items: items, placeholder: "Choose a voice")
        })
        #expect(AccessibilityTree.value(try #require(await tree.find("Voice"))) == "Birch")
        #expect(AccessibilityTree.value(try #require(tree.element("Second voice"))) == "Choose a voice")
    }
}
