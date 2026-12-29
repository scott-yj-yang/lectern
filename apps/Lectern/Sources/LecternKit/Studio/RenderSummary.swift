import SwiftUI

// What stands above the button that starts a render, on Render and in Add to Queue: one sentence, then only the
// warnings that apply. The words are pure, so they can be tested.

public enum RenderSentence {
    /// "3 chapters, about 1 h of audio." and "Ready about 6:05 PM." Without a `placement` the time isn't known.
    public static func lines(chapters: Int, audioS: Double, books: Int = 1, placement: QueuePlacement?, now: Date = Date(),
                            calendar: Calendar = .current, locale: Locale = .current) -> [String] {
        guard chapters > 0 else { return ["Choose at least one chapter."] }
        let what = RenderScopeModel.chapters(chapters) + (books > 1 ? " in \(books) books" : "")
        let made = "\(what), about \(Format.duration(audioS)) of audio."
        return [made] + (placement.map { [ready($0, now: now, calendar: calendar, locale: locale)] } ?? [])
    }

    private static func ready(_ placement: QueuePlacement, now: Date, calendar: Calendar, locale: Locale) -> String {
        if placement.held { return "Starts when you resume the queue." }
        if !placement.estimated { return "Starts after \(placement.ahead) render\(placement.ahead == 1 ? "" : "s")." }
        return "Ready about \(moment(placement.finishAt, now: now, calendar: calendar, locale: locale))."
    }

    /// Of a render that waits in the queue: "Queued, #2. Starts about 8:15 PM." `entry`: its place there, once that is read.
    static func waiting(_ entry: QueuedJob?, held: Bool, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let starts = entry?.job.startedAt == nil ? "Starts" : "Goes on"
        if held { return "Queue paused. \(starts) when you resume it." }
        guard let entry else { return "Queued." }
        let start = entry.estStartAt.map { "\(starts) about \(moment($0, now: now, calendar: calendar, locale: locale))." }
            ?? (entry.position > 1 ? "\(starts) after the render before it." : "\(starts) next.")
        return "Queued, #\(entry.position). \(start)"
    }

    /// "6:05 PM", "6:05 PM tomorrow", "6:05 PM on Monday", "6:05 PM on Dec 14"
    private static func moment(_ at: Double, now: Date, calendar: Calendar, locale: Locale) -> String {
        let date = Date(timeIntervalSince1970: at)
        let time = Format.time(at, calendar: calendar, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch days {
        case ..<1: return time
        case 1: return "\(time) tomorrow"
        case 2..<7: return "\(time) on \(date.formatted(style.weekday(.wide)))"
        default: return "\(time) on \(date.formatted(style.month(.abbreviated).day()))"
        }
    }

    /// "Replaces the files of chapters 2, 7."; nil when none of them has a file.
    public static func replaces(_ sections: [BookSection]) -> String? {
        guard !sections.isEmpty else { return nil }
        return "Replaces the file\(sections.count == 1 ? "" : "s") of \(RenderScopeModel.phrase(sections))."
    }
}

extension RenderSentence {
    /// The same for the chapters of several books: "Replaces the files of 5 chapters."
    public static func replaces(count: Int) -> String? {
        count == 0 ? nil : "Replaces the file\(count == 1 ? "" : "s") of \(RenderScopeModel.chapters(count))."
    }
}

extension RenderSentence {
    /// Why Add to Queue is off, by the titles of the books it waits for: "Choose a voice for Steep Trails.",
    /// "Still reading the style of 2 books."
    static func held(noVoice: [String], reading: [String], failed: [String]) -> [String] {
        [("Choose a voice for", noVoice), ("Still reading the style of", reading), ("Couldn't read the style of", failed)]
            .filter { !$0.1.isEmpty }
            .map { what, books in "\(what) \(books.count == 1 ? books[0] : "\(books.count) books")." }
    }
}

extension RenderSentence {
    /// The Studio was lost while `books` were being added: "1 of 3 books was added. Add the rest once the Studio answers."
    static func cutShort(added: Int, of books: Int, remote: Bool) -> String {
        let back = remote ? "once the Studio answers" : "once the service is running"
        guard added > 0 else { return "\(books == 1 ? "The book wasn't" : "None of the \(books) books was") added. Try again \(back)." }
        return "\(added) of \(books) books \(added == 1 ? "was" : "were") added. Add the rest \(back)."
    }
}

/// What the button does, and says.
public enum RenderAction: Equatable, Sendable {
    /// The style's voice is gone: opens the style editor.
    case chooseVoice
    case renderNow
    case addToQueue

    public init(voiceIsGone: Bool, queueIsEmpty: Bool, held: Bool) {
        self = voiceIsGone ? .chooseVoice : queueIsEmpty && !held ? .renderNow : .addToQueue
    }

    public var title: String {
        switch self {
        case .chooseVoice: "Choose a voice"
        case .renderNow: "Render Now"
        case .addToQueue: "Add to Queue"
        }
    }

    /// Until the service has answered.
    var busyTitle: String {
        switch self {
        case .chooseVoice: title
        case .renderNow: "Starting…"
        case .addToQueue: "Adding…"
        }
    }
}

/// What will be made, and under it when it is ready.
struct RenderSentenceView: View {
    var lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) { ForEach(lines, id: \.self) { Text($0) } }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

/// Render's bottom right: the sentence, the warnings that apply, the button.
struct RenderSummary: View {
    @Environment(AppState.self) private var state
    var book: Book
    var plan: RenderPlan
    var style: BookStyleState
    var changeVoice: () -> Void

    var body: some View {
        let queue = state.liveQueue
        let voiceIsGone = style.isKnown && StyleText.missingVoice(style.style.settings.voice, in: state.voices) != nil
        let action = RenderAction(voiceIsGone: voiceIsGone, queueIsEmpty: queue.jobs.isEmpty, held: queue.held)
        let placement = QueuePlacement.estimate(queue: queue, words: plan.words, extraS: plan.enrichS, now: state.now.timeIntervalSince1970)
        let canStart = state.serviceUp && style.isKnown && !voiceIsGone
        let isStarting = state.startingRenders.contains(book.id)
        VStack(alignment: .leading, spacing: 10) {
            RenderSentenceView(lines: RenderSentence.lines(chapters: plan.sections.count, audioS: plan.audioS,
                                                           placement: canStart ? placement : nil, now: state.now))
            if let replaces = RenderSentence.replaces(plan.replaced) { WarningLine(replaces) }
            if !state.serviceUp { WarningLine("\(ConnectionCopy.serviceDownTitle(remote: state.isRemote)).") }
            Button {
                if action == .chooseVoice { changeVoice() } else { Task { await state.startRender(book: book) } }
            } label: { Text(isStarting ? action.busyTitle : action.title).frame(maxWidth: .infinity) }
                .buttonStyle(PrimaryActionStyle())
                .disabled(isStarting || (action != .chooseVoice && (plan.isEmpty || !state.serviceUp || !style.isKnown)))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
