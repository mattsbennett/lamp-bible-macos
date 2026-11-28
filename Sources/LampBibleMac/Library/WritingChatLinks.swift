#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Shows a place a writing chat links to: the document's tab, then the
/// place in it (`lamp-bible-core/Documentation/WritingChatLinksPlan.md`).
///
/// A reference held by the writing's window, so the chat's replies can be
/// handed one stable object: a closure in the environment would differ on
/// every update, and each reply would be laid out again on every keystroke.
@MainActor
final class WritingChatPlaceOpener {
    /// Set by the writing's window, which knows its tabs and editors.
    var open: ((WritingChatDocuments.Place, _ words: String?) -> Void)?
}

private struct WritingChatDocumentsKey: EnvironmentKey {
    static let defaultValue: WritingChatDocuments? = nil
}

private struct WritingChatPlaceOpenerKey: EnvironmentKey {
    static let defaultValue: WritingChatPlaceOpener? = nil
}

extension EnvironmentValues {
    /// The documents of the writing whose chat this is; nil in a reader chat.
    var writingChatDocuments: WritingChatDocuments? {
        get { self[WritingChatDocumentsKey.self] }
        set { self[WritingChatDocumentsKey.self] = newValue }
    }

    var writingChatPlaceOpener: WritingChatPlaceOpener? {
        get { self[WritingChatPlaceOpenerKey.self] }
        set { self[WritingChatPlaceOpenerKey.self] = newValue }
    }
}
