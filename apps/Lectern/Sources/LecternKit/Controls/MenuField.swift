import AppKit
import SwiftUI

// A field that shows the current value and opens a list to choose another: the Studio's own pop-up button, with sections,
// a line of detail and a search field for long lists.

public struct MenuFieldItem<Value: Hashable>: Identifiable, Equatable {
    /// Unique in its list.
    public var value: Value
    public var title: String
    public var detail: String?
    /// The heading it stands under. Sections come in the order of their first items; items without one are together too.
    public var section: String?
    public var symbol: String?
    public var isEnabled: Bool
    public var id: Value { value }

    public init(value: Value, title: String, detail: String? = nil, section: String? = nil, symbol: String? = nil,
                isEnabled: Bool = true) {
        self.value = value
        self.title = title
        self.detail = detail
        self.section = section
        self.symbol = symbol
        self.isEnabled = isEnabled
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
    let selection: Value
    private(set) var query = ""
    private(set) var sections: [MenuFieldSection<Value>]
    /// The row ⏎ chooses. Nil when the current value can't be chosen: ⏎ right after opening never changes the value.
    private(set) var highlighted: Value?
    /// The highlight went where a key took it, so it has to be in sight. The pointer only takes it to rows that are.
    private(set) var followsKeys = false

    private var typed = ""
    private var typedAt: TimeInterval = 0
    private var pointer: CGPoint?
    /// Where the pointer lay when a key moved the highlight.
    private var pointerAtKey: CGPoint?

    /// Letters typed with less than this between them are one word.
    private static var typingPause: TimeInterval { 1 }

    package init(items: [MenuFieldItem<Value>], selection: Value) {
        self.items = items
        self.selection = selection
        sections = MenuFieldModel.rows(items, query: "")
        highlighted = start
    }

    var showsSearch: Bool { items.count > MenuFieldModel.searchAbove }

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

    /// The pointer is over a row. When only the list moved under it (an arrow key scrolled), the highlight stays.
    mutating func point(at value: Value, pointer: CGPoint) {
        self.pointer = pointer
        guard pointer != pointerAtKey else { return }
        pointerAtKey = nil
        followsKeys = false
        if rows.contains(where: { $0.value == value && $0.isEnabled }) { highlighted = value }
    }

    /// The items changed while it is open.
    mutating func update(items: [MenuFieldItem<Value>]) {
        self.items = items
        sections = MenuFieldModel.rows(items, query: query)
        if !rows.contains(where: { $0.value == highlighted && $0.isEnabled }) { highlighted = start }
    }

    private mutating func keyed(to value: Value?) {
        highlighted = value
        followsKeys = true
        pointerAtKey = pointer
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

public struct MenuField<Value: Hashable, Accessory: View>: View {
    private let label: String
    @Binding private var selection: Value
    private let items: [MenuFieldItem<Value>]
    private let placeholder: String
    private let accessory: (MenuFieldItem<Value>) -> Accessory

    @State private var isOpen = false
    /// Closed from inside the list, not by a click on something else, which may want the focus itself.
    @State private var takesFocusBack = false
    @State private var press = PopoverPress()
    @State private var width: CGFloat = 0
    @FocusState private var isFocused: Bool

    /// `placeholder` shows while the value isn't one of the items. `accessory` stands at the end of each row, outside of
    /// what chooses it: a button there does its own thing and the list stays open.
    public init(_ label: String, selection: Binding<Value>, items: [MenuFieldItem<Value>], placeholder: String = "Choose…",
                @ViewBuilder accessory: @escaping (MenuFieldItem<Value>) -> Accessory) {
        self.label = label
        _selection = selection
        self.items = items
        self.placeholder = placeholder
        self.accessory = accessory
    }

    public var body: some View {
        let current = items.first { $0.value == selection }
        Button { isOpen = press.opens() } label: {
            HStack(spacing: 7) {
                if let symbol = current?.symbol { Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true) }
                Text(current?.title ?? placeholder)
                    .foregroundStyle(current == nil ? .secondary : .primary)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(MenuFieldStyle(isOpen: isOpen) { press.begin(isOpen: isOpen, at: ProcessInfo.processInfo.systemUptime) })
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .focused($isFocused)
        .onKeyPress(.downArrow) { open() }
        .onKeyPress(.return) { open() }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            MenuFieldPopover(label, list: MenuFieldList(items: items, selection: selection), items: items, width: width,
                             choose: choose, close: close, accessory: accessory)
        }
        .onChange(of: isOpen) {
            guard !isOpen else { return }
            press.closed(at: ProcessInfo.processInfo.systemUptime)
            if takesFocusBack { isFocused = true }
            takesFocusBack = false
        }
        .accessibilityLabel(label)
        .accessibilityValue(current?.title ?? placeholder)
    }

    private func open() -> KeyPress.Result {
        isOpen = true
        return .handled
    }

    private func choose(_ value: Value) {
        if value != selection { selection = value }
        close()
    }

    private func close() {
        takesFocusBack = true
        isOpen = false
    }
}

extension MenuField where Accessory == EmptyView {
    public init(_ label: String, selection: Binding<Value>, items: [MenuFieldItem<Value>], placeholder: String = "Choose…") {
        self.init(label, selection: selection, items: items, placeholder: placeholder) { _ in EmptyView() }
    }
}

/// A click on the button of an open popover closes it. The popover may already be closing by itself when the button hears
/// of the click, which must not open it again.
struct PopoverPress {
    private static let justNow: TimeInterval = 0.25

    private var closedAt: TimeInterval?
    private var isDown = false
    private var closes = false

    /// The button went down.
    mutating func begin(isOpen: Bool, at time: TimeInterval) {
        isDown = true
        closes = isOpen || closedAt.map { time - $0 < Self.justNow } == true
    }

    mutating func closed(at time: TimeInterval) {
        closedAt = time
        if isDown { closes = true }
    }

    /// The button's action: whether the popover is open after it.
    mutating func opens() -> Bool {
        defer { (isDown, closes) = (false, false) }
        return !closes
    }
}

private struct MenuFieldStyle: ButtonStyle {
    var isOpen: Bool
    var pressed: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ActionBody(configuration: configuration, shape: shape) { look in
            configuration.label
                .font(.system(size: 13))
                .lineLimit(1)
                .padding(.leading, 11)
                .padding(.trailing, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 32)
                .foregroundStyle(.primary)
                .background { shape.fill(.primary.opacity(look == .pressed ? 0.20 : look == .hover || isOpen ? 0.14 : 0.08)) }
        }
        .onChange(of: configuration.isPressed) { if configuration.isPressed { pressed() } }
    }
}

/// What the popover holds: the search field and the rows.
package struct MenuFieldPopover<Value: Hashable, Accessory: View>: View {
    private let label: String
    private let items: [MenuFieldItem<Value>]
    private let width: CGFloat
    private let choose: (Value) -> Void
    private let close: () -> Void
    private let accessory: (MenuFieldItem<Value>) -> Accessory

    @State private var list: MenuFieldList<Value>
    @State private var popover = PopoverWindow()
    @FocusState private var isFocused: Bool

    /// `list` is how it opens; `width` the field's.
    package init(_ label: String, list: MenuFieldList<Value>, items: [MenuFieldItem<Value>], width: CGFloat,
                 choose: @escaping (Value) -> Void, close: @escaping () -> Void,
                 @ViewBuilder accessory: @escaping (MenuFieldItem<Value>) -> Accessory) {
        self.label = label
        self.items = items
        self.width = width
        self.choose = choose
        self.close = close
        self.accessory = accessory
        _list = State(initialValue: list)
    }

    package var body: some View {
        VStack(spacing: 0) {
            if list.showsSearch {
                search
                Divider()
            }
            rows
        }
        .frame(width: MenuFieldMetrics.width(items, field: width, hasAccessory: Accessory.self != EmptyView.self))
        .background { WindowReader { [popover] in popover.window = $0 } }
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape]) { key($0.key) }
        .onChange(of: items) { list.update(items: items) }
        .task {
            // Scrolling to the current value as the list appears can lose the focus again: asked until it stays.
            for _ in 0..<20 where !isFocused {
                isFocused = true
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search", text: Binding(get: { list.query }, set: { list.search($0) }))
                .textFieldStyle(.plain)
                .focused($isFocused)
        }
        .font(.system(size: 13))
        .padding(.horizontal, MenuFieldMetrics.margin + MenuFieldMetrics.inset)
        .frame(height: 36)
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }

    @ViewBuilder private var rows: some View {
        let scroll = ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(list.sections) { section in
                        if let title = section.title { header(title) }
                        ForEach(section.items) { row($0) }
                    }
                    if list.sections.isEmpty { noMatch }
                }
                .padding(MenuFieldMetrics.margin)
            }
            .onAppear { proxy.scrollTo(list.selection, anchor: .center) }
            .onChange(of: list.highlighted) { follow(proxy) }
            .onChange(of: list.query) { follow(proxy) }
        }
        .frame(height: MenuFieldMetrics.height(items))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        if list.showsSearch {
            scroll
        } else {
            scroll
                .focusable()
                .focusEffectDisabled()
                .focused($isFocused)
                .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols).union(.whitespaces)) { type($0) }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, MenuFieldMetrics.inset)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: MenuFieldMetrics.header, alignment: .bottomLeading)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: MenuFieldItem<Value>) -> some View {
        MenuFieldRow(item: item, isSelected: item.value == list.selection, isHighlighted: item.value == list.highlighted,
                     choose: { choose(item.value) }, accessory: accessory)
            .onContinuousHover(coordinateSpace: .global) { phase in
                if case .active(let pointer) = phase { list.point(at: item.value, pointer: pointer) }
            }
            .id(item.value)
    }

    private var noMatch: some View {
        Text("No matches for “\(list.query.trimmingCharacters(in: .whitespaces))”")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, MenuFieldMetrics.inset)
            .frame(maxWidth: .infinity, minHeight: MenuFieldMetrics.row)
    }

    private func follow(_ proxy: ScrollViewProxy) {
        if list.followsKeys, let highlighted = list.highlighted { proxy.scrollTo(highlighted) }
    }

    private func key(_ key: KeyEquivalent) -> KeyPress.Result {
        guard !popover.isComposing else { return .ignored }
        switch key {
        case .upArrow: move(-1)
        case .downArrow: move(1)
        case .return: chooseHighlighted()
        default: close()
        }
        return .handled
    }

    private func move(_ by: Int) {
        list.move(by)
        // The keys stay in the list or its search field: VoiceOver has to be told where they went.
        if let item = items.first(where: { $0.value == list.highlighted }) {
            AccessibilityNotification.Announcement([item.title, item.detail].compactMap(\.self).joined(separator: ", ")).post()
        }
    }

    private func chooseHighlighted() {
        if let highlighted = list.highlighted { choose(highlighted) }
    }

    private func type(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let now = ProcessInfo.processInfo.systemUptime
        if press.characters == " ", !list.isTyping(at: now) {
            chooseHighlighted()
        } else {
            list.type(press.characters, at: now)
        }
        return .handled
    }
}

@MainActor private final class PopoverWindow {
    weak var window: NSWindow?

    /// An input method is making characters of what is typed (Pinyin, say): ↑ ↓ ⏎ and esc are for that.
    var isComposing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }
}

private struct MenuFieldRow<Value: Hashable, Accessory: View>: View {
    var item: MenuFieldItem<Value>
    var isSelected: Bool
    var isHighlighted: Bool
    var choose: () -> Void
    var accessory: (MenuFieldItem<Value>) -> Accessory

    @State private var isPressed = false
    @Environment(\.controlPose) private var pose

    var body: some View {
        let look = MenuRowLook(selected: isSelected, highlighted: isHighlighted, pressed: isPressed || (isHighlighted && pose.pressed),
                               enabled: item.isEnabled)
        HStack(spacing: 0) {
            Button(action: choose) { content(look) }
                .buttonStyle(RowStyle(isPressed: $isPressed))
                .focusable(false)
                .disabled(!item.isEnabled)
                .accessibilityLabel(item.title)
                .accessibilityValue(item.detail ?? "")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            accessory(item)
        }
        .padding(.trailing, Accessory.self == EmptyView.self ? 0 : 3)
        .frame(height: MenuFieldMetrics.height(item))
        .background { MenuRowFill(fill: look.fill) }
    }

    private func content(_ look: MenuRowLook) -> some View {
        HStack(spacing: MenuFieldMetrics.spacing) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .opacity(look.showsTick ? 1 : 0)
                .frame(width: MenuFieldMetrics.tick)
            if let symbol = item.symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: MenuFieldMetrics.symbol)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: MenuFieldMetrics.titleSize, weight: look.weight))
                if let detail = item.detail {
                    Text(detail).font(.system(size: MenuFieldMetrics.detailSize)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
        .padding(.horizontal, MenuFieldMetrics.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .opacity(look.opacity)
        .contentShape(Rectangle())
    }

    private struct RowStyle: ButtonStyle {
        @Binding var isPressed: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onChange(of: configuration.isPressed) { isPressed = configuration.isPressed }
        }
    }
}

private struct MenuRowFill: View {
    var fill: MenuRowLook.Fill
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Tint.blue.opacity(opacity))
    }

    private var opacity: Double {
        switch fill {
        case .clear: 0
        case .highlight: scheme == .dark ? 0.34 : 0.18
        case .pressed: scheme == .dark ? 0.50 : 0.32
        }
    }
}
