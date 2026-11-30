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
/// A citation's note target (`bookScriptureTarget`) and a link to a
/// commentary's passage are not followed: which note a target means, and
/// what to open when the commentary has none there, is core's to resolve
/// (RichModulesPlan step 6), and the Mac's guesses kept opening the wrong
/// note or an empty pane. Until the Mac takes core's resolver (M4), a
/// citation with a target opens as a plain citation and such a link at its
/// web address.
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
    /// over a link, as the reader always drew them. Only a link's target to
    /// a book is followed (see the type's comment): any other target is no
    /// target, and the link opens its web address, as a reader that knows no
    /// targets would.
    ///
    /// `moduleID` is the module the text is in, which a target naming no
    /// module points into, and `containingKind` its kind, "book" or
    /// "commentary", which a target naming no kind means: in a commentary,
    /// that is a passage of it, which is not followed.
    public static func url(
        passage: LampBookPassage?,
        footnote: LampBookFootnoteMark?,
        linkTarget: LampLinkTarget?,
        web: URL?,
        moduleID: String,
        containingKind: String = "book"
    ) -> URL? {
        if containingKind == "commentary" {
            // A commentary's text, wherever it is drawn: one policy.
            switch CommentaryLink(passage: passage, footnote: footnote, linkTarget: linkTarget, web: web) {
            case .note(let id): return BookTextLink.footnote(id: id).url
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
            return ScriptureAnnotationLink(startReference: passage.start, endReference: passage.end)
                .flatMap { BookTextLink.passage($0).url }
        }
        if let place = linkTarget.flatMap({ placeLink($0, moduleID: moduleID, containingKind: containingKind) }) {
            return BookTextLink.place(place, web: web).url
        }
        return web
    }

    /// The book a target goes to, if it is one a URL can carry.
    private static func placeLink(_ target: LampLinkTarget, moduleID: String, containingKind: String) -> LampApplicationLink? {
        guard let link = LampApplicationLink(target: target, containingKind: containingKind, containingModuleID: moduleID),
              case .book = link,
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
/// for the pane's own text and for its blocks drawn by views alike, from the
/// roles core's resolver gave it (`LampBookTextResolver`, which reads a
/// commentary's cross-references as citations):
///
/// - a note, its marker or the words it covers: the note, over anything else
///   on the same words;
/// - a cited passage, `scripture` or `crossref`: its preview, through the
///   pane;
/// - a link with a web address: the address;
/// - a link to a place with no web address: nothing, plain words. Opening a
///   book's section or a commentary's passage from the pane is not in this
///   cut.
public enum CommentaryLink: Equatable, Sendable {
    case note(id: String)
    case passage(start: Int, end: Int?)
    case web(URL)

    public init?(passage: LampBookPassage?, footnote: LampBookFootnoteMark?, linkTarget: LampLinkTarget?, web: URL?) {
        if let footnote {
            self = .note(id: footnote.id)
        } else if let passage {
            self = .passage(start: passage.start, end: passage.end)
        } else if let web {
            self = .web(web)
        } else {
            return nil
        }
    }
}
