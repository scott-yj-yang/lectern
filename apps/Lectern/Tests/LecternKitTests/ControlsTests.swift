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
