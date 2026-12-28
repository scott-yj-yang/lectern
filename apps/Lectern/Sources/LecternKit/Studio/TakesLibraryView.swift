import SwiftUI

/// The Tune inspector's Takes tab: takes grouped by the passage they read (newest first), with
/// filters, play, ★, the A/B pair, rename and delete.
struct TakesLibraryView: View {
    @Environment(AppState.self) private var state
    var book: Book

    @State private var renaming: Take?
    @State private var nameDraft = ""
    @State private var deleting: Take?

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Picker("Show", selection: $state.takesFilter) {
                    ForEach(TakesFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("This passage: the takes of the passage above the text · All passages: every take of the book")
                Toggle(isOn: $state.favoritesOnly) {
                    Image(systemName: state.favoritesOnly ? "star.fill" : "star")
                        .foregroundStyle(state.favoritesOnly ? Tint.orange : .secondary)
                }
                .toggleStyle(.button)
                .help("Favorites only")
                .accessibilityLabel("Favorites only")
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            if !state.comparison.isEmpty { ComparisonStrip(book: book).padding(.horizontal, 14).padding(.bottom, 8) }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let job = runningJob, state.take(for: job) == nil {
                        GeneratingRow(title: "Take \(state.takeNumber(for: job))", job: job)  // not listed yet
                    }
                    ForEach(groups) { group in
                        GroupHeader(group: group, isCurrent: group.id == state.passages[book.id]?.key)
                        ForEach(group.takes) { take in
                            if let job = runningJob, job.takeId == take.id {
                                GeneratingRow(title: take.displayName, job: job)
                            } else {
                                TakeRow(take: take, rename: { startRenaming(take) }, delete: { deleting = take })
                            }
                        }
                    }
                    emptyState
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
        .alert(renaming.map { "Rename \($0.displayName)" } ?? "Rename",
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("Rename") {
                if let take = renaming { Task { await state.renameTake(take, to: nameDraft) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("A short label, like “Warm, slower”. Leave it empty to call it Take \(renaming?.number ?? 0) again.")
        }
        .confirmationDialog(deleting.map { "Delete \($0.displayName)?" } ?? "Delete?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Take", role: .destructive) {
                if let take = deleting { Task { await state.deleteTake(take) } }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Its audio and text are removed from the Studio. This can’t be undone.")
        }
    }

    private var runningJob: JobSummary? { state.activeTakeJob(bookID: book.id) }

    private var groups: [TakeGroup] {
        let scope: TakesScope
        if state.takesFilter == .thisPassage, let key = state.passages[book.id]?.key { scope = .passage(key) } else { scope = .all }
        return TakesLibrary.groups(state.takes(for: book.id), scope: scope, favoritesOnly: state.favoritesOnly)
    }

    @ViewBuilder private var emptyState: some View {
        let all = state.takes(for: book.id)
        if groups.isEmpty && runningJob == nil {
            VStack(alignment: .leading, spacing: 8) {
                if all.isEmpty {
                    Text("No takes yet. Pick a passage, set the style, then Generate. Make a few and compare two with A/B.")
                } else if state.favoritesOnly {
                    Text(state.takesFilter == .thisPassage ? "No favorites of this passage yet." : "No favorites yet. Star the takes you like.")
                } else {
                    Text("No takes of this passage yet.")
                }
                if !all.isEmpty {
                    Button("Show All Takes") {
                        state.takesFilter = .all
                        state.favoritesOnly = false
                    }
                    .controlSize(.small)
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
        }
    }

    private func startRenaming(_ take: Take) {
        nameDraft = take.name ?? ""
        renaming = take
    }
}

/// "Ch. 3 · A Ride on an Avalanche" / "¶ 3–6 · 166 words · 4 takes"
private struct GroupHeader: View {
    var group: TakeGroup
    var isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(group.passage.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if isCurrent {
                    Text("Current")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(.primary.opacity(0.08)))
                        .fixedSize()
                        .help("The passage above the text: the next take reads it")
                }
            }
            Text(group.detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 3)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension ABSide {
    var color: Color { self == .a ? Tint.blue : Tint.orange }
}

/// A round "A" / "B" label.
struct ABBadge: View {
    var side: ABSide
    var size: CGFloat = 16

    var body: some View {
        Text(side.rawValue)
            .font(.system(size: size * 0.62, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(side.color))
            .accessibilityLabel("Side \(side.rawValue)")
    }
}

/// "A Warm, slower · B Take 3   ⇄ Swap · Clear" above the list while a comparison is set up.
private struct ComparisonStrip: View {
    @Environment(AppState.self) private var state
    var book: Book

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ABSide.allCases, id: \.self) { side in
                HStack(spacing: 4) {
                    ABBadge(side: side, size: 15)
                    Text(name(side)).lineLimit(1).foregroundStyle(state.comparison.id(for: side) == nil ? .tertiary : .primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { state.comparison.swap() } label: { Image(systemName: "arrow.left.arrow.right") }
                .buttonStyle(.borderless)
                .help("Swap A and B")
                .accessibilityLabel("Swap A and B")
            Button { state.comparison = TakeComparison() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Stop comparing")
                .accessibilityLabel("Stop comparing")
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
        .accessibilityElement(children: .contain)
    }

    private func name(_ side: ABSide) -> String {
        guard let id = state.comparison.id(for: side) else { return side == .b ? "choose B" : "choose A" }
        return state.takes(for: book.id).first { $0.id == id }?.displayName ?? "—"
    }
}

private struct GeneratingRow: View {
    var title: String
    var job: JobSummary

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ProgressView().controlSize(.mini).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                ProgressBar(fraction: job.progress, height: 3).padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }

    private var detail: String {
        var parts: [String] = []
        if let s = job.settings { parts.append("\(s.level.title) \(s.expressiveness)") }
        parts.append(job.status == .running ? "\(job.phase?.title ?? "Working")… \(Format.percent(job.progress))" : PauseText.describe(job))
        return parts.joined(separator: " · ")
    }
}

private struct TakeRow: View {
    @Environment(AppState.self) private var state
    var take: Take
    var rename: () -> Void
    var delete: () -> Void

    private var selected: Bool { take.id == state.selectedTakeID }
    private var isPlaying: Bool { state.player.takeID == take.id && state.player.isPlaying }
    private var side: ABSide? { state.comparison.side(of: take.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: playPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(selected ? .white : .primary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(selected ? AnyShapeStyle(Tint.blue) : AnyShapeStyle(.primary.opacity(0.12))))
            }
            .buttonStyle(.plain)
            .disabled(!take.isPlayable)
            .accessibilityLabel(isPlaying ? "Pause \(take.displayName)" : "Play \(take.displayName)")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(take.displayName).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    if take.hasCustomName {
                        Text("Take \(take.number)").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                    }
                    Spacer(minLength: 4)
                    compareButton
                    Button { Task { await state.setFavorite(take, !take.favorite) } } label: {
                        Image(systemName: take.favorite ? "star.fill" : "star")
                            .foregroundStyle(take.favorite ? Tint.orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(take.favorite ? "Remove from favorites" : "Mark as favorite")
                    .accessibilityLabel(take.favorite ? "Remove \(take.displayName) from favorites" : "Mark \(take.displayName) as favorite")
                }
                Group {
                    switch take.status {
                    case "done": Text(styleLine)
                    case "failed": Text("Failed · \(take.styleLine)").foregroundStyle(Tint.red)
                    default: Text("\(take.status.capitalizedFirst) · \(take.styleLine)")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let excerpt = take.directionExcerpt(limit: 40) {
                    Text(excerpt).font(.system(size: 11.5)).italic().foregroundStyle(.secondary).lineLimit(1)
                }
                Text(footer).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Tint.blue.opacity(0.15) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? Tint.blue.opacity(0.45) : .clear))
        .opacity(take.status == "done" ? 1 : 0.65)
        .contentShape(Rectangle())
        .onTapGesture { state.selectTake(take) }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAction(named: "Show text") { state.selectTake(take) }
    }

    private var compareButton: some View {
        Button { state.toggleCompare(take) } label: {
            Text(side?.rawValue ?? "A/B")
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(side == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.white))
                .frame(minWidth: 16)
                .padding(.horizontal, side == nil ? 4 : 2)
                .padding(.vertical, 2)
                .background(Capsule().fill(side?.color ?? .clear))
                .overlay(Capsule().strokeBorder(side == nil ? Color.secondary.opacity(0.45) : .clear))
        }
        .buttonStyle(.plain)
        .disabled(!take.isPlayable)
        .help(compareHelp)
        .accessibilityLabel(side.map { "\(take.displayName) is \($0.rawValue). Remove from the comparison" } ?? "Compare \(take.displayName)")
    }

    private var compareHelp: String {
        if let side { return "\(take.displayName) is \(side.rawValue) in the A/B comparison. Click to take it out." }
        let c = state.comparison
        guard c.accepts(take) else {
            return "Compare: start a new A/B with this take as A (A/B compares takes of the same passage)."
        }
        if c.a == nil { return "Compare: make this A. Then choose B, another take of this passage." }
        if c.b == nil { return "Compare: make this B and switch between A and B in the player." }
        return "Compare: make this B instead."
    }

    @ViewBuilder private var menu: some View {
        Button(isPlaying ? "Pause" : "Play", action: playPause).disabled(!take.isPlayable)
        Divider()
        ForEach(ABSide.allCases, id: \.self) { s in
            Button(side == s ? "Remove from A/B" : "Compare as \(s.rawValue)") {
                if side == s { state.comparison.remove(take.id) } else { state.setCompare(take, as: s) }
            }
            .disabled(!take.isPlayable)
        }
        Divider()
        Button("Rename…", action: rename)
        Button(take.favorite ? "Remove from Favorites" : "Add to Favorites") { Task { await state.setFavorite(take, !take.favorite) } }
        Divider()
        Button("Use These Settings for the Next Take") { state.adoptSettings(of: take) }
        Button("Render the Book with \(take.displayName)…") { state.useForWholeBook(take) }.disabled(!take.isPlayable)
        Divider()
        Button("Delete…", role: .destructive, action: delete)
    }

    private func playPause() {
        if state.player.takeID == take.id { state.toggleLoadedPlayback() } else { Task { await state.play(take: take) } }
    }

    /// "Lively 55 · Narrator · 1:11"
    private var styleLine: String {
        var parts = [take.styleLine, state.voiceName(take.settings.voice)]
        if let d = take.durationS { parts.append(Format.clock(d)) }
        return parts.joined(separator: " · ")
    }

    /// "Today 9:31 PM · WER 4% · 6 cues"
    private var footer: String {
        ([Format.when(take.createdAt, now: state.now)] + [take.checksLine].compactMap { $0 }).joined(separator: " · ")
    }

    private var accessibilityText: String {
        var parts = [take.displayName]
        if take.hasCustomName { parts.append("Take \(take.number)") }
        parts.append(styleLine)
        if let excerpt = take.directionExcerpt(limit: 120) { parts.append("direction \(excerpt)") }
        parts.append(footer)
        if take.favorite { parts.append("favorite") }
        if let side { parts.append("compared as \(side.rawValue)") }
        return parts.joined(separator: ", ")
    }
}
