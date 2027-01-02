import SwiftUI

/// Behind a chapter's ⓘ on Render: how its file was rendered, and when it needs attention, why (its last render failed, or
/// which paragraphs failed the speech check) and what to do about it.
public struct ChapterInfoView: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection

    public init(book: Book, section: BookSection) {
        self.book = book
        self.section = section
    }

    public var body: some View {
        let chapterState = ChapterState(section)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: chapterState.symbol).foregroundStyle(chapterState.color)
                Text(chapterState.needsAttention ? "Needs attention" : chapterState.title)
            }
            .font(.system(size: 12, weight: .semibold))
            Text(section.shortTitle).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            switch chapterState {
            case .failed(let message):
                Text("Its last render stopped before this chapter was finished:")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Text(message ?? "No reason was given.")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true)
                Text("Tick it and render it again.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .fileMissing(let message):
                Text("It was rendered, but its chapter file was deleted or moved:")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Text(message ?? "The chapter file is gone.")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.orange).fixedSize(horizontal: false, vertical: true)
                Text("Put the file back in the book's folder, or tick the chapter and render it again.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            default:
                if let r = section.rendered, r.failedUnits > 0 {
                    let n = r.failedUnits
                    Text(n == 1 ? "1 paragraph doesn't sound like its text, even after a second try:"
                         : "\(n) paragraphs don't sound like their text, even after a second try:")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(ChapterStateText.issueLines(r.issues).enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("•").foregroundStyle(.secondary)
                                Text(line).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if r.issues.count < n {
                            Text("… and \(n - r.issues.count) more").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 12))
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.05)))
                    Text("Listen to those paragraphs. If they sound wrong, render the chapter again; its file is replaced.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let rendered = section.rendered {
                if chapterState.needsAttention { Divider() }
                file(rendered)
            }
            HStack(spacing: 8) {
                if section.rendered != nil {
                    Button {
                        Task { await state.playChapter(bookID: book.id, sectionID: section.id, title: section.displayTitle) }
                    } label: { Label("Play Chapter", systemImage: "play.fill") }
                }
                Spacer(minLength: 0)
                if state.renderSelection(for: book).contains(section.id) {
                    Label("Ticked to render again", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(.secondary)
                } else if !chapterState.isLocked {
                    Button("Tick to Render Again") { state.changeRenderSelection(for: book) { $0.add([section.id]) } }
                }
            }
            .buttonStyle(SecondaryActionStyle())
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 350, alignment: .leading)
    }

    /// The file there is: when it was made, how long it is, and its style.
    private func file(_ rendered: RenderedChapter) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text([rendered.finishedAt > 0 ? Format.when(rendered.finishedAt, now: state.now) : nil, Format.duration(rendered.durationS)]
                .compactMap { $0 }.joined(separator: " · "))
            if let settings = rendered.settings {
                let style = [rendered.unsaid.contains(.voice) ? nil : state.voiceName(settings.voice),
                             rendered.unsaid.contains(.expressiveness) ? nil : StyleText.level(settings)].compactMap(\.self)
                if !style.isEmpty { Text(style.joined(separator: " · ")) }
                Text(StyleText.direction(settings)).lineLimit(3)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
