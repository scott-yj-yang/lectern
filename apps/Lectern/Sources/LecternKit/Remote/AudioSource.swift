import Foundation

/// Where the audio a player loads comes from: a file on this Mac, a stream of Range requests to the Studio
/// (`StreamingAudio`), or a route downloaded to a temp file first. Paths are service routes, never URLs with the key.
public enum AudioSource: Equatable, Sendable {
    case file(URL)
    case stream(path: String)
    case download(path: String)
}
