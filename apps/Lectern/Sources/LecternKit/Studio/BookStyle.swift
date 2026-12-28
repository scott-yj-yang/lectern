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
        // Without a palette: pauses or pace, above Monotone (tone lines are only offered where a palette says so).
        guard let palette else { return level != .monotone && kinds?.contains { $0 == "point" || $0 == "span" } ?? true }
        let allowed = palette.allowed(at: level)
        func on(_ kind: String) -> Bool { kinds?.contains(kind) ?? true }
        return (allowed.line && on("line")) || (!allowed.point.isEmpty && on("point")) || (!allowed.span.isEmpty && on("span"))
    }
}

/// What one row of Add to Render Queue offers and sends.
public struct QueuePickRow: Equatable, Sendable {
    public var bookID: String
    public var style: BookStyle
    public var takes: [Take]
    /// The style can be trusted (`AppState.styleIsKnown`).
    public var isKnown: Bool

    public init(bookID: String, style: BookStyle, takes: [Take], isKnown: Bool) {
        self.bookID = bookID
        self.style = style
        self.takes = takes
        self.isKnown = isKnown
    }

    /// The pick in force: what you picked, else the book's own. A take that is gone, or "the book's own" once that
    /// is a take, give the book's own.
    public func pick(_ chosen: QueuePick?) -> QueuePick {
        switch chosen {
        case .custom: return .custom
        case .take(let id) where takes.contains(where: { $0.id == id }): return .take(id)
        default: return .default(for: style)
        }
    }

    /// The takes on offer: the starred ones, and the book's own when it isn't starred.
    public var takeChoices: [Take] {
        let starred = LibraryQueuePlan.starredTakes(takes)
        guard case .take(let id) = style.source, !starred.contains(where: { $0.id == id }),
              let own = takes.first(where: { $0.id == id }) else { return starred }
        return [own] + starred
    }

    /// The book's own style has an item of its own (a take is listed with the takes).
    public var offersOwn: Bool { QueuePick.default(for: style) == .book }

    public var ownTitle: String {
        let from = switch style.source {
        case .lastRender: "Last render"
        case .standard: "Standard"
        case .custom, .take: "This book's style"
        }
        return "\(from) · \(ChapterStateText.style(style.settings))"
    }

    /// The settings the row's render will use.
    public func settings(_ pick: QueuePick, custom: StyleSettings) -> StyleSettings {
        switch pick {
        case .book: return style.settings
        case .take(let id): return takes.first { $0.id == id }?.settings ?? style.settings
        case .custom: return custom
        }
    }
}
