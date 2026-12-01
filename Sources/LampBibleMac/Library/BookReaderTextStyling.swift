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
/// footnote, an original-language word, underlining, small capitals, and the
/// place in the app a citation or a link names. It deliberately attaches no
/// link to the first three, because the URL that reaches a reader's own
/// handler is the app's business, not the book's: `BookTextLink` says which.
///
/// This runs off the main thread, so it sets no font a reader's text size
/// would change: small capitals are left as the book's role for
/// `BookInlineText` to draw on the main thread, in the font it is given there.
enum BookReaderTextStyling {
    /// `moduleID` is the module the text is in, which a link target naming
    /// no module points into, and `containingKind` what kind it is, "book"
    /// or "commentary", which a target naming no kind means.
    static func styled(_ resolved: AttributedString, moduleID: String, containingKind: String = "book") -> AttributedString {
        var value = resolved
        // The roles are read off first: the ranges then belong to the string
        // being changed, and attributes are all that changes, so they stay
        // good for the whole pass.
        let roles = value.runs.map {
            (
                range: $0.range,
                link: BookTextLink.url(
                    passage: $0.bookScripture,
                    footnote: $0.bookFootnote,
                    linkTarget: $0.bookLinkTarget,
                    scriptureTarget: $0.bookScriptureTarget,
                    web: $0.link,
                    moduleID: moduleID,
                    containingKind: containingKind
                ),
                footnote: $0.bookFootnote,
                originalLanguage: $0.bookOriginalLanguage,
                isUnderlined: $0.bookUnderline == true
            )
        }

        for role in roles {
            value[role.range].link = role.link
            if let footnote = role.footnote {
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
}
