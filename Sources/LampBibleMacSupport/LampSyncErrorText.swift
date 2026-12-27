import Foundation
import LampModuleKit

/// Turns a sync failure into a sentence someone can act on.
///
/// Core's `LampSyncSettingsStore.StoreError` carries no `errorDescription`,
/// so it reaches a person as "LampSyncSettingsStore.StoreError error 2",
/// which says nothing about what happened, whether anything was changed, or
/// what to do next. Each case here answers those three.
public enum LampSyncErrorText {
    public static func sentence(for error: any Error) -> String {
        if let store = error as? LampSyncSettingsStore.StoreError {
            return sentence(for: store)
        }
        return error.localizedDescription
    }

    public static func sentence(for error: LampSyncSettingsStore.StoreError) -> String {
        switch error {
        case .notMigrated:
            """
            The server still holds the older library layout, so the new sync \
            did not run. Nothing was changed. Sync Now, then use the move \
            offered in Sync settings.
            """
        case .unversioned:
            """
            The server did not give the sync file a strong ETag, so it could \
            not be written over safely. Nothing was changed. This is a server \
            setting rather than something Lamp Bible can work around.
            """
        case .tooManyAttempts:
            """
            The sync file could not be written: every attempt was refused, \
            either because another device wrote first each time or because \
            the server did not confirm the write. Nothing was lost — the next \
            sync starts again from whatever is there.
            """
        case .unreadableVersion(let detail):
            """
            The server holds a copy of the sync file this version cannot \
            read, so it was left alone rather than written over: \(detail). \
            Nothing was changed.
            """
        case .versionsNeedAMerge:
            """
            iCloud is holding more than one version of the sync file and this \
            sync had no way to merge them. Nothing was changed. Resolve the \
            conflict in iCloud Drive, then sync again.
            """
        }
    }
}

/// Why the Mac's sync stopped, where the reason is the Mac's own: its
/// settings, its keychain and the Move. The pass's own are core's
/// (`LampSyncLibraryPass.PassError`).
public enum LibrarySyncError: LocalizedError {
    case providerNotConfigured
    case folderNotConfigured
    case invalidWebDAVURL
    /// The keychain refused to hold the WebDAV password.
    case passwordNotStored(OSStatus)
    /// The keychain refused to let the WebDAV password go.
    case passwordNotRemoved(OSStatus)
    /// A password may be stored and could not be read.
    case passwordNotRead(OSStatus)
    /// The stored password was typed for another server than this host.
    case passwordIsForAnotherServer(String)
    /// Sources are only on the server, reached another way than this.
    case offloadsHeldElsewhere
    case missingRemoteRevision(String)
    case archiveUnreadable
    case libraryMovedOn
    case oldLibraryNotKept(String)
    case oldLibraryRefused
    case notMovedYet

    public var errorDescription: String? {
        switch self {
        case .providerNotConfigured: "Choose a sync provider first."
        case .passwordNotStored(let status):
            // Named rather than numbered where macOS has a name for it: the
            // common causes are a locked login keychain or a denied prompt,
            // and both have messages a person can act on.
            """
            Your password could not be saved to the keychain\
            \(SecCopyErrorMessageString(status, nil).map { " (\($0))" } ?? " (error \(status))").
            Sync is otherwise set up; unlock your login keychain and enter it again.
            """
        case .passwordNotRemoved(let status):
            """
            Your password couldn't be removed from the keychain\
            \(SecCopyErrorMessageString(status, nil).map { " (\($0))" } ?? " (error \(status))"). \
            Unlock your login keychain and forget the sync details again.
            """
        case .passwordNotRead(let status):
            """
            Your WebDAV password couldn't be read from the keychain\
            \(SecCopyErrorMessageString(status, nil).map { " (\($0))" } ?? " (error \(status))").
            Lamp didn't sync rather than connect without it. Unlock your login keychain and try again.
            """
        case .passwordIsForAnotherServer(let host):
            """
            The sync address now points at a different server, so Lamp didn't send \
            it your saved password. Check the address, then enter the password for \
            \(host) in Sync settings.
            """
        case .offloadsHeldElsewhere:
            """
            Some sources are only on the server, and Lamp is now set to reach it as \
            a different account from the one they were put there as, so it didn't \
            sync. Sign in as that account again, or download them first.
            """
        case .folderNotConfigured: "Choose an iCloud Drive or local folder for sync."
        case .invalidWebDAVURL: "Enter a valid HTTP or HTTPS WebDAV folder URL."
        case .archiveUnreadable:
            "Sync stopped before publishing because the remote library could not be read. Publishing now would have written over it as though it were not there. Nothing was changed; try again."
        case .missingRemoteRevision(let path):
            "Sync stopped because the server did not provide an ETag for \(path)."
        case .notMovedYet:
            "This library is still in the older layout, so it was not synced. Move it to the new one from Sync settings, after updating Lamp Bible on your other devices."
        case .libraryMovedOn:
            "The library on the server changed after the last sync, so the move was not started. Nothing was changed. Sync Now again, then move."
        case .oldLibraryRefused:
            "The server wouldn't keep a copy of the old library, so the move was not started. Nothing was changed."
        case .oldLibraryNotKept(let path):
            "Lamp couldn't confirm a copy of the old library was kept on the server: “\(path)” there isn't it, so the move was not started. Nothing was changed. If that file is left from an earlier try, move it aside on the server, then move again."
        }
    }
}
