import LampCore
import SwiftUI

/// Where a link in a book's text that names a place in the app is opened,
/// such as another book's section or a commentary's note: a view that can
/// show the place opens it and returns true. No view sets one yet, so every
/// link gets the default, which opens nothing and returns false.
struct BookLinkActions {
    var open: @MainActor (LampApplicationLink) -> Bool = { _ in false }
}

extension EnvironmentValues {
    @Entry var bookLinkActions = BookLinkActions()
}
