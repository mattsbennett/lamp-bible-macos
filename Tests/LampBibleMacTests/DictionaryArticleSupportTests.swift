import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SQLite3
import SwiftUI
import Testing
@testable import LampBibleMac

struct DictionaryArticleSupportTests {
    private typealias Place = DictionaryArticlePlace

    @Test func filteringKeepsTheOpenArticleUntilAnotherRowIsChosen() {
        func row(_ title: String) -> DictionaryListing.Row {
            .init(title: title, words: [.init(moduleID: "words", key: title, title: title)])
        }
        let ark = row("Ark"), ash = row("Ash")
        let both = DictionaryListing.Group(id: 2, block: nil, letter: "A", rows: [ark, ash])
        let onlyArk = DictionaryListing.Group(id: 2, block: nil, letter: "A", rows: [ark])
        let match = DictionaryListing.selection(in: [both], current: ash, linked: nil, saved: ark.id)
        #expect(match.row?.id == ash.id)
        #expect(match.group == 2)
        let hidden = DictionaryListing.selection(in: [onlyArk], current: ash, linked: nil, saved: nil)
        #expect(hidden.row?.id == ash.id)
        #expect(hidden.group == nil)
        let empty = DictionaryListing.selection(in: [], current: ash, linked: nil, saved: nil)
        #expect(empty.row?.id == ash.id)
        let chosen = DictionaryListing.selection(in: [both], current: ark, linked: nil, saved: ash.id)
        #expect(chosen.row?.id == ark.id)
        let initial = DictionaryListing.selection(in: [both], current: nil, linked: nil, saved: nil)
        #expect(initial.row?.id == ark.id)
    }

    @Test func dictionaryIndexFitsTheListHeight() {
        let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
        let step = DictionaryIndexItem.rowHeight
        for capacity in 0...28 {
            let items = DictionaryIndexItem.fitted(letters, height: CGFloat(capacity + 1) * step - 0.5)
            #expect(items.count <= capacity)
            if capacity < 2 { continue }
            #expect(items.count == min(capacity, letters.count))
            #expect(items.first?.label == "A")
            #expect(items.last?.label == "Z")
            #expect(items.map(\.id) == Array(Set(items.map(\.id))).sorted())
            for item in items where item.label != "•" {
                #expect(item.label == letters[item.id])
            }
            #expect(items.contains { $0.label == "•" } == (3..<letters.count).contains(capacity))
        }
        let short = DictionaryIndexItem.fitted(letters, height: 5 * step)
        #expect(short.map(\.label) == ["A", "•", "N", "•", "Z"])
        #expect(short.map(\.range) == ["A", "B–M", "N", "O–Y", "Z"])
        let hebrew = ["א", "ב", "ג"]
        #expect(DictionaryIndexItem.fitted(hebrew, height: 3 * step).map(\.label) == hebrew)
        #expect(DictionaryIndexItem.fitted([], height: step).isEmpty)
        #expect(DictionaryIndexItem.fitted(["א"], height: step).first?.label == "א")
    }

    @Test func dictionaryMenuAndSearchUseTheInstalledAbbreviation() {
        let bdb = LampDictionarySource(moduleID: "bdb", name: "Brown-Driver-Briggs", isHeadword: false)
        let other = LampInstalledModule(id: "other", kind: .dictionary, name: "Other", abbreviation: "OT")
        let module = LampInstalledModule(id: "bdb", kind: .dictionary, name: bdb.name, isBundled: true)
        let label = DictionarySourceLabel(source: bdb, modules: [other, module])
        #expect(label.title == bdb.name)
        #expect(label.prompt == "Search \(bdb.name)")
        let source = LampDictionarySource(moduleID: "example-articles", name: "Example Articles", isHeadword: true)
        let installed = LampInstalledModule(id: source.moduleID, kind: .dictionary, name: source.name, abbreviation: "EA")
        #expect(DictionarySourceLabel(source: source, modules: [other, installed]).title == "EA")
        #expect(DictionarySourceLabel(source: source, modules: [other]).title == source.name)
        #expect(DictionarySourceLabel(source: nil, modules: [module]).prompt == "Search All Dictionaries")
    }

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

    @Test func lexiconSearchExcludesHeadwordsEvenAsDefaultsOrPicks() {
        let greek = LampDictionarySource(moduleID: "greek", name: "Greek", isHeadword: false)
        let hebrew = LampDictionarySource(moduleID: "hebrew", name: "Hebrew", isHeadword: false)
        let words = LampDictionarySource(moduleID: "words", name: "Words", isHeadword: true)
        let shelf = LampDictionaryShelf([greek, hebrew, words])
        let defaults = DictionaryPaneSearch.defaults(for: ["grace"]) { $0.rawValue }
        let both = Set([greek.id, hebrew.id])
        #expect(DictionaryPaneSearch(shelf: shelf, picked: nil, defaults: defaults).entries == both)
        #expect(DictionaryPaneSearch(shelf: shelf, picked: "words", defaults: []).entries == both)
        #expect(DictionaryPaneSearch(shelf: shelf, picked: "hebrew", defaults: defaults).entries == [hebrew.id])
        let alone = LampDictionaryShelf([words])
        #expect(DictionaryPaneSearch(shelf: alone, picked: nil, defaults: ["words"]).entries.isEmpty)
    }

    @MainActor @Test func strongsKeepsLanguageMappingAndExactKeyLookup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let json = #"""
        {"meta":{"schemaVersion":"3.0","id":"greek","type":"dictionary","name":"Greek","keyType":"strongs","language":"greek"},
         "entries":[{"key":"G26","lemma":"ἀγάπη","senses":[{"id":"1","definition":"love"}]},
                    {"key":"G27","lemma":"other","senses":[{"id":"1","definition":"See G26."}]}]}
        """#
        let compiled = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "greek.json",
                                                       destinationURL: root.appendingPathComponent("greek.lamp"))
        _ = try await library.install(from: compiled.outputURL)
        let shelf = LampDictionaryShelf(try await library.dictionarySourceFiles().map(\.source))
        let defaults = DictionaryPaneSearch.defaults(for: ["G0026"]) { $0.rawValue }
        #expect(defaults == ["greek"])
        let plan = DictionaryPaneSearch(shelf: shelf, picked: nil, defaults: defaults)
        #expect(plan.moduleIDs == ["greek"])
        let exact = try await plan.exact(["G0026"], library: library)
        #expect(exact.map(\.key) == ["G26"])
        let temporary = TemporaryDefaults("lamp.verse.pin.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults)
        let other = json.replacingOccurrences(of: #""id":"greek""#, with: #""id":"greek2""#)
            .replacingOccurrences(of: #""name":"Greek""#, with: #""name":"Second Greek""#)
        let second = try LampModuleCompiler().compile(data: Data(other.utf8), sourceFilename: "greek2.json",
                                                     destinationURL: root.appendingPathComponent("greek2.lamp"))
        _ = try await library.install(from: second.outputURL)
        let unfiltered = try await library.dictionaryEntries(keys: ["G0026"])
        #expect(Set(unfiltered.map(\.moduleID)) == ["greek", "greek2"])
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        for preferred in ["greek", "greek2"] {
            temporary.defaults.set(preferred, forKey: "studyInspector.greekDictionaryModuleID")
            pane.tool = "verse"
            pane.pinStrongs("G0026", model: model)
            await pane.articleTask?.value
            let item = try #require(pane.study.pinned)
            #expect(item.kind == .lexiconEntry)
            #expect(item.dictionaryPlace == Place(moduleID: preferred, key: "G26"))
        }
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

    @MainActor @Test func pinnedLinksFollowBibleEntriesAndOpenLexiconInThePane() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let temporary = TemporaryDefaults("lamp.pin.links.")
        defer { temporary.remove() }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let pane = StudyPaneState(defaults: temporary.defaults)
        let first = Place(moduleID: "example-articles", key: "synagogue")
        let second = Place(moduleID: "example-articles", key: "temple", anchor: "temple-courts")
        let lexicon = Place(moduleID: "lexicon_example", key: "EX1")
        let original = try await DictionaryArticlePage.read(first, library: library)
        let pin = try #require(original).dictionaryPin
        pane.pinBesideReader(pin)
        var shown: DictionaryArticlePage?
        var missing = false
        func follow(_ place: Place) {
            pane.openStudyEntry(
                place, model: model, command: false, show: { shown = $0.page }, otherwise: { missing = true }
            )
        }
        follow(second)
        await pane.articleTask?.value
        let page = try #require(shown)
        #expect(page.place == second)
        #expect(page.landing.blockIndex >= 0)
        #expect(pane.study.showing == .pinned(page.dictionaryPin))
        #expect(pane.study.backSteps == [pin])
        #expect(pane.recentPins.entries == [page.dictionaryPin, pin])
        follow(lexicon)
        await pane.articleTask?.value
        #expect(pane.study.showing == .tool(.lexicon))
        #expect(pane.article?.place == lexicon)
        #expect(pane.recentArticles.value(for: lexicon, as: DictionaryArticlePage.self)?.place == lexicon)
        let next = Place(moduleID: "lexicon_example", key: "EX2")
        follow(next)
        await pane.articleTask?.value
        #expect(pane.article?.place == next)
        #expect(pane.articleTrail == [lexicon])
        pane.backFromArticle(library: library)
        await pane.articleTask?.value
        #expect(pane.article?.place == lexicon)
        #expect(pane.study.backSteps == [pin])
        pane.apply(.showPinned)
        #expect(pane.study.pinned == page.dictionaryPin)
        #expect(!missing)
        follow(Place(moduleID: "example-articles", key: "absent"))
        await pane.articleTask?.value
        #expect(missing)
        #expect(pane.study.backSteps == [pin])
        pane.apply(.back)
        #expect(pane.study.showing == .pinned(pin))

        follow(second)
        let pending = pane.articleTask
        pane.lookUp(DictionaryLookup(keys: ["G26"], word: "love"))
        await pending?.value
        #expect(pane.study.showing == .tool(.lexicon))
        #expect(pane.study.pinned == pin)
    }

    @MainActor @Test func showingAnArticleDropsTheReaderWordMark() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let pane = StudyPaneState()
        let mark = ReaderLookupMark(link: "w=word", translationID: "example", occurrence: 0)
        pane.lookUp(DictionaryLookup(keys: ["EX1"], word: "word"), mark: mark)
        #expect(pane.shownLookupMark(isStudyShown: true) == mark)
        let place = Place(moduleID: "lexicon_example", key: "EX2")
        let page = try await DictionaryArticlePage.read(place, library: library)
        pane.showArticle(try #require(page))
        #expect(pane.lookupMark == nil)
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

    @MainActor private func courtsPicture(in page: DictionaryArticlePage, library: LampLibrary) throws -> BookMediaBlockView {
        let figure = try #require(page.document.decoded.blocks.first { $0.type == "figure" })
        if case .caption(let caption) = BookFigureParts.parts(of: figure).first {
            #expect(caption.text == "A schematic view of the courts.")
        } else {
            Issue.record("Missing figure caption")
        }
        let view = BookFigureView(
            figure: figure, document: page.document, moduleID: page.entry.moduleID,
            libraryRootURL: library.rootURL, fontSize: 16, lineSpacing: 5, typeface: .serif,
            selectFootnote: { _ in }, presentImage: { _, _ in }
        )
        try #require(figure.children.count == 1)
        return try #require(view.childView(at: 0).mediaBlockView())
    }

    @discardableResult
    private func putPicture(in kind: String, library: LampLibrary) throws -> URL {
        let folder = library.rootURL.appendingPathComponent("Media/\(kind)/example-articles")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("courts.png")
        try Data("fixture".utf8).write(to: file)
        return file
    }

    @MainActor @Test func aFigureFindsOnlyItsDictionaryPictureAndKeepsItsCaptionWithoutIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let place = Place(moduleID: "example-articles", key: "temple")
        let page = try #require(try await DictionaryArticlePage.read(place, library: library))
        let picture = try courtsPicture(in: page, library: library)
        try putPicture(in: "Books", library: library)
        try putPicture(in: "Commentaries", library: library)
        #expect(picture.url == nil)
        let file = try putPicture(in: "Dictionaries", library: library)
        #expect(picture.url?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
    }

    @MainActor @Test func anUnreadableInventoryLeavesTheLocalArticleOpenWithoutPictures() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = try await installExamples(at: root)
        let bundle = root.appendingPathComponent("broken.zlib")
        try Data("broken".utf8).write(to: bundle)
        let library = LampLibrary(rootURL: installed.rootURL, bundledModulesArchiveURL: bundle)
        try putPicture(in: "Books", library: library)
        let place = Place(moduleID: "example-articles", key: "temple")
        let page = try #require(try await DictionaryArticlePage.read(place, library: library))
        #expect(page.document.mediaByID["courts"]?.filename == "courts.png")
        #expect(page.document.mediaFolders == LampBookMediaFiles.Folders(
            read: [], install: library.rootURL.appendingPathComponent("Media/Dictionaries", isDirectory: true),
            anchor: library.rootURL, kind: .dictionary
        ))
        let picture = try courtsPicture(in: page, library: library)
        #expect(picture.url == nil)
    }

    @Test func dictionaryPicturesRequirePlainNamesExactReferencesAndMatchingKinds() throws {
        func picture(_ id: String, _ filename: String) -> LampBookMedia {
            LampBookMedia(id: id, type: "image", filename: filename, mimeType: "image/png")
        }
        // The Kelvin sign compares equal to K as a Swift string.
        let valid = picture("K", "K.png")
        let index = DictionaryArticlePage.mediaIndex([valid, picture("\u{212A}", "other.png"), picture("bad", "\u{212A}.png")])
        #expect(index.count == 1)
        let document = BookSectionReaderDocument(
            sectionID: "town", moduleID: "atlas", decoded: BookReaderJSON.decodeBlocks("[]"),
            footnotes: [], footnoteNumbers: [:], mediaByID: index, containingKind: "dictionary", mediaFolders: nil
        )
        #expect(document.media(id: "K", declaredKind: "image") == valid)
        #expect(document.media(id: "\u{212A}", declaredKind: "image") == nil)
        #expect(document.media(id: "K", declaredKind: "audio") == nil)
    }

    private func installPicture(in library: LampLibrary, id: String, filename: String) async throws {
        let source = #"""
        {"meta":{"schemaVersion":"3.1","id":"\#(id)","type":"dictionary","name":"Atlas","keyType":"headword","language":"english"},
         "media":[{"id":"map","type":"image","filename":"\#(filename)","mimeType":"image/png"}],
         "entries":[{"key":"town","lemma":"Town","blocks":[{"type":"image","mediaId":"map"}]}]}
        """#
        let folder = library.rootURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try LampModuleCompiler().compile(
            data: Data(source.utf8), sourceFilename: "atlas.json", destinationURL: folder.appendingPathComponent(id + ".lamp")
        )
        _ = try await library.install(from: file.outputURL)
    }

    @Test func aCachedArticleFollowsAChangedMediaListWithTheSameBlocks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let place = Place(moduleID: "atlas", key: "town")
        try await installPicture(in: library, id: "atlas", filename: "old.png")
        let old = try #require(try await DictionaryArticlePage.read(place, library: library))
        #expect(old.document.mediaByID["map"]?.filename == "old.png")
        try await installPicture(in: library, id: "atlas", filename: "new.png")
        let new = try #require(try await DictionaryArticlePage.read(place, library: library, current: old))
        #expect(new.document.mediaByID["map"]?.filename == "new.png")
    }

    @Test func aCachedArticleLosesItsFolderWhenAnotherSpellingArrives() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let first = Place(moduleID: "café", key: "town")
        let second = Place(moduleID: "cafe\u{301}", key: "town")
        try await installPicture(in: library, id: first.moduleID.string, filename: "map.png")
        let old = try #require(try await DictionaryArticlePage.read(first, library: library))
        #expect(old.document.mediaFolders?.read.count == 1)
        try await installPicture(in: library, id: second.moduleID.string, filename: "map.png")
        for place in [first, second] {
            let page = try #require(try await DictionaryArticlePage.read(place, library: library, current: old))
            #expect(page.document.mediaFolders?.read == [])
        }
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
        let temporary = TemporaryDefaults("lamp.articles.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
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
        let temporary = TemporaryDefaults("lamp.articles.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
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
        var list = LampDictionaryArticleList()
        list.append(try await LampDictionaryArticleList.page(library: library, moduleID: "pages", after: nil))
        let first = try #require(list.divisions.first)
        #expect(first.id == nil)
        #expect(first.articles.count == 200)
        let cursor = try #require(list.next)
        list.append(try await LampDictionaryArticleList.page(library: library, moduleID: "pages", after: cursor))
        #expect(list.next == nil)
        #expect(list.divisions.count == 2)
        #expect(list.divisions.first?.articles.map(\.key) == (1...201).map { "word\($0)" })
        let last = try #require(list.divisions.last?.articles.last)
        #expect(Place(last) == Place(moduleID: "pages", key: "last"))
    }

    @MainActor @Test func librarySearchFindsArticlesThatLexiconExcludes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let temporary = TemporaryDefaults("lamp.articles.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        await model.refresh().value
        await model.restOfTheLibraryRead?.value
        let wanted = Place(moduleID: "example-articles", key: "synagogue")
        for kind in [nil, LampModuleKind.dictionary] {
            let task = try #require(model.searchModules("Nazareth", kind: kind))
            await task.value
            #expect(model.moduleSearchResults.compactMap(Place.init(searchHit:)) == [wanted])
        }
        let catalog = try await model.dictionaryCatalog(for: model.dictionaryInventory)
        let plan = DictionaryPaneSearch(shelf: catalog.shelf, picked: nil, defaults: [])
        #expect(try await plan.search("Nazareth", library: library).isEmpty)
        let unfiltered = try await library.searchDictionaries(query: "Synagogue")
        #expect(unfiltered.contains { $0.moduleID == "example-articles" })
        #expect(try await plan.search("Synagogue", library: library).isEmpty)
        #expect(try await plan.search("word", library: library).map(\.moduleID) == ["lexicon_example"])
        #expect(try await plan.exact(["synagogue"], library: library).isEmpty)
    }

    @Test func bridgeUsesFilingKeyAndOpensTheStoredEntry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let json = #"""
        {"meta":{"schemaVersion":"3.1","id":"words","type":"dictionary","name":"Words","keyType":"headword","language":"english"},
         "entries":[{"key":"article-1","lemma":"ʾĀDÔN","blocks":[{"type":"paragraph","content":{"text":"Lord."}}]}]}
        """#
        let file = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "words.json",
                                                  destinationURL: root.appendingPathComponent("words.lamp"))
        _ = try await library.install(from: file.outputURL)
        let sources = try await library.dictionarySourceFiles()
        let catalog = DictionaryCatalog(sources, hidden: [])
        let found = await catalog.bridge(for: "adon")
        let match = try #require(found)
        #expect(match.title == "ʾĀDÔN")
        #expect(match.place == Place(moduleID: "words", key: "article-1"))
        #expect(try await DictionaryArticlePage.read(match.place, library: library)?.title == match.title)
        let hidden = DictionaryCatalog(sources, hidden: [LampExactID("words")])
        #expect(await hidden.bridge(for: "adon") == nil)
    }

    @MainActor @Test func toolClickKeepsThePinAndCommandClickReplacesIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let temporary = TemporaryDefaults("lamp.peek.")
        defer { temporary.remove() }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let pane = StudyPaneState(defaults: temporary.defaults)
        let original = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "example-articles", key: "temple", title: "Temple")
        let place = Place(moduleID: "example-articles", key: "synagogue")
        pane.pinBesideReader(original)
        for tool in LampStudyPane.Tool.allCases {
            pane.apply(.showTool(tool))
            var peek: StudyPeek?
            pane.openStudyEntry(place, model: model, command: false, show: { peek = $0 })
            await pane.articleTask?.value
            #expect(peek?.id == place)
            #expect(pane.study.showing == .tool(tool))
            #expect(pane.study.pinned == original)
            #expect(pane.recentPins.entries == [original])
        }
        pane.openStudyEntry(place, model: model, command: true, show: { _ in Issue.record("Unexpected peek") })
        await pane.articleTask?.value
        #expect(pane.study.pinned?.dictionaryPlace == place)
        #expect(pane.study.backSteps == [original])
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

extension DictionaryArticleSupportTests {
    @MainActor @Test func dictionaryLinksAndSearchHitsOpenTheLibraryArticle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let url = try #require(URL(string: "lampbible://dictionary?module=example-articles&entry=SYNAGOGUE&anchor=synagogue-1"))
        let link = try #require(LampApplicationLink(url: url))
        func open(_ link: LampApplicationLink) async throws -> DictionaryArticlePage {
            let pane = StudyPaneState()
            let place = try #require(Place(link: link))
            var selected: LibrarySection?
            var requested: DictionaryArticlePage?
            LibraryRootView.openArticle(place, pane: pane, library: library,
                                        request: { requested = $0 }, select: { selected = $0 })
            await pane.articleTask?.value
            #expect(selected == .dictionaries)
            return try #require(requested)
        }
        let opened = try await open(link)
        #expect(opened.landing.blockIndex == 1)
        let hits = try await library.searchDictionaryArticles(query: "Nazareth", moduleIDs: ["example-articles"])
        let hit = try #require(hits.first)
        guard case .dictionaryArticle(let target) = LibraryRootView.libraryRoute(for: hit, placement: .here) else {
            Issue.record("Search lost the article destination")
            return
        }
        let found = try await open(target)
        #expect(found.place.sameEntry(as: opened.place))
    }

    @MainActor @Test func dictionaryHitClickPreviewsBeforeOpening() {
        let place = Place(moduleID: "words", key: "temple")
        let hit = LampModuleSearchResult(id: "hit", kind: .dictionary, moduleID: "words", moduleName: "Words",
                                         title: "Temple", snippet: "courts", entryKey: "temple", place: place.link)
        var selected: String?
        var saved = 0
        var opened: String?
        func click(_ count: Int) {
            UnifiedSearchView.clickResult(hit, count: count, select: { selected = $0 },
                                          save: { saved += 1 }, open: { opened = $0.id })
        }
        click(1)
        #expect(selected == hit.id)
        #expect(saved == 0)
        #expect(opened == nil)
        click(2)
        #expect(saved == 1)
        #expect(opened == hit.id)
    }

    @MainActor @Test func dictionaryLinksKeepAnInclusiveSourceAndUnlistedPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let place = Place(moduleID: "example-articles", key: "temple")
        let page = try #require(try await DictionaryArticlePage.read(place, library: library))
        let sources = try await library.dictionarySources()
        let all = LampDictionaryShelf(sources)
        let other = LampDictionaryShelf.Scope.source(LampExactID("lexicon_example"))
        let target = LampDictionaryShelf.Scope.source(place.moduleID)
        #expect(DictionaryBrowser.Link(page, current: .allDictionaries, shelf: all).scope == .allDictionaries)
        #expect(DictionaryBrowser.Link(page, current: other, shelf: all).scope == target)
        let extra = LampDictionarySource(moduleID: "visible", name: "Visible", isHeadword: true)
        let hidden = LampDictionaryShelf(sources + [extra], hidden: [place.moduleID])
        for current in [other, .allDictionaries, .source(extra.id)] {
            let link = DictionaryBrowser.Link(page, current: current, shelf: hidden)
            #expect(link.scope == current)
            #expect(link.page(in: current)?.place == page.place)
            #expect(link.page(in: target) == nil)
        }
    }

    @Test func hidingOtherModulesKeepsTheDictionaryInventory() {
        let words = LampExactID("words")
        let revisions = [DictionaryBrowseKey(moduleID: words, revision: nil)]
        let inventory = DictionaryBrowser.Inventory(revisions: revisions, hidden: [words, LampExactID("translation")])
        #expect(inventory.hidden == [words])
    }

    @MainActor @Test func dictionaryShelfReadsBothKindsAndFallsBackAfterRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let browser = DictionaryBrowser()
        let temporary = TemporaryDefaults("lamp.shelf.")
        defer { temporary.remove() }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        func refresh() async {
            await model.refreshNow()
            await browser.refresh(model.dictionaryInventory, model: model)
        }
        await refresh()
        let catalog = try #require(browser.catalog)
        let stored = "lexicon_example"
        let scope = try #require(browser.resolved(stored))
        #expect(scope == .source(LampExactID(stored)))
        let lexicon = try await catalog.load(scope)
        let byKey = try await lexicon.groups(matching: "ex2")
        #expect(byKey.flatMap(\.rows).map(\.id.key.string) == ["EX2"])
        let byLemma = try await lexicon.groups(matching: "דָּבָר")
        #expect(byLemma.first?.rows.first?.id.key.string == "EX1")
        let all = try await catalog.load(.allDictionaries).groups(matching: "")
        #expect(all.flatMap(\.rows).map(\.title) == ["Sanctuary", "Synagogue", "Temple"])
        for (choice, expected) in [(scope, true), (.allDictionaries, false)] {
            let task = try #require(model.searchModules("speech", kind: .dictionary, dictionaryScope: choice))
            await task.value
            #expect(model.moduleSearchResults.contains { $0.moduleID == stored } == expected)
        }
        try await library.remove(moduleID: stored)
        await refresh()
        #expect(browser.resolved(stored) == .allDictionaries)
    }

    @MainActor @Test(arguments: [false, true])
    func newerDictionaryRequestWinsAndFiltersReuseTheRevision(changeScope: Bool) async throws {
        let browser = DictionaryBrowser()
        let id = LampExactID("words")
        let inventory = DictionaryBrowser.Inventory(revisions: [.init(moduleID: id, revision: nil)], hidden: [])
        let source = DictionaryBrowser.Source(inventory: inventory, scope: .allDictionaries)
        let next = DictionaryBrowser.Source(inventory: inventory, scope: changeScope ? .source(id) : .allDictionaries)
        let new = DictionaryBrowser.Query(source: next, filter: LampExactID("ash"))
        var loads = 0
        func listing(_ title: String) -> DictionaryListing {
            loads += 1
            return .dictionaries(LampDictionaryIndex([[
                .init(moduleID: "words", key: title, title: title),
                .init(moduleID: "words", key: "Ark", title: "Ark")
            ]]))
        }
        // Type during the first read. Only a source change starts another load.
        await browser.prepare(source) { _ in
            let first = listing(changeScope ? "Old" : "Ash")
            #expect(browser.ready(new) == nil)
            if changeScope {
                await browser.prepare(next) { _ in listing("Ash") }
            } else {
                await browser.apply(new)
            }
            return first
        }
        let ready = try #require(browser.ready(new))
        await browser.apply(ready)
        #expect(browser.displayed == new)
        #expect(browser.groups.flatMap(\.rows).map(\.title) == ["Ash"])
        let reset = DictionaryBrowser.Query(source: next, filter: LampExactID(""))
        #expect(browser.showing(reset))
        await browser.prepare(next) { _ in listing("Repeated") }
        #expect(browser.displayed == new)
        await browser.apply(reset)
        #expect(loads == (changeScope ? 2 : 1))
        #expect(browser.groups.flatMap(\.rows).map(\.title) == ["Ark", "Ash"])
        let revision = LampModuleRevision(size: 42, modified: Date(timeIntervalSince1970: 0), fileNumber: 1)
        let changed = DictionaryBrowser.Inventory(revisions: [.init(moduleID: id, revision: revision)], hidden: [])
        let replacement = DictionaryBrowser.Source(inventory: changed, scope: next.scope)
        let revised = DictionaryBrowser.Query(source: replacement, filter: reset.filter)
        #expect(!browser.showing(revised))
        await browser.prepare(replacement) { _ in
            #expect(browser.groups.isEmpty)
            return listing("New")
        }
        await browser.apply(revised)
        #expect(loads == (changeScope ? 3 : 2))
        #expect(browser.groups.flatMap(\.rows).map(\.title) == ["Ark", "New"])
    }

    private func arkGroups() async throws -> [DictionaryListing.Group] {
        let listing = DictionaryListing.dictionaries(LampDictionaryIndex([[
            .init(moduleID: "one", key: "a", title: "Ark"),
            .init(moduleID: "one", key: "b", title: "ARK"),
            .init(moduleID: "two", key: "b", title: "ark")
        ]]))
        return try await listing.groups(matching: "AR")
    }

    @Test func swappingEntryChipsKeepsTheRowAndRestoresTheChosenArticle() async throws {
        let groups = try await arkGroups()
        let initial = DictionaryListing.selection(in: groups, current: nil, linked: nil, saved: nil)
        let row = try #require(initial.row)
        #expect(row.selected.place == Place(moduleID: "one", key: "a"))
        let target = Place(moduleID: "two", key: "b")
        let swapped = try #require(row.selecting(target))
        #expect(swapped.selected.place == target)
        #expect(swapped.words == row.words)
        #expect(swapped.id == row.id)
        #expect(swapped.selecting(row.id)?.selected == row.selected)
        let filtered = DictionaryListing.selection(in: groups, current: swapped, linked: nil, saved: row.id)
        #expect(filtered.row?.selected.place == target)
        let restored = DictionaryListing.selection(in: groups, current: nil, linked: nil, saved: target)
        #expect(restored.row?.selected.place == target)
    }

    @Test func entryStepsStopAtTheEndsOfTheHeadword() async throws {
        let groups = try await arkGroups()
        let first = try #require(groups.first?.rows.first)
        #expect(first.adjacentEntry(-1) == nil)
        let secondPlace = try #require(first.adjacentEntry(1))
        let middle = try #require(first.selecting(secondPlace))
        #expect(middle.selected.place == Place(moduleID: "one", key: "b"))
        #expect(middle.adjacentEntry(-1) == first.selected.place)
        let lastPlace = try #require(middle.adjacentEntry(1))
        let last = try #require(middle.selecting(lastPlace))
        #expect(last.selected.place == Place(moduleID: "two", key: "b"))
        #expect(last.adjacentEntry(-1) == middle.selected.place)
        #expect(last.adjacentEntry(1) == nil)
    }

    @Test func linkedHeadwordSelectsTheMatchingChipIgnoringItsAnchor() async throws {
        let groups = try await arkGroups()
        let row = try #require(groups.first?.rows.first)
        let target = Place(moduleID: "one", key: "b", anchor: "origin")
        let linked = DictionaryListing.selection(in: groups, current: row, linked: target, saved: row.id)
        #expect(linked.row?.selected.place == Place(moduleID: "one", key: "b"))
        #expect(linked.row?.words == row.words)
        #expect(linked.group == groups.first?.id)
    }

    @MainActor @Test func entryChipsWrapUnderTheTitle() async throws {
        let groups = try await arkGroups()
        let row = try #require(groups.first?.rows.first?.selecting(Place(moduleID: "one", key: "b")))
        let sources = [
            LampDictionarySource(moduleID: "one", name: "Smith’s Bible Dictionary", isHeadword: true, abbreviation: "SBD"),
            LampDictionarySource(moduleID: "two", name: "Easton’s Bible Dictionary", isHeadword: true, abbreviation: "EBD")
        ]
        let header = DictionaryEntryHeader(row: row, sources: sources, lexiconKey: nil) { _ in }
        func draw(_ width: CGFloat, _ scheme: ColorScheme) throws -> Int {
            let renderer = ImageRenderer(content: header.frame(width: width, alignment: .leading)
                .padding(32).environment(\.colorScheme, scheme))
            renderer.scale = 2
            return try #require(renderer.cgImage).height
        }
        for scheme in [ColorScheme.light, .dark] {
            let wide = try draw(670, scheme)
            let narrow = try draw(280, scheme)
            let compact = try draw(140, scheme)
            #expect(narrow > wide)
            #expect(compact < narrow)
        }
        if let path = ProcessInfo.processInfo.environment["LAMP_ENTRY_CHIP_CAPTURE"] {
            try await captureEntryDetail(in: URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    @MainActor private func captureEntryDetail(in folder: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await installExamples(at: root)
        let temporary = TemporaryDefaults("lamp.entry.chips.")
        defer { temporary.remove() }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let pane = StudyPaneState(defaults: temporary.defaults)
        let place = Place(moduleID: "example-articles", key: "synagogue")
        let page = try #require(try await DictionaryArticlePage.read(place, library: library))
        let smith = LampDictionarySource(moduleID: "smith", name: "Smith’s Bible Dictionary",
                                         isHeadword: true, abbreviation: "SBD")
        let files = try await library.dictionarySourceFiles()
        let catalog = DictionaryCatalog(files + [(smith, root)], hidden: [])
        let row = DictionaryListing.Row(title: page.title, words: [
            .init(moduleID: smith.moduleID, key: "one", title: page.title),
            .init(moduleID: smith.moduleID, key: "two", title: page.title),
            .init(moduleID: page.entry.moduleID, key: page.entry.key, title: page.title)
        ])
        let selected = try #require(row.selecting(page.place))
        let detail = DictionaryEntryDetail(row: selected, linkedPage: page, catalog: catalog,
                                           choose: { _ in }, pinBesideReader: { _ in })
            .environmentObject(model).environment(pane).defaultAppStorage(temporary.defaults)
            .accentColor(Color(nsColor: NSColor(LampColorRole.accent.color)))
        for dark in [false, true] {
            for width in [380, 760] {
                let name = "chips-\(width)-\(dark ? "dark" : "light").png"
                let url = folder.appendingPathComponent(name)
                try await EditableModuleListsTests().capture(
                    detail, size: CGSize(width: width, height: 540), dark: dark, to: url)
                guard width == 760 else { continue }
                let data = try Data(contentsOf: url)
                let pixels = try #require(NSBitmapImageRep(data: data))
                let scale = pixels.pixelsWide / width
                // The first capsule meets the left margin near its middle and curves away above it.
                func brightness(_ x: Int, _ y: Int) throws -> CGFloat {
                    let color = try #require(pixels.colorAt(x: x * scale, y: y * scale))
                    return try #require(color.usingColorSpace(.sRGB)).brightnessComponent
                }
                let background = try brightness(40, 97)
                let edge = try abs(brightness(45, 97) - background)
                let shoulder = try abs(brightness(45, 90) - background)
                #expect(edge > 0.02)
                #expect(shoulder < edge / 2)
            }
        }
    }

    @Test func historyRestoresDictionaryShelfSources() throws {
        var tab = SearchTab()
        var history = LampSearchHistory()
        for id in [nil, "words"] {
            let entry = LampSearchHistory.Entry(query: "grace", kinds: [.dictionary], moduleIDs: id.map { [$0] },
                                                fromDictionaryShelf: true, searchedAt: Date(timeIntervalSince1970: 0))
            history.record(entry, resultCount: 1)
            let saved = try #require(LampSearchHistory.decoded(from: history.encoded()).entries.first)
            tab.restoreSource(from: saved, heldModuleID: id)
            #expect(tab.dictionaryScope == LampDictionaryShelf.Scope(stored: id ?? ""))
        }
        let ordinary = LampSearchHistory.Entry(query: "grace", kinds: [.dictionary])
        history.record(ordinary, resultCount: 1)
        #expect(history.entries.count == 3)
        tab.restoreSource(from: ordinary, heldModuleID: nil)
        #expect(tab.dictionaryScope == nil)
    }

    @Test func dictionarySearchTabsKeepTheirScope() throws {
        var tabs = SearchTabCollection()
        let scope = LampDictionaryShelf.Scope.source(LampExactID("words"))
        tabs.show(SearchTab(query: "grace", dictionaryScope: .allDictionaries))
        #expect(tabs.selected.dictionaryScope == .allDictionaries)
        tabs.show(SearchTab(query: "grace", dictionaryScope: scope))
        #expect(tabs.tabs.count == 2)
        let decoded = try JSONDecoder().decode(SearchTabCollection.self, from: JSONEncoder().encode(tabs))
        #expect(decoded.selected.dictionaryScope == scope)
        tabs.updateSelected { $0.moduleID = nil }
        #expect(tabs.selected.dictionaryScope == nil)
    }
}
