import Foundation
import LampCore
import LampModuleKit
import Observation
import SQLite3
import SwiftUI
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// A bundled dictionary's edition with pictures as a download: offered while
/// the bundled copy is all there is, and put in whole or not at all, never
/// over a copy of the reader's own.
@MainActor
struct PictureEditionDownloadTests {
    private static let ids = ["beasts", "plants", "tools"]
    private let editions = Self.ids.map(Self.edition)
    private var beasts: LampPictureEdition { editions[0] }

    private static func edition(_ id: String) -> LampPictureEdition {
        LampPictureEdition(
            download: LampOfferedModule(
                id: id, name: "Book of \(id)", abbreviation: id, version: "1",
                url: URL(string: "https://lamp.invalid/\(id).lamp")!, size: 1, sha256: "", refusedStorefronts: []),
            pictureCount: 1)
    }

    /// An app's bundle holding a dictionary under each of `ids`.
    private func bundle(_ ids: [String], in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("bundle.sqlite")
        var db: OpaquePointer?
        try #require(sqlite3_open(database.path, &db) == SQLITE_OK)
        let rows = ids.map { id -> String in "INSERT INTO lexicons VALUES ('\(id)', 'Bundled \(id)', 'english');" }
        let result = sqlite3_exec(
            db, "CREATE TABLE lexicons(id TEXT, name TEXT, language TEXT);" + rows.joined(), nil, nil, nil)
        sqlite3_close(db)
        try #require(result == SQLITE_OK)
        let archive = root.appendingPathComponent("bundled_modules.db.zlib")
        try LampZlib.compress(fileAt: database, to: archive)
        return archive
    }

    private func dictionary(_ id: String, named name: String, picture: Bool, in root: URL) throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let media = picture ? #""media":[{"id":"p","type":"image","filename":"one.png","mimeType":"image/png"}],"# : ""
        let block = picture ? #"{"type":"image","mediaId":"p"}"# : #"{"type":"paragraph","content":{"text":"A"}}"#
        let file = try LampModuleCompiler().compile(data: Data(#"""
            {"meta":{"schemaVersion":"3.1","id":"\#(id)","type":"dictionary","name":"\#(name)","keyType":"headword","language":"english"},
             \#(media)
             "entries":[{"key":"a","lemma":"A","blocks":[\#(block)]}]}
            """#.utf8), sourceFilename: "\(id).json", destinationURL: folder.appendingPathComponent("\(id).lamp")).outputURL
        guard picture else { return file }
        return try ModuleMediaFixture.carrying(file, files: [("one.png", ModuleMediaFixture.one)], in: root)
    }

    /// What Lamp published for `id`.
    private func published(_ id: String, in root: URL) throws -> URL {
        try dictionary(id, named: "Pictured \(id)", picture: true, in: root)
    }

    /// A copy of the reader's own, named to tell it from the download.
    private func own(_ id: String, in root: URL) throws -> URL {
        try dictionary(id, named: "My Own \(id)", picture: false, in: root)
    }

    private func withLibrary(
        bundling bundled: [String] = Self.ids, _ check: (LibraryModel, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = TemporaryDefaults("lamp.pictures.")
        defer { defaults.remove() }
        let library = LampLibrary(
            rootURL: root.appendingPathComponent("Library"),
            bundledModulesArchiveURL: try bundle(bundled, in: root))
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        #expect(model.pictureEditions == LampPictureEdition.all)
        model.pictureEditions = editions
        #expect(model.offeredPictureEditions.isEmpty, "nothing is offered before the modules are read")
        await model.refreshNow()
        try await check(model, root)
    }

    /// Downloads that hand over a copy of the file for each ID, as core's do.
    private func downloading(_ files: [String: URL], folders: Folders = Folders()) -> PictureEditionDownloads {
        PictureEditionDownloads { module, folder, _ in
            folders.append(folder)
            guard let file = files[module.id] else { return .tryLater }
            let copy = folder.appendingPathComponent("download.lamp")
            try FileManager.default.copyItem(at: file, to: copy)
            return .ready(copy)
        }
    }

    private func offers(_ model: LibraryModel) -> [String] {
        model.offeredPictureEditions.map(\.moduleID)
    }

    private func held(_ model: LibraryModel) async throws -> [String] {
        try await model.library.installedModules().map(\.name).sorted()
    }

    private func state(_ edition: LampPictureEdition, in model: LibraryModel) -> OfferedModuleDownload.State {
        model.pictureDownloads.download(for: edition).state
    }

    // MARK: The offer

    @Test func onlyADictionaryHereAsTheBundledCopyAloneIsOffered() async throws {
        try await withLibrary(bundling: ["beasts", "plants"]) { model, root in
            #expect(offers(model) == ["beasts", "plants"])
            model.setModuleHidden("beasts", hidden: true)
            #expect(offers(model) == ["beasts", "plants"], "hidden, it can still have its pictures")
            _ = try await model.library.install(from: own("beasts", in: root))
            await model.refreshNow()
            #expect(!model.dictionaries.contains { $0.id == "beasts" })
            #expect(offers(model) == ["plants"], "a hidden copy of the reader's own is still theirs")
            // Not here at all, it isn't offered, and asking for it starts nothing.
            let folders = Folders()
            model.pictureDownloads = downloading(["tools": try published("tools", in: root)], folders: folders)
            let tools = editions[2]
            #expect(model.pictureDownloads.start(tools, into: model) == nil)
            #expect(state(tools, in: model) == .idle && folders.all.isEmpty)
        }
    }

    /// At the head of every whole article of that dictionary, and nowhere else.
    @Test func anArticleOffersItsOwnDictionarysPictures() async throws {
        try await withLibrary(bundling: ["beasts"]) { model, root in
            func page(_ id: String) async throws -> DictionaryArticlePage {
                let library = LampLibrary(rootURL: root.appendingPathComponent("Read \(id)"))
                _ = try await library.install(from: own(id, in: root))
                return try #require(try await DictionaryArticlePage.read(
                    DictionaryArticlePlace(moduleID: id, key: "a"), library: library))
            }
            func height(_ page: DictionaryArticlePage, isPreview: Bool = false, pane: StudyPaneState? = nil) -> CGFloat {
                NSHostingView(rootView: DictionaryArticleView(page: page, pane: pane, isPreview: isPreview)
                    .environmentObject(model).frame(width: 500)).fittingSize.height
            }
            let beast = try await page("beasts"), plant = try await page("plants")
            let pane = StudyPaneState()
            let offered = (height(beast), height(beast, pane: pane), height(beast, isPreview: true), height(plant))
            model.pictureEditions = []
            #expect(offered.0 > height(beast))
            #expect(offered.1 > height(beast, pane: pane))
            #expect(offered.2 == height(beast, isPreview: true), "a peek is only a glance")
            #expect(offered.3 == height(plant), "another dictionary's article")
        }
    }

    @Test func askingForADownloadAsAViewDrawsChangesNothing() async throws {
        try await withLibrary { model, _ in
            let changed = Flag()
            let published = model.objectWillChange.sink { changed.raise() }
            defer { published.cancel() }
            let first = withObservationTracking {
                _ = model.offeredPictureEditions
                return model.pictureDownloads.download(for: beasts)
            } onChange: { changed.raise() }
            let others = editions.dropFirst().map { model.pictureDownloads.download(for: $0) }
            #expect(!changed.isRaised)
            #expect(model.pictureDownloads.download(for: beasts) === first)
            #expect(Set((others + [first]).map(ObjectIdentifier.init)).count == 3)
        }
    }

    // MARK: Installing

    @Test func installingPutsThePicturesInAndEndsTheOffer() async throws {
        try await withLibrary { model, root in
            let folders = Folders()
            model.pictureDownloads = downloading(["beasts": try published("beasts", in: root)], folders: folders)
            await model.pictureDownloads.start(beasts, into: model)?.value
            #expect(state(beasts, in: model) == .idle)
            #expect(offers(model) == ["plants", "tools"])
            #expect(try await held(model) == ["Bundled plants", "Bundled tools", "Pictured beasts"])
            let picture = model.library.rootURL.appendingPathComponent("Media/Dictionaries/beasts/one.png")
            #expect(try Data(contentsOf: picture) == ModuleMediaFixture.one)
            #expect(model.errorMessage == nil && !model.isImporting)
            #expect(model.moduleInstallMessage == "Added the pictures to “Pictured beasts”.")
            let folder = try #require(folders.all.first)
            #expect(folders.all.count == 1 && !FileManager.default.fileExists(atPath: folder.path))
            // A dictionary the reader adds from a file is still said to be installed.
            await model.install([try own("atlas", in: root)])?.value
            #expect(model.moduleInstallMessage == "Installed “My Own atlas”, a dictionary.")
        }
    }

    @Test func picturesLeftOutAreCounted() {
        var media = LampLibraryAddition.MediaTally()
        media.added = 5
        media.alreadyHere = 2
        #expect(LibraryModel.picturesSummary("Beasts", media: media) == "Added the pictures to “Beasts”.")
        #expect(LibraryModel.picturesLeftOut("Beasts", media: media) == nil)
        media.keptOther = 1
        #expect(LibraryModel.picturesSummary("Beasts", media: media)
            == "Added the pictures to “Beasts”. 1 of them couldn’t be put in place.")
        media.inTheWay = 1
        media.noPlace = 1
        #expect(LibraryModel.picturesSummary("Beasts", media: media)
            == "Added the pictures to “Beasts”. 3 of them couldn’t be put in place.")
    }

    /// All three are under way at once, and one that can't go in takes
    /// neither of the others with it.
    @Test(.timeLimit(.minutes(5)), arguments: [nil, "plants"] as [String?])
    func threeStartedTogetherAllGoIn(damaged: String?) async throws {
        try await withLibrary { model, root in
            var files: [String: URL] = [:]
            for id in Self.ids { files[id] = try published(id, in: root) }
            if let damaged {
                let file = root.appendingPathComponent("damaged")
                try Data("{}".utf8).write(to: file)
                files[damaged] = file
            }
            let ready = files
            let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
            let gate = Gate()
            model.pictureDownloads = PictureEditionDownloads { module, folder, _ in
                beginning.yield()
                await gate.opened()
                let copy = folder.appendingPathComponent("download.lamp")
                try FileManager.default.copyItem(at: ready[module.id]!, to: copy)
                return .ready(copy)
            }
            let tasks = editions.compactMap { model.pictureDownloads.start($0, into: model) }
            try #require(Set(tasks).count == 3)
            #expect(model.pictureDownloads.start(beasts, into: model) == tasks[0], "asking again starts nothing")
            var count = 0
            for await _ in begun {
                count += 1
                if count == 3 { break }
            }
            #expect(editions.allSatisfy { state($0, in: model) == .downloading(0) })
            await gate.open()
            for task in tasks { await task.value }
            #expect(try await held(model)
                == Self.ids.map { $0 == damaged ? "Bundled \($0)" : "Pictured \($0)" }.sorted())
            #expect(offers(model) == Self.ids.filter { $0 == damaged })
            for edition in editions {
                if edition.moduleID == damaged {
                    guard case .failed = state(edition, in: model) else {
                        Issue.record("\(state(edition, in: model))")
                        continue
                    }
                } else {
                    #expect(state(edition, in: model) == .idle)
                }
            }
        }
    }

    /// Unlike a translation, which is shown once it is asked for.
    @Test func aHiddenDictionaryGetsItsPicturesAndStaysHidden() async throws {
        try await withLibrary { model, root in
            model.setModuleHidden("beasts", hidden: true)
            model.pictureDownloads = downloading(["beasts": try published("beasts", in: root)])
            await model.pictureDownloads.start(beasts, into: model)?.value
            #expect(try await held(model).contains("Pictured beasts"))
            #expect(model.hiddenModuleIDs == ["beasts"])
            #expect(model.dictionaries.map(\.id) == ["plants", "tools"])
        }
    }

    // MARK: Failing

    @Test func eachFailureInstallsNothingAndSaysItsSentence() async throws {
        let away = "The pictures aren’t available right now. Try again later."
        let outcomes: [(LampModuleDownload.Outcome?, String)] = [
            (.offline, "You’re offline. Connect to the internet, then try again."),
            (.damaged, "The download didn’t arrive whole. Try again."),
            (.notOfferedHere, away), (.regionUnknown, away), (.tryLater, away),
            (nil, "Lamp couldn’t save the download. Check that this Mac has free space, then try again."),
        ]
        try await withLibrary { model, root in
            for (outcome, sentence) in outcomes {
                let folders = Folders()
                model.pictureDownloads = PictureEditionDownloads { _, folder, _ in
                    folders.append(folder)
                    guard let outcome else { throw CocoaError(.fileWriteOutOfSpace) }
                    return outcome
                }
                await model.pictureDownloads.start(beasts, into: model)?.value
                #expect(state(beasts, in: model) == .failed(sentence))
                #expect(model.errorMessage == nil && model.moduleInstallMessage == nil && !model.isImporting)
                #expect(offers(model) == Self.ids)
                #expect(folders.all.count == 1
                    && folders.all.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
            }
            // The last failure goes once a copy comes another way.
            _ = try await model.library.install(from: own("beasts", in: root))
            await model.refreshNow()
            #expect(state(beasts, in: model) == .idle)
        }
    }

    /// The alert goes as the library is read again or another install starts.
    /// The row still says why, until it is asked again.
    @Test func aFileThatCannotGoInIsStillSaidInTheRowAfterTheAlertGoes() async throws {
        try await withLibrary { model, root in
            let damaged = root.appendingPathComponent("damaged")
            try Data("{}".utf8).write(to: damaged)
            model.pictureDownloads = downloading(["beasts": damaged, "plants": try published("plants", in: root)])
            await model.pictureDownloads.start(beasts, into: model)?.value
            let said = try #require(model.errorMessage)
            #expect(said.contains("Book of beasts.lamp"))
            #expect(state(beasts, in: model) == .failed(said))
            #expect(model.moduleInstallMessage == nil)
            #expect(offers(model) == Self.ids)
            await model.pictureDownloads.start(editions[1], into: model)?.value
            await model.refreshNow()
            #expect(model.errorMessage == nil)
            #expect(state(beasts, in: model) == .failed(said))
            await model.pictureDownloads.start(beasts, into: model)?.value
            #expect(state(beasts, in: model) == .failed(said))
        }
    }

    // MARK: Cancelling

    @Test(.timeLimit(.minutes(5))) func cancellingADownloadInstallsNothingEvenOnceTheFileHasCome() async throws {
        try await withLibrary { model, root in
            let file = try published("beasts", in: root)
            let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
            let gate = Gate()
            model.pictureDownloads = PictureEditionDownloads { _, folder, _ in
                beginning.yield()
                // Deaf to cancelling: the file is ready just as it is asked for.
                await Task.detached { await gate.opened() }.value
                let copy = folder.appendingPathComponent("download.lamp")
                try FileManager.default.copyItem(at: file, to: copy)
                return .ready(copy)
            }
            let task = try #require(model.pictureDownloads.start(beasts, into: model))
            for await _ in begun { break }
            model.pictureDownloads.download(for: beasts).cancel()
            #expect(state(beasts, in: model) == .idle)
            await gate.open()
            await task.value
            #expect(state(beasts, in: model) == .idle)
            #expect(offers(model) == Self.ids)
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
        }
    }

    /// Cancelled behind another install, it is passed over at its turn.
    @Test func aDownloadCancelledInTheQueueIsNotInstalled() async throws {
        try await withLibrary { model, root in
            var asked = false
            let failure = await model.installPictures(try published("beasts", in: root), of: beasts) {
                asked = true
                return false
            }
            #expect(asked && failure == nil)
            #expect(offers(model) == Self.ids)
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil && !model.isImporting)
        }
    }

    /// What the queue asks at its turn is the download's own word.
    @Test func aDownloadCancelledAsItWaitsSaysNoAtItsTurn() async throws {
        let download = OfferedModuleDownload { _, folder, _ in .ready(try Self.empty(in: folder)) }
        var goesIn: Bool?
        await download.start(beasts.download, failure: PictureEditionDownloads.failure) { _, begin in
            #expect(download.state == .waiting)
            download.cancel()
            goesIn = begin()
        }?.value
        #expect(goesIn == false)
        #expect(download.state == .idle)
    }

    /// A picture whose place another file has is left out, and the reader is
    /// told where they are, since the offer has gone.
    @Test func picturesLeftOutAreSaidInTheAlert() async throws {
        try await withLibrary { model, root in
            let place = model.library.rootURL.appendingPathComponent("Media/Dictionaries/beasts/one.png")
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("another picture".utf8).write(to: place)
            model.pictureDownloads = downloading(["beasts": try published("beasts", in: root)])
            await model.pictureDownloads.start(beasts, into: model)?.value
            #expect(offers(model) == ["plants", "tools"])
            #expect(model.errorMessage == "Added the pictures to “Pictured beasts”. 1 of them couldn’t be put in place.")
            #expect(try Data(contentsOf: place) == Data("another picture".utf8))
            #expect(state(beasts, in: model) == .idle, "offered again after a removal, it has nothing old to say")
        }
    }

    @Test func onceItIsGoingInItCannotBeStopped() async throws {
        let download = OfferedModuleDownload { _, folder, _ in .ready(try Self.empty(in: folder)) }
        var states: [OfferedModuleDownload.State] = []
        await download.start(beasts.download, failure: PictureEditionDownloads.failure) { _, begin in
            states.append(download.state)
            #expect(begin())
            download.cancel()
            download.stop()
            states.append(download.state)
        }?.value
        #expect(states == [.waiting, .installing])
        #expect(download.state == .idle)
    }

    private nonisolated static func empty(in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("download.lamp")
        try Data().write(to: file)
        return file
    }

    // MARK: One that comes another way

    /// Sync brings one, or the reader opens a file: that download stops, and
    /// the others go on.
    @Test(.timeLimit(.minutes(5))) func oneThatComesAnotherWayStopsItsDownloadAlone() async throws {
        try await withLibrary { model, root in
            let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
            model.pictureDownloads = PictureEditionDownloads { _, _, _ in
                beginning.yield()
                // Ends only by being cancelled.
                try await Task.sleep(for: .seconds(3600))
                return .tryLater
            }
            let tasks = editions.prefix(2).compactMap { model.pictureDownloads.start($0, into: model) }
            try #require(Set(tasks).count == 2)
            // Only a failing test needs it for the first.
            defer { tasks.forEach { $0.cancel() } }
            var count = 0
            for await _ in begun {
                count += 1
                if count == 2 { break }
            }
            _ = try await model.library.install(from: own("beasts", in: root))
            await model.refreshNow()
            #expect(state(beasts, in: model) == .idle)
            try #require(tasks[0].isCancelled)
            await tasks[0].value
            #expect(state(beasts, in: model) == .idle)
            #expect(state(editions[1], in: model) == .downloading(0) && !tasks[1].isCancelled)
            #expect(try await held(model) == ["Bundled plants", "Bundled tools", "My Own beasts"])
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
        }
    }

    /// It comes just as the download ends, before the library is read again.
    @Test func oneThatComesAsTheDownloadEndsIsLeftAlone() async throws {
        try await withLibrary { model, root in
            let file = try published("beasts", in: root), theirs = try own("beasts", in: root)
            let library = model.library
            model.pictureDownloads = PictureEditionDownloads { _, folder, _ in
                _ = try await library.install(from: theirs)
                let copy = folder.appendingPathComponent("download.lamp")
                try FileManager.default.copyItem(at: file, to: copy)
                return .ready(copy)
            }
            await model.pictureDownloads.start(beasts, into: model)?.value
            #expect(state(beasts, in: model) == .idle)
            #expect(try await held(model) == ["Bundled plants", "Bundled tools", "My Own beasts"])
            #expect(offers(model) == ["plants", "tools"], "the library is read again for the one that came")
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
        }
    }

    // MARK: Sync

    /// A Mac with the bundle, syncing with a server that holds a copy of the
    /// reader's own of `id`, which it doesn't have yet.
    private func syncing(_ id: String, _ check: (SyncHarness, LibraryModel) async throws -> Void) async throws {
        let first = try SyncHarness()
        defer { first.tearDown() }
        _ = try await first.library.install(from: own(id, in: first.root))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "Dictionaries/\(id).lamp") != nil, "\(first.server.paths)")
        let mac = try SyncHarness(server: first.server)
        defer { mac.tearDown() }
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        // The harness's own library has no bundle.
        let library = LibraryModel.makeLibrary(
            rootURL: mac.root, bundledModulesArchiveURL: try bundle(Self.ids, in: fixture))
        let model = LibraryModel(library: library, defaults: mac.defaults, agentApplicationSupportURL: nil)
        model.pictureEditions = editions
        model.installController = mac.controller
        await model.refreshNow()
        #expect(offers(model) == Self.ids)
        try await check(mac, model)
    }

    /// The pass has yet to bring its copy when the download is ready.
    @Test(.timeLimit(.minutes(5))) func aDownloadWaitsForASyncPassAndLeavesTheCopyItBrings() async throws {
        try await syncing("beasts") { mac, model in
            model.pictureDownloads = downloading([
                "beasts": try published("beasts", in: mac.root), "plants": try published("plants", in: mac.root),
            ])
            var tasks: [Task<Void, Never>] = []
            mac.duringThePass {
                for edition in editions.prefix(2) {
                    tasks += [model.pictureDownloads.start(edition, into: model)].compactMap(\.self)
                    while state(edition, in: model) == .downloading(0) { await Task.yield() }
                    #expect(state(edition, in: model) == .waiting)
                }
                // Long enough for an install that doesn't wait.
                await model.install([try! own("atlas", in: mac.root)])?.value
                #expect(offers(model) == Self.ids)
            }
            #expect(await mac.controller.sync(library: model.library))
            #expect(tasks.count == 2)
            for task in tasks { await task.value }
            #expect(try await held(model) == ["Bundled tools", "My Own atlas", "My Own beasts", "Pictured plants"])
            #expect(editions.allSatisfy { state($0, in: model) == .idle })
            #expect(model.errorMessage == nil)
        }
    }

    /// Cancelled while a pass runs, it is gone at once, not when the pass ends.
    @Test(.timeLimit(.minutes(5))) func aDownloadWaitingForASyncPassCanBeCancelled() async throws {
        try await syncing("atlas") { mac, model in
            model.pictureDownloads = downloading(["beasts": try published("beasts", in: mac.root)])
            var ran = false
            mac.duringThePass {
                let task = model.pictureDownloads.start(beasts, into: model)
                while state(beasts, in: model) == .downloading(0) { await Task.yield() }
                #expect(state(beasts, in: model) == .waiting)
                model.pictureDownloads.download(for: beasts).cancel()
                #expect(state(beasts, in: model) == .idle)
                await task?.value
                #expect(mac.controller.isPassRunning)
                ran = true
            }
            #expect(await mac.controller.sync(library: model.library))
            #expect(ran)
            await model.refreshNow()
            #expect(offers(model) == Self.ids)
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
        }
    }

    /// The wait before the queue isn't all: a pass can start in the queue.
    @Test(.timeLimit(.minutes(5))) func theInstallItselfStaysOutOfAPass() async throws {
        try await syncing("beasts") { mac, model in
            let file = try published("beasts", in: mac.root)
            var asked = false
            var install: Task<LampModuleInstallation?, Error>?
            mac.duringThePass {
                install = Task {
                    try await mac.controller.installReporting(
                        pictureEdition: beasts, from: file, library: model.library
                    ) {
                        asked = true
                        return true
                    }
                }
                await model.refreshNow()
                #expect(!asked)
            }
            #expect(await mac.controller.sync(library: model.library))
            #expect(try await #require(install).value == nil)
            #expect(asked)
            #expect(try await held(model) == ["Bundled plants", "Bundled tools", "My Own beasts"])
        }
    }
}

private final class Folders: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    var all: [URL] { lock.withLock { values } }
    func append(_ value: URL) { lock.withLock { values.append(value) } }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    func raise() { lock.withLock { raised = true } }
}

/// Holds everyone who waits at it until it is opened.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func opened() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
