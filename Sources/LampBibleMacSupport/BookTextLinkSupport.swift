import Foundation
import LampCore
import LampModuleKit

/// What clicking a stretch of a book's text does, as the URL the book reader
/// puts on it and reads back when it is clicked.
///
/// The text is styled off the main thread and clicked on it, and the only
/// thing a SwiftUI `Text` hands its `OpenURLAction` is the run's `link`, so
/// everything the click needs travels in that URL: a place link carries the
/// web address it falls back to.
///
/// A link to a place and a citation's note target (`bookScriptureTarget`)
/// are followed in both kinds of text, and read by core's resolver when
/// clicked: in a commentary's by the commentary's policy (`CommentaryLink`);
/// in a book's, a see-note citation is a place whose fallback is its own
/// preview (the owner's call, M4), so a note the resolver does not find
/// opens the passage as before.
public enum BookTextLink: Equatable, Sendable {
    /// A cited passage, previewed in a popover: `lamp-scripture://open`.
    case passage(ScriptureAnnotationLink)
    /// A footnote, opened in its sheet: `lamp-book://footnote?id=`.
    case footnote(id: String)
    /// A link naming a section of an installed book: opened there where the
    /// app can, else at its web address if it has one.
    /// `lamp-book://place?to=[&else=]`.
    case place(LampApplicationLink, web: URL?)

    /// The URL a run of a book's resolved text links to, from the roles
    /// `LampBookTextResolver` gave it, or nil for none.
    ///
    /// Where roles overlap, a footnote wins over everything and a citation
    /// over a link, as the reader always drew them. A link's target to a
    /// place, or a citation's to a note, is followed (see the type's
    /// comment); a target naming no place is no target, and the link opens
    /// its web address, as a reader that knows no targets would.
    ///
    /// `moduleID` is the module the text is in, which a target naming no
    /// module points into, and `containingKind` its kind, "book" or
    /// "commentary", which a target naming no kind means: in a commentary,
    /// that is a passage of it, which is not followed.
    public static func url(
        passage: LampBookPassage?,
        footnote: LampBookFootnoteMark?,
        linkTarget: LampLinkTarget?,
        scriptureTarget: LampLinkTarget? = nil,
        web: URL?,
        moduleID: String,
        containingKind: String = "book"
    ) -> URL? {
        if containingKind == "commentary" {
            // A commentary's text, wherever it is drawn: one policy, and one
            // encoding of a place, which the pane's own text writes too.
            switch CommentaryLink(
                passage: passage, footnote: footnote, linkTarget: linkTarget, scriptureTarget: scriptureTarget,
                web: web, moduleID: moduleID
            ) {
            case .note(let id): return BookTextLink.footnote(id: id).url
            case .place(let place, let web): return BookTextLink.place(place, web: web).url
            case .passage(let start, let end):
                return ScriptureAnnotationLink(startReference: start, endReference: end).flatMap { BookTextLink.passage($0).url }
            case .web(let url): return url
            case nil: return nil
            }
        }
        if let footnote {
            return BookTextLink.footnote(id: footnote.id).url
        }
        if let passage {
            let preview = ScriptureAnnotationLink(startReference: passage.start, endReference: passage.end)
                .flatMap { BookTextLink.passage($0).url }
            // A see-note citation opens the note, its preview the fallback.
            if let note = scriptureTarget.flatMap({ placeLink($0, moduleID: moduleID, containingKind: containingKind) }) {
                return BookTextLink.place(note, web: preview).url
            }
            return preview
        }
        if let place = linkTarget.flatMap({ placeLink($0, moduleID: moduleID, containingKind: containingKind) }) {
            return BookTextLink.place(place, web: web).url
        }
        return web
    }

    /// The place a target goes to, a book's section or a commentary's note
    /// or front matter, if it is one a URL can carry.
    private static func placeLink(_ target: LampLinkTarget, moduleID: String, containingKind: String) -> LampApplicationLink? {
        guard let link = LampApplicationLink(target: target, containingKind: containingKind, containingModuleID: moduleID),
              link.placeURL != nil
        else { return nil }
        return link
    }

    public init?(url: URL) {
        if let scripture = ScriptureAnnotationLink(url: url) {
            self = .passage(scripture)
            return
        }
        guard url.scheme?.lowercased() == "lamp-book",
              let parameters = Self.parameters(of: url)
        else { return nil }
        switch url.host?.lowercased() {
        case "footnote":
            guard let id = parameters["id"] else { return nil }
            self = .footnote(id: id)
        case "place":
            guard let place = parameters["to"].flatMap(Self.place(from:)) else { return nil }
            let web = parameters["else"].flatMap(URL.init(string:))
            if parameters["else"] != nil, web == nil { return nil }
            self = .place(place, web: web)
        default:
            return nil
        }
    }

    /// The passage a see-note citation carries as its fallback, or a
    /// citation's own: what a run's address shows of a cited passage
    /// whichever way it is written, so a reference drawn as either is not
    /// appended again (Codex, round 3).
    public static func citedPassage(of url: URL) -> ScriptureAnnotationLink? {
        switch BookTextLink(url: url) {
        case .passage(let scripture)?:
            return scripture
        case .place(_, let web?)?:
            if case .passage(let scripture)? = BookTextLink(url: web) { return scripture }
            return nil
        default:
            return nil
        }
    }

    public var url: URL? {
        switch self {
        case .passage(let scripture):
            return scripture.url
        case .footnote(let id):
            return Self.url(host: "footnote", [("id", id)])
        case .place(let place, let web):
            guard let placeURL = place.placeURL else { return nil }
            return Self.url(host: "place", [("to", placeURL.absoluteString), ("else", web?.absoluteString)])
        }
    }

    /// A place link read back, only as one of the places a URL can carry:
    /// a book's own web link could otherwise name any app link here.
    private static func place(from text: String) -> LampApplicationLink? {
        guard let url = URL(string: text),
              let link = LampApplicationLink(url: url), link.placeURL != nil
        else { return nil }
        return link
    }

    /// Every value encoded but for unreserved characters: left to
    /// `queryItems`, a `&`, `=` or `+` in a module ID or a nested URL would
    /// read back as another parameter or a space.
    private static let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    private static func url(host: String, _ items: [(String, String?)]) -> URL? {
        var components = URLComponents()
        components.scheme = "lamp-book"
        components.host = host
        components.percentEncodedQuery = items.compactMap { name, value in
            value.map { "\(name)=\($0.addingPercentEncoding(withAllowedCharacters: unreserved) ?? $0)" }
        }.joined(separator: "&")
        return components.url
    }

    /// The query's values by name, each decoded once; nil for a query with a
    /// name given twice or a value that does not decode, which this reader
    /// never writes.
    private static func parameters(of url: URL) -> [String: String]? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var parameters: [String: String] = [:]
        for pair in (components.percentEncodedQuery ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let name = parts[0].removingPercentEncoding,
                  let value = parts[1].removingPercentEncoding,
                  parameters[name] == nil
            else { return nil }
            parameters[name] = value
        }
        return parameters
    }
}

/// What a stretch of a commentary's text does when clicked, the one policy
/// for the pane's own text, its blocks drawn by views and its notes alike,
/// from the roles core's resolver gave it (`LampBookTextResolver`, which
/// reads a commentary's cross-references as citations). In this order:
///
/// - a note, its marker or the words it covers: the note, over anything else
///   on the same words;
/// - a place: a link's target, or a citation's note (a see-note citation,
///   the owner's call), as a place a URL can carry (`LampApplicationLink`'s
///   `placeURL`): a note, a front-matter section or a block in either, or a
///   book's section. Read when clicked, by core's resolver; a citation whose
///   note the resolver does not find opens its passage's preview, as
///   before. A target naming no module is a place in `moduleID`;
/// - a cited passage, `scripture` or `crossref`: its preview, through the
///   pane;
/// - a link with a web address: the address;
/// - anything else: nothing, plain words.
public enum CommentaryLink: Equatable, Sendable {
    case note(id: String)
    /// A place, and what it falls back to where it opens nothing: a link's
    /// web address, or a see-note citation's own passage
    /// (`BookTextLink.passage`'s address, `citedPassage`).
    case place(LampApplicationLink, web: URL?)
    case passage(start: Int, end: Int?)
    case web(URL)

    public init?(
        passage: LampBookPassage?, footnote: LampBookFootnoteMark?, linkTarget: LampLinkTarget?,
        scriptureTarget: LampLinkTarget? = nil, web: URL?, moduleID: String = ""
    ) {
        func place(_ target: LampLinkTarget?) -> LampApplicationLink? {
            guard let target,
                  let link = LampApplicationLink(target: target, containingKind: "commentary", containingModuleID: moduleID),
                  link.placeURL != nil
            else { return nil }
            return link
        }
        if let footnote {
            self = .note(id: footnote.id)
        } else if let link = place(linkTarget) {
            self = .place(link, web: web)
        } else if let passage, let link = place(scriptureTarget) {
            // A see-note citation carries its own passage, the fallback
            // where no note opens or the link cannot be read (Codex,
            // round 3).
            self = .place(link, web: ScriptureAnnotationLink(startReference: passage.start, endReference: passage.end)
                .flatMap { BookTextLink.passage($0).url })
        } else if let passage {
            self = .passage(start: passage.start, end: passage.end)
        } else if let web {
            self = .web(web)
        } else {
            return nil
        }
    }
}
