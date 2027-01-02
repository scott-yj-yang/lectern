import Foundation

// Each book's own style. Pure, so it can be tested; `AppState` keeps what you changed.

/// The style a render of one book uses, and where it came from.
public struct BookStyle: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// The newest render's settings.
        case lastRender(jobID: String)
        /// A take's settings: a render sends the take, not the settings.
        case take(id: String)
        /// Your own settings.
        case custom
        /// Nothing to go by: the default voice.
        case standard
    }

    public var source: Source
    public var settings: StyleSettings

    public init(source: Source, settings: StyleSettings) {
        self.source = source
        self.settings = settings
    }

    /// Your own settings.
    public static func custom(_ settings: StyleSettings) -> BookStyle { BookStyle(source: .custom, settings: settings) }

    /// The style of a book you haven't changed: the newest render's settings (whatever became of it; calibrations
    /// don't count), else the newest starred take's, else the default voice for the language of its text and
    /// expressiveness 35. A render that doesn't say its voice (an old one) gives that default voice too.
    public static func initial(bookID: String, jobs: [JobSummary], takes: [Take], prefs: StudioPrefs?,
                               language: VoiceLanguage = .english) -> BookStyle {
        let newest = jobs.filter { $0.kind == .render && $0.bookId == bookID && $0.settings != nil }
            .max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        let defaultVoice = prefs?.defaultVoice(for: language) ?? StyleSettings.defaultVoice
        if let newest, var settings = newest.settings {
            if newest.unsaid.contains(.voice) { settings.voice = defaultVoice }
            return BookStyle(source: .lastRender(jobID: newest.id), settings: settings)
        }
        if let take = LibraryQueuePlan.defaultTake(takes.filter { $0.bookId == bookID }) {
            return BookStyle(source: .take(id: take.id), settings: take.settings)
        }
        return BookStyle(source: .standard, settings: .defaults(voice: defaultVoice))
    }

    /// What switching a book to Custom shows: the settings you last set for it, else its last render's (or, with no
    /// render and no starred take, the standard ones), else those of the take you were looking at.
    public static func customSettings(kept: StyleSettings?, initial: BookStyle, current: BookStyle) -> StyleSettings {
        if let kept { return kept }
        if case .take = initial.source { return current.settings }
        return initial.settings
    }

    /// What a render in this style sends: a take's id alone, otherwise the settings.
    public func request(bookID: String, sections: [String]) -> RenderRequest {
        if case .take(let id) = source { return RenderRequest(bookID: bookID, sections: sections, settings: nil, fromTake: id) }
        return RenderRequest(bookID: bookID, sections: sections, settings: settings, fromTake: nil)
    }
}

extension StyleSettings {
    /// The LLM adds cues for these settings (the service's `pending()`): expressiveness above 0 and some cue type
    /// that both the level and `allowedKinds` allow (an empty list allows none).
    /// The service also skips windows too short for one cue at this density; that depends on their words, not on this.
    public func usesLLM(palette: Palette?) -> Bool {
        guard expressiveness > 0 else { return false }
        let kinds = advanced.allowedKinds
        // Without a palette: pauses or pace, above Monotone (tone lines are only offered where a palette says so).
        guard let palette else { return level != .monotone && kinds?.contains { $0 == "point" || $0 == "span" } ?? true }
        let allowed = palette.allowed(at: level)
        func on(_ kind: String) -> Bool { kinds?.contains(kind) ?? true }
        return (allowed.line && on("line")) || (!allowed.point.isEmpty && on("point")) || (!allowed.span.isEmpty && on("span"))
    }
}

/// Why a book's style isn't known: something it waits for couldn't be read.
public enum StyleFailure: Equatable, Sendable {
    /// The book's renders or its takes.
    case style
    /// The Studio's settings, without which there is no default style either.
    case settings

    public var text: String {
        switch self {
        case .style: "Couldn't read this book's last style."
        case .settings: "Couldn't read the Studio's settings."
        }
    }
}

/// What it takes to show a book's style and to change it, worked out once.
public struct BookStyleState: Equatable, Sendable {
    public var bookID: String
    public var style: BookStyle
    public var takes: [Take]
    /// The style can be trusted (`AppState.styleIsKnown`).
    public var isKnown: Bool
    /// What Custom starts from while the style is a take's (`BookStyle.customSettings`).
    public var custom: StyleSettings
    /// The settings you set yourself before, if you did.
    public var kept: StyleSettings?
    public var failure: StyleFailure?

    public init(bookID: String, style: BookStyle, takes: [Take], isKnown: Bool, custom: StyleSettings, kept: StyleSettings? = nil,
                failure: StyleFailure? = nil) {
        self.bookID = bookID
        self.style = style
        self.takes = takes
        self.isKnown = isKnown
        self.custom = custom
        self.kept = kept
        self.failure = failure
    }

    /// With the style picked for one render instead (Add to Queue), which leaves the book's alone. A picked take that is
    /// gone counts as nothing picked. `custom`: your own settings, if some were picked before.
    public func picking(_ picked: BookStyle?, custom: StyleSettings? = nil) -> BookStyleState {
        var copy = self
        if let custom { (copy.custom, copy.kept) = (custom, custom) }
        guard let picked else { return copy }
        if case .take(let id) = picked.source, !takes.contains(where: { $0.id == id && $0.isPlayable }) { return copy }
        copy.style = picked
        copy.isKnown = true
        return copy
    }
}
