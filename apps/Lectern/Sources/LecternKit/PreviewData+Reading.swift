import Foundation

/// Demo data for reading in Chinese: a book of one chapter, its text made up for the demo, rendered with every
/// character timed. It isn't in the demo's library; `openChineseBook` puts it there.
extension PreviewData {
    package static let chineseBook = Book(
        id: "b_7a2e90c1", title: "湖边的灯", author: "Lectern", language: "zh", source: "epub",
        sections: [BookSection(id: "s01", index: 1, label: "第一章", title: "起雾的早晨", kind: .chapter, include: true,
                               words: 230, estAudioS: 60,
                               rendered: RenderedChapter(file: "01 起雾的早晨.m4a", durationS: 60, finishedAt: started))])

    /// Chapter 1 · 起雾的早晨 (s01.p001 to s01.p004), with some Latin letters and figures in it.
    static let mistParagraphs: [SectionParagraph] = [
        SectionParagraph(id: "s01.p001", kind: .text, text: "天还没有亮，湖面上起了一层薄雾。阿宁提着灯，沿着石阶慢慢往下走。灯光落在水里，像一枚被人遗忘的月亮。"),
        SectionParagraph(id: "s01.p002", kind: .text, text: "她在等一条船。昨天夜里，有人在门缝里塞了一张纸条，上面只写着一行字：“明早六点，带上你的灯。”没有名字，也没有说要去哪里。"),
        SectionParagraph(id: "s01.p003", kind: .subheading, text: "船来了"),
        SectionParagraph(id: "s01.p004", kind: .text, text: "雾里传来桨声，一下，又一下。船头站着一位老人，手里拿着一台旧收音机，正放着一首 Moon River。“你就是第12位客人，”他笑着说，“上来吧，我们要在太阳出来以前，把灯送到对岸。”"),
    ]

    /// The Chinese book, open on the Read page at its first chapter.
    @MainActor
    package static func openChineseBook(on state: AppState) {
        guard let section = chineseBook.sections.first else { return }
        let title = SectionParagraph(id: "\(section.id).title", kind: .heading, text: spokenTitle(section))
        var t = 0.0
        let segments = ([title] + mistParagraphs).map { p in
            let words = characterTimings(p.text, from: t)
            let segment = TakeSegment(paragraphId: p.id, startS: t, endS: words.last?.t1 ?? t, text: p.text, cues: [], kind: p.kind,
                                      words: words, sentences: sentences(p.text, words: words))
            t = segment.endS + 0.75
            return segment
        }
        state.books.append(chineseBook)
        state.selectedBookID = chineseBook.id
        state.readings["\(chineseBook.id)/\(section.id)"] = SectionReading(
            sectionId: section.id, rendered: true, audio: ReadingAudio(file: "01 起雾的早晨.m4a", durationS: t), timing: .words, segments: segments)
        state.changeReaderPlace(bookID: chineseBook.id) { $0.sectionID = section.id }
    }

    /// Each Chinese character, and each run of other letters or figures, a quarter of a second; punctuation has no time
    /// of its own, as from the service's aligner.
    private static func characterTimings(_ text: String, from start: Double) -> [TextTiming] {
        var words: [TextTiming] = []
        var isRun = false
        for (i, character) in text.enumerated() {
            let continues = isRun && character.isLetter && !character.isHan || isRun && character.isNumber
            if continues {
                words[words.count - 1].end = i + 1
            } else if character.isHan || character.isLetter || character.isNumber {
                let t = start + Double(words.count) * 0.25
                words.append(TextTiming(start: i, end: i + 1, t0: t, t1: t + 0.25))
            }
            isRun = !character.isHan && (character.isLetter || character.isNumber)
        }
        return words
    }

    /// The sentences of a text, each with its closing quotation mark, timed by the words in them.
    private static func sentences(_ text: String, words: [TextTiming]) -> [TextTiming] {
        let characters = Array(text)
        var ends = characters.indices.filter { "。！？".contains(characters[$0]) }.map {
            $0 + 1 < characters.count && characters[$0 + 1] == "”" ? $0 + 2 : $0 + 1
        }
        if ends.last != characters.count { ends.append(characters.count) }
        return zip([0] + ends, ends).compactMap { start, end in
            let spoken = words.filter { $0.start >= start && $0.end <= end }
            guard let first = spoken.first, let last = spoken.last else { return nil }
            return TextTiming(start: start, end: end, t0: first.t0, t1: last.t1)
        }
    }
}
