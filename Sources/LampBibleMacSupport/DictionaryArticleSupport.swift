import Foundation
import LampCore
import LampModuleKit

public struct DictionaryArticlePlace: Hashable, Sendable {
    public let moduleID: LampExactID
    public let key: LampExactID
    public let anchor: LampExactID?

    public init(moduleID: String, key: String, anchor: String? = nil) {
        self.moduleID = LampExactID(moduleID)
        self.key = LampExactID(key)
        self.anchor = anchor.map(LampExactID.init)
    }

    public init?(link: LampApplicationLink) {
        guard case let .dictionaryEntry(moduleID, key, anchor) = link else { return nil }
        self.init(moduleID: moduleID, key: key, anchor: anchor)
    }

    public init?(searchHit: LampModuleSearchResult) {
        guard searchHit.opensDictionaryArticle, let link = searchHit.place else { return nil }
        self.init(link: link)
    }

    public init(_ summary: LampDictionaryArticleSummary) {
        self.init(moduleID: summary.moduleID, key: summary.key)
    }

    public var link: LampApplicationLink {
        .dictionaryEntry(moduleID: moduleID.string, key: key.string, anchor: anchor?.string)
    }

    public func sameEntry(as other: Self) -> Bool {
        moduleID == other.moduleID && key == other.key
    }

    // Scroll memory compares strings. Encode the bytes and keep the fields separate.
    public var scrollPassage: String {
        "article." + [moduleID, key].map { Data($0.string.utf8).base64EncodedString() }.joined(separator: ".")
    }

    public static func landing(_ anchor: LampBlockAnchor?) -> BookAnchorLanding {
        guard let anchor else { return BookAnchorLanding(blockIndex: -1) }
        return BookAnchorLanding(
            blockIndex: anchor.block,
            child: anchor.child.map { BookAnchorChildScrollID(block: anchor.block, child: $0) }
        )
    }
}

/// Only the shelf's visible lexicons can answer a reader lookup. A saved
/// preference or picker selection can outlive the module it referred to.
public struct DictionaryPaneSearch: Hashable, Sendable {
    public let entries: Set<LampExactID>

    public init(shelf: LampDictionaryShelf, picked: String?, defaults: [String]) {
        let visible = Set(shelf.lexicons.map(\.id))
        if let picked, visible.contains(LampExactID(picked)) {
            entries = [LampExactID(picked)]
        } else {
            let preferred = visible.intersection(defaults.map(LampExactID.init))
            entries = preferred.isEmpty ? visible : preferred
        }
    }

    public var moduleIDs: Set<String> { Set(entries.map(\.string)) }

    public func search(_ query: String, library: LampLibrary, limit: Int = 100) async throws -> [LampDictionaryResult] {
        guard !entries.isEmpty else { return [] }
        let matches = try await library.searchDictionaries(query: query, moduleIDs: moduleIDs, limit: limit)
        try Task.checkCancellation()
        return matches.filter { entries.contains(LampExactID($0.moduleID)) }
    }

    public func exact(_ keys: [String], library: LampLibrary) async throws -> [LampDictionaryResult] {
        guard !entries.isEmpty else { return [] }
        let matches = try await library.dictionaryEntries(keys: keys, moduleIDs: moduleIDs)
        try Task.checkCancellation()
        return matches.filter { entries.contains(LampExactID($0.moduleID)) }
    }
}

public struct DictionaryBrowseKey: Hashable, Sendable {
    public let moduleID: LampExactID
    public let revision: LampModuleRevision?

    public init(moduleID: LampExactID, revision: LampModuleRevision?) {
        self.moduleID = moduleID
        self.revision = revision
    }
}

extension LampDictionaryArticleList {
    public static func page(
        library: LampLibrary, moduleID: String, after cursor: LampDictionaryReader.BrowseCursor?
    ) async throws -> LampDictionaryReader.BrowsePage? {
        try await nextPage(after: cursor) { after in
            try await library.dictionaryArticles(moduleID: moduleID, after: after, limit: 200)
        }
    }
}
