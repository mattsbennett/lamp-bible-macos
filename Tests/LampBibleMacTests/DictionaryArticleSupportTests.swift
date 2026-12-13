import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SQLite3
import Testing
@testable import LampBibleMac

struct DictionaryArticleSupportTests {
    private typealias Place = DictionaryArticlePlace

    @Test func placesKeepTheBytesOfEveryID() {
        let a = "é", b = "e\u{301}"
        let place = Place(moduleID: a, key: a, anchor: a)
        let module = Place(moduleID: b, key: a, anchor: a)
        let key = Place(moduleID: a, key: b, anchor: a)
        let anchor = Place(moduleID: a, key: a, anchor: b)
        #expect(Set([place, module, key, anchor]).count == 4)
        #expect(place.sameEntry(as: anchor))
        #expect(!place.sameEntry(as: module))
        #expect(!place.sameEntry(as: key))
        #expect(place.scrollPassage != key.scrollPassage)
        #expect(Place(link: place.link) == place)
    }

    @Test func anchorsLandOnTheHeaderBlockOrFigureChild() {
        #expect(Place.landing(nil) == BookAnchorLanding(blockIndex: -1))
        #expect(Place.landing(LampBlockAnchor(block: 3)) == BookAnchorLanding(blockIndex: 3))
        #expect(Place.landing(LampBlockAnchor(block: 5, child: 2)) ==
                BookAnchorLanding(blockIndex: 5, child: BookAnchorChildScrollID(block: 5, child: 2)))
    }

    @Test func wordsAskAllVisibleArticlesButOnlyDefaultEntries() {
        let defaults = DictionaryPaneSearch.defaults(for: ["grace"]) { $0.rawValue }
        let visible = ["greek", "hebrew", "headwords"]
        let word = DictionaryPaneSearch.plan(query: "grace", picked: nil, visible: visible, defaults: defaults)
        #expect(word.entries == [LampExactID("greek"), LampExactID("hebrew")])
        #expect(word.articles == Set(visible.map(LampExactID.init)))
        let picked = DictionaryPaneSearch.plan(query: "grace", picked: "headwords", visible: visible, defaults: defaults)
        #expect(picked.entries == [LampExactID("headwords")])
        #expect(picked.articles == picked.entries)
        let none = DictionaryPaneSearch.plan(query: "grace", picked: nil, visible: visible, defaults: [])
        #expect(none.entries == word.articles)
    }

    @Test func strongsLookupsAndTypedKeysStayWithTheirLexicons() {
        let lookup = DictionaryPaneSearch.defaults(for: ["G26"]) { $0.rawValue }
        #expect(lookup == ["greek"])
        for picked in [nil, "headwords"] {
            let plan = DictionaryPaneSearch.plan(query: "G26", picked: picked, visible: ["greek", "headwords"], defaults: lookup)
            #expect(plan.entries == [LampExactID(picked ?? "greek")])
            #expect(plan.articles.isEmpty)
        }
    }

    @Test func anArticleReplacesOnlyItsOwnEntryAndRanksByTitle() {
        let key = "café"
        let place = Place(moduleID: "one", key: key)
        let hit = LampModuleSearchResult(id: "hit", kind: .dictionary, moduleID: "one", moduleName: "One",
                                         title: "Cafe", snippet: "words", entryKey: key, place: place.link)
        func entry(_ module: String, _ key: String) -> LampDictionaryResult {
            LampDictionaryResult(entryID: key, moduleID: module, moduleName: module, key: key, lemma: "Other", senses: [])
        }
        let entries = [entry("one", key), entry("two", key), entry("one", "cafe\u{301}")]
        let rows = DictionaryPaneSearch.combined(entries: entries, articles: [hit], query: "Cafe")
        #expect(rows.map(\.id) == [.article(place), .entry(LampExactID("two"), LampExactID(key)),
                                   .entry(LampExactID("one"), LampExactID("cafe\u{301}"))])
    }

    private func installExamples(at root: URL) async throws -> LampLibrary {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let schemas = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lamp-bible-core/Schemas")
        for (name, id) in [("lexicon_article_example", "example-articles"), ("lexicon_example", "lexicon_example")] {
            let source = schemas.appendingPathComponent(name + ".json")
            let archive = try LampModuleCompiler().compile(
                data: Data(contentsOf: source), sourceFilename: source.lastPathComponent,
                destinationURL: root.appendingPathComponent(id + ".lamp")
            )
            _ = try await library.install(from: archive.outputURL)
        }
        return library
    }

    @MainActor @Test func articleLinksLandAndBackRetracesEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let pane = StudyPaneState()
        let id = "example-articles"
        let first = Place(moduleID: id, key: "SYNAGOGUE", anchor: "synagogue-1")
        await pane.openArticle(first, library: library).value
        let page = try #require(pane.article)
        #expect(page.landing.blockIndex == 1)
        #expect(page.document.containingKind == "dictionary")
        #expect(page.document.decoded.blocks.count >= 4)
        let serial = pane.articleSerial
        await pane.openArticle(Place(moduleID: id, key: "synagogue", anchor: "gone"), library: library).value
        #expect(pane.article?.landing.blockIndex == -1)
        #expect(pane.articleSerial > serial)
        #expect(pane.articleTrail.isEmpty)
        var fellBack = false
        await pane.openArticle(Place(moduleID: id, key: "absent"), library: library, otherwise: { fellBack = true }).value
        #expect(fellBack)
        let next = Place(moduleID: id, key: "temple")
        await pane.openArticle(next, library: library).value
        #expect(pane.article?.place == next)
        #expect(pane.articleTrail.count == 1)
        pane.backFromArticle(library: library)
        await pane.articleTask?.value
        #expect(pane.article?.entry.key == "synagogue")
        pane.backFromArticle(library: library)
        #expect(pane.article == nil)
    }

    private func installRevision(in library: LampLibrary, at root: URL, id: String = "example-articles") async throws {
        let revised = #"""
        {"meta":{"schemaVersion":"3.1","id":"\#(id)","type":"dictionary","name":"Revised","keyType":"headword","language":"english"},
         "entries":[{"key":"synagogue","lemma":"Synagogue","blocks":[{"type":"paragraph","id":"synagogue-1","content":{"text":"Revised body"}}]}]}
        """#
        let folder = root.appendingPathComponent("revised")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try LampModuleCompiler().compile(
            data: Data(revised.utf8), sourceFilename: "revised.json", destinationURL: folder.appendingPathComponent(id + ".lamp")
        )
        _ = try await library.install(from: file.outputURL)
    }

    @Test func aReplacedArticleLandsInItsNewBody() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let place = Place(moduleID: "example-articles", key: "synagogue", anchor: "synagogue-1")
        let original = try await DictionaryArticlePage.read(place, library: library)
        let page = try #require(original)
        try await installRevision(in: library, at: root)
        let changed = try await DictionaryArticlePage.read(place, library: library, current: page)
        #expect(changed?.landing.blockIndex == 0)
        #expect(changed?.document.decoded.blocks.first?.content?.text == "Revised body")
    }

    @MainActor @Test func backResolvesReplacedAndRemovedDictionaries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let pane = StudyPaneState()
        let place = Place(moduleID: "example-articles", key: "synagogue", anchor: "synagogue-1")
        await pane.openArticle(Place(moduleID: "lexicon_example", key: "EX1"), library: library).value
        await pane.openArticle(place, library: library).value
        await pane.openArticle(Place(moduleID: "example-articles", key: "temple"), library: library).value
        try #require(pane.articleTrail.count == 2)
        try await installRevision(in: library, at: root)
        pane.backFromArticle(library: library)
        await pane.articleTask?.value
        #expect(pane.article?.landing.blockIndex == 0)
        #expect(pane.article?.document.decoded.blocks.first?.content?.text == "Revised body")
        try await library.remove(moduleID: "lexicon_example")
        pane.backFromArticle(library: library)
        await pane.articleTask?.value
        guard case .notFound = pane.articleState else { Issue.record("Expected Article Not Found"); return }
        pane.backFromArticle(library: library)
        #expect(pane.articleState == nil)
    }

    @MainActor @Test func articlePagesDoNotEvictAnotherTabsLookup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let pool = ReaderTabPool()
        let first = pool.currentStudyPane
        first.recents.keep("love", for: "G26")
        pool.show(UUID())
        let pane = pool.currentStudyPane
        #expect(first.recentArticles === pane.recentArticles)
        for index in 0..<24 {
            let place = Place(moduleID: "example-articles", key: "temple", anchor: "\(index)")
            await pane.openArticle(place, library: library).value
            #expect(pane.article?.place == place)
        }
        #expect(first.recents.value(for: "G26", as: String.self) == "love")
        let oldest = Place(moduleID: "example-articles", key: "temple", anchor: "0")
        let newest = Place(moduleID: "example-articles", key: "temple", anchor: "23")
        #expect(first.recentArticles.value(for: oldest, as: DictionaryArticlePage.self) == nil)
        #expect(first.recentArticles.value(for: newest, as: DictionaryArticlePage.self)?.place == newest)
    }

    @MainActor @Test func pickerAndBrowseKeyChangeWhenArticlesAppearOrDisappear() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        try await library.remove(moduleID: "example-articles")
        let defaults = try #require(UserDefaults(suiteName: "lamp.articles.\(UUID().uuidString)"))
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        let id = "lexicon_example"
        await model.refreshNow()
        let old = model.dictionaryBrowseKey(id)
        #expect(try await library.dictionaryArticles(moduleID: id).divisions.isEmpty)
        try await installRevision(in: library, at: root, id: id)
        await model.refreshNow()
        let revised = model.dictionaryBrowseKey(id)
        #expect(old != revised)
        #expect(try await !library.dictionaryArticles(moduleID: id).divisions.isEmpty)
        _ = try await library.install(from: root.appendingPathComponent(id + ".lamp"))
        await model.refreshNow()
        #expect(model.dictionaryBrowseKey(id) != revised)
        #expect(try await library.dictionaryArticles(moduleID: id).divisions.isEmpty)
    }

    @MainActor @Test func articleReferencesFallBackWhenTheWindowCannotOpenThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let book = #"""
        {"meta":{"schemaVersion":"1.0","id":"atlas","type":"book","title":"Atlas","language":"en"},
         "sections":[{"id":"maps","type":"chapter","title":"Maps","content":[{"type":"paragraph","content":{"text":"Text"}}]}]}
        """#
        let file = try LampModuleCompiler().compile(
            data: Data(book.utf8), sourceFilename: "atlas.json", destinationURL: root.appendingPathComponent("atlas.lamp")
        )
        _ = try await library.install(from: file.outputURL)
        let defaults = try #require(UserDefaults(suiteName: "lamp.articles.\(UUID().uuidString)"))
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let pane = StudyPaneState()
        var opened: [LampApplicationLink] = []
        var fallbacks = 0
        func follow(_ link: LampApplicationLink) {
            pane.openArticleReference(link, model: model, openPlace: { opened.append($0) }, otherwise: { fallbacks += 1 })
        }
        let section = LampApplicationLink.book(moduleID: "atlas", sectionID: "maps", anchor: nil)
        let note = LampApplicationLink.commentaryFrontMatter(moduleID: "notes", book: 1, sectionID: "intro", anchor: nil)
        for link in [section, .book(moduleID: "atlas", sectionID: "gone", anchor: nil),
                     .book(moduleID: "missing", sectionID: nil, anchor: nil), .writing(id: "other"), note] {
            follow(link)
            await pane.articleTask?.value
        }
        #expect(opened == [section, note])
        #expect(fallbacks == 3)
        follow(section)
        let pending = pane.articleTask
        pane.supersedeLinks()
        await pending?.value
        #expect(opened == [section, note])
        #expect(fallbacks == 3)
    }

    @MainActor @Test func supersededLinksNeverReplaceALookup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let pane = StudyPaneState()
        let task = pane.openArticle(Place(moduleID: "example-articles", key: "temple"), library: library)
        pane.lookUp(DictionaryLookup(keys: ["G26"], word: nil))
        await task.value
        #expect(task.isCancelled)
        #expect(pane.article == nil)
    }

    @Test func browseFollowsAnEmptyPageAndJoinsSplitDivisions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let keys = (1...200).map { "G\($0)" } + (1...201).map { "word\($0)" } + ["last"]
        let rows = keys.map { key -> String in
            let division = key == "last" ? #","division":"Z""# : ""
            return #"{"key":"\#(key)","lemma":"\#(key)"\#(division),"blocks":[{"type":"paragraph","content":{"text":"Words"}}]}"#
        }
        let json = #"""
        {"meta":{"schemaVersion":"3.1","id":"pages","type":"dictionary","name":"Pages","keyType":"example","language":"english"},
         "entries":[\#(rows.joined(separator: ","))]}
        """#
        let compiled = try LampModuleCompiler().compile(
            data: Data(json.utf8), sourceFilename: "pages.json", destinationURL: root.appendingPathComponent("pages.lamp")
        )
        // A hand-made headword file can have a whole page of keys the reader skips.
        let db = root.appendingPathComponent("pages.sqlite")
        try LampZlib.decompress(fileAt: compiled.outputURL, to: db)
        var handle: OpaquePointer?
        try #require(sqlite3_open(db.path, &handle) == SQLITE_OK)
        let result = sqlite3_exec(handle, "UPDATE module_metadata SET key_type = 'headword'", nil, nil, nil)
        sqlite3_close(handle)
        try #require(result == SQLITE_OK)
        let archive = root.appendingPathComponent("changed.lamp")
        try LampZlib.compress(fileAt: db, to: archive)
        _ = try await library.install(from: archive)
        var list = DictionaryArticleBrowse()
        list.append(try await DictionaryArticleBrowse.page(library: library, moduleID: "pages", after: nil))
        let first = try #require(list.divisions.first)
        #expect(first.id == nil)
        #expect(first.rows.count == 200)
        let cursor = try #require(list.next)
        list.append(try await DictionaryArticleBrowse.page(library: library, moduleID: "pages", after: cursor))
        #expect(list.next == nil)
        #expect(list.divisions.count == 2)
        #expect(list.divisions.first?.rows.map(\.key) == (1...201).map { "word\($0)" })
        let last = try #require(list.divisions.last?.rows.last)
        #expect(Place(last) == Place(moduleID: "pages", key: "last"))
    }

    @MainActor @Test func searchAndThePaneFindArticleWordsByPlace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let defaults = try #require(UserDefaults(suiteName: "lamp.articles.\(UUID().uuidString)"))
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        await model.refresh().value
        await model.restOfTheLibraryRead?.value
        let wanted = Place(moduleID: "example-articles", key: "synagogue")
        for kind in [nil, LampModuleKind.dictionary] {
            let task = try #require(model.searchModules("Nazareth", kind: kind))
            await task.value
            #expect(model.moduleSearchResults.compactMap(Place.init(searchHit:)) == [wanted])
        }
        let plan = DictionaryPaneSearch.plan(query: "Nazareth", picked: nil, visible: ["example-articles", "lexicon_example"],
                                             defaults: ["lexicon_example"])
        let rows = try await DictionaryPaneSearch.search("Nazareth", plan: plan, library: library)
        #expect(rows.map(\.id) == [.article(wanted)])
        if case .article(let hit, _) = rows.first {
            #expect(hit.snippet.contains("<mark>Nazareth</mark>"))
        }
    }

    @Test func anOlderDictionaryStillOpensItsSensesAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let old = Place(moduleID: "lexicon_example", key: "EX1")
        let read = try await DictionaryArticlePage.read(old, library: library)
        let page = try #require(read)
        #expect(!page.entry.senses.isEmpty)
        #expect(page.document.decoded.blocks.isEmpty)
        #expect(try await library.dictionaryArticles(moduleID: old.moduleID.string).divisions.isEmpty)
    }
}
