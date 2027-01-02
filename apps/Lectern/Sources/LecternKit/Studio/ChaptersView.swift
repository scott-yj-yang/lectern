import SwiftUI

/// Chapters: what gets read. Include toggles, words, estimated audio, why a row is off; selecting
/// a row shows its cleaned-up text (approved mockup, screen 2). The table fills the height and the
/// first readable chapter is selected, so the preview is never blank.
public struct ChaptersView: View {
    @Environment(AppState.self) private var state
    var book: Book

    public init(book: Book) {
        self.book = book
    }

    public var body: some View {
        @Bindable var state = state
        HSplitView {
            VStack(spacing: 0) {
                Table(book.sections, selection: $state.selectedSectionID) {
                    TableColumn("") { (s: BookSection) in
                        Toggle("Include \(s.displayTitle)", isOn: Binding(
                            get: { s.include },
                            set: { on in Task { await state.setIncluded(s, on) } }))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                    }
                    .width(22)
                    TableColumn("Section") { (s: BookSection) in
                        Text(s.displayTitle)
                            .foregroundStyle(s.include ? .primary : .tertiary)
                            .lineLimit(1)
                            .help(s.displayTitle)
                    }
                    .width(min: state.isRemote ? 140 : 200, ideal: state.isRemote ? 160 : 290)
                    TableColumn("Words") { (s: BookSection) in
                        Text(Format.count(s.words))
                            .monospacedDigit()
                            .foregroundStyle(s.include ? .secondary : .tertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(state.isRemote ? 56 : 64)
                    TableColumn("Audio") { (s: BookSection) in
                        Text(s.include ? Format.compact(s.estAudioS) : "—")
                            .monospacedDigit()
                            .foregroundStyle(s.include ? .secondary : .tertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(state.isRemote ? 56 : 64)
                    if state.isRemote {
                        TableColumn("Offline") { (s: BookSection) in
                            ChapterDownloadButton(bookID: book.id, section: s)
                        }
                        .width(min: 104, ideal: 116, max: 140)
                    }
                    TableColumn("") { (s: BookSection) in
                        if let reason = s.reason {
                            Text(reason)
                                .font(.system(size: 10.5))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .foregroundStyle(.secondary)
                                .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.08)))
                                .help(help(for: reason))
                        }
                    }
                    .width(min: 84, ideal: state.isRemote ? 88 : 92, max: 110)
                }
                .frame(maxHeight: .infinity)
                Divider()
                VStack(spacing: 5) {
                    HStack {
                        Text("\(included.count) of \(book.sections.count) sections · \(Format.count(includedWords)) words")
                        Spacer()
                        Text("≈ \(Format.duration(includedAudio)) of audio")
                    }
                    // Another Mac: the downloads on a line of their own, so the first stays on one line.
                    if state.isRemote { HStack(spacing: 8) { downloadsFooter }.frame(maxWidth: .infinity, alignment: .trailing) }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
            .frame(minWidth: 540, idealWidth: 600, maxHeight: .infinity)

            SectionPreview(book: book, sectionID: state.selectedSectionID)
                .frame(minWidth: 300, idealWidth: 400, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: book.id) { selectFirstReadable() }
        .onChange(of: book.sections.map(\.id)) { selectFirstReadable() }
    }

    /// Keeps a section of this book selected (another book's, or none, picks the first chapter).
    private func selectFirstReadable() {
        if !book.sections.contains(where: { $0.id == state.selectedSectionID }) {
            state.selectedSectionID = book.firstReadableSection?.id
        }
    }

    /// "Download All Rendered" and what this book holds offline.
    @ViewBuilder private var downloadsFooter: some View {
        let mine = state.chapterDownloads.filter { $0.key.hasPrefix(book.id + "/") }
        let stored: Int64 = mine.values.reduce(0) {
            switch $1 {
            case .downloaded(let bytes), .updateAvailable(let bytes): return $0 + bytes
            default: return $0
            }
        }
        let missing = book.sections.filter { s in
            guard s.rendered != nil else { return false }
            switch mine[AppState.readingKey(book.id, s.id)] {
            case nil, .updateAvailable?: return true
            default: return false
            }
        }
        if stored > 0 {
            Text("\(Format.bytes(stored)) downloaded").monospacedDigit()
        }
        Button("Download All Rendered") { state.downloads?.downloadAllRendered(book) }
            .controlSize(.small)
            .disabled(missing.isEmpty || state.isOffline)
            .help("Download every rendered chapter not stored yet, and the ones re-rendered on the Studio")
    }

    private var included: [BookSection] { book.sections.filter(\.include) }
    private var includedWords: Int { included.reduce(0) { $0 + $1.words } }
    private var includedAudio: Double { included.reduce(0) { $0 + $1.estAudioS } }

    private func help(for reason: String) -> String {
        switch reason {
        case "front matter", "back matter": return "Boilerplate is switched off automatically; tick the box to include it anyway."
        case "table": return "Mostly a table, which reads badly aloud; tick the box to include it anyway."
        case "too short": return "Very short section; tick the box to include it anyway."
        default: return reason
        }
    }
}

/// The cleaned-up text of one section, as it will be read.
struct SectionPreview: View {
    @Environment(AppState.self) private var state
    var book: Book
    var sectionID: String?

    var body: some View {
        Group {
            if let sectionID, let text = state.sectionText(bookID: book.id, sectionID: sectionID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {   // not lazy: that one guesses at heights and could go blank
                        ForEach(text.paragraphs) { p in
                            switch p.kind {
                            case .heading:
                                Text(p.text).font(.system(size: 20, weight: .semibold, design: .serif))
                            case .subheading:
                                Text(p.text).font(.system(size: 15, weight: .semibold, design: .serif)).padding(.top, 6)
                            case .text:
                                Text(p.text).font(.system(size: 14, design: .serif)).lineSpacing(5)
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if sectionID != nil {
                ProgressView("Loading text…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Select a section", systemImage: "text.alignleft",
                                       description: Text("Its cleaned-up text appears here: headers, page numbers and footnote markers removed."))
            }
        }
        .task(id: sectionID) {
            if let sectionID { await state.loadSection(bookID: book.id, sectionID: sectionID) }
        }
    }
}

#Preview("Chapters") {
    ChaptersView(book: PreviewData.book)
        .environment(PreviewData.appState(tab: .chapters))
        .frame(width: 980, height: 600)
}
