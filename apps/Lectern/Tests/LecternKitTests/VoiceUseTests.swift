import Foundation
import Testing
@testable import LecternKit

@Suite("Which books need a voice") struct VoiceUseTests {
    @Test func theServiceNamesTheBooks() throws {
        let voices = try decodeFixture(VoiceLibrary.self, "voices").voices
        #expect(voices.first { $0.id == "drama3-zh-d3000" }?.usedByBooks == ["The Long Valley"])
        #expect(voices.first { $0.id == "drama3-2008" }?.usedByBooks == [])
        let older = try StudioJSON.decode(StudioVoice.self, from: Data(#"{"id":"v","used_by":["render"]}"#.utf8))
        #expect(older.usedBy == [.render] && older.usedByBooks == [])
    }

    /// "hand": put in the shared list by hand. It didn't come with Lectern, so nothing says so.
    @Test func aVoiceAddedByHandIsNotBuiltIn() throws {
        #expect(try StudioJSON.decode(StudioVoice.self, from: Data(#"{"id":"v","made":"hand"}"#.utf8)).made == .hand)
        let byHand = VoicesModelTests.voice(made: .hand, removable: false)
        #expect(VoiceText.line(byHand) == "English, lower pitch, added by hand")
        #expect(VoiceText.reasonsToStay(byHand) == ["It was added by hand, to config/voices.toml: take it out there"])
        // One of Drama 3's own that somebody put there, too.
        #expect(VoiceText.reasonsToStay(VoicesModelTests.voice(removable: false)) == VoiceText.reasonsToStay(byHand))
    }

    /// Remove… is off: the menu says for which books.
    @Test func theMenuNamesTheBooksThatNeedIt() {
        func reasons(_ books: [String]) -> [String] {
            var voice = VoicesModelTests.voice(defaultFor: [.chinese], usedBy: [.render, .default])
            voice.usedByBooks = books
            return VoiceText.reasonsToStay(voice)
        }
        let why = "a render or take isn't finished, or a render failed", mandarin = "It is the default for Mandarin"
        #expect(reasons(["The Long Valley"]) == ["“The Long Valley” needs it: \(why)", mandarin])
        #expect(reasons(["A", "B", "A"])[0] == "“A” and “B” need it: \(why)")
        #expect(reasons(["A", "B", "C"])[0] == "“A”, “B”, and “C” need it: \(why)")
        #expect(reasons(["A", "B", "C", "D"])[0] == "“A”, “B”, and 2 more books need it: \(why)")
        #expect(reasons([String(repeating: "long ", count: 12)])[0].hasPrefix("“long long long long long long long long…” needs it"))
        #expect(reasons([])[0] == "An unfinished render or take, or a failed render, uses it")   // an older service
    }
}
