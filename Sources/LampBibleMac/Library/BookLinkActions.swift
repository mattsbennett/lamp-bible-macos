import LampCore
import SwiftUI

/// Where a link in a book's text that names a place in the app is opened,
/// such as another book's section or a commentary's note: a view that can
/// show the place opens it, and calls `otherwise` when it cannot, which may
/// be once it has looked — whether a book still has the section is a read.
/// The default opens nothing, so the text opens every link its own way.
struct BookLinkActions {
    var open: @MainActor (_ link: LampApplicationLink, _ otherwise: @escaping @MainActor () -> Void) -> Void = {
        $1()
    }
}

extension EnvironmentValues {
    @Entry var bookLinkActions = BookLinkActions()
}
