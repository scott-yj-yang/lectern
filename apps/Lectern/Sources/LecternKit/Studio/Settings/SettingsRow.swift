import SwiftUI

// What the categories are made of: groups of rows, one line each, with the explanation behind the ⓘ.

/// Rows that belong together on one surface, under a quiet title.
struct SettingsGroup<Rows: View>: View {
    private static var inset: CGFloat { 14 }

    private let title: String?
    private let rows: Rows

    init(_ title: String? = nil, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.rows = rows()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            if let title { SettingsGroupTitle(title) }
            VStack(spacing: 0) {
                Group(subviews: rows) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider().padding(.horizontal, Self.inset) }
                        row.padding(.horizontal, Self.inset)
                    }
                }
            }
            .padding(.vertical, 3)
            .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 1))
        }
    }
}

struct SettingsGroupTitle: View {
    private let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A setting: its name on the left, its control on the right, and under them why the last change wasn't saved. For one
/// that is on or off, `SettingsSwitch`.
struct SettingsRow<Content: View>: View {
    private let title: String
    private let info: String?
    private let error: String?
    private let content: Content

    @Environment(\.isEnabled) private var isEnabled

    init(title: String, info: String? = nil, error: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.info = info
        self.error = error
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    Text(title).font(.system(size: 13)).opacity(isEnabled ? 1 : 0.4)
                    // Also in a row that is off, when one wants to know why.
                    if let info { InfoButton(text: info, about: title).environment(\.isEnabled, true) }
                }
                .fixedSize()
                Spacer(minLength: 4)
                content
            }
            .frame(minHeight: SettingsMetrics.row)
            if let error { SettingsError(error).padding(.bottom, 10) }
        }
    }
}

/// A setting that is on or off: the whole row switches it.
struct SettingsSwitch: View {
    var title: String
    var info: String
    var error: String?
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SwitchRow(title: title, info: info, isOn: $isOn).frame(minHeight: SettingsMetrics.row)
            if let error { SettingsError(error).padding(.bottom, 10) }
        }
    }
}

enum SettingsMetrics {
    static let row: CGFloat = 42
    /// Of the menus on the right.
    static let field: CGFloat = 230
    /// Of the text fields, which hold addresses and long names.
    static let textField: CGFloat = 290
}

/// Why the row's change wasn't saved, or what went wrong with what it is about.
struct SettingsError: View {
    private let text: String
    init(_ text: String) { self.text = text }

    /// Red that can be read this small: `Tint.red` is 3.3:1 on a light surface.
    private static let red = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.45, blue: 0.41, alpha: 1) : NSColor(srgbRed: 0.77, green: 0.10, blue: 0.12, alpha: 1)
    })

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true).accessibilityLabel("Error: \(text)")
        }
        .font(.system(size: 12))
        .foregroundStyle(Self.red)
        // The focus is in the control above, which doesn't say it.
        .onChange(of: text, initial: true) { AccessibilityNotification.Announcement("Error: \(text)").post() }
    }
}

/// What a row says where another has a control. Too long, it loses its middle: a path is known by its ends.
struct SettingsValue: View {
    private let text: String
    init(_ text: String) { self.text = text }

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(text)
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .opacity(isEnabled ? 1 : 0.4)
            .help(text)
    }
}

/// How the window's text fields look. The first click, anywhere on one, selects all of its text; the next is the field's own.
struct SettingsFieldStyle: ViewModifier {
    var isFocused: Bool
    var focus: () -> Void

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content
            .textFieldStyle(.plain)
            .labelsHidden()
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(shape.fill(.primary.opacity(0.08)))
            .overlay {
                if isFocused {
                    FocusRing(shape: shape)   // a plain text field has none
                } else {
                    Color.clear.contentShape(shape).onTapGesture(perform: focus).pointerStyle(.horizontalText).accessibilityHidden(true)
                }
            }
    }
}

/// The name half typed in a `SettingsNameField`. A field hears a moment late that it lost the focus, and later still in a
/// busy app: one that quits takes the name itself.
@MainActor
enum TypedName {
    fileprivate static let half = HalfTyped()

    static func take() { half.take() }
}

/// A name that is saved whole: on ⏎, or when the field loses the focus or goes. Esc puts the old one back. The old one goes
/// to the binding too, which knows that it is no change: after a refusal it is an answer.
struct SettingsNameField: View {
    var label: String
    @Binding var text: String

    /// What is being typed; nil shows the saved one.
    @State private var draft: String?
    @State private var id = UUID()
    @FocusState private var isEditing: Bool

    var body: some View {
        TextField(label, text: Binding(get: { draft ?? text }, set: { draft = $0 }))
            .focused($isEditing)
            .modifier(SettingsFieldStyle(isFocused: isEditing) { isEditing = true })
            .onSubmit {
                draft = draft ?? text
                isEditing = false
            }
            .onKeyPress(.escape) {
                draft = text
                isEditing = false
                return .handled
            }
            .onChange(of: isEditing) { if !isEditing { commit() } }
            .onChange(of: draft) { if draft == nil { TypedName.half.isDone(in: id) } else { TypedName.half.isTyped(in: id, commit: commit) } }
            .onDisappear {
                commit()
                TypedName.half.isDone(in: id)
            }
            .help(draft ?? text)   // a name longer than the field
            .accessibilityLabel(label)
    }

    private func commit() {
        guard let typed = draft?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        draft = nil
        text = typed
    }
}
