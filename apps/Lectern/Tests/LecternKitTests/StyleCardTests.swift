import Foundation
import Testing
@testable import LecternKit

/// What the card "How it will sound", the style editor and the Expressiveness control say and do.
@Suite("How it will sound")
struct StyleCardTests {
    static let voices = [Voice(id: "drama3-narrator", name: "Drama 3 · Narrator (BF16)", model: ""),
                         Voice(id: "my-voice", name: "Drama 3 · Scott (BF16)", model: "")]

    static func settings(_ expressiveness: Int = 35, voice: String = "drama3-narrator", direction: String = "") -> StyleSettings {
        StyleSettings(voice: voice, expressiveness: expressiveness, direction: direction, advanced: AdvancedSettings())
    }

    static func take(_ id: String, _ number: Int, name: String? = nil, favorite: Bool = false, voice: String = "drama3-narrator",
                     direction: String = "") -> Take {
        var take = Take(id: id, bookId: "b", number: number, createdAt: Double(number), status: "done", favorite: favorite,
                        settings: settings(voice: voice, direction: direction),
                        passage: Passage(sectionId: "s1", start: 0, end: 1, title: "Ch. 1", words: 10), durationS: 10,
                        audioUrl: "/studio/takes/\(id)/audio", segments: [], checks: nil)
        take.name = name
        return take
    }

    // MARK: Words

    @Test func theLevelIsAWordAndItsNumber() {
        #expect(StyleText.level(Self.settings(35)) == "Natural, 35")
        #expect(StyleText.level(Self.settings(61)) == "Slightly lively, 61")
        #expect(StyleText.level(Self.settings(20)) == "Monotone, 20")
        #expect(StyleText.level(Self.settings(0)) == "Plain read")
    }

    @Test func theDirectionIsQuotedOrSaidToBeMissing() {
        #expect(StyleText.direction(Self.settings(direction: " Calm and unhurried.\n")) == "“Calm and unhurried.”")
        #expect(StyleText.direction(Self.settings(direction: " \n")) == "No direction")
    }

    @Test func whereTheStyleCameFrom() {
        let takes = [Self.take("t4", 4, name: "Warm, slower"), Self.take("t5", 5)]
        func source(_ source: BookStyle.Source) -> String {
            StyleText.source(BookStyle(source: source, settings: Self.settings()), takes: takes)
        }
        #expect(source(.lastRender(jobID: "j")) == "From your last render")
        #expect(source(.take(id: "t4")) == "From take 4, Warm, slower")
        #expect(source(.take(id: "t5")) == "From take 5")
        #expect(source(.custom) == "Custom")
        #expect(source(.standard) == "The default style")
    }

    @Test func aVoiceIsGoneOnlyOnceTheListIsLoadedWithoutIt() {
        #expect(StyleText.missingVoice("drama3-gone", in: Self.voices) == "The voice “Gone” is no longer there.")
        #expect(StyleText.missingVoice("drama3-narrator", in: Self.voices) == nil)
        #expect(StyleText.missingVoice("drama3-gone", in: []) == nil)
    }

    /// Two voices of one name need the rest of it, wherever a voice is named.
    @Test func voicesOfOneNameAreToldApart() {
        func name(_ id: String, _ voices: [Voice]) -> String { StyleText.voice(id, in: voices) }
        let narrators = PreviewData.voices.filter { $0.shortName == "Narrator" }
        #expect(narrators.map { name($0.id, PreviewData.voices) } == ["Narrator (BF16)", "Narrator (8-bit, faster)"])
        #expect(name("drama3-2008", PreviewData.voices) == "Voice 2008")
        #expect(name("drama3-narrator", Self.voices) == "Narrator" && name("drama3-gone", Self.voices) == "Gone")
    }

    @Test func aStyleOnOneLine() {
        let style = BookStyle(source: .take(id: "t4"), settings: Self.settings(55, voice: "my-voice"))
        #expect(StyleText.line(style, takes: [Self.take("t4", 4)], voices: Self.voices) == "Scott · Natural, 55 · From take 4")
    }

    @Test func theVoicesToChooseFrom() {
        func items(_ voices: [Voice], _ current: String) -> [String] {
            StyleText.voiceItems(voices, current: current).map { [$0.title, $0.detail].compactMap { $0 }.joined(separator: " | ") }
        }
        #expect(items(PreviewData.voices, "drama3-gone")
                == ["Narrator (BF16)", "Voice 2008 | female", "Voice 2009 | male", "Voice 2005 | male, lighter", "Narrator (8-bit, faster)"])
        #expect(items([], "drama3-narrator") == ["Narrator"])   // not loaded yet
    }

    @Test func theDetailsInWords() {
        var advanced = AdvancedSettings(paragraphPauseS: 0.75, sentencePauseS: 0.6)
        #expect(StyleText.pauses(advanced) == "Paragraphs 0.75 s, sentences 0.6 s")
        func cueTypes(isPlain: Bool = false) -> String {
            StyleText.cueTypes(advanced, isPlain: isPlain, choices: CueTypeChoice.timingDefaults)
        }
        #expect(cueTypes() == "All")
        advanced.allowedKinds = ["span"]
        #expect(cueTypes() == "Pace")
        #expect(cueTypes(isPlain: true) == "None")     // a plain read has no cues
        advanced.allowedKinds = []
        #expect(cueTypes() == "None")
    }

    // MARK: Expressiveness

    @Test func aLevelsCardSetsItsPreset() {
        #expect(ExpressivenessLevel.onSlider.map(\.preset) == [10, 35, 75])
        #expect(ExpressivenessLevel.onSlider.map { ExpressivenessLevel(expressiveness: $0.preset) } == ExpressivenessLevel.onSlider)
        #expect(ExpressivenessLevel.lively.expressiveness(from: 35) == 75)
        #expect(ExpressivenessLevel.natural.expressiveness(from: 0) == 35)
        #expect(ExpressivenessLevel.monotone.expressiveness(from: 100) == 10)
    }

    @Test func aNumberAlreadyInTheLevelStays() {
        #expect(ExpressivenessLevel.natural.expressiveness(from: 55) == 55)
        #expect(ExpressivenessLevel.monotone.expressiveness(from: 0) == 0)
        #expect(ExpressivenessLevel.lively.expressiveness(from: 61) == 61)
    }

    // MARK: Cue types

    @Test func turningCueTypesOnAndOff() {
        var advanced = AdvancedSettings()
        #expect(advanced.allows("point") && advanced.allows("span"))
        advanced.allow("point", false)
        #expect(advanced.allowedKinds == ["line", "span"] && !advanced.allows("point"))
        advanced.allow("span", false)
        #expect(advanced.allowedKinds == ["line"])
        advanced.allow("point", true)
        advanced.allow("span", true)
        #expect(advanced.allowedKinds == nil)
    }

    // MARK: What the editor hands back

    static let takes = [take("t4", 4, name: "Warm, slower", favorite: true, direction: "warm"), take("t5", 5, direction: "five"),
                        take("t6", 6, voice: "drama3-gone")]

    static func draft(_ source: BookStyle.Source, _ settings: StyleSettings = settings(direction: "now"),
                      custom: StyleSettings = settings(direction: "typed earlier"), kept: StyleSettings? = nil) -> StyleDraft {
        StyleDraft(style: BookStyle(source: source, settings: settings), custom: custom, kept: kept)
    }

    @Test func theEditorOpensOnWhatTheStyleIs() {
        let onTake = Self.draft(.take(id: "t4"))
        #expect(onTake.kind == .take && onTake.takeID == "t4" && onTake.custom.direction == "typed earlier")
        for source in [BookStyle.Source.lastRender(jobID: "j"), .standard, .custom] {
            let draft = Self.draft(source)
            #expect(draft.kind == .custom && draft.takeID == nil && draft.custom.direction == "now")
        }
    }

    @Test func nothingNewWritesNothing() {
        #expect(Self.draft(.take(id: "t4")).result(takes: Self.takes) == nil)
        for source in [BookStyle.Source.lastRender(jobID: "j"), .standard, .custom] {
            #expect(Self.draft(source).result(takes: Self.takes) == nil)
        }
        var looked = Self.draft(.lastRender(jobID: "j"))
        looked.kind = .take   // looked at the takes, chose none
        #expect(looked.result(takes: Self.takes) == nil && !looked.canUse(takes: Self.takes, voices: Self.voices))
    }

    @Test func aTakeOrYourOwnSettingsComeBack() {
        var draft = Self.draft(.lastRender(jobID: "j"))
        draft.kind = .take
        draft.takeID = "t5"
        #expect(draft.result(takes: Self.takes) == BookStyle(source: .take(id: "t5"), settings: Self.takes[1].settings))
        #expect(draft.canUse(takes: Self.takes, voices: Self.voices))
        draft.kind = .custom
        draft.custom.expressiveness = 60
        #expect(draft.result(takes: Self.takes) == BookStyle(source: .custom, settings: draft.custom))
        // From a take to the same settings as your own: what they come from is new.
        var same = Self.draft(.take(id: "t4"), Self.takes[0].settings, custom: Self.takes[0].settings)
        same.kind = .custom
        #expect(same.result(takes: Self.takes) == BookStyle(source: .custom, settings: Self.takes[0].settings))
    }

    @Test func aTakeOrAVoiceThatIsGoneCantBeUsed() {
        var draft = Self.draft(.take(id: "t9"))
        #expect(!draft.canUse(takes: Self.takes, voices: Self.voices) && draft.result(takes: Self.takes) == nil)
        draft.takeID = "t6"
        #expect(!draft.canUse(takes: Self.takes, voices: Self.voices))
        #expect(draft.canUse(takes: Self.takes, voices: []))   // the list isn't loaded: nothing is known to be gone
        draft.kind = .custom
        #expect(draft.canUse(takes: Self.takes, voices: Self.voices))
        draft.custom.voice = "drama3-gone"
        #expect(!draft.canUse(takes: Self.takes, voices: Self.voices))
    }

    /// Opened because the voice is gone: the same settings, for another voice to be chosen.
    @Test func choosingAnotherVoiceStartsFromTheStyleItself() {
        let style = BookStyle(source: .take(id: "t6"), settings: Self.takes[2].settings)
        let draft = StyleDraft(style: style, custom: Self.settings(direction: "typed earlier"), choosingVoice: true)
        #expect(draft.kind == .custom && draft.custom == style.settings)
    }

    /// Whatever the style is now, what was typed before is offered, not put in its place.
    @Test func whatWasTypedBeforeIsOffered() {
        let typed = Self.settings(direction: "typed earlier"), take = Self.takes[0]
        let gone = Self.draft(.lastRender(jobID: "j"), kept: typed)   // the book's take was deleted
        #expect(gone.earlier == typed && gone.custom.direction == "now")
        let noVoice = StyleDraft(style: BookStyle(source: .take(id: "t6"), settings: Self.takes[2].settings), custom: typed, kept: typed,
                                 choosingVoice: true)
        #expect(noVoice.earlier == typed && noVoice.custom == Self.takes[2].settings)
        var used = gone
        used.useEarlier()
        #expect(used.custom == typed && used.earlier == nil)
        #expect(used.result(takes: Self.takes) == .custom(typed))
        // Custom has it already, or there is none.
        #expect(Self.draft(.take(id: take.id), take.settings, kept: typed).earlier == nil)
        #expect(Self.draft(.custom, typed, kept: typed).earlier == nil)
        #expect(Self.draft(.lastRender(jobID: "j")).earlier == nil)
    }

    @Test func whatIsTypedIsKnownAsTyped() {
        var draft = Self.draft(.take(id: "t4"))
        #expect(draft.typed == nil)
        draft.custom.direction = "typed now"
        draft.kind = .take
        #expect(draft.typed?.direction == "typed now")
    }

    @Test func takesAreListedStarredFirst() {
        let groups = StyleDraft.groups(Self.takes)
        #expect(groups.map(\.title) == ["Starred", "Other takes"])
        #expect(groups.map { $0.takes.map(\.id) } == [["t4"], ["t6", "t5"]])
        #expect(StyleDraft.groups([Self.takes[1]]).map(\.title) == [nil])   // one group needs no heading
        #expect(StyleDraft.groups([]).isEmpty)
    }
}
