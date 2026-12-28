import SwiftUI
import Testing
@testable import LecternKit

private func items(_ values: [Int], disabled: Set<Int> = []) -> [ChoiceItem<Int>] {
    values.map { ChoiceItem(value: $0, title: "Item \($0)", isEnabled: !disabled.contains($0)) }
}

@Suite struct ChoiceStepTests {
    @Test func stepsToTheNeighbour() {
        #expect(ChoiceStep.next(from: 2, in: items([1, 2, 3]), by: 1) == 3)
        #expect(ChoiceStep.next(from: 2, in: items([1, 2, 3]), by: -1) == 1)
    }

    @Test func skipsDisabledItems() {
        let list = items([1, 2, 3, 4], disabled: [2, 3])
        #expect(ChoiceStep.next(from: 1, in: list, by: 1) == 4)
        #expect(ChoiceStep.next(from: 4, in: list, by: -1) == 1)
    }

    @Test func nilAtBothEnds() {
        #expect(ChoiceStep.next(from: 3, in: items([1, 2, 3]), by: 1) == nil)
        #expect(ChoiceStep.next(from: 1, in: items([1, 2, 3]), by: -1) == nil)
    }

    @Test func nilWhenOnlyDisabledItemsRemain() {
        #expect(ChoiceStep.next(from: 2, in: items([1, 2, 3], disabled: [3]), by: 1) == nil)
    }

    @Test func nilForAnUnknownValueOrNoStep() {
        #expect(ChoiceStep.next(from: 9, in: items([1, 2, 3]), by: 1) == nil)
        #expect(ChoiceStep.next(from: 2, in: items([1, 2, 3]), by: 0) == nil)
    }

    @Test func stepsFromADisabledValue() {
        #expect(ChoiceStep.next(from: 2, in: items([1, 2, 3], disabled: [2]), by: 1) == 3)
    }

    @Test func countsOnlyEnabledItemsForALongerStep() {
        #expect(ChoiceStep.next(from: 1, in: items([1, 2, 3, 4], disabled: [2]), by: 2) == 4)
    }
}

@Suite struct ControlLookTests {
    private func look(selected: Bool = false, hovered: Bool = false, pressed: Bool = false,
                      enabled: Bool = true) -> ChoiceSegmentLook {
        ChoiceSegmentLook(selected: selected, hovered: hovered, pressed: pressed, enabled: enabled)
    }

    @Test func selectedIsRaisedAndSemiboldNotJustColoured() {
        #expect(look(selected: true).fill == .raised)
        #expect(look(selected: true).weight == .semibold)  // the view takes its text weight from here
        #expect(look().fill == .clear)
        #expect(look().weight == .regular)
        #expect(look(hovered: true, pressed: true).weight == .regular)
    }

    @Test func hoverAndPressTintAnUnselectedSegment() {
        #expect(look(hovered: true).fill == .hover)
        #expect(look(hovered: true, pressed: true).fill == .pressed)
        #expect(look(selected: true, hovered: true).fill == .raised)
    }

    @Test func disabledIsDimmedAndDoesNotReact() {
        let off = look(hovered: true, pressed: true, enabled: false)
        #expect(off.fill == .clear)
        #expect(off.opacity < look().opacity)
    }

    /// White on the primary button's blue under its black overlay (composited in sRGB, as drawn).
    private func contrastWithWhite(shade: Double) -> Double {
        let blue = Tint.blue.resolve(in: EnvironmentValues())
        func linear(_ c: Float) -> Double {
            let v = Double(c) * (1 - shade)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(blue.red) + 0.7152 * linear(blue.green) + 0.0722 * linear(blue.blue)
        return 1.05 / (luminance + 0.05)
    }

    @Test func thePrimaryButtonDarkensVisiblyAndStaysReadable() {
        let shades = [ActionLook.normal, .hover, .pressed].map(PrimaryActionStyle.shade)
        #expect(shades[1] - shades[0] >= 0.08)
        #expect(shades[2] - shades[1] >= 0.08)
        for shade in shades { #expect(contrastWithWhite(shade: shade) >= 4.5) }
    }

    @Test func everyTargetIsAtLeast28Points() {
        #expect(ChoiceBarSize.compact.height == 28)
        #expect(ChoiceBarSize.regular.height == 32)
        #expect(PrimaryActionStyle.height == 34)
        #expect(SecondaryActionStyle.height == 28)
        #expect(IconActionStyle().size == 32)
        #expect(IconActionStyle(size: 40).size == 40)
        #expect(IconActionStyle(size: 20).size == 28)
    }
}

@Suite struct StudioStepChoiceTests {
    @Test func theToolbarOffersTheFourStepsInOrder() {
        let choices = StudioTab.choices
        #expect(choices.map(\.value) == [.chapters, .read, .tune, .render])
        #expect(choices.map(\.title) == ["Chapters", "Read", "Tune", "Render"])
        #expect(choices.map(\.symbol) == ["list.bullet", "book", "slider.horizontal.3", "waveform"])
        #expect(choices.filter { !$0.isEnabled }.isEmpty)
    }
}

@Suite struct ChosenLookTests {
    @Test func aChosenCardOrPillIsToldApartWithoutItsColour() {
        let chosen = ChosenLook(chosen: true, look: .normal), other = ChosenLook(chosen: false, look: .normal)
        #expect(chosen.showsTick && !other.showsTick)
        #expect(chosen.weight == .semibold && other.weight != .semibold)
        #expect(chosen.accent > 0 && other.accent == 0)
    }

    @Test(arguments: [true, false]) func everyStateLooksDifferent(chosen: Bool) {
        let shades = [ActionLook.normal, .hover, .pressed].map { ChosenLook(chosen: chosen, look: $0).shade }
        #expect(shades[0] < shades[1] && shades[1] < shades[2])
    }
}

@MainActor @Observable private final class Model {
    var isOn = false
    var scope = "Still to do"
}

/// What VoiceOver finds in the cards, pills and rows.
@Suite @MainActor struct ControlsAccessibilityTests {
    private let model = Model()

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    private struct Cards: View {
        @Bindable var model: Model

        var body: some View {
            HStack {
                ForEach(["Still to do", "Need attention", "Choose chapters"], id: \.self) { title in
                    ChoiceCard(title: title, detail: "3 chapters", isSelected: model.scope == title) { model.scope = title }
                }
            }
            .choiceCards("What to render")
        }
    }

    @Test func aGroupOfCardsSaysWhichOneIsChosen() async throws {
        let tree = AccessibilityTree(Cards(model: model))
        let group = try #require(await tree.find("What to render"))
        #expect(await eventually { AccessibilityTree.value(group) == "Still to do" })
        let other = try #require(tree.element("Need attention"))
        #expect(AccessibilityTree.value(other) == "3 chapters")
        #expect(!AccessibilityTree.isSelected(other))
        #expect(AccessibilityTree.isSelected(try #require(tree.element("Still to do"))))
        press(other)
        #expect(model.scope == "Need attention")
        #expect(await eventually {
            tree.element("What to render").flatMap(AccessibilityTree.value) == "Need attention"
                && tree.element("Need attention").map(AccessibilityTree.isSelected) == true
                && tree.element("Still to do").map(AccessibilityTree.isSelected) == false
        })
    }

    private struct Switches: View {
        @Bindable var model: Model

        var body: some View {
            VStack {
                TogglePill(title: "Pauses", isOn: $model.isOn, help: "Short and long pauses")
                SwitchRow(title: "Read chapter titles", detail: "Before each chapter", info: "The title is read first.", isOn: $model.isOn)
            }
        }
    }

    @Test func aPillAndARowSayWhetherTheyAreOn() async throws {
        let tree = AccessibilityTree(Switches(model: model))
        let pill = try #require(await tree.find("Pauses"))
        let row = try #require(tree.element("Read chapter titles"))
        #expect(AccessibilityTree.value(pill) == "Off")
        #expect(AccessibilityTree.value(row) == "Off")
        #expect(AccessibilityTree.help(pill) == "Short and long pauses")
        #expect(AccessibilityTree.help(row) == "Before each chapter")
        press(pill)
        #expect(model.isOn)
        #expect(await eventually { tree.element("Read chapter titles").flatMap(AccessibilityTree.value) == "On" })
        press(try #require(tree.element("Read chapter titles")))
        #expect(!model.isOn)
    }

    /// The ⓘ in a row is a button of its own, named after the row.
    @Test func theInfoButtonIsNotPartOfTheRow() async throws {
        let tree = AccessibilityTree(Switches(model: model))
        #expect(await tree.find("About Read chapter titles") != nil)
        #expect(tree.count == 3)
        // A row that is off still says what it is about.
        let off = AccessibilityTree(Switches(model: model).disabled(true))
        #expect(AccessibilityTree.isEnabled(try #require(await off.find("About Read chapter titles"))))
        #expect(!AccessibilityTree.isEnabled(try #require(off.element("Read chapter titles"))))
        let plain = AccessibilityTree(InfoButton(text: "Drama 3 stays in memory."))
        #expect(await plain.find("More information") != nil)
    }
}
