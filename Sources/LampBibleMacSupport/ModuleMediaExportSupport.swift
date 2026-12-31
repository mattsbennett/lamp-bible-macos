import Foundation
import LampCore
import LampModuleKit

/// What the export sheet offers and says for a book or commentary that can
/// carry its media files (pictures and recordings) inside its `.lamp`
/// (core's `LampLibrary.exportModuleCarryingMedia`, plan step M2).
///
/// Said as "media files", as an install's report is: core counts files by
/// path and cannot tell a picture from a recording.
///
/// The export with media is offered only where core's dry run
/// (`mediaToCarry`) finds files to carry within what an import takes. A
/// throw from the dry run is read as "offer only the plain export": core
/// throws there wherever the export itself would.
///
/// Counts and sizes are written in `locale`, the user's unless a caller
/// (a test) names another.
public enum LampExportWithMedia {
    public enum Offer: Equatable, Sendable {
        /// Offer "Include media files". `size` says how many files and how
        /// large ("314 files, 57 MB"); `notes` say what won't go with them.
        case include(LampModuleMediaExport, size: String, notes: [String])
        /// Offer only the plain export, with a short reason where it helps.
        case plainOnly(reason: String?)

        /// Whether the toggle is shown, and so starts on (owner, 2026-12-03).
        public var isOffered: Bool {
            if case .include = self { true } else { false }
        }
    }

    /// Only books and commentaries carry their media (owner, D2). Other
    /// kinds are not asked about at all.
    public static func canCarryMedia(_ kind: LampModuleKind) -> Bool {
        kind == .book || kind == .commentary
    }

    /// What the sheet's dry run is keyed by: the installed book or
    /// commentary chosen, being exported as `.lamp`. Nil for anything else,
    /// a Markdown export included, which is then not counted at all: the
    /// count holds the library's actor, which a Markdown export needs.
    /// Found by Codex.
    public static func dryRunKey(installed module: LampInstalledModule?, format: LampModuleExportFormat) -> String? {
        guard format == .lamp, let module, canCarryMedia(module.kind) else { return nil }
        return "\(module.kind.rawValue):\(module.id)"
    }

    /// The offer for a module of `kind` whose dry run gave `count`.
    public static func offer(
        kind: LampModuleKind, count: Result<LampModuleMediaExport, Error>, locale: Locale = .autoupdatingCurrent
    ) -> Offer {
        guard canCarryMedia(kind) else { return .plainOnly(reason: nil) }
        switch count {
        case .failure(LampModuleMedia.ExportError.kindCarriesNoMedia):
            return .plainOnly(reason: nil)
        case .failure(LampModuleMedia.ExportError.notUTF8):
            return .plainOnly(reason: "Its text isn’t stored as UTF-8, so its media files can’t go inside it.")
        case .failure:
            return .plainOnly(reason: "Lamp couldn’t read which media files it names, so it exports without them.")
        case .success(let count) where !count.isWithinLimits:
            return .plainOnly(reason: """
                Its media files (\(size(of: count, locale: locale))) are more than Lamp takes in one module, \
                so it exports without them.
                """)
        case .success(let count) where count.files == 0:
            return .plainOnly(reason: noneIncluded(count, locale: locale))
        case .success(let count):
            var notes: [String] = []
            if count.missing > 0 {
                notes.append(count.missing == 1
                    ? "1 named file isn’t in this library and won’t be included."
                    : "\(number(count.missing, locale)) named files aren’t in this library and won’t be included.")
            }
            if count.notCarried > 0 {
                notes.append(count.notCarried == 1
                    ? "1 file here won’t be included, because an import would refuse it."
                    : "\(number(count.notCarried, locale)) files here won’t be included, because an import would refuse them.")
            }
            return .include(count, size: size(of: count, locale: locale), notes: notes)
        }
    }

    /// Why nothing goes with the module, where it names media files: those
    /// not here, and those here an import would refuse (every one over a
    /// limit, say). Nil where it names none. Found by Codex.
    private static func noneIncluded(_ count: LampModuleMediaExport, locale: Locale) -> String? {
        switch (count.missing, count.notCarried) {
        case (0, 0):
            return nil
        case (1, 0):
            return "The 1 media file it names isn’t in this library."
        case (let missing, 0):
            return "None of the \(number(missing, locale)) media files it names are in this library."
        case (0, 1):
            return "Its 1 media file here can’t be included, because an import would refuse it."
        case (0, let refused):
            return "Its \(number(refused, locale)) media files here can’t be included, because an import would refuse them."
        case (let missing, let refused):
            return """
                None of its media files can be included: \(number(missing, locale)) \
                \(missing == 1 ? "isn’t" : "aren’t") in this library, and an import would refuse \
                the \(number(refused, locale)) here.
                """
        }
    }

    /// What the sheet offers for `module`: core's dry run, on the library's
    /// actor rather than the caller's thread, read by `offer`. A kind that
    /// carries no media is not asked.
    public static func offer(
        for module: LampInstalledModule, in library: LampLibrary, locale: Locale = .autoupdatingCurrent
    ) async -> Offer {
        guard canCarryMedia(module.kind) else { return .plainOnly(reason: nil) }
        let count: Result<LampModuleMediaExport, Error>
        do {
            count = .success(try await library.mediaToCarry(moduleID: module.id))
        } catch {
            count = .failure(error)
        }
        return offer(kind: module.kind, count: count, locale: locale)
    }

    public enum Outcome: Equatable, Sendable {
        /// Written: what it carried and left out, in words.
        case exported(String)
        /// Not written: why, in words.
        case failed(String)
    }

    /// The sheet's export with media: `module` from `library` to
    /// `destination`, a `.lamp` outside the library. Core runs it off the
    /// library's actor, asking it only for the module's file and folders.
    public static func export(
        _ module: LampInstalledModule, from library: LampLibrary, to destination: URL,
        locale: Locale = .autoupdatingCurrent
    ) async -> Outcome {
        do {
            let carried = try await library.exportModuleCarryingMedia(moduleID: module.id, to: destination)
            return .exported(exported(module.name, carried, locale: locale))
        } catch {
            return .failed(failure(error, locale: locale))
        }
    }

    /// "314 files, 57 MB".
    public static func size(of count: LampModuleMediaExport, locale: Locale = .autoupdatingCurrent) -> String {
        let files = count.files == 1 ? "1 file" : "\(number(count.files, locale)) files"
        return "\(files), \(bytes(count.bytes, locale))"
    }

    /// What the sheet says once an export with media has been written, from
    /// core's own count of what it wrote, not the dry run's: a file gone
    /// meanwhile is said as not here (plan D9). Found by Codex.
    public static func exported(
        _ name: String, _ count: LampModuleMediaExport, locale: Locale = .autoupdatingCurrent
    ) -> String {
        let carried = switch count.files {
        case 0: "no media files"
        case 1: "1 media file, \(bytes(count.bytes, locale))"
        default: "\(number(count.files, locale)) media files, \(bytes(count.bytes, locale))"
        }
        var left: [String] = []
        if count.missing > 0 {
            left.append(count.missing == 1
                ? "1 named file wasn’t in this library"
                : "\(number(count.missing, locale)) named files weren’t in this library")
        }
        if count.notCarried > 0 {
            left.append(count.notCarried == 1
                ? "1 file here wasn’t included, because an import would refuse it"
                : "\(number(count.notCarried, locale)) files here weren’t included, because an import would refuse them")
        }
        return "Exported “\(name)” with \(([carried] + left).joined(separator: "; "))."
    }

    /// What the sheet says of a Markdown export.
    public static let markdownDescription = "A readable text version. Pictures and recordings aren’t included."

    /// What the sheet says of writings going out as Markdown with their
    /// pictures and recordings beside it.
    public static func markdownDescription(
        of folder: LampLibrary.MarkdownFolder, locale: Locale = .autoupdatingCurrent
    ) -> String {
        guard folder.mediaCount > 0 else { return markdownDescription }
        let files = folder.mediaCount == 1 ? "media file" : "\(number(folder.mediaCount, locale)) media files"
        let description = "A readable text version, as a folder: one Markdown file with its \(files) beside it."
        guard folder.missing > 0 else { return description }
        return description + (folder.missing == 1
            ? " 1 media file can’t be found on this Mac and will be left out."
            : " \(number(folder.missing, locale)) media files can’t be found on this Mac and will be left out.")
    }

    /// What the panel says as the person chooses where that folder goes.
    public static func markdownFolderMessage(_ folder: LampLibrary.MarkdownFolder) -> String {
        "Lamp makes a folder named “\(folder.name)” here."
    }

    /// What the sheet says once it is made, by the name it got and what went in.
    public static func exported(
        folderAt url: URL, _ folder: LampLibrary.MarkdownFolder, locale: Locale = .autoupdatingCurrent
    ) -> String {
        "Exported the folder “\(url.lastPathComponent)”." + (folder.missing == 0 ? "" : folder.missing == 1
            ? " 1 media file couldn’t be found and was left out."
            : " \(number(folder.missing, locale)) media files couldn’t be found and were left out.")
    }

    /// What the sheet says once writings have been exported and some name a
    /// picture their reader won't find, or nil where none does. The first
    /// three are named, as sync names those that wait.
    public static func exported(_ name: String, faults: [LampWritingPictureFault]) -> String? {
        guard !faults.isEmpty else { return nil }
        let more = faults.count - 3
        return (["Exported “\(name)”."] + faults.prefix(3).map(\.leftOut)
            + (more > 0 ? [more == 1 ? "1 more writing is missing a picture." : "\(more) more writings are missing pictures."] : []))
            .joined(separator: "\n")
    }

    /// What to say when an export with media fails. Core writes to a
    /// scratch copy and moves it into place only once it has read it back,
    /// so a failure leaves the chosen place as it was. Errors this export
    /// adds are put in plain words; any other says what core says.
    public static func failure(_ error: Error, locale: Locale = .autoupdatingCurrent) -> String {
        switch error {
        case LampModuleMedia.ExportError.kindCarriesNoMedia:
            return "Only books and commentaries can be exported with their media files. Export it without them."
        case LampModuleMedia.ExportError.moreThanLampTakes(let count):
            return """
                Its media files (\(size(of: count, locale: locale))) are more than Lamp takes in one module. \
                Export it without them.
                """
        case LampModuleMedia.ExportError.changedWhileRead(let path):
            return "“\(path)” changed while it was being read. Try the export again."
        case LampModuleMedia.ExportError.notVerified:
            return "The exported module didn’t read back as it was written, so it wasn’t saved. Try the export again."
        case LampModuleMedia.ExportError.notUTF8:
            return "Its text isn’t stored as UTF-8, so its media files can’t go inside it. Export it without them."
        case LampLibraryError.invalidFileExtension:
            return "A module exported with its media files has to be saved as a .lamp file."
        case LampLibraryError.moduleTooLarge:
            return "With its media files it would be larger than Lamp takes in one module. Export it without them."
        default:
            return error.localizedDescription
        }
    }

    private static func number(_ value: Int, _ locale: Locale) -> String {
        value.formatted(.number.locale(locale))
    }

    private static func bytes(_ value: Int64, _ locale: Locale) -> String {
        value.formatted(.byteCount(style: .file).locale(locale))
    }

    /// The sheet's state for an export with media, apart from the SwiftUI
    /// view so a test can drive it.
    ///
    /// The export running is held apart from the live selection: a library
    /// refresh can change the choices, or remove the module, while a long
    /// export runs, and the sheet must stay busy, keep Cancel off, and say
    /// what the export did when it ends. Found by Codex.
    public struct SheetState: Equatable, Sendable {
        public enum Export: Equatable, Sendable {
            case plain
            case withMedia
        }

        /// The dry run's answer for `offerKey`. Nil while it counts.
        public private(set) var offer: Offer?
        /// The `dryRunKey` the offer is, or will be, for. Nil when no
        /// dry run applies.
        public private(set) var offerKey: String?
        public var includeMedia = false
        /// The export running now, whatever is chosen meanwhile.
        public private(set) var running: Export?
        /// What an export with media carried, once it has, or what a plain
        /// one left out.
        public private(set) var exported: String?
        /// Why an export with media failed.
        public private(set) var failed: String?

        public init() {}

        /// A new selection, keyed by `dryRunKey`: its dry run starts, or
        /// none applies. An export running is untouched.
        public mutating func select(_ key: String?) {
            offerKey = key
            offer = nil
            includeMedia = false
        }

        /// The dry run's answer for `key`, kept only if `key` is still the
        /// selection. An offer starts the toggle on (owner, 2026-12-03).
        public mutating func answer(_ offer: Offer, for key: String) {
            guard key == offerKey else { return }
            self.offer = offer
            includeMedia = offer.isOffered
        }

        /// Whether Export, pressed now, carries media.
        public var exportsMedia: Bool {
            offerKey != nil && includeMedia && offer?.isOffered == true
        }

        /// The sheet is busy with an export with media: the busy line shows,
        /// and Cancel and dismissal are off, until it ends.
        public var isBusyWithMedia: Bool { running == .withMedia }

        public var isExporting: Bool { running != nil }

        public mutating func start(_ export: Export) {
            running = export
            failed = nil
        }

        /// A plain export ended, with nothing to say or by its own alert.
        public mutating func endPlain() {
            if running == .plain { running = nil }
        }

        /// An export ended, with something to say.
        public mutating func end(_ outcome: Outcome) {
            running = nil
            switch outcome {
            case .exported(let words): exported = words
            case .failed(let words): failed = words
            }
        }

        /// The failure has been shown.
        public mutating func dismissFailure() {
            failed = nil
        }
    }
}
