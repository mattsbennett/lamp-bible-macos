import Foundation
import LampCore

/// Writing imports an agent has asked Lamp to review.
///
/// `import_writings` runs in `lamp-mcp`, a process of its own, and Lamp has
/// the library open, so the helper writes down what was asked for and Lamp
/// shows it in its review sheet. Nothing an agent asks for is imported until
/// the person chooses it there (owner decision, 2026-11-15).
///
/// The files' text, and the pictures, recordings and decks they bring, are
/// copied into the request when it is made — the text into its JSON, the
/// files into a folder of the same name — so the agent's folder can change
/// afterwards without changing what is reviewed. In Application Support
/// beside the descriptor, outside the library, so a request is never synced
/// as a side effect of where it was left.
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

        public struct Deck: Codable, Equatable, Sendable {
            public let path: String
            public let data: Data
            /// The folder in the request's folder holding its `Assets`.
            public let assets: String
        }

        init(
            path: String, markdown: String, modified: Date?, created: Date?,
            ancestry: [String]?, attachments: [String: String]?, deck: Deck?, readError: String?
        ) {
            self.readError = readError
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
                readError: readError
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

            public init(
                kind: LampWritingImportItem.Kind, path: String, writingID: String, writingItemID: String,
                title: String, state: LampWritingImportOutcome.State, reason: String, media: Int? = nil,
                deckID: String? = nil, slides: Int? = nil, hiddenSlides: Int? = nil,
                picturesExpected: Int? = nil, picturesPresent: Int? = nil, missingPictures: [String]? = nil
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
                picturesExpected: row.deck?.pictures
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
            let decks = Dictionary(
                items.filter { $0.kind == .deck }.map { ($0.writingItemID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return items.filter { $0.kind == .writing }.map { manuscript in
                WritingParts(manuscript: manuscript, deck: decks[manuscript.writingItemID])
            }
        }
    }

    /// A writing and its parts after a review: its text and, for a talk, its
    /// deck and the deck's pictures. The writing's documents and sources
    /// will be parts beside these.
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
        /// The writing is in the library with every part that came with it,
        /// and every picture its deck names.
        public let complete: Bool

        init(manuscript: Outcome.Item, deck: Outcome.Item?) {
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
            link = self.manuscript.arrived ? LampApplicationLink.writingURL(id: manuscript.writingID).absoluteString : nil
            complete = self.manuscript.arrived && (self.deck?.arrived ?? true)
                && (deckAssets.map { $0.present == $0.expected } ?? true)
        }

        /// Some of it is in the library, and some is not.
        public var isPartial: Bool {
            !complete && (manuscript.arrived || deck?.arrived == true)
        }

        /// Whether a result lists it: the import did something to a part of
        /// it, or tried to, or it is in Lamp without every part, as a talk
        /// whose text was unchanged and whose deck was rejected, or is
        /// missing pictures. Otherwise it was left whole as it was.
        public var isWorthListing: Bool {
            ([manuscript] + [deck].compactMap { $0 }).contains { [.imported, .refused, .failed].contains($0.state) }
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

        public var errorDescription: String? {
            switch self {
            case .unusableIdentifier(let id): "‘\(id)’ cannot name a writing import."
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

    /// Writes a request down, copying each file's pictures, recordings and
    /// deck (with the pictures it names) into the request's folder.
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
            entries.append(File(
                path: file.path, markdown: file.markdown, modified: file.modified,
                created: file.created, ancestry: file.ancestry,
                attachments: attachments.isEmpty ? nil : attachments, deck: deck,
                readError: file.readError
            ))
        }
        let request = Request(id: id, sourceName: sourceName, files: entries, note: note)
        _ = try save(request, to: requestURL(root, id: id), fileManager: fileManager)
        return request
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
