import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

/// Turns what core says a stretch of a book's text *is* into how this app draws
/// it, and into what clicking it does.
///
/// `LampBookTextResolver` sets Foundation's own attributes for what they can
/// say — emphasis, a link to the web — and the roles in
/// `AttributeScopes.LampBookAttributes` for what they cannot: a citation, a
/// footnote, an original-language word, underlining. It deliberately attaches
/// no link to the first three, because the URL that reaches a reader's own
/// handler is the app's business, not the book's.
enum BookReaderTextStyling {
    /// `moduleID` is the book the text is in, which a link target naming no
    /// module points into. Nothing here reads it yet.
    static func styled(_ resolved: AttributedString, moduleID: String) -> AttributedString {
        var value = resolved
        // The roles are read off first: the ranges then belong to the string
        // being changed, and attributes are all that changes, so they stay
        // good for the whole pass.
        let roles = value.runs.map {
            (
                range: $0.range,
                passage: $0.bookScripture,
                footnote: $0.bookFootnote,
                originalLanguage: $0.bookOriginalLanguage,
                isUnderlined: $0.bookUnderline == true
            )
        }

        for role in roles {
            if let passage = role.passage {
                value[role.range].link = ScriptureAnnotationLink(
                    startReference: passage.start,
                    endReference: passage.end
                )?.url
            }
            if let footnote = role.footnote {
                value[role.range].link = makeFootnoteURL(footnote.id)
                if footnote.isMarker {
                    value[role.range].font = .caption
                    value[role.range].baselineOffset = 4
                }
            }
            if role.originalLanguage != nil {
                value[role.range].underlineStyle = .single
                value[role.range].foregroundColor = .lampOriginalLanguage
            }
            if role.isUnderlined {
                value[role.range].underlineStyle = .single
            }
        }
        // Last, as it moves the ranges the roles were read at: Hebrew
        // followed by "1 Kgs" would otherwise draw the 1 before the Hebrew.
        LampBidiNumbers.holdLeftToRight(in: &value)
        return value
    }

    static func makeFootnoteURL(_ id: String) -> URL? {
        var components = URLComponents()
        components.scheme = "lamp-book"
        components.host = "footnote"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url
    }
}
