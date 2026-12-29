import Foundation

/// Demo data for the Read page (reader round): three chapters of *The Yosemite* as the service
/// reads them (Muir, 1912, public domain; text as Lectern's ingest extracts it):
/// Ch. 3 "Snow-Storms" rendered with word timings, Ch. 1 rendered with paragraph timing only
/// (an align job running), Ch. 7 not rendered. The Original view shows small XHTML pages made
/// from the same paragraphs, laid out like the Project Gutenberg EPUB.
extension PreviewData {
    /// Chapter 1 · The Approach to the Valley (s03.p001, s03.p002, s03.p003).
    static let approachParagraphs: [SectionParagraph] = [
        SectionParagraph(id: "s03.p001", kind: .text, text: "When I set out on the long excursion that finally led to California I wandered afoot and alone, from Indiana to the Gulf of Mexico, with a plant-press on my back, holding a generally southward course, like the birds when they are going from summer to winter. From the west coast of Florida I crossed the gulf to Cuba, enjoyed the rich tropical flora there for a few months, intending to go thence to the north end of South America, make my way through the woods to the headwaters of the Amazon, and float down that grand river to the ocean. But I was unable to find a ship bound for South America—fortunately perhaps, for I had incredibly little money for so long a trip and had not yet fully recovered from a fever caught in the Florida swamps. Therefore I decided to visit California for a year or two to see its wonderful flora and the famous Yosemite Valley. All the world was before me and every day was a holiday, so it did not seem important to which one of the world’s wildernesses I first should wander."),
        SectionParagraph(id: "s03.p002", kind: .text, text: "Arriving by the Panama steamer, I stopped one day in San Francisco and then inquired for the nearest way out of town. “But where do you want to go?” asked the man to whom I had applied for this important information. “To any place that is wild,” I said. This reply startled him. He seemed to fear I might be crazy and therefore the sooner I was out of town the better, so he directed me to the Oakland ferry."),
        SectionParagraph(id: "s03.p003", kind: .text, text: "So on the first of April, 1868, I set out afoot for Yosemite. It was the bloom-time of the year over the lowlands and coast ranges the landscapes of the Santa Clara Valley were fairly drenched with sunshine, all the air was quivering with the songs of the meadow-larks, and the hills were so covered with flowers that they seemed to be painted. Slow indeed was my progress through these glorious gardens, the first of the California flora I had seen. Cattle and cultivation were making few scars as yet, and I wandered enchanted in long wavering curves, knowing by my pocket map that Yosemite Valley lay to the east and that I should surely find it."),
    ]

    /// Chapter 3 · Snow-Storms (s05.p001, s05.p002, s05.p003, s05.p004, s05.p005, s05.p006).
    static let snowStormParagraphs: [SectionParagraph] = [
        SectionParagraph(id: "s05.p001", kind: .text, text: "As has been already stated, the first of the great snow-storms that replenish the Yosemite fountains seldom sets in before the end of November. Then, warned by the sky, wide-awake mountaineers, together with the deer and most of the birds, make haste to the lowlands or foothills; and burrowing marmots, mountain beavers, wood-rats, and other small mountain people, go into winter quarters, some of them not again to see the light of day until the general awakening and resurrection of the spring in June or July. The fertile clouds, drooping and condensing in brooding silence, seem to be thoughtfully examining the forests and streams with reference to the work that lies before them. At length, all their plans perfected, tufted flakes and single starry crystals come in sight, solemnly swirling and glinting to their blessed appointed places; and soon the busy throng fills the sky and makes darkness like night. The first heavy fall is usually from about two to four feet in depth then with intervals of days or weeks of bright weather storm succeeds storm, heaping snow on snow, until thirty to fifty feet has fallen. But on account of its settling and compacting, and waste from melting and evaporation, the average depth actually found at any time seldom exceeds ten feet in the forest regions, or fifteen feet along the slopes of the summit peaks. After snow-storms come avalanches, varying greatly in form, size, behavior and in the songs they sing; some on the smooth slopes of the mountains are short and broad; others long and river-like in the side cañons of yosemites and in the main cañons, flowing in regular channels and booming like waterfalls, while countless smaller ones fall everywhere from laden trees and rocks and lofty cañon walls. Most delightful it is to stand in the middle of Yosemite on still clear mornings after snow-storms and watch the throng of avalanches as they come down, rejoicing, to their places, whispering, thrilling like birds, or booming and roaring like thunder. The noble yellow pines stand hushed and motionless as if under a spell until the morning sunshine begins to sift through their laden spires; then the dense masses on the ends of the leafy branches begin to shift and fall, those from the upper branches striking the lower ones in succession, enveloping each tree in a hollow conical avalanche of fairy fineness; while the relieved branches spring up and wave with startling effect in the general stillness, as if each tree was moving of its own volition. Hundreds of broad cloud-shaped masses may also be seen, leaping over the brows of the cliffs from great heights, descending at first with regular avalanche speed until, worn into dust by friction, they float in front of the precipices like irised clouds. Those which descend from the brow of El Capitan are particularly fine; but most of the great Yosemite avalanches flow in regular channels like cascades and waterfalls. When the snow first gives way on the upper slopes of their basins, a dull rushing, rumbling sound is heard which rapidly increases and seems to draw nearer with appalling intensity of tone. Presently the white flood comes bounding into sight over bosses and sheer places, leaping from bench to bench, spreading and narrowing and throwing off clouds of whirling dust like the spray of foaming cataracts. Compared with waterfalls and cascades, avalanches are short-lived, few of them lasting more than a minute or two, and the sharp, clashing sounds so common in falling water are mostly wanting; but in their low massy thundertones and purple-tinged whiteness, and in their dress, gait, gestures and general behavior, they are much alike."),
        SectionParagraph(id: "s05.p002", kind: .subheading, text: "Avalanches"),
        SectionParagraph(id: "s05.p003", kind: .text, text: "Besides these common after-storm avalanches that are to be found not only in the Yosemite but in all the deep, sheer-walled cañon of the Range there are two other important kinds, which may be called annual and century avalanches, which still further enrich the scenery. The only place about the Valley where one may be sure to see the annual kind is on the north slope of Clouds’ Rest. They are composed of heavy, compacted snow, which has been subjected to frequent alternations of freezing and thawing. They are developed on cañon and mountain-sides at an elevation of from nine to ten thousand feet, where the slopes are inclined at an angle too low to shed off the dry winter snow, and which accumulates until the spring thaws sap their foundations and make them slippery; then away in grand style go the ponderous icy masses without any fine snow-dust. Those of Clouds’ Rest descend like thunderbolts for more than a mile."),
        SectionParagraph(id: "s05.p004", kind: .text, text: "The great century avalanches and the kind that mow wide swaths through the upper forests occur on mountain-sides about ten or twelve thousand feet high, where under ordinary weather conditions the snow accumulated from winter to winter lies at rest for many years, allowing trees, fifty to a hundred feet high, to grow undisturbed on the slopes beneath them. On their way down through the woods they seldom fail to make a perfectly clean sweep, stripping off the soil as well as the trees, clearing paths two or three hundred yards wide from the timber line to the glacier meadows or lakes, and piling their uprooted trees, head downward, in rows along the sides of the gaps like lateral moraines. Scars and broken branches of the trees standing on the sides of the gaps record the depth of the overwhelming flood; and when we come to count the annual wood-rings on the uprooted trees we learn that some of these immense avalanches occur only once in a century or even at still wider intervals."),
        SectionParagraph(id: "s05.p005", kind: .subheading, text: "A Ride On An Avalanche"),
        SectionParagraph(id: "s05.p006", kind: .text, text: "Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. In all my mountaineering I have enjoyed only one avalanche ride, and the start was so sudden and the end came so soon I had but little time to think of the danger that attends this sort of travel, though at such times one thinks fast. One fine Yosemite morning after a heavy snowfall, being eager to see as many avalanches as possible and wide views of the forest and summit peaks in their new white robes before the sunshine had time to change them, I set out early to climb by a side cañon to the top of a commanding ridge a little over three thousand feet above the Valley. On account of the looseness of the snow that blocked the cañon I knew the climb would require a long time, some three or four hours as I estimated; but it proved far more difficult than I had anticipated. Most of the way I sank waist deep, almost out of sight in some places. After spending the whole day to within half an hour or so of sundown, I was still several hundred feet below the summit. Then my hopes were reduced to getting up in time to see the sunset. But I was not to get summit views of any sort that day, for deep trampling near the cañon head, where the snow was strained, started an avalanche, and I was swished down to the foot of the cañon as if by enchantment. The wallowing ascent had taken nearly all day, the descent only about a minute. When the avalanche started I threw myself on my back and spread my arms to try to keep from sinking. Fortunately, though the grade of the cañon is very steep, it is not interrupted by precipices large enough to cause outbounding or free plunging. On no part of the rush was I buried. I was only moderately imbedded on the surface or at times a little below it, and covered with a veil of back-streaming dust particles; and as the whole mass beneath and about me joined in the flight there was no friction, though I was tossed here and there and lurched from side to side. When the avalanche swedged and came to rest I found myself on top of the crumpled pile without bruise or scar. This was a fine experience. Hawthorne says somewhere that steam has spiritualized travel; though unspiritual smells, smoke, etc., still attend steam travel. This flight in what might be called a milky way of snow-stars was the most spiritual and exhilarating of all the modes of motion I have ever experienced. Elijah’s flight in a chariot of fire could hardly have been more gloriously exciting."),
    ]

    /// Chapter 7 · The Big Trees (s09.p001, s09.p002).
    static let bigTreesParagraphs: [SectionParagraph] = [
        SectionParagraph(id: "s09.p001", kind: .text, text: "Between the heavy pine and silver fir zones towers the Big Tree (Sequoia gigantea), the king of all the conifers in the world, “the noblest of the noble race.” The groves nearest Yosemite Valley are about twenty miles to the westward and southward and are called the Tuolumne, Merced and Mariposa groves. It extends, a widely interrupted belt, from a very small grove on the middle fork of the American River to the head of Deer Creek, a distance of about 260 miles, its northern limit being near the thirty-ninth parallel, the southern a little below the thirty-sixth. The elevation of the belt above the sea varies from about 5000 to 8000 feet. From the American River to Kings River the species occurs only in small isolated groups so sparsely distributed along the belt that three of the gaps in it are from forty to sixty miles wide. But from Kings River south-ward the sequoia is not restricted to mere groves but extends across the wide rugged basins of the Kaweah and Tule Rivers in noble forests, a distance of nearly seventy miles, the continuity of this part of the belt being broken only by the main cañons. The Fresno, the largest of the northern groves, has an area of three or four square miles, a short distance to the southward of the famous Mariposa grove. Along the south rim of the cañon of the south fork of Kings River there is a majestic sequoia forest about six miles long by two wide. This is the northernmost group that may fairly be called a forest. Descending the divide between the Kings and Kaweah Rivers you come to the grand forests that form the main continuous portion of the belt. Southward the giants become more and more irrepressibly exuberant, heaving their massive crowns into the sky from every ridge and slope, waving onward in graceful compliance with the complicated topography of the region. The finest of the Kaweah section of the belt is on the broad ridge between Marble Creek and the middle fork, and is called the Giant Forest. It extends from the granite headlands, overlooking the hot San Joaquin plains, to within a few miles of the cool glacial fountains of the summit peaks. The extreme upper limit of the belt is reached between the middle and south forks of the Kaweah at a height of 8400 feet, but the finest block of big tree forests in the entire belt is on the north fork of Tule River, and is included in the Sequoia National Park."),
        SectionParagraph(id: "s09.p002", kind: .text, text: "In the northern groves there are comparatively few young trees or saplings. But here for every old storm-beaten giant there are many in their prime and for each of these a crowd of hopeful young trees and saplings, growing vigorously on moraines, rocky edges, along water courses and meadows. But though the area occupied by the big tree increases so greatly from north to south, here is no marked increase in the size of the trees. The height of 275 feet or thereabouts and a diameter of about twenty feet, four feet from the ground is, perhaps, about the average size of what may be called full-grown trees, where they are favorably located. The specimens twenty-five feet in diameter are not very rare and a few are nearly three hundred feet high. In the Calaveras grove there are four trees over 300 feet in height, the tallest of which as measured by the Geological Survey is 325 feet. The very largest that I have yet met in the course of my explorations is a majestic old fire-scarred monument in the Kings River forest. It is thirty-five feet and eight inches in diameter inside the bark, four feet above the ground. It is burned half through, and I spent a day in clearing away the charred surface with a sharp ax and counting the annual wood-rings with the aid of a pocket lens. I succeeded in laying bare a section all the way from the outside to the heart and counted a little over four thousand rings, showing that this tree was in its prime about twenty-seven feet in diameter at the beginning of the Christian era. No other tree in the world, as far as I know, has looked down on so many centuries as the sequoia or opens so many impressive and suggestive views into history. Under the most favorable conditions these giants probably live 5000 years or more though few of even the larger trees are half as old. The age of one that was felled in Calaveras grove, for the sake of having its stump for a dancing-floor, was about 1300 years, and its diameter measured across the stump twenty-four feet inside the bark. Another that was felled in the Kings River forest was about the same size but nearly a thousand years older (2200 years), though not a very old-looking tree."),
    ]

    /// The chapters the demo can read, by section id.
    static var readerChapters: [String: (paragraphs: [SectionParagraph], timing: ReadingTiming?)] {
        ["s03": (approachParagraphs, .paragraphs), "s05": (snowStormParagraphs, .words), "s09": (bigTreesParagraphs, nil)]
    }

    /// `GET …/sections/{sid}/reading` in the demo: rendered chapters with their timings, the
    /// rest not rendered.
    public static func reading(bookID: String, sectionID: String) -> SectionReading {
        guard bookID == PreviewData.bookID, let chapter = readerChapters[sectionID], let timing = chapter.timing,
              let section = book.sections.first(where: { $0.id == sectionID }), let rendered = section.rendered else {
            return SectionReading(sectionId: sectionID, rendered: false, audio: nil, timing: .paragraphs, segments: [])
        }
        let segments = readerSegments(title: spokenTitle(section), sectionID: sectionID, paragraphs: chapter.paragraphs,
                                      words: timing == .words)
        // The chapter's whole audio; the demo's text is its opening paragraphs.
        let audio = ReadingAudio(file: rendered.file, url: "/studio/books/\(bookID)/chapters/\(sectionID)/audio",
                                 durationS: max(rendered.durationS, segments.last?.endS ?? 0), jobId: rendered.jobId)
        return SectionReading(sectionId: sectionID, rendered: true, audio: audio, timing: timing,
                              aligning: timing == .paragraphs, segments: segments)
    }

    /// "Chapter 3. Snow-Storms." (what the narrator reads first).
    static func spokenTitle(_ section: BookSection) -> String {
        [section.label, section.title].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .:;,")) }
            .filter { !$0.isEmpty }.joined(separator: ". ") + "."
    }

    /// The spoken title and the paragraphs at ~2.6 words a second, 0.75 s apart (1.4 s after the
    /// title and before a subheading): words and sentences timed, or each sentence with its
    /// paragraph's start and end (paragraph timing).
    static func readerSegments(title: String, sectionID: String, paragraphs: [SectionParagraph], words: Bool) -> [TakeSegment] {
        var t = 0.0
        var out: [TakeSegment] = []
        let all = [SectionParagraph(id: "\(sectionID).title", kind: .heading, text: title)] + paragraphs
        for p in all {
            if p.kind == .subheading { t += 0.65 }
            let length = Double(p.text.split(whereSeparator: \.isWhitespace).count) / 2.6 + 0.4
            let (w, s) = timings(p.text, from: t + 0.12, to: t + length - 0.1)
            let sentences = p.kind == .text ? s : [TextTiming(start: 0, end: p.text.unicodeScalars.count, t0: t + 0.12, t1: t + length - 0.1)]
            out.append(TakeSegment(paragraphId: p.id, startS: t, endS: t + length, text: p.text, cues: [], kind: p.kind,
                                   words: words ? w : [],
                                   sentences: words ? sentences : sentences.map { TextTiming(start: $0.start, end: $0.end, t0: t, t1: t + length) }))
            t += length + (p.id.hasSuffix(".title") ? 1.4 : 0.75)
        }
        return out
    }

    /// The section text of the demo's chapter that isn't rendered (`GET …/sections/s09`).
    static var bigTreesText: SectionText { demoText("s09", "The Big Trees", bigTreesParagraphs) }

    /// `GET …/sections/{sid}` in the demo: the chapters above with their sentences (split like the
    /// demo's readings, so a selection on the Read page and in the picker mean the same sentences).
    static func demoText(_ id: String, _ title: String, _ paragraphs: [SectionParagraph]) -> SectionText {
        SectionText(id: id, title: title, paragraphs: paragraphs.map { p in
            let spans = p.kind == .text ? timings(p.text, from: 0, to: 1).sentences.map { TextSpan(start: $0.start, end: $0.end) } : nil
            return SectionParagraph(id: p.id, kind: p.kind, text: p.text, sentences: spans)
        })
    }

    /// The demo's chapter texts, by section id (what the picker reads and searches).
    static var demoTexts: [String: SectionText] {
        ["s03": demoText("s03", "The Approach to the Valley", approachParagraphs),
         "s05": demoText("s05", "Snow-Storms", snowStormParagraphs),
         "s09": bigTreesText]
    }

    /// `GET /studio/books/{id}/pages/{sid}` in the demo: an HTML page with `data-pid` on the
    /// title heading and every paragraph, hard-wrapped and styled like the Gutenberg EPUB (a page
    /// number in the margin too, which the reader skips like ingest does), with italics and a link in the sentence the
    /// pictures read. nil: no such page.
    public static func originalPage(bookID: String, sectionID: String) -> Data? {
        guard bookID == PreviewData.bookID, let chapter = readerChapters[sectionID],
              let section = book.sections.first(where: { $0.id == sectionID }) else { return nil }
        func wrapped(_ text: String) -> String {
            var lines: [String] = [], line = ""
            for word in text.split(separator: " ") {
                if !line.isEmpty, line.count + word.count + 1 > 76 { lines.append(line); line = "" }
                line += (line.isEmpty ? "" : " ") + escaped(String(word))
            }
            lines.append(line)
            return lines.joined(separator: "\n")
        }
        var body = "<h2 data-pid=\"\(sectionID).title\"><a id=\"chap\(sectionID)\"></a>\(escaped(section.label))<br/>\n\(escaped(section.title))</h2>\n"
        for (i, p) in chapter.paragraphs.enumerated() {
            switch p.kind {
            case .subheading, .heading:
                body += "<h3 data-pid=\"\(p.id)\">\(escaped(p.text))</h3>\n"
            case .text:
                var text = wrapped(p.text)
                if p.id == "s05.p001" {
                    text = text.replacingOccurrences(of: "evaporation", with: "<a href=\"#note\">evaporation</a>")
                        .replacingOccurrences(of: "actually", with: "<i>actually</i>")
                }
                if i == 2, let space = text.firstIndex(of: "\n") {   // a page number, as Gutenberg marks them
                    text.insert(contentsOf: "<span class=\"pagenum\"><a id=\"Page_45\">[45]</a></span>", at: space)
                }
                body += "<p data-pid=\"\(p.id)\">\n\(text)\n</p>\n"
            }
        }
        let page = """
            <html lang="en">
            <head><meta charset="utf-8"/><title>\(escaped(section.label)) \(escaped(section.title))</title>
            <style>
            body { text-align: justify; margin-left: 20%; margin-right: 20%; font-family: Georgia, serif; }
            h2, h3 { text-align: center; font-weight: normal; line-height: 1.5; }
            h2 { font-size: 150%; margin-top: 2em; margin-bottom: 1em; }
            h3 { font-size: 120%; margin-top: 1.5em; }
            p { text-indent: 1em; margin-top: 0.25em; margin-bottom: 0.25em; }
            .pagenum { position: absolute; left: 92%; font-size: smaller; text-indent: 0; color: gray; }
            </style></head>
            <body><div class="chapter">
            \(body)</div></body></html>
            """
        return Data(page.utf8)
    }

    private static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
