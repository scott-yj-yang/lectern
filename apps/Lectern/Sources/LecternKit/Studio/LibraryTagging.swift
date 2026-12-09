import SwiftUI

// Reading status and tags, set on one library item or several (Library's toolbar and context menu, the
// sidebar, Home's cards, the book page's toolbar). "Auto-discovered" is not a tag: it is shown as a fixed chip.

/// Set Status ▸ — the four statuses and No status, with a checkmark on the one every item shares.
struct ReadingStatusMenu: View {
    @Environment(AppState.self) private var state
    var keys: [String]
    /// The menu's own label shows the status (the book page's toolbar); else "Set Status".
    var showsStatus = false

    var body: some View {
        let common = LibraryModel.commonStatus(state.libraryItems(keys: keys))
        Menu {
            ForEach(ReadingStatus.choices, id: \.self) { status in
                Toggle(status.title, isOn: Binding(get: { common == .some(status) },
                                                   set: { _ in Task { await state.setReadingStatus(status, keys: keys) } }))
            }
            Divider()
            Toggle(ReadingFilter.noStatus.title, isOn: Binding(get: { common == .some(nil) },
                                                               set: { _ in Task { await state.setReadingStatus(nil, keys: keys) } }))
        } label: {
            if showsStatus {
                Label(label(common), systemImage: ReadingStatusChip.icon(common ?? nil))
            } else {
                Text("Set Status")
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(keys.isEmpty)
        .help("Your reading status: To read, Reading, Finished or Abandoned")
    }

    private func label(_ common: ReadingStatus??) -> String {
        switch common {
        case .some(.some(let s)) where s != .unknown: return s.title
        case .some: return ReadingFilter.noStatus.title
        case .none: return "Mixed"
        }
    }
}

/// Tags ▸ — every tag with a checkmark where all items have it (choosing one adds or removes it on all),
/// New Tag… and Manage Tags….
struct TagsMenu: View {
    @Environment(AppState.self) private var state
    var keys: [String]
    var title = "Tags"

    var body: some View {
        let items = state.libraryItems(keys: keys)
        let tags = state.libraryInfo?.tags ?? []
        Menu {
            ForEach(tags, id: \.self) { tag in
                let mark = LibraryModel.tagState(tag, in: items)
                Toggle(mark == .someItems ? "\(tag) (some)" : tag,
                       isOn: Binding(get: { mark == .everyItem }, set: { _ in Task { await state.toggleTag(tag, keys: keys) } }))
            }
            if !tags.isEmpty { Divider() }
            Button("New Tag…") { state.tagSheet = .new(keys) }
            Button("Manage Tags…") { state.tagSheet = .manage }
                .disabled(tags.isEmpty)
        } label: {
            Label(title, systemImage: "tag")
        }
        .disabled(keys.isEmpty)
        .help("Your own tags; a book can have up to 20")
    }
}

/// A reading status as a small chip (Library rows).
struct ReadingStatusChip: View {
    var status: ReadingStatus?

    var body: some View {
        if let status, status != .unknown {
            Label(status.title, systemImage: Self.icon(status))
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .foregroundStyle(Self.color(status))
                .background(Capsule().fill(Self.color(status).opacity(0.14)))
                .fixedSize()
        } else {
            Text("—").foregroundStyle(.tertiary).accessibilityLabel(ReadingFilter.noStatus.title)
        }
    }

    static func icon(_ status: ReadingStatus?) -> String {
        switch status {
        case .toRead?: return "bookmark"
        case .reading?: return "book"
        case .finished?: return "checkmark.circle"
        case .abandoned?: return "xmark.circle"
        default: return "circle.dashed"
        }
    }

    static func color(_ status: ReadingStatus) -> Color {
        switch status {
        case .toRead: return Tint.blue
        case .reading: return Tint.purple
        case .finished: return Tint.green
        case .abandoned, .unknown: return .secondary
        }
    }
}

/// Tag chips: the fixed "Auto-discovered" chip first, then the item's own tags; as many as fit, then "+N".
struct TagChips: View {
    var item: LibraryItem

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((0...min(item.tags.count, 4)).reversed(), id: \.self) { shown in chips(shown) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .help(([item.autoDiscovered ? LibraryModel.autoDiscoveredTag : nil] + item.tags.map(Optional.some))
            .compactMap { $0 }.joined(separator: ", "))
    }

    private func chips(_ shown: Int) -> some View {
        HStack(spacing: 4) {
            if item.autoDiscovered {
                chip(LibraryModel.autoDiscoveredTag, icon: "sparkle.magnifyingglass", color: Tint.orange)
            }
            ForEach(item.tags.prefix(shown), id: \.self) { chip($0, icon: nil, color: .secondary) }
            if item.tags.count > shown {
                Text("+\(item.tags.count - shown)").font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize()
            }
        }
        .lineLimit(1)
    }

    private func chip(_ text: String, icon: String?, color: Color) -> some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).imageScale(.small) }
            Text(text)
        }
        .font(.system(size: 10.5, weight: .medium))
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .foregroundStyle(color)
        .background(Capsule().strokeBorder(color.opacity(0.45), lineWidth: 0.8))
        .fixedSize()
    }
}

/// New Tag…: a name, added to the chosen items.
struct NewTagSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var keys: [String]
    @State private var name = ""

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved = trimmed.caseInsensitiveCompare(LibraryModel.autoDiscoveredTag) == .orderedSame
        VStack(alignment: .leading, spacing: 12) {
            Text(keys.count == 1 ? "New Tag" : "New Tag for \(keys.count) Books").font(.system(size: 15, weight: .semibold))
            TextField("Tag name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            if reserved {
                Text("“\(LibraryModel.autoDiscoveredTag)” is set by Lectern.").font(.system(size: 11)).foregroundStyle(.red)
            } else if trimmed.count > 40 {
                Text("A tag can be at most 40 characters long.").font(.system(size: 11)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Add Tag", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || reserved || trimmed.count > 40)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func add() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40,
              trimmed.caseInsensitiveCompare(LibraryModel.autoDiscoveredTag) != .orderedSame else { return }
        Task { await state.changeTags(add: [trimmed], remove: [], keys: keys) }
        dismiss()
    }
}

/// Manage Tags…: every tag with how many books carry it; rename (merging into a tag that exists) or delete,
/// across the whole library.
struct ManageTagsSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var editing: String?
    @State private var newName = ""

    var body: some View {
        let counts = LibraryModel.tagCounts(state.libraryInfo?.items ?? [])
        let tags = state.libraryInfo?.tags ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Tags").font(.system(size: 15, weight: .semibold))
            if tags.isEmpty {
                Text("No tags yet. Choose Tags › New Tag… on a book.").foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(tags, id: \.self) { tag in
                        HStack {
                            if editing == tag {
                                TextField("Name", text: $newName)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { rename(tag) }
                                Button("Rename") { rename(tag) }
                                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                                Button("Cancel") { editing = nil }
                            } else {
                                Text(tag)
                                Spacer()
                                Text("\(counts[tag] ?? 0) book\(counts[tag] == 1 ? "" : "s")").foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Button("Rename…") { editing = tag; newName = tag }
                                Button(role: .destructive) { Task { await state.deleteTag(tag) } } label: { Image(systemName: "trash") }
                                    .help("Remove “\(tag)” from every book")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .frame(minHeight: 160, maxHeight: 320)
                Text("Renaming to a tag that exists merges the two.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func rename(_ tag: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = nil
        guard !name.isEmpty, name != tag else { return }
        Task { await state.renameTag(from: tag, to: name) }
    }
}
