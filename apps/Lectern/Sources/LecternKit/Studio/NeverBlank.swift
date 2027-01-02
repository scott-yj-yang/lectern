import SwiftUI

extension View {
    /// A scroll view with a chapter in it (`ChapterTextColumn`). Once it has shown nothing for a moment it goes back: to the
    /// line that was on top; if you scrolled, to the text there. `paragraphs`: those under the heading, whose own number is
    /// the one before.
    ///
    /// The lazy stack builds no paragraph when the window is where it only guessed that there was one. What wakes it is a scroll
    /// that really moves the window; one to a place that it guesses is further on than all it has told of moves nothing. So this
    /// goes near the place first, if need be from ever further off, and to it once text shows again.
    ///
    /// `place`: the paragraph to go back to when the window doesn't say it, as the voice's. `goBack`: finds the line in it.
    func neverBlank(_ layout: ChapterTextLayout, paragraphs: Range<Int>, proxy: ScrollViewProxy, place: (() -> Int?)? = nil,
                    goBack: (() -> Void)? = nil) -> some View {
        modifier(NeverBlank(layout: layout, paragraphs: paragraphs, proxy: proxy, place: place, goBack: goBack))
    }
}

private struct NeverBlank: ViewModifier {
    private enum Goal: Equatable {
        /// Back to where you were; to where you scrolled; to the end, for there you scrolled to it.
        case place(Int), paragraph(Int), end
    }

    var layout: ChapterTextLayout
    var paragraphs: Range<Int>
    var proxy: ScrollViewProxy
    var place: (() -> Int?)?
    var goBack: (() -> Void)?

    /// What the layout told last (`ChapterTextLayout.blank`), and how often it has.
    @State private var told = (times: 0, isOver: false, count: 0)
    @State private var goal: Goal?
    @State private var arrived: ContinuousClock.Instant?

    private var heading: Int { paragraphs.lowerBound - 1 }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in layout.viewport = height }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in layout.contentHeight = height }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height > $0.contentSize.height - 1 } action: { _, isAtEnd in
                layout.isAtEnd = isAtEnd
            }
            .onAppear { layout.blank = { told = ($0, $1, told.count + 1) } }
            .onDisappear { layout.blank = nil }
            .onChange(of: told.count) { told.isOver ? goOn() : wake() }
    }

    /// To a paragraph near the goal: that one, then half-way up to it, the heading, and for a window that is there the last one.
    private func wake() {
        if told.times == 1 { goal = findGoal() }
        let near: Int
        switch goal {
        case .place(let i):
            near = i
            layout.holdsLine = true
        case .paragraph(let i): near = i
        case .end: near = paragraphs.upperBound - 11   // sent to the last ones themselves it thinks it is there
        case nil: near = min(layout.guess(among: paragraphs), paragraphs.upperBound - 11)
        }
        proxy.scrollTo([max(heading, near), (heading + max(heading, near)) / 2, heading, paragraphs.upperBound - 1][(told.times - 1) % 4], anchor: .top)
    }

    private func findGoal() -> Goal? {
        if let arrived, arrived.duration(to: .now) < .seconds(1) { return nil }   // going there left it blank: stay near
        if let place = place?() { return .place(place) }
        if layout.isAtItsLine, let line = layout.line, paragraphs.contains(line.segment) {
            return .place(line.segment == paragraphs.lowerBound && line.fraction < 0 ? heading : line.segment)
        }
        return layout.isAtEnd ? .end : .paragraph(layout.top <= 0 ? heading : layout.guess(among: paragraphs))
    }

    /// Text shows again: from near the goal to it.
    private func goOn() {
        defer { (goal, arrived) = (nil, goal == nil ? nil : .now) }
        switch goal {
        case .place(let i):
            if i == heading {
                proxy.scrollTo(i, anchor: layout.headingAnchor)
            } else if goBack == nil, let line = layout.line {
                let move = layout.move(to: line, viewport: layout.viewport) ?? (line.segment, .top)
                proxy.scrollTo(move.segment, anchor: move.anchor)
            }
            if let goBack { goBack() } else { layout.holdsLine = false }
        case .paragraph(let i): if told.times > 1 { proxy.scrollTo(i, anchor: .top) }
        case .end:
            if told.times > 1 { proxy.scrollTo(max(heading, paragraphs.upperBound - 11), anchor: .top) }   // from far off it may not get there
            Task {
                if told.times > 1 { try? await Task.sleep(for: .milliseconds(150)) }
                proxy.scrollTo(ChapterTextLayout.End.footer, anchor: .bottom)
            }
        case nil: break
        }
    }
}
