import SwiftUI

/// The Settings window (⌘, and the gears): categories on the left, a few rows of the chosen one on the right. A change
/// applies at once (`SettingsEditor`); only Connection waits for its button.
public struct SettingsWindow: View {
    public static let size = CGSize(width: 720, height: 500)

    private let state: AppState
    /// The categories drawn as if they had the keyboard, which a window that is never shown can't give them.
    private let posesFocused: Bool
    @State private var editor: SettingsEditor
    @State private var connection: ConnectionDraft
    @State private var actions: SettingsActions

    /// In a demo it is a preview's: what Connect saves there is none of the app's own.
    public init(state: AppState) {
        if state.isPreview { self.init(previewing: state) } else {
            self.init(state: state, editor: SettingsEditor(state: state), defaults: .standard, hasSavedKey: false, posesFocused: false)
        }
    }

    /// For snapshots, previews and tests: it reads neither this Mac's connection settings nor its remote key; `hasSavedKey` is
    /// what it is told, until it appears and asks the state's own store. `focused`: the categories have the keyboard, as in
    /// a window that just opened.
    package init(previewing state: AppState, editor: SettingsEditor? = nil, hasSavedKey: Bool = false, focused: Bool = false) {
        // A suite named by a path keeps its plist there, in the temp folder, never in ~/Library/Preferences. Each run has its
        // own, so what Connect saved in an earlier one doesn't show; there is a file only once it saves something.
        let name = "lectern-preview-defaults-\(ProcessInfo.processInfo.processIdentifier)"
        let path = FileManager.default.temporaryDirectory.appending(path: name).path
        self.init(state: state, editor: editor ?? SettingsEditor(state: state), defaults: UserDefaults(suiteName: path) ?? .standard,
                  hasSavedKey: hasSavedKey, posesFocused: focused)
    }

    /// `defaults`: where the connection setting is kept (a preview's is in the temp folder, never this Mac's own).
    private init(state: AppState, editor: SettingsEditor, defaults: UserDefaults, hasSavedKey: Bool, posesFocused: Bool) {
        self.state = state
        self.posesFocused = posesFocused
        _editor = State(initialValue: editor)
        _connection = State(initialValue: ConnectionDraft(state: state, defaults: defaults, hasSavedKey: hasSavedKey))
        _actions = State(initialValue: SettingsActions(state: state))
    }

    public var body: some View {
        let category = state.settingsCategory.kept(remote: state.isRemote)
        HStack(spacing: 0) {
            SettingsSidebar(categories: SettingsCategory.shown(remote: state.isRemote),
                            selection: Binding { category } set: { state.settingsCategory = $0 }, posesFocused: posesFocused)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(category.title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    page(category)
                }
                .padding(24)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(category)   // each from its top
        }
        .frame(minWidth: Self.size.width, idealWidth: Self.size.width, maxWidth: .infinity,
               minHeight: Self.size.height, idealHeight: Self.size.height, maxHeight: .infinity)
        .environment(state)
        .background { WindowReader { [editor] in editor.window = $0 } }
        .navigationTitle("Settings")
        .task {
            async let settings: Void = state.refreshPrefs()
            async let voices: Void = state.loadVoiceLibrary()
            await state.refreshLibrary()
            _ = await (settings, voices)
        }
        // The choice itself, not only what shows: back on another Mac the window stays in Connection.
        .onChange(of: state.isRemote, initial: true) { state.settingsCategory = category }
        .onAppear(perform: connection.reset)
        .onChange(of: state.connectionGeneration) { connection.reset() }
        .onDisappear {
            connection.reset()   // a typed key isn't kept
            Task { await editor.flush() }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                AppActivation.returnToMenuBarIfNoWindows()
            }
        }
    }

    @ViewBuilder private func page(_ category: SettingsCategory) -> some View {
        switch category {
        case .connection: ConnectionSettingsView(draft: connection)
        case .downloads: DownloadsSettings(actions: actions)
        case .voice, .library, .performance:
            if let notice = state.settingsNotice {
                SettingsNoticeView(notice: notice)
            } else if let form = editor.form {
                studioSettings(category, form).id(state.connectionGeneration)   // what is half typed stays with its Studio
            }
        }
    }

    @ViewBuilder private func studioSettings(_ category: SettingsCategory, _ form: SettingsForm) -> some View {
        switch category {
        case .voice: VoiceQualitySettings(form: form)
        case .library: LibrarySettings(form: form, actions: actions)
        default: PerformanceSettings(form: form, actions: actions)
        }
    }
}

/// The categories: one stop for the keyboard, ↑ ↓ move in it.
private struct SettingsSidebar: View {
    var categories: [SettingsCategory]
    @Binding var selection: SettingsCategory
    var posesFocused: Bool

    @FocusState private var isFocused: Bool
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        VStack(spacing: 2) {
            ForEach(categories) { category in
                Button {
                    selection = category
                    isFocused = true
                } label: {
                    Label(category.title, systemImage: category.symbol)
                }
                .buttonStyle(RowStyle(isSelected: category == selection, isFocused: posesFocused || (isFocused && appearsActive)))
                .focusable(false)
                .accessibilityAddTraits(category == selection ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 190)
        .background(.primary.opacity(0.03))
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()   // the chosen row shows it
        .focused($isFocused)
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onAppear { isFocused = true }   // else a text field would take it
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Categories")
    }

    private func move(_ by: Int) -> KeyPress.Result {
        let items = categories.map { ChoiceItem(value: $0, title: $0.title) }
        if let next = ChoiceStep.next(from: selection, in: items, by: by) { selection = next }
        return .handled
    }

    /// The chosen row is filled: blue while the arrow keys move it, grey otherwise.
    private struct RowStyle: ButtonStyle {
        var isSelected: Bool
        var isFocused: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let isBlue = isSelected && isFocused
            ActionBody(configuration: configuration, shape: shape) { look in
                configuration.label
                    .labelStyle(CategoryLabel())
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isBlue ? .white : .primary)
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background {
                        if isBlue {
                            shape.fill(Tint.blue).overlay(shape.fill(.black.opacity(PrimaryActionStyle.shade(look))))
                        } else {
                            shape.fill(.primary.opacity((isSelected ? 0.10 : 0) + (look == .pressed ? 0.10 : look == .hover ? 0.05 : 0)))
                        }
                    }
            }
        }
    }

    private struct CategoryLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 8) {
                configuration.icon.frame(width: 20)
                configuration.title.lineLimit(1)
            }
            .font(.system(size: 13))
        }
    }
}

#Preview("Settings") {
    SettingsWindow(previewing: PreviewData.appState())
}
