import Foundation
import LampCore
import LampModuleKit

/// A deck being edited that the library will not take yet.
///
/// `LampPresentationDeckStore` holds valid decks only — it checks on save, on
/// encode and on decode — because the presenter, the agent and sync all read
/// from it, and a broken deck reaching any of them is a worse problem than a
/// deck that cannot be stored for a minute.
///
/// But every error the validator raises is a state someone passes through while
/// editing: a title cleared to retype, a half-typed hex colour, every slide
/// deleted to start again. With nowhere to put those, Slide Studio simply threw
/// away everything typed since the deck last validated, as soon as the window
/// closed or the deck was changed.
///
/// So the work is kept here instead, beside the app rather than inside the
/// library. A draft is this machine's unfinished business: syncing a broken
/// deck to another device would spread the problem rather than back the work
/// up, and the library is what syncs.
public enum LampSlideStudioDrafts {
    /// Where drafts live under a given Application Support directory.
    public static func directoryURL(inApplicationSupport root: URL) -> URL {
        root
            .appendingPathComponent("Lamp Bible", isDirectory: true)
            .appendingPathComponent("SlideStudioDrafts", isDirectory: true)
    }

    /// The file a deck's draft is in, or would go in. Two decks' IDs can be
    /// given one name, so a file with another deck's draft is left to it, and
    /// this one takes a name no other ID is given.
    public static func url(forDeck id: String, inApplicationSupport root: URL) -> URL {
        let names = urls(forDeck: id, inApplicationSupport: root)
        func holds(_ url: URL) -> String? { read(url)?.deck.id }
        return names.first { holds($0).map { LampExactID.same($0, id) } ?? false }
            ?? (holds(names[0]) == nil ? names[0] : names[1])
    }

    private static func urls(forDeck id: String, inApplicationSupport root: URL) -> [URL] {
        let key = storageKey(for: id), folder = directoryURL(inApplicationSupport: root)
        return [key, "\(key)-\(LampSyncContentRevision.digest(for: Data(id.utf8)))"].map {
            folder.appendingPathComponent($0).appendingPathExtension("json")
        }
    }

    private static func read(_ url: URL) -> Kept? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
    }

    /// A draft and the library's version it was made from, in one file that
    /// still reads as the deck alone.
    private struct Kept: Codable {
        var deck: LampPresentationDeck
        var madeFrom: LampPresentationDeck?

        private enum CodingKeys: String, CodingKey { case madeFrom = "draftMadeFrom" }

        init(deck: LampPresentationDeck, madeFrom: LampPresentationDeck?) {
            (self.deck, self.madeFrom) = (deck, madeFrom)
        }

        init(from decoder: any Decoder) throws {
            deck = try LampPresentationDeck(from: decoder)
            madeFrom = try? decoder.container(keyedBy: CodingKeys.self).decode(LampPresentationDeck.self, forKey: .madeFrom)
        }

        func encode(to encoder: any Encoder) throws {
            try deck.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(madeFrom, forKey: .madeFrom)
        }
    }

    /// Keeps `deck` as the unfinished version of itself, with the library's
    /// version it was made from: the file there can change before the draft
    /// is opened again.
    ///
    /// Encoded directly rather than through the store, whose `encoded(_:)`
    /// rejects exactly the decks this exists to hold.
    public static func write(
        _ deck: LampPresentationDeck,
        madeFrom base: LampPresentationDeck? = nil,
        inApplicationSupport root: URL
    ) throws {
        let directory = directoryURL(inApplicationSupport: root)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Kept(deck: deck, madeFrom: base)).write(
            to: url(forDeck: deck.id, inApplicationSupport: root),
            options: .atomic
        )
    }

    /// The unfinished version of a deck, if one was kept.
    ///
    /// Decoded directly, for the same reason it is encoded directly. A draft
    /// that will not decode is treated as no draft: it is a recovery copy, and
    /// failing to open one must not stop the stored deck opening.
    public static func read(
        forDeck id: String,
        inApplicationSupport root: URL
    ) -> LampPresentationDeck? {
        kept(forDeck: id, inApplicationSupport: root)?.deck
    }

    /// The same, with the library's version it was made from, which is nil
    /// where that isn't known. Whose draft it is, the draft says: its file's
    /// name can be another deck's too.
    public static func kept(
        forDeck id: String,
        inApplicationSupport root: URL
    ) -> (deck: LampPresentationDeck, madeFrom: LampPresentationDeck?)? {
        for url in urls(forDeck: id, inApplicationSupport: root) {
            if let kept = read(url), LampExactID.same(kept.deck.id, id) { return (kept.deck, kept.madeFrom) }
        }
        return nil
    }

    /// The newest draft of a deck for this writing that isn't among `decks`:
    /// one deleted, or that this Lamp can't read, or that isn't here.
    public static func left(
        ofWriting id: String, notAmong decks: [LampPresentationDeck], inApplicationSupport root: URL
    ) -> LampPresentationDeck? {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL(inApplicationSupport: root), includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard let deck = read(url)?.deck, deck.writingID == id, !decks.contains(where: { LampExactID.same($0.id, deck.id) })
            else { return nil }
            return (deck, LampFileModification.date(of: url) ?? .distantPast)
        }.max { (one: (LampPresentationDeck, Date), other: (LampPresentationDeck, Date)) in one.1 < other.1 }?.0
    }

    /// The pictures every draft shows. A draft can outlast its deck, and is
    /// then all that names them.
    static func assetNames(inApplicationSupport root: URL) -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL(inApplicationSupport: root), includingPropertiesForKeys: nil)) ?? []
        return files.reduce(into: []) { names, url in names.formUnion(read(url)?.deck.referencedAssetNames ?? []) }
    }

    /// Forgets the draft, once the real deck has been stored.
    public static func discard(forDeck id: String, inApplicationSupport root: URL) {
        for url in urls(forDeck: id, inApplicationSupport: root) {
            if let kept = read(url), !LampExactID.same(kept.deck.id, id) { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// A deck ID as a filename, by the same rule the deck store uses, so a
    /// draft sits under a recognisable name beside its deck.
    private static func storageKey(for id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let readable = id.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "_" }
        let result = String(readable.prefix(96))
        return result.isEmpty ? "deck" : result
    }
}

/// Slide Studio's save: into the library, or beside the app where the library
/// can't take the deck as it is.
public enum LampSlideStudioSaving {
    public enum Outcome: Equatable, Sendable {
        /// In the library as `deck`. `notice` is what to tell the person of a
        /// version that was there and is kept beside it.
        case stored(LampPresentationDeck, notice: String?)
        /// Not valid yet, so held as a draft.
        case unfinished
        /// The library has a version this deck wasn't made from, which
        /// couldn't be kept. That one stays, and this is held as a draft.
        case notSavedOver(String)
    }

    /// `base` is the library's version `deck` was made from: what the window
    /// last read from the file or wrote there. The file is compared with it
    /// first, since sync or another window can have changed it since. Once
    /// `deck` is stored, `base` is what was stored.
    ///
    /// `original` is the deck whose draft this new one was made from. Until
    /// this is stored it is held as that draft, which is where the person
    /// would find it again, and only then is that draft let go.
    public static func save(
        _ deck: LampPresentationDeck,
        madeFrom base: inout LampPresentationDeck?,
        fromDraftOf original: String? = nil,
        in store: LampPresentationDeckStore,
        inApplicationSupport root: URL
    ) throws -> Outcome {
        let stored = deck.withoutEmptyTextBlocks
        var draft = deck
        if let original { draft.id = original }
        do {
            let kept = try store.save(stored, madeFrom: base)
            LampSlideStudioDrafts.discard(forDeck: draft.id, inApplicationSupport: root)
            base = stored
            return .stored(stored, notice: LampPresentationDeckStore.keptNotice(
                of: stored, was: "was changed outside this window before your changes were saved. "
                    + "Yours are saved now.", keptAs: kept
            ))
        } catch LampPresentationDeckStoreError.invalidDeck {
            // The draft keeps everything as typed, empty blocks and all.
            try LampSlideStudioDrafts.write(draft, madeFrom: base, inApplicationSupport: root)
            return .unfinished
        } catch let error as LampPresentationDeckStoreError {
            switch error {
            case .otherVersionNotKept, .otherVersionHidden: break
            default: throw error
            }
            try LampSlideStudioDrafts.write(draft, madeFrom: base, inApplicationSupport: root)
            return .notSavedOver("\(error.localizedDescription) Your changes are kept as a draft on this Mac.")
        }
    }

    /// What the window says of the deck it holds as a draft.
    public static let unfinishedStatus = "Unfinished \u{2014} fix the errors to save"
    public static let notSavedStatus = "Not saved \u{2014} kept as a draft"

    /// What the window says as it opens a deck, by the draft it opened in
    /// its place. A draft with nothing to fix was held because the library's
    /// other version couldn't be kept.
    public static func status(openingWith draft: LampPresentationDeck?) -> String {
        guard let draft else { return "Saved" }
        return LampPresentationDeckValidator.errors(in: draft.withoutEmptyTextBlocks).isEmpty
            ? notSavedStatus : unfinishedStatus
    }

    /// Saves a deck a slide was added to outside its window. `read` is the
    /// version that was read and added to, or nil for a new deck. A version
    /// saved since is kept beside it, and the answer says so.
    public static func saveAddedSlide(
        in deck: LampPresentationDeck, madeFrom read: LampPresentationDeck?, to store: LampPresentationDeckStore
    ) throws -> String? {
        LampPresentationDeckStore.keptNotice(
            of: deck, was: "was changed while a slide was being added to it. The one with the new slide is in your library.",
            keptAs: try store.save(deck, madeFrom: read)
        )
    }

    /// This deck as another, for a file whose own name here is another
    /// presentation's. Its ID comes from the first deck's, so bringing the
    /// same file in again as a copy updates that copy.
    public static func copy(of deck: LampPresentationDeck) -> LampPresentationDeck {
        var copy = deck
        copy.id = LampWorkspaceCopies.copiedDeckID(deck.id, to: "Import as a Copy")
        return copy
    }

    /// Saves a deck brought in from a file. The library's version of it, if
    /// another, is kept beside it, and the answer says so.
    public static func bringIn(_ deck: LampPresentationDeck, to store: LampPresentationDeckStore) throws -> String? {
        LampPresentationDeckStore.keptNotice(
            of: deck, was: "was already in your library in another version. The one you opened took its place.",
            keptAs: try store.save(deck, madeFrom: nil)
        )
    }
}

extension LampPresentationDeck {
    /// This deck as Slide Studio stores, presents and exports it: without
    /// text blocks whose words have all been cleared.
    ///
    /// Clearing a heading's words is how an author takes the heading off a
    /// slide, so a video or a picture can stand alone. An empty text block
    /// is an error to the validator, and to every older Lamp that reads the
    /// deck, so it is left out of what is saved rather than kept as a deck
    /// that cannot be presented. The editor keeps the block, so the author
    /// can type into it again.
    public var withoutEmptyTextBlocks: LampPresentationDeck {
        var copy = self
        for index in copy.slides.indices {
            copy.slides[index].blocks.removeAll { block in
                block.kind != .image && block.kind != .chart
                    && block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return copy
    }
}

extension LampPresentationBlock {
    /// What Slide Studio calls this block: its role, except that a picture
    /// block is named for what it shows. A video is kept as a picture block
    /// with its still, but an author who added a clip looks for a clip, not
    /// an image.
    public var studioName: String {
        guard kind == .image else { return kind.displayName }
        if clip != nil { return "Clip" }
        if video != nil { return "Looping Video" }
        return kind.displayName
    }
}

/// Names for files Slide Studio copies into a deck's assets.
public enum SlideStudioAssetName {
    /// A copy of `source` named after it, so an author can tell which file
    /// a picture came from, with eight random hex digits so two files of
    /// one name never meet: `sunset-3f2a1b9c.heic`. Lower case, letters,
    /// digits and dashes only, which every file system and sync keeps.
    public static func copy(of source: URL, extension pathExtension: String, fallback: String) -> String {
        stem(source.deletingPathExtension().lastPathComponent, fallback: fallback)
            + "-" + UUID().uuidString.lowercased().prefix(8)
            + "." + pathExtension.lowercased()
    }

    static func stem(_ name: String, fallback: String) -> String {
        var result = ""
        var lastWasDash = true
        for character in name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                result.append(character)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
            if result.count >= 40 { break }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return result.isEmpty ? fallback : result
    }
}

/// A video Slide Studio brings in, made and measured apart from the deck's
/// assets and moved in only once a block will name it: while it is made,
/// nothing names it, and a prune of the assets would take it away.
public enum SlideStudioVideoImport {
    /// A new folder on the assets' own volume, outside them, for the files
    /// being made. Removed by the caller.
    public static func stagingDirectory(for assets: URL) throws -> URL {
        let parent = assets.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true
        )
    }

    /// Moves each staged file into `assets` under its own name, all or none,
    /// and returns where they are, each checked to be there. A file already
    /// of that name is left alone and the move refused.
    public static func publish(_ staged: [URL], into assets: URL) throws -> [URL] {
        let manager = FileManager.default
        try manager.createDirectory(at: assets, withIntermediateDirectories: true)
        var moved: [URL] = []
        do {
            for file in staged {
                let destination = assets.appendingPathComponent(file.lastPathComponent)
                try manager.moveItem(at: file, to: destination)
                moved.append(destination)
            }
            guard moved.allSatisfy({ manager.fileExists(atPath: $0.path) }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return moved
        } catch {
            for file in moved { try? manager.removeItem(at: file) }
            throw error
        }
    }
}

/// How Slide Studio names where an issue is, for a person rather than a
/// parser: "Slide 3, Clip" for `slides[2].blocks[1].altText`.
public enum SlideStudioIssuePlace {
    public static func name(of path: String, in deck: LampPresentationDeck) -> String {
        guard let slideMatch = path.firstMatch(of: #/^slides\[(\d+)\]/#),
              let slideIndex = Int(slideMatch.1)
        else { return "Deck" }
        let slide = "Slide \(slideIndex + 1)"
        guard let blockMatch = path.firstMatch(of: #/\.blocks\[(\d+)\]/#),
              let blockIndex = Int(blockMatch.1),
              deck.slides.indices.contains(slideIndex),
              deck.slides[slideIndex].blocks.indices.contains(blockIndex)
        else { return slide }
        return "\(slide), \(deck.slides[slideIndex].blocks[blockIndex].studioName)"
    }
}

/// A deck from a file that wasn't brought in, because another presentation
/// has the file it would be kept in. Nil for any other refusal.
public struct LampRefusedDeckImport {
    public let deck: LampPresentationDeck
    public let message: String

    public init?(_ deck: LampPresentationDeck, _ error: any Error) {
        guard case LampPresentationDeckStoreError.fileHoldsAnotherDeck = error else { return nil }
        self.deck = deck
        message = "\(error.localizedDescription) You can import it as a copy, in a file of its own. "
            + "Importing it as a copy again updates that copy."
    }
}
