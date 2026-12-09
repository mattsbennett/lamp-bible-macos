import Darwin
import Foundation
import LampCore

// Limit: a source that grows, within its own limit, between the helper's
// plan and the request being written can carry a row past its total and
// still be staged. Lamp's own plan refuses that row again, and the copy at
// Import stops one byte past a file's limit and calls it too large.

/// Writing imports an agent has asked Lamp to review.
///
/// `import_writings` runs in `lamp-mcp`, a process of its own, and Lamp has
/// the library open, so the helper writes down what was asked for and Lamp
/// shows it in its review sheet. Nothing an agent asks for is imported until
/// the person chooses it there (owner decision, 2026-11-15).
///
/// The files' text, and the pictures, recordings, decks, documents and
/// sources they bring, are copied into the request when it is made — the
/// text into its JSON, the files into a folder of the same name — so the
/// agent's folder can change afterwards without changing what is reviewed.
/// In Application Support beside the descriptor, outside the library, so a
/// request is never synced as a side effect of where it was left. A
/// document or source is cloned where the volume can (APFS, the same
/// volume), so a gigabyte of sources costs no space until it is changed.
public enum LampWritingImportRequests {
    public static let directoryName = "WritingImports"

    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let markdown: String
        public let modified: Date?
        public let created: Date?
        /// The folders above the one chosen, so Lamp's plan finds writings
        /// imported before from a folder further up, as the helper's did.
        public let ancestry: [String]?
        /// Each picture or recording, by the link as written, as a path in
        /// the request's folder.
        public let attachments: [String: String]?
        public let deck: Deck?
        /// Why the file could not be read, carried so Lamp shows the same
        /// reason the helper saw.
        public let readError: String?
        /// The documents and sources the manifest names for it, each copied
        /// into the request's folder, and the entries passed over.
        public let workspace: Workspace?

        public struct Deck: Codable, Equatable, Sendable {
            public let path: String
            public let data: Data
            /// The folder in the request's folder holding its `Assets`.
            public let assets: String
        }

        public struct Workspace: Codable, Equatable, Sendable {
            public struct Entry: Codable, Equatable, Sendable {
                public let kind: LampWritingImportWorkspaceFile.Kind
                public let path: String
                public let name: String
                public let bytes: Int64
                /// Its copy, as a path in the request's folder; nil for one
                /// too large to copy, which the plan then says.
                public let stored: String?
            }

            public let files: [Entry]
            public let skipped: [LampWritingImportWorkspaceSkip]
            /// The helper's walk of a folder stopped before it had seen
            /// everything, which refuses the row whole, as in the helper.
            public let walkStopped: Bool?
            /// The limits it was read within, so Lamp's plan holds it to the
            /// same; absent, the standard ones.
            public let limits: LampWritingImportWorkspaceLimits?
        }

        init(
            path: String, markdown: String, modified: Date?, created: Date?,
            ancestry: [String]?, attachments: [String: String]?, deck: Deck?, readError: String?,
            workspace: Workspace? = nil
        ) {
            self.readError = readError
            self.workspace = workspace
            self.path = path
            self.markdown = markdown
            self.modified = modified
            self.created = created
            self.ancestry = ancestry
            self.attachments = attachments
            self.deck = deck
        }

        /// The file as an import reads it, its pictures and deck found in
        /// `folder`, the request's own.
        public func importFile(in folder: URL) -> LampWritingImportFile {
            LampWritingImportFile(
                path: path, markdown: markdown, modified: modified, created: created,
                ancestry: ancestry ?? [],
                attachments: (attachments ?? [:]).mapValues { folder.appendingPathComponent($0) },
                deck: deck.map {
                    LampWritingImportDeckFile(
                        path: $0.path, data: $0.data,
                        assetsDirectory: folder.appendingPathComponent($0.assets, isDirectory: true)
                    )
                },
                readError: readError,
                workspace: workspace.map { workspace in
                    let limits = workspace.limits ?? .standard
                    return LampWritingImportWorkspaceFiles(
                        files: workspace.files.map { entry in
                            LampWritingImportWorkspaceFile(
                                kind: entry.kind, path: entry.path, name: entry.name, bytes: entry.bytes,
                                root: folder, relativePath: entry.stored ?? "",
                                byteLimit: entry.kind == .document ? limits.documentBytes : limits.sourceBytes
                            )
                        },
                        skipped: workspace.skipped, limits: limits, walkStopped: workspace.walkStopped ?? false
                    )
                }
            )
        }
    }

    public struct Request: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        /// What was imported, as the agent named it: a folder's name, or a
        /// count of documents.
        public let sourceName: String
        public let files: [File]
        /// What the agent wants the person to know, shown in the sheet.
        public let note: String?
        public let askedAt: Date

        public init(
            id: String = UUID().uuidString,
            sourceName: String,
            files: [File],
            note: String? = nil,
            askedAt: Date = Date()
        ) {
            self.id = id
            self.sourceName = sourceName
            self.files = files
            self.note = note
            self.askedAt = askedAt
        }
    }

    /// What the person decided, left for `writing_import_status`.
    public struct Outcome: Codable, Equatable, Sendable {
        public let requestID: String
        public let decidedAt: Date
        /// The paths of the files whose writings were imported.
        public let imported: [String]
        /// Chosen, but left as they were: changed in Lamp while the person
        /// was choosing, or, for a deck, its writing not imported with it.
        /// `items` says which.
        public let refused: [String]
        /// The person cancelled the review, so nothing was imported.
        public let cancelled: Bool
        /// Chosen, but not imported because something went wrong, with why.
        public let failed: [String: String]?
        /// Every row the review showed, with what became of it. Absent from
        /// an outcome recorded before rows were.
        public let items: [Item]?
        /// What went wrong after the writings were written.
        public let problems: [String]?

        /// One row of the review, and what became of it.
        public struct Item: Codable, Equatable, Sendable {
            public let kind: LampWritingImportItem.Kind
            public let path: String
            public let writingID: String
            /// The writing's row, which a deck's row belongs to.
            public let writingItemID: String
            public let title: String
            public let state: LampWritingImportOutcome.State
            public let reason: String
            /// The pictures and recordings a writing's text brings.
            public let media: Int?
            public let deckID: String?
            /// A deck's slides: read back from the library where it is
            /// there, else as the file has them.
            public let slides: Int?
            public let hiddenSlides: Int?
            /// The picture and video files the deck names, each once.
            public let picturesExpected: Int?
            /// Of those, the ones the library holds. Nil where the deck
            /// is not in the library as the file has it.
            public let picturesPresent: Int?
            public let missingPictures: [String]?
            /// A workspace row's files, each with what became of it.
            public let workspace: [LampWritingImportWorkspaceFileOutcome]?

            public init(
                kind: LampWritingImportItem.Kind, path: String, writingID: String, writingItemID: String,
                title: String, state: LampWritingImportOutcome.State, reason: String, media: Int? = nil,
                deckID: String? = nil, slides: Int? = nil, hiddenSlides: Int? = nil,
                picturesExpected: Int? = nil, picturesPresent: Int? = nil, missingPictures: [String]? = nil,
                workspace: [LampWritingImportWorkspaceFileOutcome]? = nil
            ) {
                self.kind = kind
                self.path = path
                self.writingID = writingID
                self.writingItemID = writingItemID
                self.title = title
                self.state = state
                self.reason = reason
                self.media = media
                self.deckID = deckID
                self.slides = slides
                self.hiddenSlides = hiddenSlides
                self.picturesExpected = picturesExpected
                self.picturesPresent = picturesPresent
                self.missingPictures = missingPictures
                self.workspace = workspace
            }
        }

        public init(
            requestID: String, decidedAt: Date = Date(), imported: [String], refused: [String],
            cancelled: Bool, failed: [String: String]? = nil, items: [Item]? = nil, problems: [String]? = nil
        ) {
            self.requestID = requestID
            self.decidedAt = decidedAt
            self.imported = imported
            self.refused = refused
            self.cancelled = cancelled
            self.failed = failed
            self.items = items
            self.problems = problems
        }

        /// What the person chose, from what importing it did: each part by
        /// its own path, a deck's apart from its writing's, and pictures and
        /// recordings with their writing rather than on a line of their own.
        ///
        /// Each deck the library holds after the import is read back from
        /// `libraryRoot`, for its slides and which of its pictures are
        /// there: what arrived, rather than what was meant to.
        public init(
            requestID: String, decidedAt: Date = Date(), result: LampWritingImportResult, libraryRoot: URL?
        ) {
            let decks = libraryRoot.map(LampPresentationDeckStore.init(rootURL:))
            self.init(
                requestID: requestID, decidedAt: decidedAt,
                imported: result.imported.map(\.path),
                refused: result.refused.map(\.path),
                cancelled: false,
                failed: Dictionary(
                    result.failed.map { ($0.item.path, $0.reason) }, uniquingKeysWith: { first, _ in first }
                ),
                items: result.outcomes.map { Self.item($0, readingBackFrom: decks) },
                problems: result.problems.isEmpty ? nil : result.problems
            )
        }

        private static func item(
            _ outcome: LampWritingImportOutcome, readingBackFrom decks: LampPresentationDeckStore?
        ) -> Item {
            let row = outcome.item
            var item = Item(
                kind: row.kind, path: row.path, writingID: row.writingID, writingItemID: outcome.writingItemID,
                title: row.title, state: outcome.state, reason: outcome.reason, media: outcome.counts?.media,
                deckID: row.deck?.id, slides: row.deck?.slides, hiddenSlides: row.deck?.hiddenSlides,
                picturesExpected: row.deck?.pictures, workspace: outcome.workspace
            )
            // Read back only a deck the library should now hold as the file
            // has it; another copy there (one kept over a refusal) would
            // answer for a deck that did not arrive.
            guard row.kind == .deck, outcome.isInLibrary, let id = row.deck?.id, let decks else { return item }
            guard let stored = try? decks.deck(id: id) else {
                let imported = outcome.state == .imported
                return Item(
                    kind: item.kind, path: item.path, writingID: item.writingID,
                    writingItemID: item.writingItemID, title: item.title, state: imported ? .failed : .refused,
                    reason: imported
                        ? "Imported, but not in the library when it was read back."
                        : "Not in the library when the import finished: removed after this import was planned.",
                    deckID: id, slides: item.slides, hiddenSlides: item.hiddenSlides,
                    picturesExpected: item.picturesExpected, picturesPresent: 0
                )
            }
            let pictures = Array(Set(stored.slides.flatMap(\.assetPaths))).sorted()
            let missing = pictures.filter { path in
                !LampPresentationDeckValidator.isSafeAssetPath(path)
                    || !FileManager.default.fileExists(atPath: decks.decksDirectoryURL.appendingPathComponent(path).path)
            }
            item = Item(
                kind: item.kind, path: item.path, writingID: item.writingID, writingItemID: item.writingItemID,
                title: item.title, state: item.state, reason: item.reason, deckID: id,
                slides: stored.slides.count, hiddenSlides: stored.slides.filter(\.isHidden).count,
                picturesExpected: pictures.count, picturesPresent: pictures.count - missing.count,
                missingPictures: missing.isEmpty ? nil : missing.map(Self.pictureName)
            )
            return item
        }

        /// A stored picture's name as the deck's file gave it: an import
        /// stores it as `<deck>-<bytes>-<name>` in Assets.
        static func pictureName(_ path: String) -> String {
            let name = (path as NSString).lastPathComponent
            guard let range = name.range(of: "^[0-9a-f]{12}-[0-9a-f]{12}-", options: .regularExpression) else {
                return name
            }
            return String(name[range.upperBound...])
        }

        /// The rows grouped by writing, each writing with its parts, in the
        /// review's order. Empty for an outcome recorded before rows were.
        public var writings: [WritingParts] {
            guard let items else { return [] }
            func rows(_ kind: LampWritingImportItem.Kind) -> [String: Item] {
                Dictionary(
                    items.filter { $0.kind == kind }.map { ($0.writingItemID, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
            }
            let decks = rows(.deck)
            let workspaces = rows(.workspace)
            return items.filter { $0.kind == .writing }.map { manuscript in
                WritingParts(
                    manuscript: manuscript, deck: decks[manuscript.writingItemID],
                    workspace: workspaces[manuscript.writingItemID]
                )
            }
        }
    }

    /// A writing and its parts after a review: its text and, for a talk, its
    /// deck and the deck's pictures, and the documents and sources its
    /// manifest named.
    public struct WritingParts: Codable, Equatable, Sendable, Identifiable {
        public struct Part: Codable, Equatable, Sendable {
            public let path: String
            public let state: LampWritingImportOutcome.State
            public let reason: String
            /// A writing's pictures and recordings.
            public let media: Int?
            /// A deck's slides.
            public let slides: Int?
            public let hiddenSlides: Int?

            /// Whether the library holds it as the file has it.
            public var arrived: Bool { state == .imported || state == .unchanged }
        }

        /// A deck's pictures: how many it names, and how many the library
        /// holds. Reported only for a deck the library holds.
        public struct DeckAssets: Codable, Equatable, Sendable {
            public let expected: Int
            public let present: Int
            /// The file names of those not there.
            public let missing: [String]?
        }

        /// A writing's documents and sources: what became of their row, how
        /// many of each were sent and added, and each file not in the
        /// workspace, with why.
        public struct WorkspacePart: Codable, Equatable, Sendable {
            public struct Counts: Codable, Equatable, Sendable {
                /// Named in the manifest, or found in a folder it named,
                /// those passed over by rule included.
                public let sent: Int
                public let added: Int
                public let alreadyThere: Int
                public let notAdded: Int
            }

            public let state: LampWritingImportOutcome.State
            public let reason: String
            public let documents: Counts
            public let sources: Counts
            /// Every file not in the workspace as the bundle has it, with its
            /// state and reason.
            public let notInLamp: [LampWritingImportWorkspaceFileOutcome]

            init(_ row: Outcome.Item) {
                state = row.state
                reason = row.reason
                let files = row.workspace ?? []
                func counts(_ kind: LampWritingImportWorkspaceFile.Kind) -> Counts {
                    let mine = files.filter { $0.kind == kind }
                    let added = mine.filter { $0.state == .added }.count
                    let there = mine.filter { $0.state == .alreadyThere }.count
                    return Counts(sent: mine.count, added: added, alreadyThere: there, notAdded: mine.count - added - there)
                }
                documents = counts(.document)
                sources = counts(.source)
                notInLamp = files.filter { !$0.isInWorkspace }
            }

            /// Whether the row went in, or had nothing to add.
            public var arrived: Bool { state == .imported || state == .unchanged }

            /// It went in with every file but those passed over by rule.
            public var complete: Bool { arrived && !notInLamp.contains(where: \.countsAgainstComplete) }
        }

        public var id: String { writingItemID }
        public let writingItemID: String
        public let writingID: String
        public let title: String
        /// Opens the writing in Lamp: present when the library holds it.
        public let link: String?
        public let manuscript: Part
        public let deck: Part?
        public let deckID: String?
        public let deckAssets: DeckAssets?
        public let workspace: WorkspacePart?
        /// The writing is in the library with every part that came with it,
        /// every picture its deck names, and every document and source but
        /// those passed over by rule.
        public let complete: Bool

        init(manuscript: Outcome.Item, deck: Outcome.Item?, workspace: Outcome.Item? = nil) {
            writingItemID = manuscript.writingItemID
            writingID = manuscript.writingID
            title = manuscript.title
            self.manuscript = Part(
                path: manuscript.path, state: manuscript.state, reason: manuscript.reason,
                media: manuscript.media, slides: nil, hiddenSlides: nil
            )
            self.deck = deck.map {
                Part(path: $0.path, state: $0.state, reason: $0.reason, media: nil,
                     slides: $0.slides, hiddenSlides: $0.hiddenSlides)
            }
            deckID = deck?.deckID
            if let deck, let expected = deck.picturesExpected, let present = deck.picturesPresent {
                deckAssets = DeckAssets(expected: expected, present: present, missing: deck.missingPictures)
            } else {
                deckAssets = nil
            }
            self.workspace = workspace.map(WorkspacePart.init)
            link = self.manuscript.arrived ? LampApplicationLink.writingURL(id: manuscript.writingID).absoluteString : nil
            complete = self.manuscript.arrived && (self.deck?.arrived ?? true)
                && (deckAssets.map { $0.present == $0.expected } ?? true)
                && (self.workspace?.complete ?? true)
        }

        /// Some of it is in the library, and some is not.
        public var isPartial: Bool {
            !complete && (manuscript.arrived || deck?.arrived == true || workspace?.arrived == true)
        }

        /// Whether a result lists it: the import did something to a part of
        /// it, or tried to, or it is in Lamp without every part, as a talk
        /// whose text was unchanged and whose deck was rejected, or is
        /// missing pictures. Otherwise it was left whole as it was.
        public var isWorthListing: Bool {
            ([manuscript] + [deck].compactMap { $0 }).contains { [.imported, .refused, .failed].contains($0.state) }
                || [.imported, .refused, .failed].contains(workspace?.state)
                || (manuscript.arrived && !complete)
        }

        /// Its text is in Lamp and its deck is not, for a reason importing
        /// the same folder again can get past: the deck failed, or was
        /// refused. One rejected by the plan is rejected again.
        public var deckComesInAgain: Bool {
            manuscript.arrived && [.failed, .refused].contains(deck?.state)
        }
    }

    public enum RequestError: Error, LocalizedError, Equatable {
        case unusableIdentifier(String)
        /// A document or source could not be cloned, and the disk has too
        /// little room to copy it.
        case notEnoughSpace(String)

        public var errorDescription: String? {
            switch self {
            case .unusableIdentifier(let id): "‘\(id)’ cannot name a writing import."
            case .notEnoughSpace(let path):
                "There is not enough room on this Mac to copy \(path) for Lamp\u{2019}s review. Free some space, or name fewer sources."
            }
        }
    }

    public static func directoryURL(inApplicationSupport root: URL) -> URL {
        LampAgentDescriptorStore.directoryURL(inApplicationSupport: root)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    private static func requestURL(_ root: URL, id: String) -> URL {
        directoryURL(inApplicationSupport: root).appendingPathComponent("\(id).json")
    }

    private static func outcomeURL(_ root: URL, id: String) -> URL {
        directoryURL(inApplicationSupport: root)
            .appendingPathComponent("Decided", isDirectory: true)
            .appendingPathComponent("\(id).json")
    }

    public static func isUsableIdentifier(_ id: String) -> Bool {
        LampReadingPlanAdditions.isUsableIdentifier(id)
    }

    /// The folder a request's pictures, recordings and decks were copied to.
    public static func folderURL(inApplicationSupport root: URL, id: String) -> URL {
        directoryURL(inApplicationSupport: root).appendingPathComponent(id, isDirectory: true)
    }

    /// Writes a request down, copying each file's pictures, recordings,
    /// deck (with the pictures it names), documents and sources into the
    /// request's folder. Nothing is left of a request that could not be
    /// written whole.
    @discardableResult
    public static func write(
        sourceName: String,
        files: [LampWritingImportFile],
        note: String?,
        inApplicationSupport root: URL,
        id: String = UUID().uuidString,
        fileManager: FileManager = .default
    ) throws -> Request {
        guard isUsableIdentifier(id) else { throw RequestError.unusableIdentifier(id) }
        let folder = folderURL(inApplicationSupport: root, id: id)
        var copied = 0
        func copy(_ source: URL, into relativeFolder: String, as name: String? = nil) throws -> String {
            copied += 1
            let relative = relativeFolder + "/" + (name ?? "\(copied)-\(source.lastPathComponent)")
            let destination = folder.appendingPathComponent(relative)
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try fileManager.copyItem(at: source, to: destination)
            return relative
        }
        do {
            return try writeEntries(
                sourceName: sourceName, files: files, note: note, root: root, id: id, folder: folder,
                fileManager: fileManager, copyFile: copy
            )
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
    }

    private static func writeEntries(
        sourceName: String, files: [LampWritingImportFile], note: String?, root: URL, id: String, folder: URL,
        fileManager: FileManager, copyFile: (URL, String, String?) throws -> String
    ) throws -> Request {
        func copy(_ source: URL, into relativeFolder: String, as name: String? = nil) throws -> String {
            try copyFile(source, relativeFolder, name)
        }
        var entries: [File] = []
        for (index, file) in files.enumerated() {
            var attachments: [String: String] = [:]
            for (target, url) in file.attachments.sorted(by: { $0.key < $1.key }) {
                attachments[target] = try copy(url, into: "media")
            }
            var deck: File.Deck?
            if let delivered = file.deck {
                let assets = "deck-\(index + 1)"
                if let directory = delivered.assetsDirectory,
                   let parsed = try? LampPresentationDeckStore.decodeUnvalidated(delivered.data) {
                    let base = directory.resolvingSymlinksInPath().standardizedFileURL.path
                    // Every file a slide names, a design's still among them
                    // (core's `LampPresentationSlide.assetPaths`, record 0125).
                    for path in Set(parsed.slides.flatMap(\.assetPaths))
                    where LampPresentationDeckValidator.isSafeAssetPath(path) {
                        // Only a file truly inside the deck's folder: a linked
                        // `Assets` must not carry in one from elsewhere.
                        let source = directory.appendingPathComponent(path)
                            .resolvingSymlinksInPath().standardizedFileURL
                        guard source.path.hasPrefix(base + "/"),
                              (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                        else { continue }
                        _ = try copy(source, into: assets + "/" + (path as NSString).deletingLastPathComponent,
                                     as: (path as NSString).lastPathComponent)
                    }
                }
                deck = File.Deck(path: delivered.path, data: delivered.data, assets: assets)
            }
            var workspace: File.Workspace?
            if let found = file.workspace {
                // Refused whole by a count or a total: nothing is copied, and
                // Lamp's plan refuses the row again from what is carried.
                let refused = found.overLimit != nil
                var staged: [File.Workspace.Entry] = []
                for (number, item) in found.files.enumerated() {
                    var stored: String?
                    var bytes = item.bytes
                    if !item.isTooLarge, !refused {
                        let relative = "workspace-\(index + 1)/\(number + 1)"
                        switch try stage(item, at: folder.appendingPathComponent(relative), fileManager: fileManager) {
                        case .copied: stored = relative
                        case .tooLarge(let size): bytes = size
                        case .notAPlainFile: stored = relative
                        }
                    }
                    staged.append(.init(kind: item.kind, path: item.path, name: item.name, bytes: bytes, stored: stored))
                }
                workspace = File.Workspace(
                    files: staged, skipped: found.skipped, walkStopped: found.walkStopped ? true : nil,
                    limits: found.limits == .standard ? nil : found.limits
                )
            }
            entries.append(File(
                path: file.path, markdown: file.markdown, modified: file.modified,
                created: file.created, ancestry: file.ancestry,
                attachments: attachments.isEmpty ? nil : attachments, deck: deck,
                readError: file.readError, workspace: workspace
            ))
        }
        let request = Request(id: id, sourceName: sourceName, files: entries, note: note)
        _ = try save(request, to: requestURL(root, id: id), fileManager: fileManager)
        return request
    }

    /// Copies a document or source into the request, read with no link
    /// followed (`LampWritingImportWorkspaceFile.withOpenFile`): cloned
    /// where the volume can, so it costs no space, else copied, bytes and
    /// extended attributes, once the disk is seen to have room. One that
    /// has become something else than a plain file since it was found is
    /// not copied, and Lamp's plan then says it could not be read. One
    /// grown past its limit since it was found is not copied either, and is
    /// carried at the size it has now, which the plan says is too large.
    enum Staged: Equatable { case copied, tooLarge(Int64), notAPlainFile }

    static func stage(
        _ item: LampWritingImportWorkspaceFile, at destination: URL, fileManager: FileManager
    ) throws -> Staged {
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            return try item.withOpenFile { source -> Staged in
                var info = stat()
                guard fstat(source, &info) == 0 else { return .notAPlainFile }
                guard Int64(info.st_size) <= item.byteLimit else { return .tooLarge(Int64(info.st_size)) }
                if fclonefileat(source, AT_FDCWD, destination.path, 0) == 0 { return .copied }
                let available = (try? destination.deletingLastPathComponent()
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
                if let available, available < Int64(info.st_size) + (64 << 20) {
                    throw RequestError.notEnoughSpace(item.path)
                }
                let out = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
                guard out >= 0 else { throw CocoaError(.fileWriteUnknown) }
                defer { close(out) }
                guard fcopyfile(source, out, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
                return .copied
            }
        } catch is LampWritingImportWorkspaceFiles.ReadError {
            try? fileManager.removeItem(at: destination)
            return .notAPlainFile
        }
    }

    /// The request's files as an import reads them.
    public static func importFiles(
        of request: Request, inApplicationSupport root: URL
    ) -> [LampWritingImportFile] {
        let folder = folderURL(inApplicationSupport: root, id: request.id)
        return request.files.map { $0.importFile(in: folder) }
    }

    /// The imports waiting for review, oldest first. A file that cannot be
    /// read is left where it is.
    public static func pending(
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) -> [Request] {
        let directory = directoryURL(inApplicationSupport: root)
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names
            .filter { $0.hasSuffix(".json") }
            .compactMap { try? decoder.decode(Request.self, from: Data(contentsOf: directory.appendingPathComponent($0))) }
            .sorted { $0.askedAt < $1.askedAt }
    }

    /// Records what the person decided and takes the request off the queue.
    public static func decide(
        _ outcome: Outcome,
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) throws {
        guard isUsableIdentifier(outcome.requestID) else {
            throw RequestError.unusableIdentifier(outcome.requestID)
        }
        try save(outcome, to: outcomeURL(root, id: outcome.requestID), fileManager: fileManager)
        try? fileManager.removeItem(at: requestURL(root, id: outcome.requestID))
        try? fileManager.removeItem(at: folderURL(inApplicationSupport: root, id: outcome.requestID))
    }

    public enum Status: Equatable, Sendable {
        case waiting
        case decided(Outcome)
        case unknown
    }

    public static func status(id: String, inApplicationSupport root: URL) -> Status {
        guard isUsableIdentifier(id) else { return .unknown }
        if let outcome = try? decoder.decode(Outcome.self, from: Data(contentsOf: outcomeURL(root, id: id))) {
            return .decided(outcome)
        }
        return FileManager.default.fileExists(atPath: requestURL(root, id: id).path) ? .waiting : .unknown
    }

    private static func save<Value: Encodable>(
        _ value: Value, to url: URL, fileManager: FileManager
    ) throws -> URL {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
        return url
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
