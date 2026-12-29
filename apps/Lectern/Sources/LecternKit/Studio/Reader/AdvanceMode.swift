import CoreGraphics
import Foundation

// How the Read page's Text view goes on, as the reader chose it: scrolling, or turning pages. Everything here is pure so
// it can be tested; `ReaderTextView` and `ReaderPagesView` move the page.

public enum AdvanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// One column that goes along with the voice.
    case scrollWithVoice
    /// One column that keeps still until the voice leaves the window, then moves once.
    case scrollByScreen
    /// Pages pushed sideways as they turn.
    case pagesSlide
    /// Pages that change at once.
    case pagesAtOnce

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .scrollWithVoice: "Scroll with the voice"
        case .scrollByScreen: "Scroll a screen at a time"
        case .pagesSlide: "Pages that slide"
        case .pagesAtOnce: "Pages that change at once"
        }
    }

    public var layout: ReaderLayout {
        switch self {
        case .scrollWithVoice, .scrollByScreen: .scroll
        case .pagesSlide, .pagesAtOnce: .pages
        }
    }

    /// What a layout did before there was a choice.
    init(_ layout: ReaderLayout) { self = layout == .pages ? .pagesAtOnce : .scrollWithVoice }
}

/// How many pages show side by side, where the window is wide enough for two.
public enum ReaderColumns: String, CaseIterable, Identifiable, Codable, Sendable {
    case one, two
    public var id: String { rawValue }
}

extension ReaderPlace {
    /// Scroll or Pages. Choosing the one that is on already changes nothing.
    public var layout: ReaderLayout {
        get { advance.layout }
        set { if newValue != layout { advance = AdvanceMode(newValue) } }
    }
}

/// A place in a chapter, to the line: a paragraph and how much of it comes before (0: its start).
public struct ReaderSpot: Equatable, Sendable {
    public var paragraphID: String
    public var fraction: Double
    /// Its first character in the paragraph, where that is known: `fraction` is only near it, for lines hold more or less.
    public var character: Int?

    public init(paragraphID: String, fraction: Double = 0, character: Int? = nil) {
        self.paragraphID = paragraphID
        self.fraction = min(1, max(0, fraction))
        self.character = character
    }
}

/// Scroll a screen at a time: when the page moves for the voice, and where to.
enum ScreenAdvance {
    /// How far under the window's top the voice goes on: the line before stays in view, whole. `line`: from one to the next.
    static func margin(line: CGFloat) -> CGFloat { max(24, line) }
    /// How far the highlight reaches over and under the text: a wash 3 points, an underline 2.5. It is in view too.
    static let reach: CGFloat = 3

    /// The content offset to go to; nil: what is read is in view, or as far up as it gets. `spoken` (the text, without its
    /// highlight) and `visible` are in the content's coordinates.
    static func offset(spoken: CGRect, visible: CGRect, contentHeight: CGFloat, line: CGFloat) -> CGFloat? {
        guard spoken.minY - reach < visible.minY || spoken.maxY + reach > visible.maxY else { return nil }
        let offset = max(0, min(spoken.minY - margin(line: line), contentHeight - visible.height))
        return abs(offset - visible.minY) < 1 ? nil : offset
    }
}

/// Where a scroll that has begun will end. While the page moves it is judged by that: a word read meanwhile doesn't move it
/// again, and another key goes on from there.
struct ScrollCourse: Equatable {
    private var destination: CGFloat = 0
    private var ends = Date.distantPast
    /// Where the page was as it began.
    private var origin: CGFloat?

    /// The page's top knows of a scroll a moment late, in a busy app much later, so it counts a little longer than it takes,
    /// and for as long as the page says that it is where it was.
    mutating func start(to destination: CGFloat, from origin: CGFloat, duration: Double, at now: Date = .now) {
        (self.destination, self.origin, ends) = (destination, origin, now + duration + 0.1)
    }

    /// The page is there, or goes no further by itself: the reader scrolls.
    mutating func stop() { (origin, ends) = (nil, .distantPast) }

    func top(from current: CGFloat, at now: Date = .now) -> CGFloat { now < ends || current == origin ? destination : current }
}
