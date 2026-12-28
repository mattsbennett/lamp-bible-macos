import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SQLite3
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

/// The reader's place in an open article as pictures come in above it: a
/// dictionary that came with Lamp gets its edition with pictures.
extension OpenArticleRefreshTests {
    enum Place: CaseIterable { case pane, search, dictionaries }

    private static let edition = LampPictureEdition(
        download: LampOfferedModule(
            id: "atlas", name: "Atlas", abbreviation: "atlas", version: "1", url: URL(string: "https://lamp.invalid/atlas.lamp")!,
            size: 1, sha256: "", refusedStorefronts: []),
        pictureCount: 4)

    /// Eighty paragraphs, and with `sized` pictures before three of the first
    /// and one near the end.
    /// `lost` are paragraphs left out. `named` gives each an ID, which shows
    /// nowhere.
    private func long(sized: Bool? = nil, lost: Range<Int> = 0..<0, named: Bool = false) -> String {
        let blocks = (1...80).filter { !lost.contains($0) }.flatMap { n -> [String] in
            let paragraph = #"{\#(named ? #""id":"p\#(n)","# : "")"type":"paragraph","content":{"text":"Town \#(n), as it was."}}"#
            let picture = #"{"type":"image","mediaId":"map"}"#
            return sized != nil && [1, 5, 10, 75].contains(n) ? [picture, paragraph] : [paragraph]
        }
        let size = sized == true ? #","width":600,"height":600"# : ""
        let media = sized == nil ? "" : #""media":[{"id":"map","type":"image","filename":"map.png","mimeType":"image/png"\#(size)}],"#
        return #"""
        {"meta":{"schemaVersion":"3.1","id":"atlas","type":"dictionary","name":"Atlas","keyType":"headword","language":"english"},
         \#(media)"entries":[{"key":"town","lemma":"Town","blocks":[\#(blocks.joined(separator: ","))]}]}
        """#
    }

    private func compiled(_ json: String, in root: URL) throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "atlas.json",
                                               destinationURL: folder.appendingPathComponent("atlas.lamp")).outputURL
    }

    /// An app's own modules, with the atlas and no pictures.
    private func bundle(in root: URL) throws -> URL {
        let module = try compiled(long(), in: root), database = root.appendingPathComponent("bundle.sqlite")
        try LampZlib.decompress(fileAt: module, to: database)
        var db: OpaquePointer?
        try #require(sqlite3_open(database.path, &db) == SQLITE_OK)
        let made = sqlite3_exec(db, """
            CREATE TABLE lexicons(id TEXT, name TEXT, language TEXT, key_type TEXT);
            INSERT INTO lexicons VALUES ('atlas', 'Atlas', 'english', 'headword');
            """, nil, nil, nil)
        sqlite3_close(db)
        try #require(made == SQLITE_OK)
        let archive = root.appendingPathComponent("bundled_modules.db.zlib")
        try LampZlib.compress(fileAt: database, to: archive)
        return archive
    }

    private func installPictures(
        sized: Bool = true, lost: Range<Int> = 0..<0, named: Bool = false, in host: DictionariesPageHost, root: URL
    ) async throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let file = try ModuleMediaFixture.carrying(
            compiled(long(sized: sized, lost: lost, named: named), in: root), files: [("map.png", png)], in: root)
        _ = try await host.library.install(from: file)
        await host.model.refreshNow()
    }

    private struct Look {
        let offset, height: CGFloat
        /// The rows of pixels in view, from the top.
        let rows: [Data]

        /// How many rows from `first` down `before` had neither there nor a
        /// pixel away. What is above can grow by a fraction of one.
        func moved(from before: Look, first: Int = 0) -> Int {
            rows.indices.dropFirst(first).count { row in
                !(row - 1...row + 1).contains { before.rows.indices.contains($0) && before.rows[$0] == rows[row] }
            }
        }
    }

    /// What of the article is in view, and how far down it that is.
    private func look(in host: DictionariesPageHost) throws -> Look {
        host.window.contentView?.layoutSubtreeIfNeeded()
        let scroll = try articleScroll(in: host), article = try #require(scroll.documentView)
        // The words, and not the scroller, whose knob shortens as the article
        // grows.
        var shown = article.convert(scroll.contentView.bounds, from: scroll.contentView).insetBy(dx: 20, dy: 0)
        shown.size.width = 300
        let picture = try #require(article.bitmapImageRepForCachingDisplay(in: shown))
        article.cacheDisplay(in: shown, to: picture)
        let bytes = try #require(picture.bitmapData), length = picture.bytesPerRow
        let rows = (0..<picture.pixelsHigh).map { Data(bytes: bytes + $0 * length, count: length) }
        return Look(offset: scroll.contentView.bounds.minY, height: article.frame.height, rows: rows)
    }

    /// The atlas's one article, offering its pictures, `offset` down it. The
    /// closure gives the page on screen.
    private func open(
        at offset: CGFloat, in place: Place, root: URL
    ) async throws -> (host: DictionariesPageHost, page: () -> DictionaryArticlePage?) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let host = try await DictionariesPageHost(bundled: bundle(in: root)), page: () -> DictionaryArticlePage?
        host.model.pictureEditions = [Self.edition]
        await host.model.refreshNow()
        switch place {
        case .pane:
            let (pane, _) = try await showPane(in: host)
            await pane.openArticle(town, library: host.library).value
            page = { pane.article }
        case .search:
            let article = SearchArticle()
            // As the result's pane has it.
            show(ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Town").font(.system(size: 28, weight: .bold))
                    SearchDictionaryArticle(place: town, article: article)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.vertical, 34)
                .frame(maxWidth: .infinity)
            }, in: host)
            page = { article.page }
        case .dictionaries:
            await host.show()
            page = { host.browser.reading?.page }
        }
        try await host.settle("the article is shown") { page() != nil }
        await host.turn(60)
        #expect(host.model.offeredPictureEdition(of: "atlas") != nil)
        let scroll = try articleScroll(in: host)
        try #require((scroll.documentView?.frame.height ?? 0) > offset + 2 * scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        await host.turn(5)
        try #require(scroll.contentView.bounds.minY == offset)
        return (host, page)
    }

    /// Every look from the one that shows the pictures' edition on, until its
    /// pictures are in and all is still.
    private func looks(in host: DictionariesPageHost, once isShown: () -> Bool) async throws -> [Look] {
        for _ in 0..<2_000 where !isShown() { await host.turn() }
        try #require(isShown())
        await host.turn()
        var looks: [Look] = []
        for _ in 0..<120 {
            looks.append(try look(in: host))
            await host.turn()
        }
        return looks
    }

    @Test(arguments: Place.allCases, [true, false])
    func picturesComingInAboveMoveNothingInView(in place: Place, sized: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (host, page) = try await open(at: 1_000, in: place, root: root)
        defer { host.close() }
        let before = try look(in: host)
        try await installPictures(sized: sized, in: host, root: root)
        let looks = try await looks(in: host) { page()?.document.mediaByID["map"] != nil }
        #expect(host.model.offeredPictureEdition(of: "atlas") == nil)
        let after = try #require(looks.last)
        #expect(after.height > before.height + 1_000, "the pictures are in")
        #expect(after.offset > before.offset + 1_000)
        #expect(Set(before.rows).count > 100, "words are in view")
        #expect(looks.allSatisfy { $0.moved(from: before) == 0 }, "\(Set(looks.map(\.offset)))")
        #expect(after.rows == before.rows)
    }

    @Test(arguments: Place.allCases)
    func aReaderAtTheTopStaysThere(in place: Place) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (host, page) = try await open(at: 0, in: place, root: root)
        defer { host.close() }
        try await installPictures(in: host, root: root)
        let looks = try await looks(in: host) { page()?.document.mediaByID["map"] != nil }
        #expect(looks.allSatisfy { $0.offset == 0 }, "\(Set(looks.map(\.offset)))")
    }

    /// The edition can word a paragraph another way, or leave it out. The
    /// next one down is held then.
    @Test func whereTheTopParagraphHasGoneTheNextStays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (host, page) = try await open(at: 1_000, in: .pane, root: root)
        defer { host.close() }
        let before = try look(in: host)
        // The one at the top of the view, with some on either side.
        try await installPictures(lost: 22..<34, in: host, root: root)
        let looks = try await looks(in: host) { page()?.document.mediaByID["map"] != nil }
        let half = before.rows.count / 2
        #expect(Set(before.rows.dropFirst(half)).count > 100, "words are in view")
        #expect(looks.allSatisfy { $0.moved(from: before, first: half) == 0 }, "\(Set(looks.map(\.offset)))")
        #expect(looks.allSatisfy { $0.moved(from: before) > 0 }, "the ones that went were in view")
    }

    /// As when its scroller comes or goes, which is no change to the article.
    @Test func aChangeOfWidthLeavesTheArticleAsFarDown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (host, page) = try await open(at: 1_000, in: .pane, root: root)
        defer { host.close() }
        try await installPictures(in: host, root: root)
        let wide = try #require(try await looks(in: host) { page()?.document.mediaByID["map"] != nil }.last)
        host.window.setContentSize(CGSize(width: 450, height: 640))
        await host.turn(20)
        let narrow = try look(in: host)
        #expect(narrow.height < wide.height - 200, "the pictures have shrunk with it")
        #expect(narrow.offset == wide.offset)
    }

    /// Dictionaries takes the article down for the new edition, and the
    /// window can be resized before it is back.
    @Test func anArticleComesBackToItsPlaceAtAnotherWidth() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (host, page) = try await open(at: 1_000, in: .dictionaries, root: root)
        defer { host.close() }
        let before = try look(in: host), width = try articleScroll(in: host).contentView.bounds.width
        // Behind another place, the page reads nothing until it is back.
        host.requests.isBehind = true
        await host.turn(5)
        try await installPictures(in: host, root: root)
        try await host.settle("the article is down") {
            host.views(NSScrollView.self).allSatisfy { ($0.documentView?.frame.height ?? 0) < 1_000 }
        }
        host.window.setContentSize(CGSize(width: 760, height: 640))
        await host.turn(5)
        host.requests.isBehind = false
        let looks = try await looks(in: host) { page()?.document.mediaByID["map"] != nil }
        #expect(try articleScroll(in: host).contentView.bounds.width < width - 50)
        #expect(Set(before.rows).count > 100, "words are in view")
        #expect(looks.allSatisfy { $0.moved(from: before) == 0 }, "\(Set(looks.map(\.offset)))")
    }

    /// The same in a paragraph many windows long, which is shorter in a wider
    /// one: the reader comes back as far through it, not as far down it.
    @Test func aPlaceInALongParagraphComesBackInAWiderWindow() async throws {
        func edition(of others: Int) -> String {
            let words = (1...900).map { "Word \($0) of many." }.joined(separator: " ")
            let entries = [#"{"key":"town","lemma":"Town","blocks":[{"type":"paragraph","content":{"text":"\#(words)"}}]}"#]
                + (0..<others).map { #"{"key":"z\#($0)","lemma":"Z\#($0)","blocks":[{"type":"paragraph","content":{"text":"Z"}}]}"# }
            return #"""
            {"meta":{"schemaVersion":"3.1","id":"atlas","type":"dictionary","name":"Atlas","keyType":"headword","language":"english"},
             "entries":[\#(entries.joined(separator: ","))]}
            """#
        }
        let host = try await DictionariesPageHost()
        defer { host.close() }
        try await host.install(edition(of: 1), id: "atlas")
        await host.show()
        try await host.settle("the entry is shown") { host.front == "town" }
        let wide = host.window.contentLayoutRect.size
        host.window.setContentSize(CGSize(width: wide.width - 200, height: wide.height))
        await host.turn(20)
        let scroll = try articleScroll(in: host), tall = try #require(scroll.documentView).frame.height
        try #require(tall > 4_000)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: tall / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        await host.turn(5)

        host.requests.isBehind = true
        await host.turn(5)
        try await host.install(edition(of: 2), id: "atlas")
        await host.model.refreshNow()
        try await host.settle("the article is down") {
            host.views(NSScrollView.self).allSatisfy { ($0.documentView?.frame.height ?? 0) < 2_000 }
        }
        host.window.setContentSize(wide)
        await host.turn(5)
        host.requests.isBehind = false
        try await host.settle("the article is back") {
            host.views(NSScrollView.self).contains { ($0.documentView?.frame.height ?? 0) > 2_000 }
        }
        await host.turn(20)
        let back = try articleScroll(in: host), short = try #require(back.documentView).frame.height
        try #require(short < tall * 0.8)
        #expect(abs(back.contentView.bounds.minY / short - 0.5) < 0.02, "\(back.contentView.bounds.minY) of \(short), was \(tall / 2) of \(tall)")
    }

    /// The next edition's blocks are found among those of the one on screen,
    /// though it drew nothing anywhere else than the one before it.
    @Test(arguments: [Place.pane, .search])
    func anEditionThatLooksTheSameIsStillTheOneComparedWith(in place: Place) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (host, page) = try await open(at: 1_000, in: place, root: root)
        defer { host.close() }
        // The first ends the offer, so that the second moves nothing.
        for named in [false, true] {
            let reading = page()?.reading
            try await host.install(long(named: named), id: "atlas")
            await host.model.refreshNow()
            try await host.settle("the edition is shown") { page()?.reading != reading }
            await host.turn(20)
        }
        #expect(page()?.document.decoded.blocks.first?.id == "p1")
        let before = try look(in: host)
        try await installPictures(named: true, in: host, root: root)
        let looks = try await looks(in: host) { page()?.document.mediaByID["map"] != nil }
        #expect(looks.allSatisfy { $0.moved(from: before) == 0 }, "\(Set(looks.map(\.offset)))")
        #expect(try #require(looks.last).offset > before.offset + 1_000)
    }
}
