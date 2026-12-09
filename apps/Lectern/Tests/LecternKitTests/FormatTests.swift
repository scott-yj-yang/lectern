import Foundation
import Testing
@testable import LecternKit

@Suite("Formatting durations, sizes and progress")
struct FormatTests {

    @Test func durationFromPlan() {
        #expect(Format.duration(4262) == "1 h 11 min")
    }

    @Test func etaFromPlan() {
        #expect(Format.eta(8100) == "≈ 2 h 15 min left")
    }

    @Test func durationRanges() {
        #expect(Format.duration(45) == "45 s")
        #expect(Format.duration(840) == "14 min")
        #expect(Format.duration(7200) == "2 h")
        #expect(Format.duration(23450) == "6 h 31 min")
        #expect(Format.duration(0) == "0 s")
    }

    @Test func etaEdges() {
        #expect(Format.eta(nil) == "")
        #expect(Format.eta(20) == "less than a minute left")
        #expect(Format.eta(600) == "≈ 10 min left")
    }

    @Test func clockTimes() {
        #expect(Format.clock(58) == "0:58")
        #expect(Format.clock(178.2) == "2:58")
        #expect(Format.clock(861) == "14:21")
        #expect(Format.clock(4262) == "1:11:02")
        #expect(Format.clock(-3) == "0:00")
        #expect(Format.clock(.nan) == "0:00")
    }

    @Test func compactDurationForTables() {
        #expect(Format.compact(4233) == "1 h 11 m")
        #expect(Format.compact(844) == "14 m")
        #expect(Format.compact(20) == "< 1 m")
    }

    @Test func percentAndCounts() {
        #expect(Format.percent(0.41) == "41%")
        #expect(Format.percent(0.999) == "99%")
        #expect(Format.percent(1.0) == "100%")
        #expect(Format.percent(-1) == "0%")
        #expect(Format.count(60584) == "60,584")
        #expect(Format.count(318) == "318")
    }

    @Test func memorySizes() {
        #expect(Format.gb(72.7) == "72.7 GB")
        #expect(Format.gb(41.0) == "41 GB")
        #expect(Format.gbWhole(72.7) == "72 GB")
    }

    @Test func ago() {
        #expect(Format.ago(45) == "45 s ago")
        #expect(Format.ago(840) == "14 min ago")
        #expect(Format.ago(7200) == "2 h ago")
    }

    @Test func idleChoicesMatchTheOldMenu() {
        #expect(IdleChoice.all.map(\.seconds) == [300, 900, 1800, 3600, 7200, 0])
        #expect(IdleChoice.all.map(\.label) == ["5 min", "15 min", "30 min", "1 h", "2 h", "Never"])
    }

    @Test func expressivenessLevelBoundaries() {
        // Timing-first: Monotone 0–20, Natural 21–60, Slightly lively 61–100; Theatrical is off the slider.
        #expect(ExpressivenessLevel(expressiveness: 0) == .monotone)
        #expect(ExpressivenessLevel(expressiveness: 20) == .monotone)
        #expect(ExpressivenessLevel(expressiveness: 21) == .natural)
        #expect(ExpressivenessLevel(expressiveness: 60) == .natural)
        #expect(ExpressivenessLevel(expressiveness: 61) == .lively)
        #expect(ExpressivenessLevel(expressiveness: 100) == .lively)
        #expect(ExpressivenessLevel.onSlider == [.monotone, .natural, .lively])
        #expect(ExpressivenessLevel.onSlider.map(\.title) == ["Monotone", "Natural", "Slightly lively"])
    }

    @Test func sliderCaptionIsAboutTiming() {
        let palette = Palette(
            version: 2, calibrated: true,
            point: [PaletteEntry(name: "pause", minLevel: .monotone), PaletteEntry(name: "long pause", minLevel: .natural),
                    PaletteEntry(name: "sighs", minLevel: .theatrical)],
            span: [PaletteEntry(name: "slow", minLevel: .lively), PaletteEntry(name: "emphasis", minLevel: .theatrical)],
            line: PaletteLine(freeForm: true, minLevel: .theatrical))
        #expect(palette.caption(for: .monotone)
                == "Pause. Further right adds long pause and slow. Timing only: the tone of voice is left alone.")
        #expect(palette.caption(for: .lively) == "Pause, long pause and slow. Timing only: the tone of voice is left alone.")
    }

    @Test func cueTypeSwitchesShowOnlyWhatTheSliderCanUse() {
        let timing = Palette(
            version: 2, calibrated: true,
            point: [PaletteEntry(name: "pause", minLevel: .monotone), PaletteEntry(name: "long pause", minLevel: .natural),
                    PaletteEntry(name: "sighs", minLevel: .theatrical)],
            span: [PaletteEntry(name: "slow", minLevel: .lively), PaletteEntry(name: "whisper", minLevel: .theatrical)],
            line: PaletteLine(freeForm: true, minLevel: .theatrical))
        #expect(timing.cueTypeChoices.map(\.kind) == ["point", "span"])
        #expect(timing.cueTypeChoices.map(\.title) == ["Pauses", "Pace"])
        #expect(timing.cueTypeChoices.map(\.help) == ["Pause and long pause", "Slow"])
        let older = Palette(
            version: 1, calibrated: true,
            point: [PaletteEntry(name: "pause"), PaletteEntry(name: "sighs", minLevel: .lively)],
            span: [PaletteEntry(name: "emphasis", minLevel: .natural)],
            line: PaletteLine(freeForm: true, minLevel: .natural))
        #expect(older.cueTypeChoices.map(\.title) == ["Tone lines", "Pauses and vocal events", "Emphasis and pace"])
        #expect(PreviewData.palette.cueTypeChoices.map(\.title) == ["Pauses", "Pace"])   // the demo mirrors this Mac's palette
    }

    @Test func installedMemoryIsShownInGiB() {
        // psutil reports decimal GB (137.4 for a 128 GB Mac); the header shows what Apple sells.
        #expect(Format.installedMemory(bytes: 137_438_953_472) == "128 GB")
    }
}
