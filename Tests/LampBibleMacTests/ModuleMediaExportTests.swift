import Foundation
@testable import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// The export sheet's offer of a book's or commentary's media files, and
/// what it says (plan step M2).
///
/// These test the seam the sheet calls, `LampExportWithMedia`, not the
/// SwiftUI sheet: `ModuleExportWizard` keys its dry run by `dryRunKey`,
/// holds its offer and the export running in `SheetState`, shows
/// `offer(for:in:)` as its rows and runs `export(_:from:to:)` on Export, and
/// nothing else in it decides what is offered or said.
///
/// Wording is checked in `en_US`, named, so a Mac set to another region
/// reads the same; the user sees their own.
struct ModuleMediaExportTests {
    static let en = Locale(identifier: "en_US")

    private func count(files: Int = 0, bytes: Int64 = 0, missing: Int = 0, notCarried: Int = 0) -> LampModuleMediaExport {
        var count = LampModuleMediaExport()
        count.files = files
        count.bytes = bytes
        count.missing = missing
        count.notCarried = notCarried
        return count
    }

    private func offer(_ kind: LampModuleKind, _ count: Result<LampModuleMediaExport, Error>) -> LampExportWithMedia.Offer {
        LampExportWithMedia.offer(kind: kind, count: count, locale: Self.en)
    }

    /// A book's.
    private func offer(_ count: Result<LampModuleMediaExport, Error>) -> LampExportWithMedia.Offer {
        offer(.book, count)
    }

    // MARK: - The offer

    @Test func filesToCarryAreOfferedWithTheirCountAndSize() {
        let found = count(files: 314, bytes: 57_000_000)
        #expect(offer(.success(found)) == .include(found, size: "314 files, 57 MB", notes: []))
        let one = count(files: 1, bytes: 17)
        #expect(offer(.commentary, .success(one)) == .include(one, size: "1 file, 17 bytes", notes: []))
    }

    /// Counts and sizes are written in the locale asked for, the user's in
    /// the sheet: a French Mac reads its own digits.
    @Test func countsAndSizesAreWrittenInTheLocaleAskedFor() {
        let fr = Locale(identifier: "fr_FR")
        let found = count(files: 20_000, bytes: 5_500_000_000)
        #expect(LampExportWithMedia.size(of: found, locale: Self.en) == "20,000 files, 5.5 GB")
        #expect(
            LampExportWithMedia.size(of: found, locale: fr)
                == "\(20_000.formatted(.number.locale(fr))) files, \(Int64(5_500_000_000).formatted(.byteCount(style: .file).locale(fr)))"
        )
        #expect(LampExportWithMedia.size(of: found, locale: fr) != LampExportWithMedia.size(of: found, locale: Self.en))
    }

    /// Named files that aren't here are said, and so are files here that an
    /// import would refuse: neither goes with the module.
    @Test func filesNotHereOrNotCarriedAreSaidBesideTheOffer() {
        let found = count(files: 2, bytes: 2_000_000, missing: 12, notCarried: 3)
        #expect(
            offer(.success(found)) == .include(found, size: "2 files, 2 MB", notes: [
                "12 named files aren’t in this library and won’t be included.",
                "3 files here won’t be included, because an import would refuse them.",
            ])
        )
        guard case .include(_, _, let notes) = offer(.success(count(files: 2, bytes: 2, missing: 1, notCarried: 1))) else {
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
        #expect(
            offer(.success(count(files: LampModuleMedia.mostFiles + 1, bytes: 1)))
                == .plainOnly(reason: "Its media files (20,001 files, 1 byte) are more than Lamp takes in one module, so it exports without them.")
        )
        let tooLarge = count(files: 2, bytes: LampModuleMedia.largestTotal + 1)
        #expect(!tooLarge.isWithinLimits)
        #expect(
            offer(.success(tooLarge)) == .plainOnly(reason: """
                Its media files (\(LampExportWithMedia.size(of: tooLarge, locale: Self.en))) are more than Lamp takes \
                in one module, so it exports without them.
                """)
        )
        #expect(offer(.success(count(files: LampModuleMedia.mostFiles, bytes: LampModuleMedia.largestTotal))).isOffered)
    }

    /// A throw from the dry run offers only the plain export: core throws
    /// there wherever the export would. A reason is given where it helps.
    @Test func adryRunThatThrowsOffersOnlyThePlainExport() {
        #expect(
            offer(.failure(LampModuleMedia.ExportError.notUTF8))
                == .plainOnly(reason: "Its text isn’t stored as UTF-8, so its media files can’t go inside it.")
        )
        #expect(
            offer(.commentary, .failure(LampLibraryError.moduleNotFound("R")))
                == .plainOnly(reason: "Lamp couldn’t read which media files it names, so it exports without them.")
        )
        #expect(offer(.failure(LampModuleMedia.ExportError.kindCarriesNoMedia(.book))) == .plainOnly(reason: nil))
    }

    /// Nothing to carry offers nothing; nothing here of what it names says
    /// so; and a kind other than a book or commentary is never offered,
    /// whatever a count says (owner, D2).
    @Test func nothingToCarryOrAnotherKindOffersOnlyThePlainExport() {
        #expect(offer(.success(count())) == .plainOnly(reason: nil))
        #expect(offer(.success(count(missing: 3))) == .plainOnly(reason: "None of the 3 media files it names are in this library."))
        #expect(offer(.success(count(missing: 1))) == .plainOnly(reason: "The 1 media file it names isn’t in this library."))
        for kind in LampModuleKind.allCases where kind != .book && kind != .commentary {
            #expect(!LampExportWithMedia.canCarryMedia(kind))
            #expect(offer(kind, .success(count(files: 2, bytes: 2))) == .plainOnly(reason: nil), "\(kind)")
        }
    }

    /// Every file here over a limit carries nothing, and the sheet says
    /// why rather than showing nothing. Found by Codex.
    @Test func filesHereAnImportWouldRefuseAreAReasonForThePlainExport() {
        #expect(
            offer(.success(count(notCarried: 2)))
                == .plainOnly(reason: "Its 2 media files here can’t be included, because an import would refuse them.")
        )
        #expect(
            offer(.success(count(notCarried: 1)))
                == .plainOnly(reason: "Its 1 media file here can’t be included, because an import would refuse it.")
        )
        #expect(
            offer(.success(count(missing: 3, notCarried: 2)))
                == .plainOnly(reason: "None of its media files can be included: 3 aren’t in this library, and an import would refuse the 2 here.")
        )
    }

    // MARK: - The sheet's state

    /// Only an installed book or commentary exported as `.lamp` is counted:
    /// Markdown and every other kind start no dry run. Found by Codex.
    @Test func onlyALampExportOfABookOrCommentaryIsCounted() {
        let book = LampInstalledModule(id: "B", kind: .book, name: "Pictures")
        #expect(LampExportWithMedia.dryRunKey(installed: book, format: .lamp) == "book:B")
        #expect(LampExportWithMedia.dryRunKey(installed: book, format: .markdown) == nil)
        let commentary = LampInstalledModule(id: "B", kind: .commentary, name: "Notes")
        #expect(LampExportWithMedia.dryRunKey(installed: commentary, format: .lamp) == "commentary:B")
        #expect(LampExportWithMedia.dryRunKey(installed: nil, format: .lamp) == nil)
        for kind in LampModuleKind.allCases where kind != .book && kind != .commentary {
            #expect(LampExportWithMedia.dryRunKey(installed: LampInstalledModule(id: "X", kind: kind, name: "X"), format: .lamp) == nil)
        }
    }

    /// An offer starts the toggle on (owner, 2026-12-03); a plain-only one
    /// leaves it off, and an answer for a selection gone is dropped.
    @Test func anOfferStartsOnAndAStaleAnswerIsDropped() {
        let found = count(files: 2, bytes: 2)
        let offered = offer(.success(found))
        var state = LampExportWithMedia.SheetState()
        state.select("book:B")
        #expect(state.offer == nil && !state.exportsMedia)
        state.answer(offered, for: "book:B")
        #expect(state.includeMedia && state.exportsMedia)

        state.select("book:C")
        state.answer(offered, for: "book:B")
        #expect(state.offer == nil && !state.includeMedia, "an answer for the module no longer chosen")
        state.answer(.plainOnly(reason: nil), for: "book:C")
        #expect(!state.includeMedia && !state.exportsMedia)

        state.select(nil)
        #expect(!state.exportsMedia)
    }

    /// An export with media keeps the sheet busy, Cancel off, through any
    /// change of selection (a library refresh removing the module), and
    /// says what it did when it ends. Found by Codex.
    @Test func anExportWithMediaHoldsThroughARefreshAndReportsItsEnd() {
        var state = LampExportWithMedia.SheetState()
        state.select("book:B")
        state.answer(offer(.success(count(files: 2, bytes: 2))), for: "book:B")
        state.start(.withMedia)
        state.select(nil)
        state.select("commentary:R")
        #expect(state.isBusyWithMedia && state.isExporting)
        state.end(.exported("Exported “Pictures” with 2 media files, 2 bytes."))
        #expect(!state.isBusyWithMedia && !state.isExporting)
        #expect(state.exported == "Exported “Pictures” with 2 media files, 2 bytes.")

        var failing = LampExportWithMedia.SheetState()
        failing.start(.withMedia)
        failing.select("book:C")
        failing.end(.failed("why"))
        #expect(failing.failed == "why" && failing.exported == nil && !failing.isExporting)

        var plain = LampExportWithMedia.SheetState()
        plain.start(.plain)
        #expect(plain.isExporting && !plain.isBusyWithMedia)
        plain.endPlain()
        #expect(!plain.isExporting)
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
            #expect(LampExportWithMedia.failure(error, locale: Self.en) == words)
            #expect(words != error.localizedDescription, "core's own sentence, not plain words: \(error)")
        }
        let other = LampLibraryError.moduleNotFound("B")
        #expect(LampExportWithMedia.failure(other, locale: Self.en) == other.localizedDescription)
    }

    /// From core's final count: what went, and what didn't (plan D9).
    @Test func anExportSaysWhatItCarriedAndWhatItLeftOut() {
        let exported = { LampExportWithMedia.exported("Pictures", $0, locale: Self.en) }
        #expect(exported(count(files: 314, bytes: 57_000_000)) == "Exported “Pictures” with 314 media files, 57 MB.")
        #expect(
            exported(count(files: 312, bytes: 57_000_000, missing: 2))
                == "Exported “Pictures” with 312 media files, 57 MB; 2 named files weren’t in this library."
        )
        #expect(
            exported(count(files: 1, bytes: 17, missing: 1, notCarried: 3))
                == "Exported “Pictures” with 1 media file, 17 bytes; 1 named file wasn’t in this library; 3 files here weren’t included, because an import would refuse them."
        )
        #expect(exported(count(notCarried: 1)) == "Exported “Pictures” with no media files; 1 file here wasn’t included, because an import would refuse it.")
        #expect(exported(count()) == "Exported “Pictures” with no media files.")
    }

    @Test(arguments: [
        (12, 0, "A readable text version, as a folder: one Markdown file with its 12 media files beside it.", ""),
        (1, 1, """
            A readable text version, as a folder: one Markdown file with its media file beside it. \
            1 media file can’t be found on this Mac and will be left out.
            """, " 1 media file couldn’t be found and was left out."),
        (1_200, 3, """
            A readable text version, as a folder: one Markdown file with its 1,200 media files beside it. \
            3 media files can’t be found on this Mac and will be left out.
            """, " 3 media files couldn’t be found and were left out."),
        (0, 2, "A readable text version. Pictures and recordings aren’t included.",
         " 2 media files couldn’t be found and were left out."),
    ])
    func aMarkdownFolderSaysWhatItHolds(files: Int, missing: Int, before: String, after: String) {
        let folder = LampLibrary.MarkdownFolder(name: "My Writing", mediaCount: files, missing: missing)
        #expect(LampExportWithMedia.markdownDescription(of: folder, locale: Self.en) == before)
        #expect(LampExportWithMedia.markdownFolderMessage(folder) == "Lamp makes a folder named “My Writing” here.")
        #expect(LampExportWithMedia.exported(
            folderAt: URL(fileURLWithPath: "/tmp/My Writing 2"), folder, locale: Self.en
        ) == "Exported the folder “My Writing 2”." + after)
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

        let offer = await LampExportWithMedia.offer(for: module, in: library, locale: Self.en)
        let expected = count(files: 2, bytes: bytes, missing: 1)
        #expect(offer == .include(expected, size: LampExportWithMedia.size(of: expected, locale: Self.en), notes: [
            "1 named file isn’t in this library and won’t be included.",
        ]))

        let destination = libraries.exports.appendingPathComponent("\(module.id).lamp")
        let outcome = await LampExportWithMedia.export(module, from: library, to: destination, locale: Self.en)
        #expect(outcome == .exported(LampExportWithMedia.exported(module.name, expected, locale: Self.en)))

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

    /// A file gone between the dry run and the export is said by the
    /// export's own count as not here, and the rest still go (plan D9).
    /// Found by Codex.
    @Test func afileGoneAfterTheDryRunIsSaidAsNotHere() async throws {
        let libraries = try Libraries()
        defer { libraries.remove() }
        let library = libraries.library
        let module = try await library.install(
            from: ModuleMediaFixture.book(id: "B", pictures: ["one.png", "two.png", "gone.png"], in: libraries.fixtures)
        )
        try libraries.put(ModuleMediaFixture.one, at: "Media/Books/B/one.png", in: library)
        try libraries.put(ModuleMediaFixture.two, at: "Media/Books/B/two.png", in: library)
        #expect(await LampExportWithMedia.offer(for: module, in: library, locale: Self.en).isOffered)

        try FileManager.default.removeItem(at: library.rootURL.appendingPathComponent("Media/Books/B/two.png"))
        let destination = libraries.exports.appendingPathComponent("B.lamp")
        #expect(
            await LampExportWithMedia.export(module, from: library, to: destination, locale: Self.en)
                == .exported("Exported “Pictures” with 1 media file, \(ModuleMediaFixture.one.count) bytes; 2 named files weren’t in this library.")
        )
        let installation = try await libraries.other.installReporting(from: destination)
        #expect(installation.media.files.map(\.path) == ["one.png"])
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
