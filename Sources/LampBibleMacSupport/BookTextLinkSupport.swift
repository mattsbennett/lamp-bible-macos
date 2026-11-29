import Foundation
import LampCore
import LampModuleKit

/// What clicking a stretch of a book's text does, as the URL the book reader
/// puts on it and reads back when it is clicked.
///
/// The text is styled off the main thread and clicked on it, and the only
/// thing a SwiftUI `Text` hands its `OpenURLAction` is the run's `link`, so
/// everything the click needs travels in that URL: a note link carries the
/// passage it falls back to, a place link the web address it falls back to.
public enum BookTextLink: Equatable, Sendable {
    /// A cited passage, previewed in a popover: `lamp-scripture://open`.
    case passage(ScriptureAnnotationLink)
    /// A footnote, opened in its sheet: `lamp-book://footnote?id=`.
    case footnote(id: String)
    /// A cited passage whose annotation names a commentary's note on it: the
    /// note is opened where the app can show it, else the passage previewed
    /// as for a plain citation. `lamp-book://note?place=&sv=&ev=`.
    case note(LampApplicationLink, passage: ScriptureAnnotationLink)
    /// A link naming a place in an installed module: opened there where the
    /// app can, else at its web address if it has one.
    /// `lamp-book://place?to=[&else=]`.
    case place(LampApplicationLink, web: URL?)

    /// The URL a run of a book's resolved text links to, from the roles
    /// `LampBookTextResolver` gave it, or nil for none.
    ///
    /// Where roles overlap, a footnote wins over everything and a citation
    /// over a link, as the reader always drew them. A target the app cannot
    /// turn into a place it can open is no target: a citation then opens its
    /// passage and a link its web address, as a reader that knows no targets
    /// would.
    ///
    /// `moduleID` is the book the text is in, which a target naming no
    /// module points into.
    public static func url(
        passage: LampBookPassage?,
        scriptureTarget: LampLinkTarget?,
        footnote: LampBookFootnoteMark?,
        linkTarget: LampLinkTarget?,
        web: URL?,
        moduleID: String
    ) -> URL? {
        if let footnote {
            return BookTextLink.footnote(id: footnote.id).url
        }
        if let passage {
            guard let scripture = ScriptureAnnotationLink(startReference: passage.start, endReference: passage.end)
            else { return nil }
            if let place = scriptureTarget.flatMap({ placeLink($0, moduleID: moduleID) }) {
                return BookTextLink.note(place, passage: scripture).url
            }
            return BookTextLink.passage(scripture).url
        }
        if let place = linkTarget.flatMap({ placeLink($0, moduleID: moduleID) }) {
            return BookTextLink.place(place, web: web).url
        }
        return web
    }

    /// The place a target in a book goes, if it is one a URL can carry.
    private static func placeLink(_ target: LampLinkTarget, moduleID: String) -> LampApplicationLink? {
        guard let link = LampApplicationLink(target: target, containingKind: "book", containingModuleID: moduleID),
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
        case "note":
            guard let place = parameters["place"].flatMap(Self.place(from:)),
                  let start = parameters["sv"].flatMap(Int.init),
                  let scripture = ScriptureAnnotationLink(
                      startReference: start, endReference: parameters["ev"].flatMap(Int.init)
                  )
            else { return nil }
            self = .note(place, passage: scripture)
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
        case .note(let place, let scripture):
            guard let placeURL = place.placeURL else { return nil }
            return Self.url(host: "note", [
                ("place", placeURL.absoluteString),
                ("sv", String(scripture.startReference)),
                ("ev", String(scripture.endReference)),
            ])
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
