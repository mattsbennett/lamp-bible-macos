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
public enum LampExportWithMedia {
    public enum Offer: Equatable, Sendable {
        /// Offer "Include media files". `size` says how many files and how
        /// large ("314 files, 57 MB"); `notes` say what won't go with them.
        case include(LampModuleMediaExport, size: String, notes: [String])
        /// Offer only the plain export, with a short reason where it helps.
        case plainOnly(reason: String?)
    }

    /// Only books and commentaries carry their media (owner, D2). Other
    /// kinds are not asked about at all.
    public static func canCarryMedia(_ kind: LampModuleKind) -> Bool {
        kind == .book || kind == .commentary
    }

    /// The offer for a module of `kind` whose dry run gave `count`.
    public static func offer(kind: LampModuleKind, count: Result<LampModuleMediaExport, Error>) -> Offer {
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
                Its media files (\(size(of: count))) are more than Lamp takes in one module, \
                so it exports without them.
                """)
        case .success(let count) where count.files == 0:
            guard count.missing > 0 else { return .plainOnly(reason: nil) }
            return .plainOnly(reason: count.missing == 1
                ? "The 1 media file it names isn’t in this library."
                : "None of the \(count.missing.formatted()) media files it names are in this library.")
        case .success(let count):
            var notes: [String] = []
            if count.missing > 0 {
                notes.append(count.missing == 1
                    ? "1 named file isn’t in this library and won’t be included."
                    : "\(count.missing.formatted()) named files aren’t in this library and won’t be included.")
            }
            if count.notCarried > 0 {
                notes.append(count.notCarried == 1
                    ? "1 file here won’t be included, because an import would refuse it."
                    : "\(count.notCarried.formatted()) files here won’t be included, because an import would refuse them.")
            }
            return .include(count, size: size(of: count), notes: notes)
        }
    }

    /// What the sheet offers for `module`: core's dry run, on the library's
    /// actor rather than the caller's thread, read by `offer`. A kind that
    /// carries no media is not asked.
    public static func offer(for module: LampInstalledModule, in library: LampLibrary) async -> Offer {
        guard canCarryMedia(module.kind) else { return .plainOnly(reason: nil) }
        let count: Result<LampModuleMediaExport, Error>
        do {
            count = .success(try await library.mediaToCarry(moduleID: module.id))
        } catch {
            count = .failure(error)
        }
        return offer(kind: module.kind, count: count)
    }

    public enum Outcome: Equatable, Sendable {
        /// Written: what it carried, in words.
        case exported(String)
        /// Not written: why, in words.
        case failed(String)
    }

    /// The sheet's export with media: `module` from `library` to
    /// `destination`, a `.lamp` outside the library. Core runs it off the
    /// library's actor, asking it only for the module's file and folders.
    public static func export(
        _ module: LampInstalledModule, from library: LampLibrary, to destination: URL
    ) async -> Outcome {
        do {
            let carried = try await library.exportModuleCarryingMedia(moduleID: module.id, to: destination)
            return .exported(exported(module.name, carried))
        } catch {
            return .failed(failure(error))
        }
    }

    /// "314 files, 57 MB".
    public static func size(of count: LampModuleMediaExport) -> String {
        let files = count.files == 1 ? "1 file" : "\(count.files.formatted()) files"
        return "\(files), \(ByteCountFormatter.string(fromByteCount: count.bytes, countStyle: .file))"
    }

    /// What the sheet says once an export with media has been written: the
    /// files carried and their bytes.
    public static func exported(_ name: String, _ count: LampModuleMediaExport) -> String {
        guard count.files > 0 else { return "Exported “\(name)” with no media files." }
        let files = count.files == 1 ? "1 media file" : "\(count.files.formatted()) media files"
        return "Exported “\(name)” with \(files), \(ByteCountFormatter.string(fromByteCount: count.bytes, countStyle: .file))."
    }

    /// What to say when an export with media fails. Core writes to a
    /// scratch copy and moves it into place only once it has read it back,
    /// so a failure leaves the chosen place as it was. Errors this export
    /// adds are put in plain words; any other says what core says.
    public static func failure(_ error: Error) -> String {
        switch error {
        case LampModuleMedia.ExportError.kindCarriesNoMedia:
            return "Only books and commentaries can be exported with their media files. Export it without them."
        case LampModuleMedia.ExportError.moreThanLampTakes(let count):
            return "Its media files (\(size(of: count))) are more than Lamp takes in one module. Export it without them."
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
}
