import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Where a link in a book's text that names a place in the app is opened,
/// such as another book's section or a commentary's note: a view that can
/// show the place opens it, and calls `otherwise` when it cannot, which may
/// be once it has looked — whether a book still has the section is a read.
/// The default opens nothing, so the text opens every link its own way.
struct BookLinkActions {
    @MainActor static var commandClick: Bool {
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.command)
    }

    /// A reader host handles direct dictionary URLs as well as the
    /// structured targets encoded by BookTextLink.
    var opensDictionaryURLs = false
    var bookURLFallback: (@MainActor (LampApplicationLink) -> Void)?
    var open: @MainActor (_ link: LampApplicationLink, _ otherwise: @escaping @MainActor () -> Void) -> Void = {
        $1()
    }
    /// Any other link in the text was followed — a citation, a footnote, a
    /// web address — which overtakes a place still being looked up, as a
    /// newer place link does: the older one then neither moves the reader
    /// nor opens its web address.
    var followed: @MainActor () -> Void = {}
    /// Where a cited passage is previewed, when the text's host previews it
    /// itself: nil for the text's own popover. A commentary block is hosted
    /// outside the app's SwiftUI tree, where that popover's library is not,
    /// so the pane previews it as it previews a citation in its own text.
    var previewPassage: (@MainActor (ScriptureAnnotationLink) -> Void)? = nil
    /// A see-note citation followed: its note, and `otherwise` previewing
    /// the cited passage where none opens. Nil opens it as any place
    /// (`open`).
    var openCitation: (@MainActor (_ link: LampApplicationLink, _ cited: ScriptureAnnotationLink, _ otherwise: @escaping @MainActor () -> Void) -> Void)? = nil
}

extension EnvironmentValues {
    @Entry var bookLinkActions = BookLinkActions()
}

extension DictionaryArticlePlace {
    init?(url: URL) {
        guard let link = LampApplicationLink(url: url) else { return nil }
        self.init(link: link)
    }
}
