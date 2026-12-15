import Foundation

/// Owns one fresh domain. Keep the owner until all clients of the suite are done.
final class TemporaryDefaults {
    let name: String
    let defaults: UserDefaults
    private var removed = false

    init(_ prefix: String) {
        precondition(!prefix.contains("/"))
        name = prefix + UUID().uuidString
        defaults = UserDefaults(suiteName: name)!
    }

    func remove() {
        guard !removed else { return }
        removed = true
        defaults.removePersistentDomain(forName: name)
        defaults.synchronize()
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(name).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else { return }

        // cfprefsd can rewrite the empty plist seconds after synchronize().
        // Have a second client read the cleared domain before unlinking it.
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        reader.arguments = ["read", name]
        reader.standardOutput = FileHandle.nullDevice
        reader.standardError = FileHandle.nullDevice
        // waitUntilExit pumps the run loop and can reenter main-actor tests during cleanup.
        let exited = DispatchSemaphore(value: 0)
        reader.terminationHandler = { _ in exited.signal() }
        if (try? reader.run()) != nil { exited.wait() }
        _ = unlink(plist.path)
    }

    deinit { remove() }
}
