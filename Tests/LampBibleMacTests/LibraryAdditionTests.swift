import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// Which door a chosen file goes through, and what the window says afterwards.
///
/// Both of these were real: a `.lamp` chosen in the Bible importer was told it
/// "isn't a Bible format Lamp can import" — about a module Lamp wrote — and an
/// install that worked said nothing at all.
struct LibraryAdditionTests {
    private func url(_ name: String) -> URL {
        URL(fileURLWithPath: "/tmp/\(name)")
    }

    private func module(
        _ name: String,
        kind: LampModuleKind = .translation,
        id: String? = nil
    ) -> LampInstalledModule {
        LampInstalledModule(id: id ?? name.lowercased(), kind: kind, name: name)
    }

    // MARK: - Which door

    @Test func amoduleIsInstalledWhicheverPaneChoseIt() {
        #expect(LampLibraryAddition.isModule(url("nasb.lamp")))
        #expect(LampLibraryAddition.isModule(url("NASB.LAMP")), "the extension is the file's, not a spelling")
        #expect(LampLibraryAddition.isModule(url("nasb.usfm")) == false)
    }

    /// The finding: a `.lamp` offered to the Bible importer. It is a Bible —
    /// one already converted — so it is installed rather than refused.
    @Test func afinishedModuleGoesToTheInstaller() {
        #expect(
            LampLibraryAddition.route([url("nasb.lamp")])
                == .installModules(lamp: [url("nasb.lamp")], others: [])
        )
    }

    /// And the other way: a Bible in another format, chosen where a module was
    /// expected, is read instead of being turned away over its extension.
    @Test func abibleInAnotherFormatGoesToTheReader() {
        #expect(LampLibraryAddition.route([url("nasb.usfm")]) == .readBible(url("nasb.usfm")))
        #expect(
            LampLibraryAddition.route([url("SwordModule")]) == .readBible(url("SwordModule")),
            "a folder of books has no extension at all"
        )
    }

    /// A mixed choice installs the modules. The rest are not silently
    /// dropped — the install names them.
    @Test func modulesChosenBesideSomethingElseAreStillInstalled() {
        #expect(
            LampLibraryAddition.route([url("plan.lamp"), url("nasb.usfm")])
                == .installModules(lamp: [url("plan.lamp")], others: [url("nasb.usfm")])
        )
    }

    /// The Bible reader takes one source at a time, so several files with no
    /// module among them is a choice that cannot be carried out.
    @Test func severalFilesWithNoModuleAmongThemCannotBeActedOn() {
        #expect(LampLibraryAddition.route([url("a.usfm"), url("b.usfm")]) == .unusable)
        #expect(LampLibraryAddition.route([]) == .unusable)
    }

    // MARK: - What it says afterwards

    @Test func onemoduleIsNamedWithWhatItIs() {
        #expect(
            LampLibraryAddition.installSummary([module("The Bible Companion", kind: .plan)])
                == "Installed “The Bible Companion”, a reading plan."
        )
    }

    @Test func severalModulesAreCounted() {
        let summary = LampLibraryAddition.installSummary([
            module("Berean Standard Bible"),
            module("Easton's Bible Dictionary", kind: .dictionary),
            module("The Bible Companion", kind: .plan),
        ])

        #expect(
            summary == """
            Installed 3 modules: “Berean Standard Bible”, “Easton's Bible Dictionary” \
            and “The Bible Companion”.
            """
        )
    }

    /// A file that came along and was not a module is accounted for, so
    /// nothing a user chose disappears without a word.
    @Test func whatWasNotAModuleIsAccountedFor() {
        let summary = LampLibraryAddition.installSummary(
            [module("The Bible Companion", kind: .plan)],
            notModules: [url("nasb.usfm")]
        )

        #expect(summary?.contains("“nasb.usfm” isn’t a Lamp module") == true)
        #expect(summary?.hasPrefix("Installed “The Bible Companion”") == true)
    }

    /// Nothing installed is nothing to celebrate: the error says what went
    /// wrong, and a confirmation beside it would contradict it.
    @Test func nothingInstalledSaysNothing() {
        #expect(LampLibraryAddition.installSummary([]) == nil)
        #expect(LampLibraryAddition.installSummary([], notModules: [url("nasb.usfm")]) == nil)
    }

    /// The interface calls a devotional module a writing, as everywhere else
    /// in the app.
    @Test func awritingIsCalledAWriting() {
        #expect(LampModuleKind.devotional.additionDescription == "a writing")
    }

    // MARK: - The pictures a module carried

    private func tally(
        added: Int = 0, alreadyHere: Int = 0, keptOther: Int = 0,
        inTheWay: Int = 0, noPlace: Int = 0, skippedForKind: Int = 0
    ) -> LampLibraryAddition.MediaTally {
        var tally = LampLibraryAddition.MediaTally()
        tally.added = added
        tally.alreadyHere = alreadyHere
        tally.keptOther = keptOther
        tally.inTheWay = inTheWay
        tally.noPlace = noPlace
        tally.skippedForKind = skippedForKind
        return tally
    }

    /// Counted as media files: a report names each by its path, which
    /// cannot tell a picture from a recording.
    @Test func mediaFilesAddedAreCounted() {
        #expect(
            LampLibraryAddition.installSummary([module("ESV Study Bible", kind: .book)], media: tally(added: 314))
                == "Installed “ESV Study Bible”, a book. 314 media files added."
        )
        #expect(
            LampLibraryAddition.installSummary([module("ESV Study Bible", kind: .book)], media: tally(added: 1))
                == "Installed “ESV Study Bible”, a book. 1 media file added."
        )
    }

    /// A different picture of the same name already here is kept (owner,
    /// D6), and said, beside the ones that went in.
    @Test func apictureKeptAsItWasIsSaid() {
        let summary = LampLibraryAddition.installSummary(
            [module("ESV Study Bible", kind: .book)], media: tally(added: 312, keptOther: 2)
        )

        #expect(summary == """
            Installed “ESV Study Bible”, a book. 312 media files added. 2 media files kept as they were \
            (a different file with the same name was already here).
            """)
    }

    /// Pictures carried by a kind this version places none for: the text
    /// installs, and the pictures are said to be skipped.
    @Test func picturesOnAnotherKindAreSaidToBeSkipped() {
        let summary = LampLibraryAddition.installSummary(
            [module("My Notes", kind: .notes)], media: tally(skippedForKind: 3)
        )

        #expect(summary == """
            Installed “My Notes”, a collection of notes. 3 media files skipped: this kind of module \
            doesn’t carry media files in this version.
            """)
    }

    @Test func everyOtherOutcomeIsSaidInOneLineEach() {
        let summary = LampLibraryAddition.installSummary(
            [module("ESV Study Bible", kind: .book)], media: tally(alreadyHere: 1, inTheWay: 1, noPlace: 2)
        ) ?? ""

        #expect(summary.contains(" 1 media file was already here."))
        // About the files, never guessing what is in the way, nor that the
        // whole module has no folder: one nested path can be blocked while
        // the rest go in.
        #expect(summary.contains(" 1 media file couldn’t be put in place: something else is already at that path."))
        #expect(summary.contains(
            " 2 media files couldn’t be put in place: their paths aren’t one Lamp writes this module’s media to in this library."
        ))
        #expect(!summary.contains("folder"))
    }

    /// A module with no pictures inside it says what it always said.
    @Test func amoduleCarryingNoPicturesSaysNothingMore() {
        let plain = [module("Berean Standard Bible")]
        #expect(
            LampLibraryAddition.installSummary(plain, media: LampLibraryAddition.MediaTally())
                == LampLibraryAddition.installSummary(plain)
        )
        #expect(LampLibraryAddition.installSummary(plain) == "Installed “Berean Standard Bible”, a translation.")
    }

    /// The seam between core's report and the words: a real install of a
    /// book carrying two pictures, one of whose names is taken here by
    /// another picture, and of a translation carrying one. This covers
    /// `installReporting`'s report as `LibraryModel.install` counts it, not
    /// the SwiftUI view, which shows the string.
    @Test func areportFromARealInstallIsCountedAsItHappened() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-addition-media-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtures = root.appendingPathComponent("fixtures", isDirectory: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        let mine = library.rootURL.appendingPathComponent("Media/Books/B/two.png")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)

        let book = try ModuleMediaFixture.carrying(
            ModuleMediaFixture.book(id: "B", pictures: ["one.png", "two.png"], in: fixtures),
            files: [("one.png", ModuleMediaFixture.one), ("two.png", ModuleMediaFixture.two)], in: fixtures
        )
        let translation = try ModuleMediaFixture.carrying(
            ModuleMediaFixture.translation(id: "T", in: fixtures),
            files: [("one.png", ModuleMediaFixture.one)], in: fixtures
        )
        var counted = LampLibraryAddition.MediaTally()
        counted.add(.init(try await library.installReporting(from: book).media))
        counted.add(.init(try await library.installReporting(from: translation).media))

        #expect(counted == tally(added: 1, keptOther: 1, skippedForKind: 1))
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
    }

    // MARK: - A shared writing

    @Test func aSharedWritingIsNamedWithItsMedia() {
        typealias A = LampLibraryAddition
        #expect(A.sharedWritingAdded("Dawn", mediaFiles: 0) == "Added “Dawn” to My Writing.")
        #expect(A.sharedWritingAdded("Dawn", mediaFiles: 1) == "Added “Dawn” to My Writing. 1 media file added.")
        #expect(A.sharedWritingAdded("", mediaFiles: 3) == "Added “Untitled” to My Writing. 3 media files added.")
    }

    @Test func aSharedWritingSaysWhatItLacksAndThatItIsACopy() {
        typealias A = LampLibraryAddition
        let copy = "You already have this writing, so this one was added as a copy. Yours wasn’t changed."
        #expect(A.sharedWritingNote(mediaLeftOut: 0, alreadyHere: false) == nil)
        #expect(A.sharedWritingNote(mediaLeftOut: 1, alreadyHere: false)
            == "1 of its media files couldn’t be used, so it shows without it.")
        #expect(A.sharedWritingNote(mediaLeftOut: 2, alreadyHere: false)
            == "2 of its media files couldn’t be used, so it shows without them.")
        #expect(A.sharedWritingNote(mediaLeftOut: 0, alreadyHere: true) == copy)
        #expect(A.sharedWritingNote(mediaLeftOut: 2, alreadyHere: true)
            == "2 of its media files couldn’t be used, so it shows without them. " + copy)
    }

    @Test(arguments: [
        (LampWritingShareFile.ReadError.tooLarge as Error, "“Dawn” has more media than one file can hold, so it was not exported."),
        (LampWritingShareFile.WriteError.changed, "“Dawn” changed as it was being exported, so it was not exported. Try again."),
        (LampWritingShareFile.WriteError.taken,
         "Something else is now named “Dawn.lamp” where “Dawn” was going, so it was not exported. Try again."),
    ])
    func aWritingNotExportedSaysWhy(error: Error, words: String) {
        #expect(LampLibraryAddition.sharedWritingExportFailure(error, title: "Dawn", file: "Dawn.lamp") == words)
    }

    @Test func anExportSaysWhatItWillLackAndThatItIsLarge() {
        func caution(_ missing: Int, _ bytes: Int64, title: String = "Dawn") -> String? {
            LampLibraryAddition.sharedWritingCaution(
                title, missing: missing, mediaBytes: bytes, locale: Locale(identifier: "en_US"))
        }
        #expect(caution(0, 250_000_000) == nil)
        #expect(caution(1, 0) == "“Dawn” names 1 picture or recording that isn’t on this Mac. The file will go without it.")
        let missing = "“Dawn” names 2 pictures or recordings that aren’t on this Mac. The file will go without them."
        #expect(caution(2, 0) == missing)
        let large = "“Dawn” has 412 MB of media files. An iPhone may not be able to open a file this large."
        #expect(caution(0, 412_000_000) == large)
        #expect(caution(2, 412_000_000) == missing + " " + large)
        #expect(caution(1, 0, title: "")?.hasPrefix("“Untitled” names") == true)
    }

    @Test func sharingAsMarkdownSaysWhatStays() {
        #expect(LampLibraryAddition.markdownShareCaution("Dawn", canExport: true)
            == "Markdown carries “Dawn” without its pictures and recordings. Export… sends those too.")
        #expect(LampLibraryAddition.markdownShareCaution("", canExport: false)
            == "Markdown carries “Untitled” without its pictures and recordings.")
        #expect(LampExportWithMedia.markdownDescription
            == "A readable text version. Pictures and recordings aren’t included.")
    }

    @Test func writingsAndModulesAddedTogetherAreBothSaid() {
        #expect(
            LampLibraryAddition.installSummary(
                [module("The Bible Companion", kind: .plan)], media: tally(added: 1),
                writings: ["Added “Dawn” to My Writing."], notModules: [url("nasb.usfm")]
            )?.hasPrefix("""
                Added “Dawn” to My Writing. Installed “The Bible Companion”, a reading plan. 1 media file added. \
                “nasb.usfm” isn’t a Lamp module
                """) == true
        )
        #expect(LampLibraryAddition.installSummary([], writings: ["Added “Dawn” to My Writing."])
            == "Added “Dawn” to My Writing.")
    }

    @Test(arguments: [
        (LampWritingShareFile.ReadError.notAWriting, "isn’t a Lamp module or a shared writing"),
        (.damaged, "is damaged and can’t be opened"), (.tooLarge, "is too large for Lamp to open"),
    ])
    func aFileThatIsNoWritingSaysNothingChanged(error: LampWritingShareFile.ReadError, problem: String) {
        #expect(LampLibraryAddition.installFailure(error, file: url("Dawn.lamp"))
            == "“Dawn.lamp” \(problem). This file changed nothing in your library.")
    }

    // MARK: - When it fails

    @Test func thenewRefusalsAreSaidInWords() {
        let file = url("ESVSB.lamp")
        #expect(
            LampLibraryAddition.installFailure(LampLibraryError.invalidModuleMedia("a path is not UTF-8 text"), file: file)
                == "“ESVSB.lamp” wasn’t added: the media files inside it can’t be taken in (a path is not UTF-8 text). This file changed nothing in your library."
        )
        #expect(
            LampLibraryAddition.installFailure(LampLibraryError.moduleTooLarge, file: file)
                == "“ESVSB.lamp” wasn’t added: it unpacks to more than Lamp can take in."
        )
        #expect(
            LampLibraryAddition.installFailure(LampLibraryError.insufficientSpace, file: file)
                == "“ESVSB.lamp” wasn’t added: this Mac doesn’t have enough free space for it. Free some space, then add it again."
        )
    }

    /// Any other error may come after some writes (the database in, the
    /// module file not), so it says only that installing couldn't finish,
    /// naming the file, with core's sentence: never that nothing was added.
    @Test func otherErrorsSayTheInstallCouldNotFinish() {
        let error = LampLibraryError.decompressionFailed
        #expect(
            LampLibraryAddition.installFailure(error, file: url("nasb.lamp"))
                == "Installing “nasb.lamp” couldn’t finish. \(error.localizedDescription)"
        )
    }
}
