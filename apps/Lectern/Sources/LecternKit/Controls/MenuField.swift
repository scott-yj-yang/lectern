import AppKit
import SwiftUI

// A field that shows the current value and opens a list to choose another: the Studio's own pop-up button, with sections,
// a line of detail and a search field for long lists.

public struct MenuField<Value: Hashable, Accessory: View>: View {
    private let label: String
    @Binding private var selection: Value
    private let items: [MenuFieldItem<Value>]
    private let placeholder: String
    @Binding private var opensAt: Value?
    private let accessory: (MenuFieldItem<Value>) -> Accessory

    @State private var isOpen = false
    /// Closed from inside the list, not by a click on something else, which may want the focus itself.
    @State private var takesFocusBack = false
    @State private var press = PopoverPress()
    @State private var width: CGFloat = 0
    @FocusState private var isFocused: Bool

    /// `placeholder` shows while the value isn't one of the items. `accessory` stands at the end of each row, outside of
    /// what chooses it: a button there does its own thing and the list stays open. `opensAt`: set to a value, the list opens at
    /// its row; it is nil again once the list has closed.
    public init(_ label: String, selection: Binding<Value>, items: [MenuFieldItem<Value>], placeholder: String = "Choose…",
                opensAt: Binding<Value?> = .constant(nil), @ViewBuilder accessory: @escaping (MenuFieldItem<Value>) -> Accessory) {
        self.label = label
        _selection = selection
        self.items = items
        self.placeholder = placeholder
        _opensAt = opensAt
        self.accessory = accessory
    }

    public var body: some View {
        let current = items.first { $0.value == selection }
        Button { isOpen = press.opens() } label: {
            HStack(spacing: 7) {
                if let symbol = current?.symbol { Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true) }
                Text(current?.title ?? placeholder)
                    .font(current?.font)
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
        .onKeyDown([.downArrow, .return]) { _ in
            isOpen = true
            return .handled
        }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            MenuFieldPopover(label, list: MenuFieldList(items: items, selection: selection, at: opensAt), items: items, selection: selection,
                             width: width, choose: choose, close: close, accessory: accessory)
        }
        .onChange(of: opensAt) { if opensAt != nil { isOpen = true } }
        .onChange(of: isOpen) {
            guard !isOpen else { return }
            opensAt = nil
            press.closed(at: ProcessInfo.processInfo.systemUptime)
            if takesFocusBack { isFocused = true }
            takesFocusBack = false
        }
        .accessibilityLabel(label)
        .accessibilityValue(current?.title ?? placeholder)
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

extension View {
    /// Acts once as a key goes down. While it is held its repeats do nothing, or ⏎ would open the list and choose in it in
    /// turn. They are taken all the same: the Mac beeps at a key nobody takes.
    func onKeyDown(_ keys: Set<KeyEquivalent>, act: @escaping (KeyEquivalent) -> KeyPress.Result) -> some View {
        onKeyPress(keys: keys) { $0.phase == .down ? act($0.key) : .handled }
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
    private let selection: Value
    private let width: CGFloat
    private let choose: (Value) -> Void
    private let close: () -> Void
    private let announce: (String) -> Void
    private let accessory: (MenuFieldItem<Value>) -> Accessory

    @State private var list: MenuFieldList<Value>
    @State private var popover = PopoverWindow()
    /// Where the keyboard is as the list opens: the search field of a long one, the rows of a short one.
    @FocusState private var isFocused: Bool
    /// The search field of a list that became long while it was open.
    @FocusState private var isSearchFocused: Bool

    /// `list` is how it opens; `width` the field's; `announce` has VoiceOver say something.
    package init(_ label: String, list: MenuFieldList<Value>, items: [MenuFieldItem<Value>], selection: Value, width: CGFloat,
                 choose: @escaping (Value) -> Void, close: @escaping () -> Void,
                 announce: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
                 @ViewBuilder accessory: @escaping (MenuFieldItem<Value>) -> Accessory) {
        self.label = label
        self.items = items
        self.selection = selection
        self.width = width
        self.choose = choose
        self.close = close
        self.announce = announce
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
        .onKeyPress(keys: [.upArrow, .downArrow]) { key($0.key) }
        .onKeyDown([.return, .escape]) { key($0) }
        .onChange(of: items) { list.update(items: items, selection: selection) }
        .onChange(of: selection) { list.update(items: items, selection: selection) }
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
            TextField("Search", text: Binding(get: { list.query }, set: { search($0) }))
                .textFieldStyle(.plain)
                .focused(list.openedWithSearch ? $isFocused : $isSearchFocused)
        }
        .font(.system(size: 13))
        .padding(.horizontal, MenuFieldMetrics.margin + MenuFieldMetrics.inset)
        .frame(height: 36)
        .contentShape(Rectangle())
        .onTapGesture { if list.openedWithSearch { isFocused = true } else { isSearchFocused = true } }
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
            .onAppear { proxy.scrollTo(list.opening, anchor: .center) }
            .onChange(of: list.highlighted) { follow(proxy) }
            .onChange(of: list.query) { follow(proxy) }
        }
        .frame(height: MenuFieldMetrics.height(items))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        if list.openedWithSearch {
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
        sayHighlighted()
    }

    private func search(_ query: String) {
        let before = list.highlighted
        list.search(query)
        if list.highlighted != before { sayHighlighted() }
    }

    /// The keyboard stays in the list or its search field: VoiceOver has to be told what ⏎ would choose.
    private func sayHighlighted() {
        if let item = items.first(where: { $0.value == list.highlighted }) {
            announce([item.title, item.detail].compactMap(\.self).joined(separator: ", "))
        }
    }

    private func chooseHighlighted() {
        if let highlighted = list.highlighted { choose(highlighted) }
    }

    private func type(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let now = ProcessInfo.processInfo.systemUptime
        if press.characters == " ", !list.isTyping(at: now) {
            if press.phase == .down { chooseHighlighted() }
        } else {
            list.type(press.characters, at: now)
            sayHighlighted()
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
                Text(item.title).font(item.font ?? .system(size: MenuFieldMetrics.titleSize)).fontWeight(look.weight)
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
