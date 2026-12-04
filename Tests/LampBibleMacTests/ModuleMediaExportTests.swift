import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// The export sheet's offer of a book's or commentary's media files, and
/// what it says (plan step M2).
///
/// These test the seam the sheet calls, `LampExportWithMedia`, not the
/// SwiftUI sheet: `ModuleExportWizard` shows `offer(for:in:)` as its rows and
/// runs `export(_:from:to:)` on Export, and nothing else in it decides what
/// is offered or said.
struct ModuleMediaExportTests {
    private func count(files: Int = 0, bytes: Int64 = 0, missing: Int = 0, notCarried: Int = 0) -> LampModuleMediaExport {
        var count = LampModuleMediaExport()
        count.files = files
        count.bytes = bytes
        count.missing = missing
        count.notCarried = notCarried
        return count
    }

    // MARK: - The offer

    @Test func filesToCarryAreOfferedWithTheirCountAndSize() {
        let found = count(files: 314, bytes: 57_000_000)
        #expect(
            LampExportWithMedia.offer(kind: .book, count: .success(found))
                == .include(found, size: "314 files, 57 MB", notes: [])
        )
        let one = count(files: 1, bytes: 17)
        #expect(
            LampExportWithMedia.offer(kind: .commentary, count: .success(one))
                == .include(one, size: "1 file, 17 bytes", notes: [])
        )
    }

    /// Named files that aren't here are said, and so are files here that an
    /// import would refuse: neither goes with the module.
    @Test func filesNotHereOrNotCarriedAreSaidBesideTheOffer() {
        let found = count(files: 2, bytes: 2_000_000, missing: 12, notCarried: 3)
        #expect(
            LampExportWithMedia.offer(kind: .book, count: .success(found))
                == .include(found, size: "2 files, 2 MB", notes: [
                    "12 named files aren’t in this library and won’t be included.",
                    "3 files here won’t be included, because an import would refuse them.",
                ])
        )
        guard case .include(_, _, let notes) = LampExportWithMedia.offer(
            kind: .book, count: .success(count(files: 2, bytes: 2, missing: 1, notCarried: 1))
        ) else {
            Issue.record("not offered")
            return
        }
        #expect(notes == [
            "1 named file isn’t in this library and won’t be included.",
            "1 file here won’t be included, because an import would refuse it.",
        ])
    }

    /// More than an import takes is not offered: core would refuse the
    /// export. Each limit on its own.
    @Test func moreThanAnImportTakesOffersOnlyThePlainExport() {
        let tooMany = count(files: LampModuleMedia.mostFiles + 1, bytes: 1)
        let tooLarge = count(files: 2, bytes: LampModuleMedia.largestTotal + 1)
        for found in [tooMany, tooLarge] {
            #expect(!found.isWithinLimits)
            #expect(
                LampExportWithMedia.offer(kind: .book, count: .success(found))
                    == .plainOnly(reason: """
                        Its media files (\(LampExportWithMedia.size(of: found))) are more than Lamp takes \
                        in one module, so it exports without them.
                        """)
            )
        }
        let atTheLimit = count(files: LampModuleMedia.mostFiles, bytes: LampModuleMedia.largestTotal)
        guard case .include = LampExportWithMedia.offer(kind: .book, count: .success(atTheLimit)) else {
            Issue.record("a count at the limits is within them")
            return
        }
    }

    /// A throw from the dry run offers only the plain export: core throws
    /// there wherever the export would. A reason is given where it helps.
    @Test func adryRunThatThrowsOffersOnlyThePlainExport() {
        #expect(
            LampExportWithMedia.offer(kind: .book, count: .failure(LampModuleMedia.ExportError.notUTF8))
                == .plainOnly(reason: "Its text isn’t stored as UTF-8, so its media files can’t go inside it.")
        )
        #expect(
            LampExportWithMedia.offer(kind: .commentary, count: .failure(LampLibraryError.moduleNotFound("R")))
                == .plainOnly(reason: "Lamp couldn’t read which media files it names, so it exports without them.")
        )
        #expect(
            LampExportWithMedia.offer(
                kind: .book, count: .failure(LampModuleMedia.ExportError.kindCarriesNoMedia(.book))
            ) == .plainOnly(reason: nil)
        )
    }

    /// Nothing to carry offers nothing; nothing here of what it names says
    /// so; and a kind other than a book or commentary is never offered,
    /// whatever a count says (owner, D2).
    @Test func nothingToCarryOrAnotherKindOffersOnlyThePlainExport() {
        #expect(LampExportWithMedia.offer(kind: .book, count: .success(count())) == .plainOnly(reason: nil))
        #expect(
            LampExportWithMedia.offer(kind: .book, count: .success(count(missing: 3)))
                == .plainOnly(reason: "None of the 3 media files it names are in this library.")
        )
        #expect(
            LampExportWithMedia.offer(kind: .book, count: .success(count(missing: 1)))
                == .plainOnly(reason: "The 1 media file it names isn’t in this library.")
        )
        for kind in LampModuleKind.allCases where kind != .book && kind != .commentary {
            #expect(!LampExportWithMedia.canCarryMedia(kind))
            #expect(
                LampExportWithMedia.offer(kind: kind, count: .success(count(files: 2, bytes: 2))) == .plainOnly(reason: nil),
                "\(kind)"
            )
        }
    }

    // MARK: - The words

    @Test func eachExportErrorIsSaidInPlainWords() {
        let tooMany = count(files: 20_001, bytes: 5_000_000_000)
        let cases: [(Error, String)] = [
            (LampModuleMedia.ExportError.kindCarriesNoMedia(.translation),
             "Only books and commentaries can be exported with their media files. Export it without them."),
            (LampModuleMedia.ExportError.moreThanLampTakes(tooMany),
             "Its media files (20,001 files, 5 GB) are more than Lamp takes in one module. Export it without them."),
            (LampModuleMedia.ExportError.changedWhileRead("figures/one.png"),
             "“figures/one.png” changed while it was being read. Try the export again."),
            (LampModuleMedia.ExportError.notVerified,
             "The exported module didn’t read back as it was written, so it wasn’t saved. Try the export again."),
            (LampModuleMedia.ExportError.notUTF8,
             "Its text isn’t stored as UTF-8, so its media files can’t go inside it. Export it without them."),
            (LampLibraryError.invalidFileExtension,
             "A module exported with its media files has to be saved as a .lamp file."),
            (LampLibraryError.moduleTooLarge,
             "With its media files it would be larger than Lamp takes in one module. Export it without them."),
        ]
        for (error, words) in cases {
            #expect(LampExportWithMedia.failure(error) == words)
            #expect(words != error.localizedDescription, "core's own sentence, not plain words: \(error)")
        }
        let other = LampLibraryError.moduleNotFound("B")
        #expect(LampExportWithMedia.failure(other) == other.localizedDescription)
    }

    @Test func anExportSaysWhatItCarried() {
        #expect(
            LampExportWithMedia.exported("Pictures", count(files: 314, bytes: 57_000_000, missing: 2))
                == "Exported “Pictures” with 314 media files, 57 MB."
        )
        #expect(LampExportWithMedia.exported("Pictures", count(files: 1, bytes: 17)) == "Exported “Pictures” with 1 media file, 17 bytes.")
        #expect(LampExportWithMedia.exported("Pictures", count()) == "Exported “Pictures” with no media files.")
    }

    // MARK: - A real export, installed elsewhere

    /// Two throwaway libraries under one temporary folder, never the real
    /// one.
    private struct Libraries {
        let root: URL
        let library: LampLibrary
        let other: LampLibrary
        var fixtures: URL { root.appendingPathComponent("fixtures", isDirectory: true) }
        var exports: URL { root.appendingPathComponent("Exports", isDirectory: true) }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-media-export-\(UUID().uuidString)", isDirectory: true)
            library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
            other = LampLibrary(rootURL: root.appendingPathComponent("Other", isDirectory: true))
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        }

        func put(_ data: Data, at path: String, in library: LampLibrary) throws {
            let url = library.rootURL.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// The plan's round trip, seen from the Mac: a book and a commentary,
    /// each with its media files in this library, are offered, exported
    /// through the sheet's seam, and installed into a second library, which
    /// then holds every media file byte for byte, as an install reports.
    @Test(arguments: [LampModuleKind.book, .commentary])
    func amoduleExportedWithItsMediaInstallsElsewhereWithEveryByte(kind: LampModuleKind) async throws {
        let libraries = try Libraries()
        defer { libraries.remove() }
        let library = libraries.library
        let (plain, folder) = kind == .book
            ? (try ModuleMediaFixture.book(id: "B", pictures: ["one.png", "two.png", "gone.png"], in: libraries.fixtures),
               "Media/Books/B")
            : (try CommentaryFixture.lamp(id: "R", pictures: ["one.png", "two.png", "gone.png"], in: libraries.fixtures),
               "Media/Commentaries/R")
        let module = try await library.install(from: plain)
        try libraries.put(ModuleMediaFixture.one, at: "\(folder)/one.png", in: library)
        try libraries.put(ModuleMediaFixture.two, at: "\(folder)/two.png", in: library)
        let bytes = Int64(ModuleMediaFixture.one.count + ModuleMediaFixture.two.count)

        let offer = await LampExportWithMedia.offer(for: module, in: library)
        let expected = count(files: 2, bytes: bytes, missing: 1)
        #expect(offer == .include(expected, size: LampExportWithMedia.size(of: expected), notes: [
            "1 named file isn’t in this library and won’t be included.",
        ]))

        let destination = libraries.exports.appendingPathComponent("\(module.id).lamp")
        let outcome = await LampExportWithMedia.export(module, from: library, to: destination)
        #expect(outcome == .exported(LampExportWithMedia.exported(module.name, expected)))

        let installation = try await libraries.other.installReporting(from: destination)
        var placed = LampLibraryAddition.MediaTally()
        placed.added = 2
        #expect(LampLibraryAddition.MediaTally(installation.media) == placed)
        let elsewhere = libraries.other.rootURL.appendingPathComponent(folder)
        #expect(try Data(contentsOf: elsewhere.appendingPathComponent("one.png")) == ModuleMediaFixture.one)
        #expect(try Data(contentsOf: elsewhere.appendingPathComponent("two.png")) == ModuleMediaFixture.two)
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("gone.png").path))
        let stored = try #require(try ModuleMediaFixture.storedModule(in: libraries.other.rootURL))
        #expect(try !ModuleMediaFixture.tables(inModule: Data(contentsOf: stored)).contains("module_media"))
    }

    /// A real dry run that throws, with the module's stored file gone,
    /// offers only the plain export; and a real export refused says why,
    /// leaving nothing where it was asked to write.
    @Test func arealRefusalIsOfferedAndSaidAsTheSheetShowsIt() async throws {
        let libraries = try Libraries()
        defer { libraries.remove() }
        let library = libraries.library
        let module = try await library.install(
            from: ModuleMediaFixture.book(id: "B", pictures: ["one.png"], in: libraries.fixtures)
        )
        try libraries.put(ModuleMediaFixture.one, at: "Media/Books/B/one.png", in: library)

        let unnamed = libraries.exports.appendingPathComponent("B.zip")
        #expect(
            await LampExportWithMedia.export(module, from: library, to: unnamed)
                == .failed("A module exported with its media files has to be saved as a .lamp file.")
        )
        #expect(!FileManager.default.fileExists(atPath: unnamed.path))

        let inside = library.rootURL.appendingPathComponent("B.lamp")
        guard case .failed(let words) = await LampExportWithMedia.export(module, from: library, to: inside) else {
            Issue.record("an export into the library was written")
            return
        }
        #expect(words == "Choose a place outside Lamp's library for the exported module.")
        #expect(!FileManager.default.fileExists(atPath: inside.path))

        try FileManager.default.removeItem(at: #require(try ModuleMediaFixture.storedModule(in: library.rootURL)))
        #expect(
            await LampExportWithMedia.offer(for: module, in: library)
                == .plainOnly(reason: "Lamp couldn’t read which media files it names, so it exports without them.")
        )
    }
}
