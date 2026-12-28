import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// An article already open shows the new copy once its dictionary is
/// installed again.
@MainActor struct OpenArticleRefreshTests {
    private let town = DictionaryArticlePlace(moduleID: "atlas", key: "town")
    private let river = DictionaryArticlePlace(moduleID: "atlas", key: "river")

    /// `pictured` gives the town a picture at its end, and `towns` false
    /// leaves the town out.
    private func atlas(_ words: String, pictured: Bool = false, towns: Bool = true) -> String {
        func paragraphs(_ of: String) -> [String] {
            (1...40).map { #"{"type":"paragraph","content":{"text":"\#(of) \#($0), \#(words)."}}"# }
        }
        let picture = pictured ? [#"{"type":"image","mediaId":"map"}"#] : []
        let media = pictured ? #""media":[{"id":"map","type":"image","filename":"map.png","mimeType":"image/png"}],"# : ""
        let town = #"{"key":"town","lemma":"Town","blocks":[\#((paragraphs("Town") + picture).joined(separator: ","))]},"#
        return #"""
        {"meta":{"schemaVersion":"3.1","id":"atlas","type":"dictionary","name":"Atlas","keyType":"headword","language":"english"},
         \#(media)"entries":[\#(towns ? town : ""){"key":"river","lemma":"River","blocks":[\#(paragraphs("River").joined(separator: ","))]}]}
        """#
    }

    private func words(_ page: DictionaryArticlePage?) -> String? { page?.document.decoded.blocks.first?.content?.text }

    private func copy(_ number: UInt64) -> DictionaryBrowseKey {
        .init(moduleID: town.moduleID,
              revision: LampModuleRevision(size: number, modified: Date(timeIntervalSince1970: 0), fileNumber: number))
    }

    /// Holds a read until the test lets it end.
    @MainActor private final class Hold {
        private var hasBegun = false, isOver = false
        private var began: CheckedContinuation<Bool, Never>?
        private var held: CheckedContinuation<Void, Never>?

        func wait() async {
            hasBegun = true
            tell(true)
            if !isOver { await withCheckedContinuation { held = $0 } }
        }
        /// Runs `load`, which should come to `wait`. False if it ended first.
        func holds(_ load: @escaping @MainActor () async -> Void) async -> (began: Bool, task: Task<Void, Never>) {
            let task = Task {
                await load()
                tell(false)
            }
            return (hasBegun ? true : await withCheckedContinuation { began = $0 }, task)
        }
        private func tell(_ begun: Bool) {
            began?.resume(returning: begun)
            began = nil
        }
        func end() {
            isOver = true
            held?.resume()
            held = nil
        }
    }

    /// Counts the reads made, and those that found nothing on screen.
    @MainActor private final class Reads {
        var count = 0, blanks = 0
        func read(_ place: DictionaryArticlePlace, _ library: LampLibrary, _ current: DictionaryArticlePage?) async throws -> DictionaryArticlePage? {
            count += 1
            if current == nil { blanks += 1 }
            return try await DictionaryArticlePage.reread(place, library, current)
        }
    }

    private struct ReadFailed: Error {}

    private func library(_ json: String) async throws -> DictionariesPageHost {
        let host = try await DictionariesPageHost()
        try await host.install(json, id: "atlas")
        await host.model.refreshNow()
        return host
    }

    private func show(_ view: some View, in host: DictionariesPageHost) {
        let content = NSHostingView(rootView: view.environmentObject(host.model).defaultAppStorage(host.temporary.defaults))
        content.sizingOptions = []
        host.window.contentView = content
        host.window.showOffScreen()
    }

    /// The study pane drawn off screen, its later reads counted.
    private func showPane(in host: DictionariesPageHost) async throws -> (StudyPaneState, Reads) {
        let defaults = host.temporary.defaults
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults), reads = Reads()
        pane.rereadArticle = reads.read
        pane.tool = "lexicon"
        pane.column = .study
        let reader = ReaderWorkspace(contents: ReaderChapterContents(chapter: LampChapter(
            translationID: "T", book: LampTranslationBook(id: 62, osisID: "1John", name: "1 John", testament: "NT", chapterCount: 5),
            number: 4, verses: [LampVerse(id: 62_004_001, number: 1, text: "Words", beginsParagraph: true)], headings: []
        )))
        show(StudyInspectorView(isPresented: true, recordTypedQuery: {}, choosePin: {})
            .environmentObject(ReaderScrollLink(defaults: defaults)).environmentObject(reader).environment(pane), in: host)
        try await host.settle("the pane is up") { pane.installedCopies != nil }
        return (pane, reads)
    }

    /// The scroll view that holds the article.
    private func articleScroll(in host: DictionariesPageHost) throws -> NSScrollView {
        let all = DictionariesPageHost.views(NSScrollView.self, in: try #require(host.window.contentView))
        return try #require(all.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
    }

    @Test func theStudyPanesArticleFollowsItsDictionary() async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let (pane, reads) = try await showPane(in: host)
        await pane.openArticle(river, library: host.library).value
        await pane.openArticle(town, library: host.library).value
        await host.turn(20)
        #expect(words(pane.article) == "Town 1, old.")
        #expect(reads.count == 0, "an article just read was read again")

        let scroll = try articleScroll(in: host), serial = pane.articleSerial
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
        scroll.reflectScrolledClipView(scroll.contentView)
        await host.turn(5)
        try #require(scroll.contentView.bounds.minY == 400)

        // Another dictionary changes no article of this one's.
        try await host.install(DictionariesPageHost.headwords(), id: "words")
        await host.model.refreshNow()
        await host.turn(20)
        #expect(reads.count == 0)

        try await host.install(atlas("new", pictured: true), id: "atlas")
        await host.model.refreshNow()
        try await host.settle("the new copy is shown") { words(pane.article) == "Town 1, new." }
        #expect(pane.article?.document.mediaByID["map"]?.filename == "map.png")
        #expect(pane.article?.document.decoded.blocks.last?.type == "image")
        #expect(reads.count == 1 && reads.blanks == 0)
        #expect(pane.articleSerial == serial && pane.articleTrail == [river])
        #expect(try articleScroll(in: host) === scroll)
        #expect(scroll.contentView.bounds.minY == 400)

        await host.model.refreshNow()
        await host.turn(20)
        #expect(reads.count == 1)

        pane.backFromArticle(library: host.library)
        await pane.articleTask?.value
        await host.turn(20)
        #expect(pane.article?.place == river)
        #expect(words(pane.article) == "River 1, new.")
        #expect(reads.count == 1)
    }

    @Test func anArticleItsDictionaryLosesIsNotFoundUntilItIsBack() async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let (pane, _) = try await showPane(in: host)
        await pane.openArticle(town, library: host.library).value
        func isGone() -> Bool {
            if case .gone(let place) = pane.articleState { place == town && pane.article == nil } else { false }
        }
        try await host.install(atlas("new", towns: false), id: "atlas")
        await host.model.refreshNow()
        try await host.settle("the entry has gone") { isGone() }
        try await host.install(atlas("newer"), id: "atlas")
        await host.model.refreshNow()
        try await host.settle("the entry is back") { words(pane.article) == "Town 1, newer." }
        try await host.library.remove(moduleID: "atlas")
        await host.model.refreshNow()
        try await host.settle("the dictionary has gone") { isGone() }
        pane.backFromArticle(library: host.library)
        #expect(pane.articleState == nil)
    }

    @Test func aPaneOutOfSightReadsItsArticleAgainOnReturn() async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let (pane, reads) = try await showPane(in: host)
        await pane.openArticle(town, library: host.library).value
        await host.turn(5)
        pane.isOnScreen = false
        try await host.install(atlas("new"), id: "atlas")
        await host.model.refreshNow()
        await host.turn(20)
        #expect(reads.count == 0)
        #expect(words(pane.article) == "Town 1, old.")
        pane.isOnScreen = true
        try await host.settle("the new copy is shown") { words(pane.article) == "Town 1, new." }
        #expect(reads.count == 1)
    }

    /// The dictionary can change while a link's page is read, and the page
    /// may then hold the copy before.
    @Test(arguments: [false, true])
    func aCopyInstalledWhileALinkIsReadIsReadAgain(goingBack: Bool) async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let pane = StudyPaneState(defaults: host.temporary.defaults), reads = Reads()
        pane.rereadArticle = reads.read
        var installed = copy(1)
        pane.installedCopies = { [installed] }
        if goingBack {
            await pane.openArticle(town, library: host.library).value
            await pane.openArticle(river, library: host.library).value
            pane.backFromArticle(library: host.library)
        } else {
            pane.openArticle(town, library: host.library)
        }
        let link = try #require(pane.articleTask)
        installed = copy(2)
        await link.value
        #expect(pane.article?.place == town)
        await pane.refreshArticle(installed: copy(1), library: host.library)
        #expect(reads.count == 0)
        await pane.refreshArticle(installed: installed, library: host.library)
        #expect(reads.count == 1)
        await pane.refreshArticle(installed: installed, library: host.library)
        #expect(reads.count == 1)
    }

    enum Overtaken: CaseIterable { case link, lookup, closed }

    @Test(arguments: Overtaken.allCases)
    func anOvertakenReadIsDropped(by event: Overtaken) async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let pane = StudyPaneState(defaults: host.temporary.defaults), hold = Hold()
        await pane.openArticle(town, library: host.library).value
        let first = try #require(pane.article)
        pane.rereadArticle = { place, library, current in
            let page = try await DictionaryArticlePage.reread(place, library, current)
            await hold.wait()
            return page
        }
        try await host.install(atlas("new"), id: "atlas")
        let (began, read) = await hold.holds { await pane.refreshArticle(installed: copy(2), library: host.library) }
        try #require(began)
        switch event {
        case .link: await pane.openArticle(river, library: host.library).value
        case .lookup: pane.lookUp(DictionaryLookup(keys: ["G26"], word: nil))
        case .closed: read.cancel()
        }
        hold.end()
        await read.value
        switch event {
        case .link: #expect(pane.article?.place == river)
        case .lookup: #expect(pane.articleState == nil)
        case .closed: #expect(pane.article?.reading == first.reading)
        }
    }

    @Test func aFailedReadLeavesTheArticleAndIsTriedAgain() async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let pane = StudyPaneState(defaults: host.temporary.defaults), article = SearchArticleReads()
        await pane.openArticle(town, library: host.library).value
        let search = SearchArticle(read: article.read)
        await search.load(.init(place: town, installed: copy(1)), library: host.library)
        try await host.install(atlas("new"), id: "atlas")
        pane.rereadArticle = article.read
        article.fails = true
        await pane.refreshArticle(installed: copy(2), library: host.library)
        await search.load(.init(place: town, installed: copy(2)), library: host.library)
        #expect(words(pane.article) == "Town 1, old.")
        #expect(words(search.page) == "Town 1, old.")
        article.fails = false
        await pane.refreshArticle(installed: copy(2), library: host.library)
        await search.load(.init(place: town, installed: copy(2)), library: host.library)
        #expect(words(pane.article) == "Town 1, new.")
        #expect(words(search.page) == "Town 1, new.")
    }

    /// Reads that can be made to fail.
    @MainActor private final class SearchArticleReads {
        var fails = false
        func read(_ place: DictionaryArticlePlace, _ library: LampLibrary, _ current: DictionaryArticlePage?) async throws -> DictionaryArticlePage? {
            if fails { throw ReadFailed() }
            return try await DictionaryArticlePage.reread(place, library, current)
        }
    }

    @Test func searchsArticleFollowsItsDictionary() async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let reads = Reads(), article = SearchArticle(read: reads.read)
        show(ScrollView { SearchDictionaryArticle(place: town, article: article) }, in: host)
        try await host.settle("the article is shown") { words(article.page) == "Town 1, old." }
        try await host.install(DictionariesPageHost.headwords(), id: "words")
        await host.model.refreshNow()
        await host.turn(20)
        #expect(reads.count == 1)

        try await host.install(atlas("new", pictured: true), id: "atlas")
        await host.model.refreshNow()
        try await host.settle("the new copy is shown") { words(article.page) == "Town 1, new." }
        #expect(article.page?.document.mediaByID["map"]?.filename == "map.png")
        // Only the first read found no page.
        #expect(reads.count == 2 && reads.blanks == 1)

        try await host.install(atlas("newer", towns: false), id: "atlas")
        await host.model.refreshNow()
        try await host.settle("the entry has gone") { article.page == nil }
        #expect(!article.isLoading)
        #expect(reads.count == 3)
    }

    @Test func searchDropsAnOvertakenReadAndRepeatsNone() async throws {
        let host = try await library(atlas("old"))
        defer { host.close() }
        let hold = Hold()
        var count = 0, isSlow = false
        let article = SearchArticle { place, library, current in
            count += 1
            let holds = isSlow
            let page = try await DictionaryArticlePage.reread(place, library, current)
            if holds { await hold.wait() }
            return page
        }
        let first = SearchArticle.Request(place: town, installed: copy(1))
        await article.load(first, library: host.library)
        await article.load(first, library: host.library)
        #expect(count == 1)
        isSlow = true
        let (began, slow) = await hold.holds { await article.load(.init(place: town, installed: copy(2)), library: host.library) }
        try #require(began)
        isSlow = false
        slow.cancel()
        try await host.install(atlas("new"), id: "atlas")
        await article.load(.init(place: town, installed: copy(3)), library: host.library)
        hold.end()
        await slow.value
        #expect(words(article.page) == "Town 1, new.")
        #expect(count == 3)
    }
}
