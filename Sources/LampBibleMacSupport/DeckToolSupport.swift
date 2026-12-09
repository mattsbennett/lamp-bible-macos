import Foundation
import LampCore
import LampPresentationUI

/// Checking, deriving and drawing a deck, for callers that have the deck's text
/// rather than a folder to put it in.
///
/// The `build-lamp-deck` skill reached these three things through a shell: a
/// `python3` validator, and the helper's own `--build-deck` and
/// `--render-deck`. Two problems with that. An app like Claude Desktop has no
/// shell and no working folder, so the skill simply could not run there. And
/// macOS does not ship `python3` unless the developer tools are installed, so
/// the validation step was already failing on a plain Mac — inside Lamp's own
/// workspace, where the skill was supposed to work.
///
/// So the deck is passed as text and the answer comes back as values. The file
/// variants stay for the command line, which does have a folder, and both go
/// through the same code so a tool and a flag cannot disagree. A session in a
/// writing's workspace may name the deck's file instead, which `deckFile`
/// reads from inside the workspace alone and hands on as text (record 0102).
public enum LampDeckTools {
    public enum ToolError: Error, LocalizedError, Equatable {
        case undecodableDeck(String)
        case noSuchSlide(Int, Int)

        public var errorDescription: String? {
            switch self {
            case .undecodableDeck(let detail):
                "The deck is not readable as a Lamp deck: \(detail)"
            case .noSuchSlide(let number, let count):
                "There is no slide \(number): the deck has \(count), numbered from 1."
            }
        }
    }

    // MARK: - A deck file in the workspace

    /// Why a deck file named by its path in the workspace was not read
    /// (record 0102).
    public enum DeckFileRefusal: Error, LocalizedError, Equatable {
        /// Not a plain file reached from the workspace by plain folder
        /// steps: missing, outside it, through or at a link, or a folder,
        /// pipe or device.
        case notReachable(String)
        /// A file with another name too, which may be outside the workspace.
        case hardLink(String, links: Int)
        case tooLarge(String, bytes: Int64)
        case unreadable(String)
        /// Its name led to another file, or to none, by the time it was
        /// checked: removed or replaced while it was being opened.
        case changed(String)

        public var errorDescription: String? {
            switch self {
            case .notReachable(let path):
                "There is no deck file at ‘\(path)’ in this workspace. Lamp reads a plain file there, by a path relative "
                    + "to the workspace with no ‘..’, and follows no link on the way to it."
            case let .hardLink(path, links):
                "‘\(path)’ is a hard link, one of \(links) names for one file, and Lamp reads a deck only from a file "
                    + "with one name, since another may be outside the workspace. Write the deck to a file of its own."
            case let .tooLarge(path, bytes):
                "‘\(path)’ is \(ByteCountFormatter().string(fromByteCount: bytes)), over the "
                    + "\(ByteCountFormatter().string(fromByteCount: Int64(LampDeckTools.largestDeckFile))) "
                    + "Lamp reads as a deck."
            case .unreadable(let path):
                "‘\(path)’ could not be read."
            case .changed(let path):
                "‘\(path)’ was removed or replaced while Lamp opened it, so Lamp read nothing. Try again once "
                    + "it is written."
            }
        }
    }

    /// The most a deck file read from the workspace may hold: far past any
    /// deck (the largest made so far is about 100 KB), short of what would
    /// fill the helper's memory.
    public static let largestDeckFile = 16 * 1_024 * 1_024

    /// Run, for tests, between opening a deck file and looking at its name
    /// again: where a name can be removed or replaced under the open.
    @TaskLocal static var afterOpeningADeckFile: (@Sendable () -> Void)?

    /// The bytes of the deck file at `relativePath` in `workspace`, for the
    /// deck tools to take in place of the deck's text (record 0102).
    ///
    /// Reached as `LampWorkspaceFiles` reaches any file there: the workspace
    /// itself opened as a folder that is not a link, then a folder at a time,
    /// no step a link, the file itself not a link and plain. It is then
    /// refused if it has more than one name, since a hard link can make a
    /// file outside the workspace look like one in it; and its name is looked
    /// at again in the folder held open, without following it, to be this
    /// very file with this one name, since a second name removed, or the name
    /// replaced, between the open and the check would leave the descriptor
    /// one name, and that name outside (Codex, round 1 on 0102). It is read
    /// through the descriptor checked.
    public static func deckFile(_ relativePath: String, in workspace: URL) throws -> Data {
        let root = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw DeckFileRefusal.notReachable(relativePath) }
        defer { close(root) }
        let file: Int32
        let status: stat
        do {
            (file, status) = try LampWorkspaceFiles.openSoleFile(relativePath, in: root, afterOpening: afterOpeningADeckFile)
        } catch {
            switch error {
            case .notReachable: throw DeckFileRefusal.notReachable(relativePath)
            case .unreadable: throw DeckFileRefusal.unreadable(relativePath)
            case .changed: throw DeckFileRefusal.changed(relativePath)
            case .hardLink(let links): throw DeckFileRefusal.hardLink(relativePath, links: links)
            }
        }
        defer { close(file) }
        guard status.st_size <= Int64(largestDeckFile) else {
            throw DeckFileRefusal.tooLarge(relativePath, bytes: Int64(status.st_size))
        }
        // Read to its end, not to the size seen, but never past the limit:
        // a file still being written is read as far as it goes.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw DeckFileRefusal.unreadable(relativePath) }
            data.append(contentsOf: buffer[0..<count])
            guard data.count <= largestDeckFile else {
                throw DeckFileRefusal.tooLarge(relativePath, bytes: Int64(data.count))
            }
        }
        return data
    }

    // MARK: - Validate

    public struct ValidationReport: Codable, Sendable {
        public var valid: Bool
        public var errorCount: Int
        public var warningCount: Int
        public var issues: [LampPresentationDeckIssue]
        public var deckTitle: String?
        public var slideCount: Int?
    }

    /// Checks a deck against the same rules Lamp applies when it imports one.
    ///
    /// Core's Swift validator, not the skill's `validate_deck.py`. The two are
    /// held to each other by `DeckValidatorAgreementTests`, so this says what
    /// the script says — it just does not need Python to say it.
    ///
    /// A deck too malformed to decode is a report, not a thrown error: "this
    /// is not a deck" is the most useful validation result there is, and an
    /// agent can act on it.
    ///
    /// Two things to know about that case, since it is the one place this and
    /// the script differ. A decoding failure stops at the *first* missing or
    /// wrong field, so a deck short of three required keys is told about one
    /// of them and has to come back; the script walks the whole deck and lists
    /// all three. And these messages are outside `DeckValidatorAgreementTests`,
    /// which compares the two validators on decks that decode — so nothing
    /// holds their wording to the script's, and it could not: `keyNotFound`
    /// knows the key is absent but not what belonged there, which is why the
    /// script can say "expected a string" and this cannot.
    /// With `workspace`, the files the deck names are looked for beside it
    /// there, in `folder`, the deck file's folder (`""`, the top, for a deck
    /// given as its text), reached as `LampWorkspaceFiles` reaches a file.
    public static func validate(deckJSON: Data, workspace: URL? = nil, folder: String = "") -> ValidationReport {
        let deck: LampPresentationDeck
        do {
            deck = try LampPresentationDeckStore.decodeUnvalidated(deckJSON)
        } catch {
            return ValidationReport(
                valid: false,
                errorCount: 1,
                warningCount: 0,
                issues: [decodingIssue(error)],
                deckTitle: nil,
                slideCount: nil
            )
        }
        let deckFolder = folder
        let issues = workspace.map { folder in
            // A video's size and codec, read from its boxes as the skill's
            // validator reads them, for the warnings that point to
            // prepare_video.
            LampPresentationDeckValidator.validate(
                deck,
                assetExists: { LampWorkspaceFiles.exists(LampWorkspaceFiles.path($0, besideDeckIn: deckFolder), in: folder) },
                // From the very file the workspace's walk opened, following
                // no link.
                videoFacts: { path in
                    let root = LampWorkspaceFiles.openRoot(folder)
                    guard root >= 0 else { return nil }
                    defer { close(root) }
                    guard let file = try? LampWorkspaceFiles.openPlainFile(
                        LampWorkspaceFiles.path(path, besideDeckIn: deckFolder), in: root
                    ) else { return nil }
                    return LampPresentationVideoFacts.read(from: FileHandle(fileDescriptor: file, closeOnDealloc: true))
                }
            )
        } ?? LampPresentationDeckValidator.validate(deck)
        let errors = issues.filter { $0.severity == .error }
        return ValidationReport(
            valid: errors.isEmpty,
            errorCount: errors.count,
            warningCount: issues.count - errors.count,
            issues: issues,
            deckTitle: deck.title,
            slideCount: deck.slides.count
        )
    }

    /// A decoding failure said in terms of the deck, with the field it is at.
    ///
    /// A deck being written by hand is missing a key far more often than it is
    /// malformed, and the deck format requires several a writer would take for
    /// optional — `speakerNotes` on a slide, for one. "This is not a Lamp
    /// deck" is true of such a file and no use at all: it is one key from
    /// being a deck, and the agent cannot see which. The validator this
    /// replaces named the field, so this does too.
    private static func decodingIssue(_ error: Error) -> LampPresentationDeckIssue {
        func path(_ keys: [CodingKey]) -> String {
            keys.reduce(into: "") { result, key in
                if let index = key.intValue {
                    result += "[\(index)]"
                } else {
                    result += result.isEmpty ? key.stringValue : ".\(key.stringValue)"
                }
            }
        }

        switch error as? DecodingError {
        case .keyNotFound(let key, let context):
            let location = path(context.codingPath + [key])
            return LampPresentationDeckIssue(
                severity: .error,
                path: location,
                message: "Required field '\(location)' is missing."
            )
        case .typeMismatch(let type, let context):
            return LampPresentationDeckIssue(
                severity: .error,
                path: path(context.codingPath),
                message: "Expected \(type) here. \(context.debugDescription)"
            )
        case .valueNotFound(let type, let context):
            return LampPresentationDeckIssue(
                severity: .error,
                path: path(context.codingPath),
                message: "Expected \(type) here, and found null."
            )
        case .dataCorrupted(let context):
            let location = path(context.codingPath)
            return LampPresentationDeckIssue(
                severity: .error,
                path: location,
                message: location.isEmpty
                    ? "The deck is not valid JSON. \(context.debugDescription)"
                    : "Unreadable value. \(context.debugDescription)"
            )
        default:
            return LampPresentationDeckIssue(
                severity: .error,
                path: "",
                message: "The file is not a Lamp deck, or its JSON is malformed."
            )
        }
    }

    // MARK: - Build

    public struct BuildResult: Sendable {
        /// `LampDeckBuild.Report`, encoded, as `--build-deck` prints it.
        public var reportJSON: Data
        /// The deck with its notes and identifiers filled in.
        public var deckJSON: Data
        /// False when a slide's notes anchor is no longer in the manuscript.
        public var resolved: Bool
    }

    /// Derives what a deck can derive — speaker notes from the manuscript, and
    /// identifiers for anything new — and hands back both the report and the
    /// deck.
    ///
    /// Both, because a caller with no folder cannot read the deck back off
    /// disk afterwards the way the command line does.
    public static func build(
        deckJSON: Data,
        manuscript: String?,
        charts: LampDeckChartWorker? = nil
    ) async throws -> BuildResult {
        try await inScratchDirectory { scratch in
            let deckURL = scratch.appendingPathComponent("presentation.lampdeck")
            try deckJSON.write(to: deckURL)
            let manuscriptURL = try manuscript.map { text -> URL in
                let url = scratch.appendingPathComponent("draft.md")
                try Data(text.utf8).write(to: url)
                return url
            }
            let report = try await LampDeckBuild.build(
                deckURL: deckURL, manuscriptURL: manuscriptURL, charts: charts
            )
            return BuildResult(
                reportJSON: try encoded(report),
                // `build` writes the derived deck back over its input.
                deckJSON: try Data(contentsOf: deckURL),
                resolved: report.resolved
            )
        }
    }

    /// The command line's own path: the deck is already a file, and is
    /// rewritten in place.
    public static func buildFile(
        deckURL: URL,
        manuscriptURL: URL?,
        charts: LampDeckChartWorker? = nil
    ) async throws -> (json: Data, resolved: Bool) {
        let report = try await LampDeckBuild.build(
            deckURL: deckURL, manuscriptURL: manuscriptURL, charts: charts
        )
        return (try encoded(report), report.resolved)
    }

    // MARK: - Render

    public struct SlideImage: Sendable {
        public var slideNumber: Int
        public var title: String
        public var pngData: Data
    }

    public struct RenderResult: Sendable {
        /// `LampDeckPreview.Report`, encoded, as `--render-deck` prints it.
        public var reportJSON: Data
        public var images: [SlideImage]
        /// Slides the report says were drawn whose picture could not be read
        /// back. Carried rather than dropped: a caller comparing the report's
        /// `renderedCount` against the pictures it was given needs to be told
        /// which ones are missing, not left to count.
        public var unreadable: [Int]
    }

    /// `deckJSON` with every slide's composition and every block's frame
    /// taken out, and nothing else changed, so its slides draw by their
    /// layouts as an app that knows no composition draws them (record 0058);
    /// and every slide's own theme and the theme's type, which such an app
    /// doesn't know either (records 0065, 0066), nor a slide's design
    /// (record 0127).
    /// Edited as JSON rather than decoded, which would drop what this build
    /// doesn't read either. JSON that isn't a deck's is left for the
    /// renderer to refuse; JSON this can't edit but the renderer might still
    /// read is refused here, since drawing it composed would answer a plain
    /// drawing with the wrong picture.
    nonisolated static func withoutComposition(_ deckJSON: Data) throws -> Data {
        guard let parsed = try? JSONSerialization.jsonObject(with: deckJSON) else {
            throw PlainDrawingError.unreadable
        }
        guard var deck = parsed as? [String: Any], let slides = deck["slides"] as? [Any] else { return deckJSON }
        if var theme = deck["theme"] as? [String: Any] {
            theme.removeValue(forKey: "type")
            deck["theme"] = theme
        }
        deck["slides"] = slides.map { value -> Any in
            guard var slide = value as? [String: Any] else { return value }
            slide.removeValue(forKey: "composition")
            slide.removeValue(forKey: "theme")
            // Nor its design, which a shipped phone ignores, drawing the
            // background block written for it, if any (record 0127).
            slide.removeValue(forKey: "design")
            if let blocks = slide["blocks"] as? [Any] {
                slide["blocks"] = blocks.map { value -> Any in
                    guard var block = value as? [String: Any] else { return value }
                    block.removeValue(forKey: "frame")
                    return block
                }
            }
            return slide
        }
        guard let edited = try? JSONSerialization.data(withJSONObject: deck) else { throw PlainDrawingError.unreadable }
        return edited
    }

    /// Why a deck could not be drawn by its layouts alone.
    public enum PlainDrawingError: LocalizedError, Equatable {
        case unreadable

        public var errorDescription: String? {
            "The deck couldn't be read to draw it by its layouts, so it wasn't drawn. Check that its JSON "
                + "holds only ordinary numbers and strings."
        }
    }

    /// Draws the deck and hands back the pictures themselves.
    ///
    /// A report cannot show a layout, which is the whole reason this step
    /// exists: every layout fault found in Lamp's own decks was invisible to
    /// the validator and obvious in a picture. An app that can display an
    /// image gets to see them without a folder to write them into.
    @MainActor
    ///
    /// With `workspace`, the deck is drawn as if it stood there, in `folder`,
    /// its file's folder (`""`, the top, for a deck given as its text): the
    /// files it names are brought from beside it there first
    /// (`LampWorkspaceFiles.bringIn`). Without, it is drawn alone, and every
    /// file it names reads as missing.
    ///
    /// Quotations are checked against `scripture`, the agent's library, and
    /// not at all without one.
    public static func render(
        deckJSON: Data,
        manuscript: String?,
        libraryRoot: URL?,
        scripture: LampAgentLibrary? = nil,
        slideNumbers: [Int]?,
        width: Double,
        workspace: URL? = nil,
        folder: String = "",
        plain: Bool = false,
        designSession: (() async throws -> LampDesignRenderer)? = nil
    ) async throws -> RenderResult {
        let deckJSON = plain ? try Self.withoutComposition(deckJSON) : deckJSON
        return try await inScratchDirectory { scratch in
            // The deck and the files it names in a folder of their own, so a
            // file the deck names cannot meet the pictures drawn beside it.
            let deckFolder = scratch.appendingPathComponent("deck", isDirectory: true)
            try FileManager.default.createDirectory(at: deckFolder, withIntermediateDirectories: true)
            let deckURL = deckFolder.appendingPathComponent("presentation.lampdeck")
            try deckJSON.write(to: deckURL)
            if let workspace, let deck = try? LampPresentationDeckStore.decodeUnvalidated(deckJSON) {
                let named = LampWorkspaceFiles.paths(in: deck)
                LampWorkspaceFiles.bringIn(
                    pictures: named.pictures, movies: named.movies, from: workspace, besideDeckIn: folder, into: deckFolder
                )
            }
            let manuscriptURL = try manuscript.map { text -> URL in
                let url = scratch.appendingPathComponent("draft.md")
                try Data(text.utf8).write(to: url)
                return url
            }
            let output = scratch.appendingPathComponent("preview", isDirectory: true)
            var report = try await LampDeckPreview.render(
                deckURL: deckURL,
                outputDirectory: output,
                overviewURL: nil,
                libraryRoot: libraryRoot,
                scripture: scripture,
                manuscriptURL: manuscriptURL,
                slideNumbers: slideNumbers,
                width: width
            )
            // A design whose page now draws another still than the one
            // stored is said to be stale (core record 0130): a workspace
            // page's in its workspace, a kit page's anywhere (0135). A plain
            // drawing's deck has none, `withoutComposition` having taken
            // them out.
            if let designSession,
               let deck = try? LampPresentationDeckStore.decodeUnvalidated(deckJSON) {
                let stale = try await LampDesignTool.staleNotes(
                    in: deck, numbers: report.slides.map(\.index), workspace: workspace, folder: folder,
                    session: designSession
                )
                for index in report.slides.indices {
                    guard let note = stale[report.slides[index].index] else { continue }
                    report.slides[index].notes.append(note)
                }
                report.slidesWithProblems = report.slides.filter { !$0.notes.isEmpty }.map(\.index)
            }
            var images: [SlideImage] = []
            var unreadable: [Int] = []
            for slide in report.slides {
                // The report names each picture by its full path, so it is
                // used as one. Joining it to the output directory produced a
                // path that could not exist, and every read failed quietly.
                let url = slide.file.hasPrefix("/")
                    ? URL(fileURLWithPath: slide.file)
                    : output.appendingPathComponent(slide.file)
                guard let data = try? Data(contentsOf: url) else {
                    unreadable.append(slide.index)
                    continue
                }
                images.append(SlideImage(
                    slideNumber: slide.index,
                    title: slide.title,
                    pngData: data
                ))
            }
            return RenderResult(
                reportJSON: try encoded(report),
                images: images,
                unreadable: unreadable
            )
        }
    }

    /// The command line's own path: the deck is a file, and the pictures are
    /// written beside it for someone to open.
    @MainActor
    public static func renderFile(
        deckURL: URL,
        outputDirectory: URL,
        overviewURL: URL?,
        libraryRoot: URL?,
        scripture: LampAgentLibrary? = nil,
        manuscriptURL: URL?,
        slideNumbers: [Int]?,
        width: Double
    ) async throws -> Data {
        try encoded(
            try await LampDeckPreview.render(
                deckURL: deckURL,
                outputDirectory: outputDirectory,
                overviewURL: overviewURL,
                libraryRoot: libraryRoot,
                scripture: scripture,
                manuscriptURL: manuscriptURL,
                slideNumbers: slideNumbers,
                width: width
            )
        )
    }

    // MARK: - Survey

    /// Where words need no cover over a slide's picture, in each of its
    /// theme's two inks (record 0078), as `survey_backdrop` reports it.
    public struct BackdropSurveyReport: Codable, Sendable, Equatable {
        public struct Rect: Codable, Sendable, Equatable {
            public var x: Double
            public var y: Double
            public var width: Double
            public var height: Double
        }

        public struct Ink: Codable, Sendable, Equatable {
            public var ink: String
            public var scrim: String
            /// A row of cells at a time, from the top: the most cover words
            /// in this ink anywhere in the cell need, from 0 to 1.
            public var cover: [[Double]]
            /// Up to three rects of cells needing no cover, largest first.
            public var clear: [Rect]
        }

        public var slide: Int
        public var picture: String
        public var columns: Int
        public var rows: Int
        /// What moves, judged at every moment it may show; nil for a still.
        public var moving: String?
        /// Whether a video's greys are judged as the picture's tint draws
        /// them, apart from whether its range is read; nil without a video.
        public var videoTinted: Bool?
        public var inks: [Ink]
        /// The frame holding the picture or chart the slide's layout draws
        /// beside the words, where one holds it (records 0080 and 0094):
        /// word frames keep clear of it. The survey itself doesn't change.
        public var held: Held?
        /// The picture's wash, and the least that lets the slide's words go
        /// uncovered (record 0111).
        public var wash: LampWashSolve
        public var note: String

        public struct Held: Codable, Sendable, Equatable {
            public var frame: String
            /// `image` or `chart`, as the block's kind.
            public var kind: String
            /// The frame as it is stored, in fractions of the slide.
            public var rect: Rect
            public var note: String
        }
    }

    /// Surveys the picture behind slide `slideNumber` of the deck, as the
    /// canvas that draws it reads it (`LampPresentationSlideCanvas.survey()`):
    /// with `workspace`, the files it names are brought from beside it there,
    /// in `folder`, first, as `render` brings them.
    @MainActor
    public static func surveyBackdrop(
        deckJSON: Data,
        slideNumber: Int,
        libraryRoot: URL?,
        workspace: URL? = nil,
        folder: String = ""
    ) async throws -> BackdropSurveyReport {
        let deck: LampPresentationDeck
        do { deck = try LampPresentationDeckStore.decodeUnvalidated(deckJSON) } catch {
            throw ToolError.undecodableDeck(error.localizedDescription)
        }
        // Compared before anything is taken from it, so no number overflows.
        guard slideNumber >= 1, slideNumber <= deck.slides.count else {
            throw ToolError.noSuchSlide(slideNumber, deck.slides.count)
        }
        let slide = deck.slides[slideNumber - 1]
        return try await inScratchDirectory { scratch in
            let deckFolder = scratch.appendingPathComponent("deck", isDirectory: true)
            try FileManager.default.createDirectory(at: deckFolder, withIntermediateDirectories: true)
            if let workspace {
                let named = surveyedFiles(of: slide)
                LampWorkspaceFiles.bringIn(
                    pictures: named.pictures, movies: named.movies, from: workspace, besideDeckIn: folder, into: deckFolder
                )
            }
            let library = libraryRoot.map { LampPresentationDeckStore(rootURL: $0) }
            let resolve: (LampPresentationBlock) -> URL? = { block in
                guard let path = block.assetPath, LampPresentationDeckValidator.isSafeAssetPath(path) else { return nil }
                let beside = deckFolder.appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: beside.path) { return beside }
                guard let inLibrary = library?.assetURL(forAssetPath: path),
                      FileManager.default.fileExists(atPath: inLibrary.path) else { return nil }
                return inLibrary
            }
            // Read from its file as the disk has it now, as the wash solve
            // below draws it: on the main thread core takes a file as a
            // slide last read it, until it reads it again a second after the
            // next look, so a library's picture replaced since the last call
            // was surveyed as it was.
            let surveyed = try LampPresentationSlideCanvas.drawingFilesAsTheyAreNow {
                try LampPresentationSlideCanvas(slide: slide, style: .init(deck: deck), assetURL: resolve).survey()
            }
            let wash = await LampWashSolve.solve(slide: slide, deck: deck, assetURL: resolve)
            let survey = surveyed.survey
            let moving: String? = {
                let parts = [surveyed.drifts ? "a drift, judged at each step" : nil, Self.movingNote(survey)].compactMap { $0 }
                return parts.isEmpty ? nil : parts.joined(separator: "; ")
            }()
            return BackdropSurveyReport(
                slide: slideNumber,
                picture: surveyed.picture,
                columns: survey.columns,
                rows: survey.rows,
                moving: moving,
                videoTinted: survey.inks.first?.moving?.tinted,
                inks: survey.inks.map { ink in
                    .init(
                        ink: ink.ink,
                        scrim: ink.scrim,
                        cover: (0..<survey.rows).map { row in Array(ink.cover[(row * survey.columns)..<((row + 1) * survey.columns)]) },
                        clear: ink.clear.map { .init(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
                    )
                },
                held: Self.heldFrame(on: slide),
                wash: wash,
                note: """
                The slide is cut into \(survey.columns) by \(survey.rows) cells. For each ink, cover is what \
                words in it in a cell need laid behind them, from 0 to 1, a row at a time from the top; clear \
                lists rects, as fractions of the slide from its top left, where they need none at all. Put a \
                frame's words inside one ink's clear rect and give the frame that ink, then confirm with \
                render_deck. Outside clear, cover is a guide, not a bound: one cover laid across several cells \
                can need more than any of them alone, so render_deck says what a frame needs.
                """
            )
        }
    }

    /// The frame on `slide` that holds the picture or chart its layout
    /// draws beside the words, as the slide's plan places it, and what other
    /// frames keep clear of: the frame itself, which no drawn frame may
    /// overlap, an empty one included, and a rule's reach beside words, as
    /// core refuses the hold otherwise (record 0080; Codex, round 2 on item
    /// 8's step 4).
    static func heldFrame(on slide: LampPresentationSlide) -> BackdropSurveyReport.Held? {
        guard let placed = slide.composedPlan?.frames.first(where: { $0.picture != nil }),
              let held = placed.picture, let rect = placed.frame.unitRect else { return nil }
        let usual = LampPresentationFrameRule().reach
        let most = LampPresentationFrameRule(weight: LampPresentationFrameRule.weights.upperBound).reach
        func share(_ units: Double, of whole: Double) -> String { String(format: "%.3f", clearance(units, of: whole)) }
        let noun = held.kind == .chart ? "chart" : "picture"
        let plate = held.kind == .chart && slide.pictureBehind != nil
            ? " The chart stands on a solid plate filling the frame, so the survey's cover under it isn't used." : ""
        return .init(
            frame: placed.id,
            kind: held.kind.rawValue,
            rect: .init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
            note: """
            Frame '\(placed.id)' holds the slide's \(noun) beside its words, at rect: no other frame may \
            overlap it, whatever clear says there, an empty one included, or Lamp stops holding the \(noun) \
            and it isn't drawn. A frame with a rule and words keeps farther off by the rule's reach, its \
            weight and \(Int(2 * LampPresentationFrameRule.gap)) design units (\(Int(usual)) by default, \
            \(Int(most)) at the heaviest), taken on 1,200 units across and 900 down: \
            \(share(usual, of: 1_200)) of the slide across and \(share(usual, of: 900)) down by default, \
            \(share(most, of: 1_200)) and \(share(most, of: 900)) at the heaviest. Where \
            '\(placed.id)' has a rule and a caption, its own rule reaches as far into the others.\(plate)
            """
        )
    }

    /// `units` of `whole` as a fraction of the slide to keep clear by, as
    /// the survey prints it to three places: rounded up past at least half
    /// a thousandth more, so a frame placed at it is clear of the reach
    /// with room to spare, never on its edge or inside it (Codex, round 1
    /// on step 4: 38 of 900 printed 0.042, short of 0.0422 by more than
    /// a frame's tolerance, and a frame there unheld the picture).
    static func clearance(_ units: Double, of whole: Double) -> Double {
        ((units / whole * 1_000) + 0.5).rounded(.up) / 1_000
    }

    /// The files a survey of `slide` reads: every picture and movie it
    /// names, since its wash is solved by drawing it whole, a picture a
    /// frame holds among them (Codex, round 1 on item 5); no other slide's.
    static func surveyedFiles(of slide: LampPresentationSlide) -> (pictures: [String], movies: [String]) {
        LampWorkspaceFiles.paths(in: LampPresentationDeck(title: "", slides: [slide]))
    }

    /// How a survey judged a video's greys, as core reports it per ink.
    static func movingNote(_ survey: LampPresentationBackdrop.Survey) -> String? {
        let judged = survey.inks.compactMap { ink in ink.moving.map { (ink.ink, $0) } }
        guard let first = judged.first?.1 else { return nil }
        // The tint apart from the range: every grey after a tint is not
        // every grey untinted.
        let tint = first.tinted ? ", drawn in the picture's tint" : ""
        switch first.greys {
        case .everyGreyWithoutARange:
            return "a video, judged against every grey\(tint): it carries no videoRange, or its file has changed since"
        case .everyGreyTinted:
            return "a video, judged against every grey\(tint): a tint sets its videoRange aside"
        case .range(let greys):
            let cells = judged.map { "\($0.1.everyGreyCells) for \($0.0)" }.joined(separator: ", ")
            // Under a wash, what the range's colours wash to (record 0111).
            let washed = first.washedGreys.map { washed in
                " which the picture's wash takes to \(Self.rounded(washed.lowerBound)) to \(Self.rounded(washed.upperBound)),"
            } ?? ""
            return "a video, judged against the greys of its videoRange, \(greys.lowerBound) to \(greys.upperBound),\(washed) "
                + "where no cover is laid, and against every grey in the cells where cover is (\(cells)), "
                + "since a range holds only with nothing laid over the picture"
        }
    }

    /// A grey to three places, as the survey prints one.
    static func rounded(_ value: Double) -> Double { (value * 1_000).rounded() / 1_000 }

    // MARK: - Places

    /// One name looked up for a map: the place it draws, or what it could
    /// mean.
    public struct PlaceLookup: Codable, Sendable, Equatable {
        public struct Place: Codable, Sendable, Equatable {
            /// What to write on the map line.
            public var name: String
            /// What the map prints for it, without OpenBible's number.
            public var printedAs: String
            public var kind: String
            public var firstVerse: String
            /// OpenBible.info's confidence in the site, 0 to 100.
            public var confidencePercent: Int
            /// Drawn as an open ring, and the validator says so.
            public var uncertain: Bool
            public var latitude: Double
            public var longitude: Double

            init(_ place: LampMapPlace) {
                name = place.name
                printedAs = place.label
                kind = place.kind.rawValue
                firstVerse = place.firstVerse
                confidencePercent = place.confidence / 10
                uncertain = place.isUncertain
                latitude = place.latitude
                longitude = place.longitude
            }
        }

        public var query: String
        /// The place a line with this name draws; nil where it draws none.
        public var draws: Place?
        /// Where it draws none: the places it could mean, or those whose
        /// names contain it.
        public var candidates: [Place]
        public var note: String
    }

    /// Looks up names for a map slide against the places Lamp ships
    /// (OpenBible.info's Bible Geocoding Data).
    public static func findPlaces(_ names: [String]) -> [PlaceLookup] {
        names.map { name in
            switch LampMapPlaces.match(name) {
            case .place(let place):
                return PlaceLookup(
                    query: name, draws: .init(place), candidates: [],
                    note: place.isUncertain
                        ? "Draws, as an uncertain site; say so in the talk, or leave it off."
                        : "Draws."
                )
            case .ambiguous(let places):
                return PlaceLookup(
                    query: name, draws: nil, candidates: places.map(PlaceLookup.Place.init),
                    note: "Names more than one place, so it draws none; write the name of the one meant."
                )
            case .unknown:
                func folded(_ text: String) -> String {
                    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                }
                let wanted = folded(name.trimmingCharacters(in: .whitespacesAndNewlines))
                let near = wanted.isEmpty ? [] : LampMapPlaces.all.filter { place in
                    folded(place.name).contains(wanted) || place.otherNames.contains { folded($0).contains(wanted) }
                }
                return PlaceLookup(
                    query: name, draws: nil, candidates: near.prefix(12).map(PlaceLookup.Place.init),
                    note: near.isEmpty
                        ? "Not a place Lamp knows. Leave it off the map rather than guess a location."
                        : "Not a place Lamp knows; these have it in their names."
                )
            }
        }
    }

    // MARK: -

    private static func encoded<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    /// A directory of its own per call, removed afterwards however the call
    /// ends. The deck and its manuscript are the user's writing, so they do
    /// not stay in the temporary directory after the answer is given.
    static func inScratchDirectory<Result>(
        _ body: (URL) throws -> Result
    ) throws -> Result {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try body(scratch)
    }

    private static func inScratchDirectory<Result>(
        _ body: (URL) async throws -> Result
    ) async throws -> Result {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try await body(scratch)
    }
}
