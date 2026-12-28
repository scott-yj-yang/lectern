import Foundation

/// The demo Studio's voices (invented names): both languages, every pitch, and new ones to choose from.
extension PreviewData {
    public static let voiceLibrary = VoiceLibrary(
        voices: [
            demoVoice("drama3-narrator", "Drama 3 · Narrator (BF16)", .english, .lower, 108, defaultFor: [.english], usedBy: [.render, .default],
                      mandarin: .ready),
            demoVoice("drama3-2008", "Drama 3 · Voice 2008 (female)", .english, .higher, 204),
            demoVoice("drama3-2009", "Drama 3 · Voice 2009 (male)", .english, .lower, 116),
            demoVoice("drama3-2005", "Drama 3 · Voice 2005 (male, lighter)", .english, .middle, 148),
            demoVoice("drama3-harbour", "Harbour", .english, .middle, 162, made: .qwen,
                      description: "An unhurried storyteller with a warm, close voice."),
            demoVoice("drama3-chinese-linden", "Linden", .chinese, .lower, 112, made: .drama, defaultFor: [.chinese], usedBy: [.default]),
            demoVoice("drama3-chinese-fern", "Fern", .chinese, .higher, 221, made: .drama),
            demoVoice("drama3-chinese-slate", "Slate", .chinese, .middle, 156, made: .qwen,
                      description: "Calm and clear, like a museum guide."),
        ],
        candidates: [
            VoiceCandidate(id: "c_chinese_drama_2032", language: .chinese, method: .drama, seed: 2032, band: .higher, f0Hz: 214.9,
                           pace: 262, paceUnit: .cpm, seconds: 11.4, madeAt: now.timeIntervalSince1970 - 240),
            VoiceCandidate(id: "c_chinese_drama_2033", language: .chinese, method: .drama, seed: 2033, band: .lower, f0Hz: 109.3,
                           pace: 241, paceUnit: .cpm, seconds: 12.2, madeAt: now.timeIntervalSince1970 - 180),
            VoiceCandidate(id: "c_chinese_drama_2034", language: .chinese, method: .drama, seed: 2034, band: .middle, f0Hz: 151,
                           pace: 371, paceUnit: .cpm, seconds: 8.1, status: .rejected, reason: "too fast",
                           madeAt: now.timeIntervalSince1970 - 120),
        ],
        defaults: .init(english: "drama3-narrator", chinese: "drama3-chinese-linden"),
        languages: [.english, .chinese],
        canDesign: .init(drama: true, qwen: true))

    /// Its own language's sample is its reference, always there. Only voices made on this Mac can be removed.
    private static func demoVoice(_ id: String, _ name: String, _ language: VoiceLanguage, _ band: VoiceBand, _ f0Hz: Double,
                                  made: VoiceOrigin = .builtin, description: String? = nil, defaultFor: [VoiceLanguage] = [],
                                  usedBy: [VoiceUse] = [], mandarin: VoiceSampleState = .missing) -> StudioVoice {
        StudioVoice(id: id, name: name, language: language, band: band, f0Hz: f0Hz, made: made, description: description,
                    defaultFor: defaultFor, removable: made != .builtin, usedBy: usedBy,
                    samples: language == .english ? ["english": .ready, "chinese": mandarin] : ["english": .missing, "chinese": .ready])
    }
}
