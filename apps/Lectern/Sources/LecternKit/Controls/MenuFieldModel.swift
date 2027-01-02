import AppKit
import SwiftUI

// The pure part of `MenuField`: what its list shows, which row the keys, typing and the pointer lead to, how large it is.

public struct MenuFieldItem<Value: Hashable>: Identifiable, Equatable {
    /// Unique in its list.
    public var value: Value
    public var title: String
    public var detail: String?
    /// The heading it stands under. Sections come in the order of their first items; items without one are together too.
    public var section: String?
    public var symbol: String?
    public var isEnabled: Bool
    /// What its title is set in, about 13 pt; nil: the system's font.
    public var font: Font?
    public var id: Value { value }

    public init(value: Value, title: String, detail: String? = nil, section: String? = nil, symbol: String? = nil,
                isEnabled: Bool = true, font: Font? = nil) {
        self.value = value
        self.title = title
        self.detail = detail
        self.section = section
        self.symbol = symbol
        self.isEnabled = isEnabled
        self.font = font
    }
}

public struct MenuFieldSection<Value: Hashable>: Identifiable, Equatable {
    public var title: String?
    public var items: [MenuFieldItem<Value>]
    public var id: String? { title }
}

public enum MenuFieldModel {
    /// More items than this get a search field.
    public static let searchAbove = 8

    /// The items whose title or detail has the query in it, under their sections.
    public static func rows<Value>(_ items: [MenuFieldItem<Value>], query: String) -> [MenuFieldSection<Value>] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [MenuFieldSection<Value>] = []
        var places: [String?: Int] = [:]
        for item in items where query.isEmpty || has(query, item.title) || item.detail.map({ has(query, $0) }) == true {
            if let place = places[item.section] {
                sections[place].items.append(item)
            } else {
                places[item.section] = sections.count
                sections.append(MenuFieldSection(title: item.section, items: [item]))
            }
        }
        return sections
    }

    static func has(_ query: String, _ text: String, anchored: Bool = false) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return text.range(of: query, options: anchored ? options.union(.anchored) : options) != nil
    }
}

/// The open list: what it shows, which row ⏎ chooses, and what the arrow keys, typing and the pointer do.
package struct MenuFieldList<Value: Hashable> {
    private(set) var items: [MenuFieldItem<Value>]
    private(set) var selection: Value
    /// Long lists have a search field. One that becomes long while it is open gets it too, and none loses it.
    private(set) var showsSearch: Bool
    /// It was long as it opened: the keyboard is in the search field. Otherwise it is in the rows and stays there, whatever
    /// its items become: it would be nowhere.
    let openedWithSearch: Bool
    private(set) var query = ""
    private(set) var sections: [MenuFieldSection<Value>]
    /// The row ⏎ chooses. Nil when the current value can't be chosen: ⏎ right after opening never changes the value.
    private(set) var highlighted: Value?
    /// The row in the middle of the list as it opens.
    let opening: Value
    /// The highlight went where a key took it, so it has to be in sight. The pointer only takes it to rows that are.
    private(set) var followsKeys = false

    private var typed = ""
    private var typedAt: TimeInterval = 0
    private var pointer: CGPoint?
    /// Where the pointer lay as the list opened, or when a key last moved the highlight.
    private var pointerAtRest: CGPoint?

    /// Letters typed with less than this between them are one word.
    private static var typingPause: TimeInterval { 1 }

    /// `at`: opens at this row instead of the current value.
    package init(items: [MenuFieldItem<Value>], selection: Value, at: Value? = nil) {
        self.items = items
        self.selection = selection
        opening = at ?? selection
        openedWithSearch = items.count > MenuFieldModel.searchAbove
        showsSearch = openedWithSearch
        sections = MenuFieldModel.rows(items, query: "")
        highlighted = at ?? start
    }

    private var rows: [MenuFieldItem<Value>] { sections.flatMap(\.items) }

    /// The current value, or the first match of a search.
    private var start: Value? {
        rows.first { $0.isEnabled && (isSearching || $0.value == selection) }?.value
    }

    private var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }

    /// To the next row that can be chosen, down or up; it stays at either end. Without a highlight it starts from the
    /// current value, else from the end it moves away from.
    package mutating func move(_ by: Int) {
        let rows = by > 0 ? rows : rows.reversed()
        let from = rows.firstIndex { $0.value == highlighted ?? selection }.map { $0 + 1 } ?? 0
        if let next = rows[from...].first(where: \.isEnabled) { keyed(to: next.value) }
    }

    /// The search field's text: the highlight goes to the first match.
    package mutating func search(_ query: String) {
        guard query != self.query else { return }
        self.query = query
        sections = MenuFieldModel.rows(items, query: query)
        keyed(to: start)
    }

    /// A key typed in a list without a search field: to the first title that begins with the word typed so far, else to
    /// the first match.
    mutating func type(_ characters: String, at time: TimeInterval) {
        typed = isTyping(at: time) ? typed + characters : characters
        typedAt = time
        let match = rows.first { $0.isEnabled && MenuFieldModel.has(typed, $0.title, anchored: true) }
            ?? MenuFieldModel.rows(items, query: typed).flatMap(\.items).first(where: \.isEnabled)
        if let match { keyed(to: match.value) }
    }

    func isTyping(at time: TimeInterval) -> Bool { !typed.isEmpty && time - typedAt < Self.typingPause }

    /// The pointer is over a row. Until it moves, the highlight stays: the list may have opened under it, or an arrow key
    /// scrolled it.
    mutating func point(at value: Value, pointer: CGPoint) {
        if self.pointer == nil { pointerAtRest = pointer }
        self.pointer = pointer
        guard pointer != pointerAtRest else { return }
        pointerAtRest = nil
        followsKeys = false
        if rows.contains(where: { $0.value == value && $0.isEnabled }) { highlighted = value }
    }

    /// The items or the current value changed while it is open.
    mutating func update(items: [MenuFieldItem<Value>], selection: Value) {
        self.items = items
        self.selection = selection
        if items.count > MenuFieldModel.searchAbove { showsSearch = true }
        sections = MenuFieldModel.rows(items, query: query)
        if !rows.contains(where: { $0.value == highlighted && $0.isEnabled }) { highlighted = start }
    }

    private mutating func keyed(to value: Value?) {
        highlighted = value
        followsKeys = true
        pointerAtRest = pointer
    }
}

/// The list's sizes. It keeps the size it opens with: a search doesn't make it shrink under the pointer.
enum MenuFieldMetrics {
    static let row: CGFloat = 30
    static let detailRow: CGFloat = 44
    static let header: CGFloat = 26
    static let margin: CGFloat = 5
    static let tick: CGFloat = 16
    static let symbol: CGFloat = 18
    static let spacing: CGFloat = 6
    static let inset: CGFloat = 8
    static let accessory: CGFloat = 34
    static let scroller: CGFloat = 15   // takes its own room where scroll bars always show
    static let tallest: CGFloat = 360
    static let widest: CGFloat = 420
    static let narrowest: CGFloat = 160
    static let titleSize: CGFloat = 13
    static let detailSize: CGFloat = 11.5

    static func height<Value>(_ item: MenuFieldItem<Value>) -> CGFloat { item.detail == nil ? row : detailRow }

    /// Of the rows, without the search field: all of them, or as many as fit.
    static func height<Value>(_ items: [MenuFieldItem<Value>]) -> CGFloat {
        let sections = MenuFieldModel.rows(items, query: "")
        let headers = CGFloat(sections.count { $0.title != nil }) * header
        return min(tallest, items.reduce(headers + 2 * margin) { $0 + height($1) })
    }

    /// Room for the longest title and detail, and never narrower than the field.
    static func width<Value>(_ items: [MenuFieldItem<Value>], field: CGFloat, hasAccessory: Bool) -> CGFloat {
        let title = NSFont.systemFont(ofSize: titleSize, weight: .semibold)
        let detail = NSFont.systemFont(ofSize: detailSize)
        func text(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let longest = items.map { item in
            max(text(item.title, title), item.detail.map { text($0, detail) } ?? 0) + (item.symbol == nil ? 0 : symbol + spacing)
        }.max() ?? 0
        let around = 2 * (margin + inset) + tick + spacing + (hasAccessory ? accessory : 0) + (height(items) < tallest ? 0 : scroller)
        return max(field, narrowest, min(widest, (longest + around).rounded(.up) + 1))
    }
}

/// How a row of the list is drawn: the current value has a tick and semibold text, the highlighted row the accent.
struct MenuRowLook: Equatable {
    enum Fill: Equatable { case clear, highlight, pressed }

    var fill: Fill
    var weight: Font.Weight
    var showsTick: Bool
    var opacity: Double

    init(selected: Bool, highlighted: Bool, pressed: Bool, enabled: Bool) {
        fill = !enabled ? .clear : pressed ? .pressed : highlighted ? .highlight : .clear
        weight = selected ? .semibold : .regular
        showsTick = selected
        opacity = enabled ? 1 : 0.4
    }
}
