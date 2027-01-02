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
        #expect(try StudioJSON.decode(StudioVoice.self, from: Data(#"{"id":"v","made":"hand"}"#.utf8)).made == .unknown)
    }
}
