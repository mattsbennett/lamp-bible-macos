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
