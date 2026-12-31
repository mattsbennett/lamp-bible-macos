import Combine
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

@MainActor
struct MacModuleBundleTests {
    @Test func loneBundleGoesToModules() {
        let url = URL(fileURLWithPath: "/tmp/Books.lampbundle")
        #expect(LampLibraryAddition.route([url]) == .installModules(lamp: [url], others: []))
        #expect(LampDeepLink(url: url) == .moduleFile(url))
    }

    private func bundle(_ name: String, members: [(String, String)], in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        let files = try members.map { id, filename in
            (file: try ModuleMediaFixture.book(id: id, pictures: [], in: root), name: filename)
        }
        _ = try LampModuleBundle.write(files, to: url)
        return url
    }

    private func withLibrary(_ check: (LibraryModel, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = TemporaryDefaults("MacModuleBundleTests")
        defer { defaults.remove() }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        try await check(model, root)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!leftovers.contains { $0.hasPrefix("lamp-bundle-") })
    }

    @Test func expandsBundlesInPlaceWithoutMemberCollisions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try bundle("First.lampbundle", members: [("A", "Book.lamp")], in: root)
        let second = try bundle("Second.lampbundle", members: [("B", "Book.lamp")], in: root)
        let loose = root.appendingPathComponent("Loose.lamp")
        let urls = try LampLibraryAddition.unpackingBundles(
            [first, loose, second], into: root.appendingPathComponent("scratch")
        ).files
        try #require(urls.count == 3)
        #expect(urls.map(\.lastPathComponent) == ["Book.lamp", "Loose.lamp", "Book.lamp"])
        #expect(urls[1] == loose)
        #expect(urls[0] != urls[2])
    }

    @Test func installsBothBooksAndRemovesScratchFolder() async throws {
        try await withLibrary { model, root in
            let books = try bundle("Books.lampbundle", members: [("A", "A.lamp"), ("B", "B.lamp")], in: root)
            let task = try #require(model.install([books], temporaryDirectory: root))
            await task.value
            #expect(model.errorMessage == nil)
            #expect(try await model.library.installedModules().map(\.id).sorted() == ["A", "B"])
        }
    }

    private func series(_ id: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent("Series\(id).lampbundle")
        let book = try ModuleMediaFixture.book(id: id, pictures: [], in: root)
        let extra = root.appendingPathComponent("Extra.lamp")
        try Data("{}".utf8).write(to: extra)
        try LampModuleBundle.write([(book, "Book.lamp"), (extra, "Extra.lamp")], to: url)
        return url
    }

    @Test(arguments: [1, 2])
    func reportsUnknownEntriesAcrossBundles(count: Int) async throws {
        try await withLibrary { model, root in
            let bundles = try (1...count).map { index in
                let url = try series("Book\(index)", in: root)
                // Rename the entry in both ZIP headers without changing offsets or body CRCs.
                var data = try Data(contentsOf: url)
                for _ in 0..<2 {
                    let range = try #require(data.range(of: Data("Extra.lamp".utf8)))
                    data.replaceSubrange(range, with: "Extra.json".utf8)
                }
                try data.write(to: url)
                return url
            }
            let task = try #require(model.install(bundles, temporaryDirectory: root))
            await task.value
            #expect(model.errorMessage == nil)
            #expect(try await model.library.installedModules().count == count)
            let notice = count == 1 ? "1 item needs a newer Lamp." : "2 items need a newer Lamp."
            #expect(model.moduleInstallMessage?.hasSuffix(notice) == true)
        }
    }

    @Test func failedMemberNamesItsBundleAndKeepsFirstBook() async throws {
        try await withLibrary { model, root in
            let url = try series("A", in: root)
            let task = try #require(model.install([url], temporaryDirectory: root))
            await task.value
            #expect(try await model.library.installedModules().map(\.id) == ["A"])
            #expect(model.errorMessage?.contains("Extra.lamp in SeriesA.lampbundle") == true)
        }
    }

    @Test func damagedBundleNamesTheFileAndInstallsNothing() async throws {
        try await withLibrary { model, root in
            let good = try bundle("One.lampbundle", members: [("A", "A.lamp")], in: root)
            let bad = try bundle("Broken.lampbundle", members: [("B", "B.lamp")], in: root)
            try Data(contentsOf: bad).dropLast().write(to: bad)
            let task = try #require(model.install([good, bad], temporaryDirectory: root))
            await task.value
            #expect(try await model.library.installedModules().isEmpty)
            #expect(model.errorMessage == """
                “Broken.lampbundle” wasn’t added. This module bundle is damaged and can't be opened. \
                This file changed nothing in your library.
                """)
        }
    }

    /// Files opened together from Finder arrive as a request each: every one
    /// is installed, in order, and each says its own. One that arrives while
    /// the library is read again after the others is installed too.
    @Test func filesOpenedWhileOneInstallsWaitTheirTurn() async throws {
        try await withLibrary { model, root in
            let first = try ModuleMediaFixture.translation(id: "First", in: root)
            let damaged = root.appendingPathComponent("Damaged.lamp")
            try Data("{}".utf8).write(to: damaged)
            let second = try ModuleMediaFixture.translation(id: "Second", in: root)
            let late = try ModuleMediaFixture.translation(id: "Late", in: root)
            var reads = 0
            let watch = model.$isRefreshing.sink { refreshing in
                guard refreshing else { return }
                reads += 1
                if reads == 1 { model.install([late], temporaryDirectory: root) }
            }
            defer { watch.cancel() }
            let task = try #require(model.install([first], temporaryDirectory: root))
            #expect(model.isImporting)
            #expect(model.install([damaged], temporaryDirectory: root) == task)
            #expect(model.install([second], temporaryDirectory: root) == task)
            await task.value
            #expect(reads == 2, "once for the three that waited, once for the late one")
            #expect(Set(model.modules.map(\.id)).isSuperset(of: ["First", "Second", "Late"]))
            let said = model.moduleInstallMessage?.components(separatedBy: "\n") ?? []
            try #require(said.count == 3)
            #expect(said[0].contains("First") && said[1].contains("Second") && said[2].contains("Late"))
            #expect(model.errorMessage?.contains("Damaged.lamp") == true)
            #expect(!model.isImporting)
            // The queue is over: another asked for later is a task of its own.
            let next = try #require(model.install([first], temporaryDirectory: root))
            #expect(next != task)
            await next.value
            #expect(model.errorMessage == nil)
        }
    }

    /// A module opened while a Bible is being imported waits for it.
    @Test func aModuleOpenedDuringABibleImportIsInstalledAfterIt() async throws {
        try await withLibrary { model, root in
            let module = try ModuleMediaFixture.translation(id: "Waited", in: root)
            let usfm = root.appendingPathComponent("43-JHN.usfm")
            try Data("\\id JHN\n\\h John\n\\c 1\n\\p\n\\v 1 In the beginning was the Word\n".utf8).write(to: usfm)
            let translation = try LampTranslationImporter().read(usfm)
            let importing = try #require(model.importTranslation(
                PendingTranslationImport(sourceName: "43-JHN.usfm", translation: translation),
                name: "Mine", abbreviation: "MINE", language: "en", replacing: nil
            ))
            #expect(model.isImporting)
            #expect(model.install([module], temporaryDirectory: root) == nil)
            // Its end is the end of the install that waited for it too.
            await importing.value
            #expect(model.moduleInstallMessage?.contains("Waited") == true)
            #expect(model.translationImportMessage != nil)
            #expect(model.errorMessage == nil)
            #expect(try await model.library.installedModules().count == 2)
        }
    }

    @Test func installsByModuleIDDespiteMemberName() async throws {
        try await withLibrary { model, root in
            let book = try bundle("Book.lampbundle", members: [("Inside", "Outside.lamp")], in: root)
            let task = try #require(model.install([book], temporaryDirectory: root))
            await task.value
            #expect(try await model.library.installedModules().map(\.id) == ["Inside"])
        }
    }

    @Test func declaresBundleAsDataAndOwnsOpeningIt() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let info = try #require(plist as? [String: Any])
        let id = LampModuleBundle.typeIdentifier
        let types = try #require(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let type = try #require(types.first { $0["UTTypeIdentifier"] as? String == id })
        #expect(type["UTTypeConformsTo"] as? [String] == ["public.data"])
        let tags = try #require(type["UTTypeTagSpecification"] as? [String: Any])
        #expect(tags["public.filename-extension"] as? [String] == [LampModuleBundle.filenameExtension])
        #expect(tags["public.mime-type"] as? String == "application/vnd.lamp-bible.bundle")
        let docs = try #require(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let doc = try #require(docs.first { $0["LSItemContentTypes"] as? [String] == [id] })
        #expect(doc["CFBundleTypeRole"] as? String == "Viewer")
        #expect(doc["LSHandlerRank"] as? String == "Owner")
    }
}
