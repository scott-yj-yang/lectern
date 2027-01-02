import Foundation

/// Demo states of the player under every page (`PlaybackBar`), for the snapshots.
extension PreviewData {
    /// One bar of the gallery: what it shows, how wide, and how its controls are posed.
    package struct PlayerSample {
        package var name: String
        package var width: CGFloat
        package var pose = ControlPose()
        package var state: AppState
    }

    /// `state` while it waits for a chapter's audio.
    @MainActor
    package static func showLoading(_ sectionID: String, on state: AppState) {
        state.pendingPlayback = PendingPlayback(item: .chapter(bookID: bookID, sectionID: sectionID), title: "", bookID: bookID,
                                                autoplay: true, marksReading: false)
    }

    /// `state` as another Mac working offline (or back at the Studio), with chapter 3 downloaded and chapter 7 never rendered.
    @MainActor
    package static func setOffline(_ offline: Bool, on state: AppState) {
        state.status?.caller = offline ? .remote : .local
        state.workOffline = offline
        state.chapterDownloads = offline ? ["\(bookID)/s05": .downloaded(bytes: 12_100_000)] : [:]
        state.readingProblems = offline ? ["\(bookID)/s09": AppState.needsStudioToRead] : [:]
    }

    /// Every state of the bar, at the widths where what fits changes.
    @MainActor
    package static func playerSamples() async -> [PlayerSample] {
        var samples: [PlayerSample] = []
        func add(_ name: String, _ widths: [CGFloat], pose: ControlPose = ControlPose(), _ prepare: (AppState) async -> Void) async {
            let state = appState(status: idleStatus)
            state.page = .library
            await prepare(state)
            samples += widths.map { PlayerSample(name: name, width: $0, pose: pose, state: state) }
        }
        func chapter(_ state: AppState, at time: Double = 256) async {
            await state.playChapter(bookID: bookID, sectionID: "s05", title: "")
            state.player.seek(to: time)
        }
        func live(_ state: AppState) async {
            await state.loadReader(bookID: bookID, sectionID: "s09")
            guard let document = state.readerDocument(bookID: bookID, sectionID: "s09") else { return }
            await state.playReader(document, segment: 2, target: .sentence(5))
        }
        func retitle(_ state: AppState, book title: String, chapter: String) {
            guard let i = state.books.firstIndex(where: { $0.id == bookID }),
                  let k = state.books[i].sections.firstIndex(where: { $0.id == "s05" }) else { return }
            state.books[i].title = title
            state.books[i].sections[k].title = chapter
        }
        await add("Chapter", [1240, 1000, 760, 740, 700]) { await chapter($0) }
        await add("Hovered", [1000], pose: ControlPose(hovered: true)) { await chapter($0) }
        await add("Held", [1000], pose: ControlPose(pressed: true)) { await chapter($0) }
        await add("Focused", [1000], pose: ControlPose(focused: true)) { await chapter($0) }
        await add("Near the end", [1000, 700]) { await chapter($0, at: 715) }
        await add("Loading", [1000]) { showLoading("s05", on: $0) }
        await add("Loading, Reduce Motion", [1000], pose: ControlPose(still: true)) { showLoading("s05", on: $0) }
        func take(_ state: AppState) {
            if let take = state.selectedTake { state.player.showPreview(take: take, at: 33, playing: true) }
        }
        await add("Take, A/B", [1240, 1000, 760, 700]) { take($0) }
        await add("Take, hovered", [1000], pose: ControlPose(hovered: true)) { take($0) }
        await add("Voice sample", [1000, 700]) { state in
            if let voice = voiceLibrary.voices.last { await state.playSample(voice: voice, language: .chinese) }
        }
        await add("Read live", [1000, 700]) { await live($0) }
        await add("Waiting", [1000, 700]) { state in
            await live(state)
            state.status = status
            state.live?.ready = [:]
        }
        await add("Failed", [1000, 700]) { state in
            await live(state)
            state.player.beginLive(item: .live(bookID: bookID, sectionID: "s09"), title: "")   // no piece to play
            state.live?.failure = "The voice didn't answer in time. The service may be busy with a paper."
        }
        for offline in [false, true] {   // on the Read page, nothing playing
            await add(offline ? "Ready, offline" : "Ready, read live", [1000, 700]) { state in
                setOffline(offline, on: state)
                state.page = .book
                state.tab = .read
                await state.openReaderSection("s09", bookID: bookID)
            }
        }
        await add("Long titles", [1000, 700]) { state in
            retitle(state, book: "A Thousand-Mile Walk to the Gulf, with Notes on the Flora of Florida and Cuba",
                    chapter: "Which Describes the Snow-Storms, the Avalanches and the Uncommon Beauty of Snow Banners")
            await chapter(state)
        }
        await add("Chinese", [1000, 700]) { state in
            retitle(state, book: "红楼梦", chapter: "托内兄如海荐西宾，接外孙贾母惜孤女")
            await chapter(state, at: 0)
        }
        return samples
    }
}

extension PreviewData {
    /// Many more tags and books than a sidebar can show (the `sidebar-short-*` snapshot, scrolled to its end).
    @MainActor
    package static func crowd(_ state: AppState) {
        let tags = ["Biography", "Botany", "Geology", "History", "Letters", "Natural history", "Philosophy", "Poetry",
                    "Science", "Voyages"]
        state.libraryInfo?.tags += tags
        for i in state.libraryInfo?.items.indices ?? 0..<0 {
            state.libraryInfo?.items[i].tags += [tags[i % tags.count]]
        }
        state.books += (1...12).map { n in
            Book(id: "b_extra\(n)", title: "Journals of the High Country, Volume \(n)", author: "John Muir", source: "epub",
                 addedAt: started - 900_000 - Double(n), wordsIncluded: 40_000, estAudioS: 15_000)
        }
    }
}
