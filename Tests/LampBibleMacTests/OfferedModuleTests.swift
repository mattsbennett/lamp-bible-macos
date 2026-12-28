import Foundation
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// The KJV as a download: offered while none is held, installed whole or not
/// at all, and what the reader made in it back once it is.
@MainActor
struct OfferedModuleTests {
    private let john = 43_003_016

    private func withLibrary(
        holding held: [String], default preferred: String? = nil, remembered: String? = nil,
        _ check: (LibraryModel, URL, UserDefaults) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = TemporaryDefaults("lamp.offered.")
        defer { defaults.remove() }
        defaults.defaults.set(preferred, forKey: "reader.defaultTranslationID")
        defaults.defaults.set(remembered, forKey: "reader.translationID")
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for id in held { _ = try await library.install(from: ModuleMediaFixture.translation(id: id, in: root)) }
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        try await check(model, root, defaults.defaults)
    }

    private func offers(_ model: LibraryModel) -> [String] {
        model.bibleShelf.offers.map(\.id)
    }

    /// A download that hands over a copy of `file`, as core's does.
    private func downloading(_ file: URL, folders: Folders = Folders()) -> OfferedModuleDownload {
        OfferedModuleDownload { _, folder, _ in
            folders.append(folder)
            let copy = folder.appendingPathComponent("KJV-1.lamp")
            try FileManager.default.copyItem(at: file, to: copy)
            return .ready(copy)
        }
    }

    @Test(arguments: ["KJV", "KJVs"])
    func aHeldKJVIsNotOfferedEvenHidden(id: String) async throws {
        try await withLibrary(holding: ["BSB"]) { model, _, _ in
            #expect(offers(model) == ["KJV"])
        }
        try await withLibrary(holding: ["BSB", id]) { model, _, _ in
            #expect(offers(model).isEmpty)
            model.setModuleHidden(id, hidden: true)
            #expect(model.translations.map(\.id) == ["BSB"])
            #expect(offers(model).isEmpty)
        }
    }

    @Test func installingBringsBackTheDefaultAndHighlightsAndRemovesTheFile() async throws {
        try await withLibrary(holding: ["BSB"], default: "KJV") { model, root, defaults in
            try await model.library.saveVerseHighlight(
                translationID: "KJV", reference: john, startOffset: 0, endOffset: 3, color: "#34C759")
            #expect(model.selectedTranslationID == "BSB")
            let folders = Folders()
            let download = downloading(try ModuleMediaFixture.translation(id: "KJV", in: root), folders: folders)
            await download.start(.kjv, into: model)?.value
            #expect(download.state == .idle)
            #expect(model.errorMessage == nil)
            #expect(offers(model).isEmpty)
            #expect(model.translations.contains { $0.id == "KJV" })
            #expect(model.selectedTranslationID == "KJV")
            #expect(defaults.string(forKey: "reader.defaultTranslationID") == "KJV")
            #expect(try await model.library.verseHighlights(translationID: "KJV", reference: john).count == 1)
            let folder = try #require(folders.all.first)
            #expect(folders.all.count == 1 && !FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func eachFailureInstallsNothingAndSaysOneThing() async throws {
        try await withLibrary(holding: ["BSB"]) { model, _, _ in
            var said: Set<String> = []
            let outcomes: [LampModuleDownload.Outcome?] = [
                .offline, .notOfferedHere, .regionUnknown, .damaged, .tryLater, nil,
            ]
            for outcome in outcomes {
                let folders = Folders()
                let download = OfferedModuleDownload { _, folder, _ in
                    folders.append(folder)
                    guard let outcome else { throw CocoaError(.fileWriteOutOfSpace) }
                    return outcome
                }
                await download.start(.kjv, into: model)?.value
                guard case .failed(let sentence) = download.state else {
                    Issue.record("\(String(describing: outcome)) left \(download.state)")
                    continue
                }
                said.insert(sentence)
                #expect(model.errorMessage == nil && model.moduleInstallMessage == nil && !model.isImporting)
                #expect(offers(model) == ["KJV"])
                #expect(folders.all.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
            }
            #expect(said.count == outcomes.count)
        }
    }

    /// The install's own alert is the one thing said, under a name the reader knows.
    @Test func aFileThatCannotBeInstalledIsNamed() async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            let file = root.appendingPathComponent("damaged")
            try Data("{}".utf8).write(to: file)
            let download = downloading(file)
            await download.start(.kjv, into: model)?.value
            #expect(download.state == .idle)
            #expect(model.errorMessage?.contains("King James Version.lamp") == true)
            #expect(offers(model) == ["KJV"])
        }
    }

    @Test(.timeLimit(.minutes(5))) func cancellingInstallsNothingEvenOnceTheFileHasCome() async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            let file = try ModuleMediaFixture.translation(id: "KJV", in: root)
            let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
            let (released, releasing) = AsyncStream.makeStream(of: Void.self)
            let download = OfferedModuleDownload { _, folder, progress in
                progress(0.5)
                beginning.yield()
                // Deaf to cancelling: the file is ready just as it is asked for.
                await Task.detached { for await _ in released { break } }.value
                progress(0.9)
                let copy = folder.appendingPathComponent("KJV-1.lamp")
                try FileManager.default.copyItem(at: file, to: copy)
                return .ready(copy)
            }
            let task = try #require(download.start(.kjv, into: model))
            #expect(download.start(.kjv, into: model) == task, "asking again while it runs starts nothing")
            for await _ in begun { break }
            while download.state != .downloading(0.5) { await Task.yield() }
            download.cancel()
            #expect(download.state == .idle)
            releasing.yield()
            await task.value
            #expect(download.state == .idle)
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
            #expect(offers(model) == ["KJV"])
        }
    }

    /// A KJV of the reader's own, named to tell it from the download.
    private func own(_ id: String, in root: URL) throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(id).lamp")
        _ = try LampModuleCompiler().compile(data: Data(#"""
            {"meta":{"schemaVersion":"1.0","id":"\#(id)","type":"translation","name":"My Own KJV","abbreviation":"KJV","language":"en","versification":"eng"},
             "books":[{"id":"John","name":"John","number":43,"testament":"NT","chapters":[{"chapter":1,"verses":[{"v":1,"content":{"text":"Word"}}]}]}]}
            """#.utf8), sourceFilename: "own.json", destinationURL: file)
        return file
    }

    private func held(_ model: LibraryModel) async throws -> [String] {
        try await model.library.installedModules().map { "\($0.id): \($0.name)" }.sorted()
    }

    /// Sync brings one, or the reader opens a file: the download stops there.
    @Test(.timeLimit(.minutes(5)), arguments: ["KJV", "KJVs"])
    func oneThatComesAnotherWayStopsTheDownload(id: String) async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            let folders = Folders()
            let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
            model.offeredModuleDownload = OfferedModuleDownload { _, folder, _ in
                folders.append(folder)
                beginning.yield()
                // Ends only by being cancelled.
                try await Task.sleep(for: .seconds(3600))
                return .tryLater
            }
            let task = try #require(model.offeredModuleDownload.start(.kjv, into: model))
            // Only a failing test needs it.
            defer { task.cancel() }
            for await _ in begun { break }
            _ = try await model.library.install(from: own(id, in: root))
            await model.refreshNow()
            #expect(model.offeredModuleDownload.state == .idle)
            try #require(task.isCancelled)
            await task.value
            #expect(model.offeredModuleDownload.state == .idle)
            #expect(try await held(model) == ["BSB: BSB", "\(id): My Own KJV"])
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
            #expect(folders.all.count == 1 && !FileManager.default.fileExists(atPath: folders.all[0].path))
        }
    }

    /// It comes just as the download ends, before the library is read again.
    @Test(arguments: ["KJV", "KJVs"])
    func oneThatComesAsTheDownloadEndsIsLeftAlone(id: String) async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            // Hidden before, and not by this download's doing shown again.
            model.setModuleHidden("KJV", hidden: true)
            let file = try ModuleMediaFixture.translation(id: "KJV", in: root), theirs = try own(id, in: root)
            let library = model.library
            model.offeredModuleDownload = OfferedModuleDownload { _, folder, _ in
                _ = try await library.install(from: theirs)
                let copy = folder.appendingPathComponent("KJV-1.lamp")
                try FileManager.default.copyItem(at: file, to: copy)
                return .ready(copy)
            }
            await model.offeredModuleDownload.start(.kjv, into: model)?.value
            #expect(model.offeredModuleDownload.state == .idle)
            #expect(try await held(model) == ["BSB: BSB", "\(id): My Own KJV"])
            #expect(offers(model).isEmpty, "the library is read again for the one that came")
            #expect(model.hiddenModuleIDs == [id])
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)
        }
    }

    /// A Mac syncing with a server that holds a KJV of the reader's own,
    /// which it doesn't have yet.
    private func syncing(_ id: String, _ check: (SyncHarness, LibraryModel) async throws -> Void) async throws {
        let first = try SyncHarness()
        defer { first.tearDown() }
        _ = try await first.library.install(from: own(id, in: first.root))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "Translations/\(id).lamp") != nil, "\(first.server.paths)")
        let mac = try SyncHarness(server: first.server)
        defer { mac.tearDown() }
        let model = LibraryModel(library: mac.library, defaults: mac.defaults, agentApplicationSupportURL: nil)
        model.installController = mac.controller
        await model.refreshNow()
        try await check(mac, model)
    }

    /// The pass has yet to bring its KJV when the download is ready.
    @Test(.timeLimit(.minutes(5)), arguments: ["KJV", "KJVs"])
    func aDownloadWaitsForASyncPassAndLeavesTheCopyItBrings(id: String) async throws {
        try await syncing(id) { mac, model in
            model.setModuleHidden("KJV", hidden: true)
            let download = downloading(try ModuleMediaFixture.translation(id: "KJV", in: mac.root))
            var task: Task<Void, Never>?
            mac.duringThePass {
                task = download.start(.kjv, into: model)
                while download.state == .downloading(0) { await Task.yield() }
                #expect(download.state == .waiting)
                // Long enough for an install that doesn't wait.
                await model.install([try! own("ASV", in: mac.root)])?.value
            }
            #expect(await mac.controller.sync(library: mac.library))
            await task?.value
            #expect(download.state == .idle)
            #expect(try await held(model) == ["ASV: My Own KJV", "\(id): My Own KJV"])
            #expect(model.hiddenModuleIDs == [id])
            #expect(model.errorMessage == nil)
        }
    }

    /// The wait before the queue isn't all: a pass can start in the queue.
    @Test(.timeLimit(.minutes(5))) func theInstallItselfStaysOutOfAPass() async throws {
        try await syncing("KJVs") { mac, model in
            let file = try ModuleMediaFixture.translation(id: "KJV", in: mac.root)
            var asked = false
            var install: Task<LampModuleInstallation?, Error>?
            mac.duringThePass {
                install = Task {
                    try await mac.controller.installReporting(from: file, unlessHeld: .kjv, library: mac.library) {
                        asked = true
                        return true
                    }
                }
                await model.refreshNow()
                #expect(!asked)
            }
            #expect(await mac.controller.sync(library: mac.library))
            #expect(try await #require(install).value == nil)
            #expect(asked)
            #expect(try await held(model) == ["KJVs: My Own KJV"])
        }
    }

    /// Cancelled while a pass runs, it is gone at once, not when the pass ends.
    @Test(.timeLimit(.minutes(5))) func aDownloadWaitingForASyncPassCanBeCancelled() async throws {
        try await syncing("ESV") { mac, model in
            let folders = Folders()
            let download = downloading(try ModuleMediaFixture.translation(id: "KJV", in: mac.root), folders: folders)
            var ran = false
            mac.duringThePass {
                let task = download.start(.kjv, into: model)
                while download.state == .downloading(0) { await Task.yield() }
                #expect(download.state == .waiting)
                download.cancel()
                #expect(download.state == .idle)
                await task?.value
                #expect(mac.controller.isPassRunning)
                #expect(folders.all.count == 1 && !FileManager.default.fileExists(atPath: folders.all[0].path))
                ran = true
            }
            #expect(await mac.controller.sync(library: mac.library))
            #expect(ran)
            await model.refreshNow()
            #expect(offers(model) == ["KJV"])
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil)

            // Cancelled later, in the queue, it is passed over at its turn.
            var asked = false
            await model.installDownload(try own("KJV", in: mac.root), of: .kjv) { asked = true; return false }
            #expect(asked && offers(model) == ["KJV"])

            // With no pass running, and sync off, nothing is waited for.
            mac.controller.provider = .off
            await download.start(.kjv, into: model)?.value
            #expect(download.state == .idle && offers(model).isEmpty)
            #expect(!mac.controller.isPassRunning)
        }
    }

    /// Cancelled behind another install, it is passed over at its turn.
    @Test(.timeLimit(.minutes(5))) func aDownloadCancelledInTheQueueIsNotInstalled() async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            let download = downloading(try ModuleMediaFixture.translation(id: "KJV", in: root))
            var asked = false
            await model.installDownload(try own("KJV", in: root), of: .kjv) { asked = true; return false }
            #expect(asked)
            #expect(try await held(model) == ["BSB: BSB"])
            #expect(model.errorMessage == nil && model.moduleInstallMessage == nil && !model.isImporting)
            await download.start(.kjv, into: model)?.value
            #expect(offers(model).isEmpty)
        }
    }

    @Test func aFailureIsForgottenOnceOneIsHeld() async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            model.offeredModuleDownload = OfferedModuleDownload { _, _, _ in .offline }
            await model.offeredModuleDownload.start(.kjv, into: model)?.value
            guard case .failed = model.offeredModuleDownload.state else {
                Issue.record("\(model.offeredModuleDownload.state)")
                return
            }
            _ = try await model.library.install(from: own("KJV", in: root))
            await model.refreshNow()
            #expect(model.offeredModuleDownload.state == .idle)
        }
    }

    /// Hidden while it was in the bundle, or before it was removed.
    @Test(arguments: ["KJV", "KJVs"])
    func aDownloadShowsAKJVHiddenBeforeAndNothingElse(hidden: String) async throws {
        try await withLibrary(holding: ["BSB", "ESV"]) { model, root, defaults in
            for id in ["ESV", "GONE", hidden] { model.setModuleHidden(id, hidden: true) }
            let before = model.translations.map(\.id)
            #expect(before == ["BSB"] && offers(model) == ["KJV"])
            await downloading(try ModuleMediaFixture.translation(id: "KJV", in: root)).start(.kjv, into: model)?.value
            #expect(model.translations.map(\.id) == ["BSB", "KJV"])
            #expect(model.hiddenModuleIDs == ["ESV"])
            #expect(defaults.stringArray(forKey: "modules.hiddenIDs") == ["ESV", "GONE"])
            var waiting = WaitingReaderTabs()
            waiting.translationsChanged(from: before, to: model.translations.map(\.id))
            #expect(waiting.areDue)
        }
    }

    @Test func oneThatComesAnotherWayStaysHidden() async throws {
        try await withLibrary(holding: ["BSB"]) { model, root, _ in
            model.setModuleHidden("KJV", hidden: true)
            _ = try await model.library.install(from: own("KJV", in: root))
            await model.refreshNow()
            #expect(model.hiddenModuleIDs == ["KJV"])
            #expect(model.translations.map(\.id) == ["BSB"])
        }
    }

    // MARK: Tabs

    private func place(_ id: String) -> ReaderLocation {
        ReaderLocation(translationID: id, bookNumber: 43, chapterNumber: 3, verseReference: john)
    }

    /// A window's tabs as it opens them holding `held`, over what it saved.
    private func open(_ session: UUID, _ defaults: UserDefaults, holding held: Set<String>) -> ReaderTabCollection {
        ReaderTabSessionStore.load(
            session: session, resumingLastSession: false, defaults: defaults,
            translationIDs: held, fallbackLocation: place("BSB"))
    }

    @Test func eachWindowsTabsComeBackOnceAndTheOneReadStays() throws {
        let temporary = TemporaryDefaults("lamp.offered.tabs.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        let first = UUID(), second = UUID(), closed = UUID()
        for session in [first, second, closed] {
            var tabs = ReaderTabCollection(initialLocation: place("KJV"))
            tabs.add(location: place("BSB"))
            tabs.add(location: place("ESV"))
            ReaderTabSessionStore.save(tabs, session: session, defaults: defaults)
        }
        let held = ["BSB", "ESV"]
        // The ESV is hidden after its tab is opened, which leaves the tab.
        for session in [first, second] {
            var tabs = open(session, defaults, holding: Set(held))
            let reading = tabs.selectedID
            #expect(tabs.tabs.compactMap { $0.location?.translationID } == held)
            var waiting = WaitingReaderTabs()
            waiting.translationsChanged(from: held, to: ["BSB"])
            #expect(waiting.putBack(in: &tabs, holding: ["BSB"]).isEmpty)
            waiting.translationsChanged(from: ["BSB"], to: ["BSB", "KJV"])
            let returned = waiting.putBack(in: &tabs, holding: ["BSB", "KJV"])
            #expect(tabs.tabs.compactMap { $0.location?.translationID } == held + ["KJV"])
            #expect(returned == tabs.tabs.suffix(1).map(\.id))
            #expect(tabs.selectedID == reading)
            // Asked again, as on any later change to the window's tabs.
            waiting.translationsChanged(from: ["BSB"], to: ["BSB", "KJV"])
            #expect(waiting.putBack(in: &tabs, holding: ["BSB", "KJV"]).isEmpty)
            #expect(tabs.tabs.count == 3)
            ReaderTabSessionStore.save(tabs, session: session, defaults: defaults)
        }
        // The window closed meanwhile finds its own as it opens again.
        let reopened = open(closed, defaults, holding: ["BSB", "ESV", "KJV"])
        #expect(reopened.tabs.count == 3)
        #expect(reopened.tabs.filter { $0.location == place("KJV") }.count == 1)
    }

    /// A window whose tabs were all on the KJV opens one tab with no place,
    /// on the default where it is held and otherwise the BSB. The KJV coming
    /// before that tab has opened waits for it, and the tab is kept.
    @Test(.timeLimit(.minutes(5)), arguments: ["ASV", "KJV", nil] as [String?])
    func tabsWaitForATabStillOpening(preferred: String?) async throws {
        try await withLibrary(holding: ["ASV", "BSB"], default: preferred, remembered: "KJV") { model, root, defaults in
            let session = UUID()
            ReaderTabSessionStore.save(
                ReaderTabCollection(initialLocation: place("KJV")), session: session, defaults: defaults)
            var tabs = ReaderTabSessionStore.load(
                session: session, resumingLastSession: false, defaults: defaults,
                translationIDs: Set(model.translations.map(\.id)), fallbackLocation: place("KJV"))
            #expect(tabs.tabs.map(\.location) == [nil])
            let reading = tabs.selectedID

            let before = model.translations.map(\.id)
            _ = try await model.library.install(from: ModuleMediaFixture.translation(id: "KJV", in: root))
            await model.refreshNow()
            var waiting = WaitingReaderTabs()
            waiting.translationsChanged(from: before, to: model.translations.map(\.id))
            let unopened = tabs
            #expect(waiting.putBack(in: &tabs, holding: model.translations.map(\.id)).isEmpty)
            #expect(tabs == unopened && waiting.areDue)

            let workspace = ReaderWorkspace()
            workspace.start(model: model, at: tabs.selectedTab?.location)
            for await loading in workspace.$isLoadingChapter.values where !loading && workspace.currentLocation != nil { break }
            let opened = try #require(workspace.currentLocation)
            #expect(opened.translationID == (preferred == "ASV" ? "ASV" : "BSB"))
            tabs.updateSelected(location: opened)
            #expect(waiting.putBack(in: &tabs, holding: model.translations.map(\.id)).count == 1)
            #expect(tabs.tabs.map(\.location) == [opened, place("KJV")])
            #expect(tabs.selectedID == reading && !waiting.areDue)
            #expect(waiting.putBack(in: &tabs, holding: model.translations.map(\.id)).isEmpty)
            #expect(tabs.tabs.count == 2)
        }
    }

    @Test func aReturnedTabLeavesItsChatToTheTabThatHasIt() {
        let chat = UUID(), own = UUID()
        var tabs = ReaderTabCollection(initialLocation: place("KJV"))
        tabs.updateSelected(chatID: chat)
        tabs.add(location: place("KJV"))
        tabs.updateSelected(chatID: own)
        tabs.restoreAvailableLocations(translationIDs: ["BSB"], fallbackLocation: place("BSB"))
        // Opened from the list while the tab that had it waited.
        tabs.updateSelected(chatID: chat)
        let reading = tabs.selectedID
        var held: Set<UUID> = [chat]
        var waiting = WaitingReaderTabs()
        waiting.translationsChanged(from: ["BSB"], to: ["BSB", "KJV"])
        let returned = waiting.putBack(in: &tabs, holding: ["BSB", "KJV"])
        LibraryRootView.takeUpChats(of: returned, in: &tabs) { held.insert($0).inserted }
        #expect(tabs.tabs.map(\.chatID) == [chat, nil, own])
        #expect(tabs.selectedID == reading)
        #expect(held == [chat, own])
    }

    // MARK: The default

    /// Listed first so that opening the first would be seen.
    @Test(arguments: [("KJV", nil), (nil, "KJV"), ("KJV", "KJV")] as [(String?, String?)])
    func theBSBStandsInForATranslationNotHeld(preferred: String?, remembered: String?) async throws {
        try await withLibrary(holding: ["ASV", "BSB"], default: preferred, remembered: remembered) { model, _, defaults in
            #expect(model.translations.first?.id == "ASV")
            #expect(model.selectedTranslationID == "BSB")
            #expect(defaults.string(forKey: "reader.defaultTranslationID") == preferred)
        }
    }

    @Test func aNewReaderOpensInTheBSBAndWithoutItInTheFirstListed() async throws {
        try await withLibrary(holding: ["ASV", "BSB"]) { model, _, defaults in
            #expect(model.selectedTranslationID == "BSB")
            #expect(defaults.string(forKey: "reader.defaultTranslationID") == nil)
        }
        for preferred in ["KJV", nil] {
            try await withLibrary(holding: ["ASV", "WEB"], default: preferred) { model, _, _ in
                #expect(model.selectedTranslationID == "ASV")
            }
        }
        try await withLibrary(holding: ["ASV", "BSB", "KJV"], default: "KJV") { model, _, _ in
            #expect(model.selectedTranslationID == "KJV")
        }
    }

    // MARK: Capture

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_BIBLES_CAPTURE"] != nil))
    func theOfferDrawsOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_BIBLES_CAPTURE"])
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await withLibrary(holding: ["ASV", "BSB"]) { model, _, _ in
            let shelf = model.bibleShelf
            for state in ["idle", "downloading", "refused"] {
                let (held, holding) = AsyncStream.makeStream(of: Void.self)
                let download = OfferedModuleDownload { _, _, progress in
                    if state == "refused" { return .notOfferedHere }
                    progress(0.4)
                    for await _ in held { break }
                    return .tryLater
                }
                let task = state == "idle" ? nil : download.start(.kjv, into: model)
                if state == "refused" { await task?.value }
                if state == "downloading" {
                    while download.state != .downloading(0.4) { await Task.yield() }
                }
                for (dark, width) in [(false, 760), (true, 760), (false, 340)] {
                    try await EditableModuleListsTests().capture(
                        BiblesView(shelf: shelf, download: download, startDownload: { _ in }, open: { _, _ in }),
                        size: CGSize(width: width, height: 420), dark: dark,
                        to: output.appendingPathComponent("offer-\(state)-\(width)\(dark ? "-dark" : "").png"))
                }
                holding.finish()
                await task?.value
            }
        }
    }
}

private final class Folders: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    var all: [URL] { lock.withLock { values } }
    func append(_ value: URL) { lock.withLock { values.append(value) } }
}
