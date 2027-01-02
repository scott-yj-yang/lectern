import Foundation

/// The audio files the app downloads to play. They are in the temporary folder; a voice's sample goes once it isn't in the
/// player any more.
enum AudioFiles {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-audio", isDirectory: true)
    private static let samples = folder.appendingPathComponent("samples", isDirectory: true)

    /// Each sample in a file of its own: the same one asked for twice isn't taken from the player that has it.
    static func newSample() throws -> URL {
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        return samples.appendingPathComponent(UUID().uuidString)
    }

    /// Nothing plays this any more.
    static func drop(_ file: URL) {
        guard file.deletingLastPathComponent().standardizedFileURL == samples.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// What the name of a file with this in it ends in: AVFoundation goes by that. `type`: the answer's `Content-Type`.
    static func suffix(type: String?, data: Data) -> String {
        let type = type?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        switch type {
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return "wav"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        default: return data.starts(with: Data("RIFF".utf8)) ? "wav" : "m4a"   // not said: a WAV says it itself
        }
    }
}
