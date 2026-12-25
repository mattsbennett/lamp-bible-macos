import Foundation
import LampCore
import LampModuleKit

/// What Slide Studio opens for a deck or a writing it is asked for. It makes
/// a new deck only where nothing stands in the way: one made in the place of
/// a deck this Lamp can't read would be the later save, and sync would put it
/// over the real one on every other device.
public enum LampSlideStudioOpening: Equatable, Sendable {
    case opens(LampPresentationDeck)
    /// There is none, and one may be made.
    case makes
    /// Nothing to edit, and why.
    case nothing(String)

    /// Why a writing with a draft, and no presentation, opens nothing.
    public static let writingHasOnlyADraft = "The presentation for this writing isn\u{2019}t in your library."

    /// An ID no deck has had.
    public static func freshID() -> String { UUID().uuidString.lowercased() }

    /// What a window asked for this deck or writing opens, with every deck
    /// `store` lists. `new` is the deck to make where one may be made: a new
    /// deck's window asks by `new`'s own ID, so one opened again finds the
    /// deck it made. It goes in only where no file is.
    ///
    /// A deck that hasn't synced to this Mac yet looks the same from here as
    /// one nobody has made, but only a new deck's window makes one by ID, and
    /// its ID is fresh.
    ///
    /// Where nothing opens, `draft` is the unfinished work on that deck kept
    /// in `drafts`, which nothing else would show. A writing with no deck
    /// but such a draft opens nothing either, unless `pastDraft`.
    public static func open(
        deck id: String?, orWriting writing: String?, new: LampPresentationDeck, in store: LampPresentationDeckStore,
        drafts root: URL, pastDraft: Bool = false, beforeMaking: () throws -> Void = {}
    ) throws -> (found: Self, decks: [LampPresentationDeck], draft: LampPresentationDeck?) {
        func draft() -> LampPresentationDeck? {
            if let id { return LampSlideStudioDrafts.read(forDeck: id, inApplicationSupport: root) }
            return writing.flatMap { LampSlideStudioDrafts.left(ofWriting: $0, notAmong: decks, inApplicationSupport: root) }
        }
        var decks: [LampPresentationDeck] = [], found = makes
        // Looked at again where a file was put there as this one was made.
        for _ in 0..<2 {
            decks = try store.decks()
            if let id {
                found = .init(deck: id, making: LampExactID.same(id, new.id), among: decks, in: store)
            } else {
                found = writing.map { .init(writing: $0, among: decks, in: store) } ?? .makes
            }
            guard found == .makes else { break }
            if id == nil, !pastDraft, let draft = draft() {
                return (.nothing(writingHasOnlyADraft), decks, draft)
            }
            try beforeMaking()
            guard try store.save(new, onlyOver: nil) else { continue }
            decks = (decks + [new]).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return (.opens(new), decks, nil)
        }
        if case .nothing = found { return (found, decks, draft()) }
        return (found, decks, nil)
    }

    /// The deck with this ID, among those `store` lists. `making`, where it
    /// was asked for as a new one, with an ID nothing has had before.
    public init(deck id: String, making: Bool, among decks: [LampPresentationDeck], in store: LampPresentationDeckStore) {
        if let deck = decks.first(where: { $0.id == id }) {
            self = .opens(deck)
            return
        }
        let url = store.deckFileURL(for: id)
        // What is there, a link that leads nowhere too.
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil else {
            let stated = (try? Data(contentsOf: url)).flatMap(LampPresentationDeckStore.stated(in:))
            if let stated, !LampExactID.same(stated.id, id) {
                self = .nothing("Lamp would keep this presentation in the same file as \u{201C}\(stated.name)\u{201D}, "
                    + "so it can\u{2019}t be opened here.")
            } else {
                self = .nothing(Self.unreadable(stated?.title))
            }
            return
        }
        let deletions = try? LampPresentationDeckSync.deletions(in: store.rootURL)
        if deletions?.deletedAt[id] != nil {
            self = .nothing("This presentation was deleted.")
        } else if making {
            self = .makes
        } else {
            self = .nothing("This presentation isn\u{2019}t in your library. If it\u{2019}s on another device, "
                + "it opens here once it has synced.")
        }
    }

    /// The deck of this writing. A new one gets an ID of its own, so it takes
    /// no other's place, but isn't made beside one that can't be read.
    public init(writing id: String, among decks: [LampPresentationDeck], in store: LampPresentationDeckStore) {
        struct Header: Decodable {
            struct Source: Decodable { let kind: String, id: String }
            let title: String?, source: Source?
        }
        if let deck = decks.first(where: { $0.writingID == id }) {
            self = .opens(deck)
            return
        }
        let files = (try? LampPresentationDeckSync.deckFiles(in: store.decksDirectoryURL, fileManager: .default)) ?? []
        for file in files {
            guard let data = try? Data(contentsOf: file.url), let header = try? JSONDecoder().decode(Header.self, from: data),
                  let source = header.source, source.id == id, !["scripture", "standalone"].contains(source.kind),
                  // One that reads is of another writing, or a copy made by hand.
                  (try? LampPresentationDeckStore.decode(data)) == nil else { continue }
            self = .nothing(Self.unreadable(header.title))
            return
        }
        self = .makes
    }

    private static func unreadable(_ title: String?) -> String {
        let name = title.flatMap { $0.contains { !$0.isWhitespace } ? "\u{201C}\($0)\u{201D}" : nil } ?? "This presentation"
        return "\(name) can\u{2019}t be opened. Its file may be damaged, or from a later version of Lamp. It was left as it is."
    }
}
