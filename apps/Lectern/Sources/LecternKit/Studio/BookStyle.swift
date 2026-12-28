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

    /// The style of a book you haven't changed: the newest render's settings (whatever became of it; calibrations
    /// don't count), else the newest starred take's, else the default voice and expressiveness 35.
    public static func initial(bookID: String, jobs: [JobSummary], takes: [Take], prefs: StudioPrefs?) -> BookStyle {
        let newest = jobs.filter { $0.kind == .render && $0.bookId == bookID && $0.settings != nil }
            .max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        if let newest, let settings = newest.settings {
            return BookStyle(source: .lastRender(jobID: newest.id), settings: settings)
        }
        if let take = LibraryQueuePlan.defaultTake(takes.filter { $0.bookId == bookID }) {
            return BookStyle(source: .take(id: take.id), settings: take.settings)
        }
        return BookStyle(source: .standard, settings: .defaults(voice: prefs?.defaultVoice ?? StyleSettings.defaultVoice))
    }

    /// What a render in this style sends: a take's id alone, otherwise the settings.
    public func request(bookID: String, sections: [String]) -> RenderRequest {
        if case .take(let id) = source { return RenderRequest(bookID: bookID, sections: sections, settings: nil, fromTake: id) }
        return RenderRequest(bookID: bookID, sections: sections, settings: settings, fromTake: nil)
    }
}

/// One row's style on Add to Render Queue. It never changes the book's own style.
public enum QueuePick: Hashable, Sendable {
    /// The book's own style.
    case book
    case take(String)
    /// The sheet's shared custom style: only for the rows you give it to.
    case custom

    /// What a row starts with: the book's own style.
    public static func `default`(for style: BookStyle) -> QueuePick {
        if case .take(let id) = style.source { return .take(id) }
        return .book
    }

    public func request(bookID: String, sections: [String], style: BookStyle, custom: StyleSettings) -> RenderRequest {
        switch self {
        case .book: return style.request(bookID: bookID, sections: sections)
        case .take(let id): return RenderRequest(bookID: bookID, sections: sections, settings: nil, fromTake: id)
        case .custom: return RenderRequest(bookID: bookID, sections: sections, settings: custom, fromTake: nil)
        }
    }
}

extension StyleSettings {
    /// The LLM adds cues for these settings (the service's `pending()`): expressiveness above 0 and some cue type
    /// that both the level and `allowedKinds` allow (an empty list allows none).
    /// The service also skips windows too short for one cue at this density; that depends on their words, not on this.
    public func usesLLM(palette: Palette?) -> Bool {
        guard expressiveness > 0 else { return false }
        let kinds = advanced.allowedKinds
        guard let palette else { return level != .monotone && kinds?.isEmpty != true }
        let allowed = palette.allowed(at: level)
        func on(_ kind: String) -> Bool { kinds?.contains(kind) ?? true }
        return (allowed.line && on("line")) || (!allowed.point.isEmpty && on("point")) || (!allowed.span.isEmpty && on("span"))
    }
}
