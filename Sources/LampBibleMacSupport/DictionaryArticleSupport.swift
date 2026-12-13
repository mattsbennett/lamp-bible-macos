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

public enum DictionaryPaneSearch {
    public struct Plan: Hashable, Sendable {
        public let entries: Set<LampExactID>
        public let articles: Set<LampExactID>
    }

    public static func plan(query: String, picked: String?, visible: [String], defaults: [String]) -> Plan {
        let all = Set(visible.map(LampExactID.init))
        let selected = picked.map { Set([LampExactID($0)]) }
        return Plan(
            entries: selected ?? (defaults.isEmpty ? all : Set(defaults.map(LampExactID.init))),
            articles: LampStrongsKey.typedKey(query) == nil ? (selected ?? all) : []
        )
    }

    public enum Row: Identifiable, Sendable {
        case entry(LampDictionaryResult)
        case article(LampModuleSearchResult, DictionaryArticlePlace)

        public enum ID: Hashable, Sendable {
            case entry(LampExactID, LampExactID)
            case article(DictionaryArticlePlace)
        }

        public var id: ID {
            switch self {
            case .entry(let entry): .entry(LampExactID(entry.moduleID), LampExactID(entry.entryID))
            case .article(_, let place): .article(place)
            }
        }
    }

    public static func search(_ query: String, plan: Plan, library: LampLibrary) async throws -> [Row] {
        // Both core searches take Set<String>, which merges IDs that differ only in Unicode normalization.
        let entries = try await library.searchDictionaries(query: query, moduleIDs: Set(plan.entries.map(\.string)), limit: 100)
        try Task.checkCancellation()
        guard !plan.articles.isEmpty else { return entries.map(Row.entry) }
        let articles = try await library.searchDictionaryArticles(
            query: query, moduleIDs: Set(plan.articles.map(\.string)), limit: 100
        )
        try Task.checkCancellation()
        return combined(entries: entries, articles: articles, query: query)
    }

    public static func combined(
        entries: [LampDictionaryResult], articles: [LampModuleSearchResult], query: String
    ) -> [Row] {
        // Keep the existing entry order when there is nothing to merge.
        guard !articles.isEmpty else { return entries.map(Row.entry) }
        let kept = LampModuleSearch.entriesBesideArticles(entries, articles: articles, module: \.moduleID, key: \.key)
        let parsed = LampSearchQuery(query)
        // Give the merge the same names, excerpts and streams as library Search.
        let pairs: [(row: Row, hit: LampModuleSearchResult)] = kept.map { entry in
            let senses = entry.everySense
            let definition = senses.map {
                [$0.partOfSpeech, $0.gloss, $0.definition ?? $0.shortDefinition].compactMap { $0 }.joined(separator: ": ")
            }.joined(separator: " • ")
            let hit = LampModuleSearchResult(
                id: entry.id, kind: .dictionary, moduleID: entry.moduleID, moduleName: entry.moduleName,
                title: entry.lemma, subtitle: entry.transliteration,
                snippet: parsed.markedSnippet(definition.isEmpty ? entry.key : definition),
                holdsPhrase: parsed.holdsPhrase(definition), entryKey: entry.key,
                glosses: LampModuleSearch.glossNames(of: senses)
            )
            return (.entry(entry), hit)
        } + articles.compactMap { hit in
            guard let place = DictionaryArticlePlace(searchHit: hit) else { return nil }
            return (.article(hit, place), hit)
        }
        return LampModuleSearch.ranked(
            pairs, by: parsed, limit: 100,
            named: { [$0.hit.title, $0.hit.subtitle ?? ""] + $0.hit.glosses },
            shown: { [$0.hit.snippet] }, holdingPhrase: { $0.hit.holdsPhrase },
            from: { ($0.hit.kind.rawValue, LampModuleSearch.turnStream(of: $0.hit)) }
        ).map(\.row)
    }
}

public struct DictionaryArticleBrowse: Sendable {
    public struct Key: Hashable, Sendable {
        public let moduleID: LampExactID
        public let revision: LampModuleRevision?

        public init(moduleID: LampExactID, revision: LampModuleRevision?) {
            self.moduleID = moduleID
            self.revision = revision
        }
    }

    public struct Division: Identifiable, Sendable {
        public let id: LampExactID?
        public fileprivate(set) var rows: [LampDictionaryArticleSummary]
    }

    public private(set) var divisions: [Division] = []
    public private(set) var next: LampDictionaryReader.BrowseCursor?

    public init() {}

    public static func page(
        library: LampLibrary, moduleID: String, after cursor: LampDictionaryReader.BrowseCursor?
    ) async throws -> LampDictionaryReader.BrowsePage {
        var after = cursor
        while true {
            try Task.checkCancellation()
            let page = try await library.dictionaryArticles(moduleID: moduleID, after: after, limit: 200)
            guard page.divisions.isEmpty, let next = page.next else { return page }
            after = next
        }
    }

    public mutating func append(_ page: LampDictionaryReader.BrowsePage) {
        for division in page.divisions {
            let id = division.name.map(LampExactID.init)
            if let last = divisions.last, last.id == id {
                divisions[divisions.count - 1].rows.append(contentsOf: division.articles)
            } else {
                divisions.append(Division(id: id, rows: division.articles))
            }
        }
        next = page.next
    }
}
