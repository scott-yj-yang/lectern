import SwiftUI

// Changing how a book will sound: a take's style, or your own.

/// The copy the style editor works on. The style itself changes only when the copy is used.
public struct StyleDraft: Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case take, custom }

    /// The style as it is.
    public let style: BookStyle
    public var kind: Kind
    public var takeID: String?
    public var custom: StyleSettings
    /// What Custom started from.
    private let start: StyleSettings
    /// Your own settings from before, where Custom doesn't start from them: offered there until they are used.
    public private(set) var earlier: StyleSettings?

    /// `custom`: what Custom starts from while the style is a take's (`BookStyle.customSettings`). `kept`: your own settings
    /// from before, if there are any. `choosingVoice`: opened to replace a voice that is gone, which a take's settings
    /// can't; Custom starts from the style itself then.
    public init(style: BookStyle, custom: StyleSettings, kept: StyleSettings? = nil, choosingVoice: Bool = false) {
        self.style = style
        if case .take(let id) = style.source, !choosingVoice {
            (kind, takeID, start) = (.take, id, custom)
        } else {
            (kind, takeID, start) = (.custom, nil, style.settings)
        }
        self.custom = start
        earlier = kept == start ? nil : kept
    }

    init(_ own: BookStyleState, choosingVoice: Bool = false) {
        self.init(style: own.style, custom: own.custom, kept: own.kept, choosingVoice: choosingVoice)
    }

    mutating func useEarlier() {
        if let earlier { custom = earlier }
        earlier = nil
    }

    /// What was set under Custom here, also when a take is used in the end; nil when nothing was.
    var typed: StyleSettings? { custom == start ? nil : custom }

    /// The settings as chosen now; nil without a take.
    public func settings(takes: [Take]) -> StyleSettings? { chosen(takes)?.settings }

    private func chosen(_ takes: [Take]) -> BookStyle? {
        guard kind == .take else { return BookStyle(source: .custom, settings: custom) }
        return takes.first { $0.id == takeID }.map { BookStyle(source: .take(id: $0.id), settings: $0.settings) }
    }

    /// There is something to use, and its voice is there.
    public func canUse(takes: [Take], voices: [Voice]) -> Bool {
        chosen(takes).map { StyleText.missingVoice($0.settings.voice, in: voices) == nil } ?? false
    }

    /// What the book's style becomes; nil when nothing new was chosen.
    public func result(takes: [Take]) -> BookStyle? {
        guard let chosen = chosen(takes) else { return nil }
        if chosen.source == style.source { return chosen.source == .custom && chosen.settings != style.settings ? chosen : nil }
        // The last render's or the default settings, left as they are.
        if case .take = style.source { return chosen }
        return chosen.source == .custom && chosen.settings == style.settings ? nil : chosen
    }

    public struct TakeGroup: Identifiable, Equatable {
        public var title: String?
        public var takes: [Take]
        public var id: String { title ?? "" }
    }

    /// The takes a render can use: the starred ones, then the others.
    public static func groups(_ takes: [Take]) -> [TakeGroup] {
        let choices = RenderPlan.takeChoices(takes)
        let starred = choices.filter(\.favorite), others = choices.filter { !$0.favorite }
        guard !starred.isEmpty, !others.isEmpty else { return choices.isEmpty ? [] : [TakeGroup(takes: choices)] }
        return [TakeGroup(title: "Starred", takes: starred), TakeGroup(title: "Other takes", takes: others)]
    }
}

/// Render's style editor, open for a book.
public struct StyleEdit: Identifiable, Equatable, Sendable {
    public var bookID: String
    /// Opened because the voice is gone.
    public var choosingVoice: Bool
    public var id: String { bookID }

    public init(bookID: String, choosingVoice: Bool = false) {
        self.bookID = bookID
        self.choosingVoice = choosingVoice
    }
}

/// Render's Change…, over the Studio's window: whatever becomes of the page behind it, it stays until you close it.
struct StyleEditSheet: View {
    @Environment(AppState.self) private var state
    var edit: StyleEdit
    /// As it was at first: with the Studio out of reach the library may be without it.
    @State private var opened: Book?

    var body: some View {
        if let book = state.book(id: edit.bookID) ?? opened {
            StyleEditor(book: book, draft: StyleDraft(state.styleState(book.id), choosingVoice: edit.choosingVoice)) { draft, _ in
                state.use(draft, bookID: book.id)
            }
            .onAppear { opened = book }
        }
    }
}

/// The sheet behind Change…: a take's style, or your own. It works on a copy.
struct StyleEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var book: Book
    /// The list this book is in has others, which can get the same style (Add to Queue).
    var hasOthers: Bool
    /// The copy, and whether it is for every book in the list.
    var use: (StyleDraft, _ forEveryBook: Bool) -> Void

    @State private var draft: StyleDraft
    @State private var forEveryBook = false
    @State private var detailsExpanded = false

    init(book: Book, draft: StyleDraft, hasOthers: Bool = false, use: @escaping (StyleDraft, _ forEveryBook: Bool) -> Void) {
        self.book = book
        self.hasOthers = hasOthers
        self.use = use
        _draft = State(initialValue: draft)
    }

    var body: some View {
        let takes = state.takes(for: book.id)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("How it will sound").font(.system(size: 16, weight: .semibold))
                    Text(book.title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                ChoiceBar("Style", selection: $draft.kind, items: [
                    ChoiceItem(value: .take, title: "From a take", symbol: "waveform"),
                    ChoiceItem(value: .custom, title: "Custom", symbol: "slider.horizontal.3"),
                ])
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            Divider()
            ScrollView {
                Group {
                    switch draft.kind {
                    case .take: StyleTakes(takes: takes, empty: noTakes, chosen: $draft.takeID)
                    case .custom:
                        VStack(alignment: .leading, spacing: 18) {
                            if let earlier = draft.earlier {
                                EarlierSettings(settings: earlier) {
                                    TypedNumber.take()   // of the settings that go
                                    draft.useEarlier()
                                }
                            }
                            StyleControls(settings: $draft.custom, language: book.textLanguage, palette: state.palette, detailsExpanded: $detailsExpanded)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 400)
            Divider()
            HStack(spacing: 10) {
                if hasOthers {
                    SwitchRow(title: "Use it for every book in this list", isOn: $forEveryBook).fixedSize()
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryActionStyle(height: PrimaryActionStyle.height, padding: 16))
                    .keyboardShortcut(.cancelAction)
                Button("Use This Style") {
                    TypedNumber.take()
                    use(draft, forEveryBook)
                    dismiss()
                }
                .buttonStyle(PrimaryActionStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canUse(takes: takes, voices: state.voices))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 560)
        // Opening, a sheet gives its first text field the focus with all of its text selected: the next key would replace
        // the direction.
        .background { WindowReader { window in Task { window?.makeFirstResponder(nil) } } }
    }

    /// What stands where there are no takes.
    private var noTakes: String {
        if state.takes[book.id] != nil {
            "No finished takes yet. Make a few in Tune and compare them, or set the style yourself under Custom."
        } else if state.failedReads[.takes(book.id)] != nil {
            "Couldn't read this book's takes. You can set the style yourself under Custom."
        } else {
            "Reading this book's takes…"
        }
    }
}

/// Your own settings from before, one click away while Custom shows the style as it is.
private struct EarlierSettings: View {
    @Environment(AppState.self) private var state
    var settings: StyleSettings
    var use: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your own settings from before").font(.system(size: 13, weight: .semibold))
                Text("\(StyleText.level(settings)) · \(state.voiceName(settings.voice))").font(.system(size: 12))
                Text(StyleText.direction(settings)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Use These", action: use)
                .buttonStyle(SecondaryActionStyle())
                .fixedSize()
                .accessibilityLabel("Use your own settings from before")
        }
        .styleCardSurface()
    }
}

/// The takes to choose from, starred first.
private struct StyleTakes: View {
    var takes: [Take]
    /// Said when there are none.
    var empty: String
    @Binding var chosen: String?

    var body: some View {
        let groups = StyleDraft.groups(takes)
        if groups.isEmpty {
            Text(empty)
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(groups) { group in
                    if let title = group.title {
                        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.top, group.id == groups.first?.id ? 0 : 8)
                    }
                    ForEach(group.takes) { take in
                        StyleTakeCard(take: take, isSelected: take.id == chosen) { chosen = take.id }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Takes")
        }
    }
}

/// One take: a click anywhere chooses it, ▶ plays it.
private struct StyleTakeCard: View {
    @Environment(AppState.self) private var state
    var take: Take
    var isSelected: Bool
    var choose: () -> Void

    var body: some View {
        let missing = StyleText.missingVoice(take.settings.voice, in: state.voices)
        HStack(alignment: .top, spacing: 12) {
            PlayTakeButton(take: take, isQuiet: true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(take.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if take.hasCustomName { Text("Take \(take.number)").font(.system(size: 12)).foregroundStyle(.secondary) }
                    if take.favorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Tint.orange) }
                }
                Text("\(StyleText.level(take.settings)) · \(state.voiceName(take.settings.voice))").font(.system(size: 12))
                Text(StyleText.direction(take.settings)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                if let missing { WarningLine(missing) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 24)   // the tick's
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(12)
        .background {
            Button(action: choose) { Color.clear }
                .buttonStyle(CardStyle(isSelected: isSelected))
                .disabled(missing != nil)
                .accessibilityLabel(take.hasCustomName ? "\(take.displayName), take \(take.number)" : take.displayName)
                .accessibilityValue([take.favorite ? "Starred" : nil, StyleText.level(take.settings), state.voiceName(take.settings.voice),
                                     StyleText.direction(take.settings), missing].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private struct CardStyle: ButtonStyle {
        var isSelected: Bool

        func makeBody(configuration: Configuration) -> some View {
            ActionBody(configuration: configuration, shape: RoundedRectangle(cornerRadius: 10, style: .continuous)) { look in
                Color.clear
                    .background { CardSurface(isSelected: isSelected, look: look) }
                    .overlay(alignment: .topTrailing) {
                        if isSelected { ChosenTick().font(.system(size: 15)).padding(10) }
                    }
            }
        }
    }
}
