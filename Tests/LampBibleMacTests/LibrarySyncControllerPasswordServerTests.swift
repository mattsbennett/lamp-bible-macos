import Foundation
import LampBibleMacSupport
import LampCore
@testable import LampModuleKit
import Testing
@testable import LampBibleMac

/// The saved password goes only to the server it was typed for.
extension LibrarySyncControllerPassTests {
    private static let elsewhere = "https://elsewhere.invalid/dav/"

    /// The passwords a pass connected with, "none" for no sign-in.
    private func passwordsSent(_ harness: SyncHarness, by controller: LibrarySyncController? = nil) async -> Set<String> {
        let before = harness.server.connections.count
        _ = await (controller ?? harness.controller).sync(library: harness.library)
        return Set(harness.server.connections.dropFirst(before).map { $0.password ?? "none" })
    }

    private func relaunched(_ harness: SyncHarness) -> LibrarySyncController {
        let server = harness.server
        return LibrarySyncController(
            defaults: harness.defaults, passwords: harness.passwords.seam,
            makeWebDAVStore: { server.store(at: $0, credentials: $1) })
    }

    @Test(arguments: [
        elsewhere, "http://lamp.invalid/dav/", "https://lamp.invalid:8443/dav/", "https://lamp.invalid.example/dav/",
    ])
    func anotherServerIsNotSentTheSavedPassword(_ address: String) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        await controller.askWhetherPasswordIsStored()
        #expect(controller.passwordPrompt == "••••••••")

        controller.endpoint = address
        #expect(await passwordsSent(harness) == [])
        let host = try #require(URL(string: address)?.host())
        #expect(controller.errorMessage?.contains("enter the password for \(host)") == true)
        #expect(controller.passwordPrompt == "Needed for this server")
        // Nor by a probe, or Lamp opened again.
        let before = harness.server.connections.count
        harness.defaults.set(true, forKey: "sync.automatic")
        controller.remoteCheckQuiet = 0
        _ = await controller.syncRemoteChangesIfAny(library: harness.library)
        let next = relaunched(harness)
        _ = await next.syncRemoteChangesIfAny(library: harness.library)
        #expect(await passwordsSent(harness, by: next) == [])
        #expect(harness.server.connections.count == before)

        // Typed for it, it is used there, after a relaunch too.
        #expect(controller.updateWebDAVPassword("theirs"))
        #expect(controller.passwordPrompt == "••••••••")
        #expect(await passwordsSent(harness) == ["theirs"])
        #expect(await passwordsSent(harness, by: relaunched(harness)) == ["theirs"])
        // And not at the first server any more.
        controller.endpoint = SyncHarness.endpoint
        #expect(await passwordsSent(harness) == [])
    }

    /// A mistyped address put right asks for nothing.
    @Test func theFirstServerAgainUsesThePasswordItHad() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        for address in [Self.elsewhere, "https://third.invalid/", "not an address", "", SyncHarness.endpoint] {
            harness.controller.endpoint = address
            #expect(await passwordsSent(harness) == (address == SyncHarness.endpoint ? [SyncHarness.password] : []))
        }
        #expect(harness.passwords.writes.isEmpty)
    }

    @Test(arguments: ["https://lamp.invalid/other/", "HTTPS://Lamp.Invalid:443/dav/"])
    func anotherFolderOnTheServerKeepsThePassword(_ address: String) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.controller.endpoint = address
        #expect(await passwordsSent(harness) == [SyncHarness.password])
    }

    /// With no username there is nobody to ask for the password of.
    @Test func aServerWithNoSignInIsReachedWithoutThePassword() async throws {
        let harness = try SyncHarness(username: "")
        defer { harness.tearDown() }
        await harness.controller.askWhetherPasswordIsStored()
        harness.controller.endpoint = Self.elsewhere
        #expect(harness.controller.passwordPrompt == "Not set")
        #expect(await passwordsSent(harness) == ["none"])
    }

    /// Nor by the Move, or where a source's bytes are read back.
    @Test func noPathToAServerWithNoSignInSendsThePassword() async throws {
        let harness = try SyncHarness(username: "")
        defer { harness.tearDown() }
        let controller = harness.controller!
        controller.endpoint = Self.elsewhere
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        #expect(await !controller.sync(library: harness.library))
        try #require(controller.moveOffer == .migrate)
        #expect(await controller.move(library: harness.library), "\(controller.errorMessage ?? "")")
        #expect(await controller.sync(library: harness.library))
        #expect(controller.offloadObservation()?.account == "")
        let look = try #require(controller.offloadObservation())
        #expect(controller.isStillTheLook(look))
        #expect(!harness.server.connections.isEmpty && harness.server.connections.allSatisfy { $0.password == nil })
    }

    /// The server is named with the password, in the one write that keeps it.
    @Test func aSavedPasswordNamesTheServerTypedBesideIt() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.controller.typedEndpoint = Self.elsewhere
        #expect(harness.controller.updateWebDAVPassword("theirs"))
        #expect(harness.passwords.server == "https://elsewhere.invalid:443")
        // Lamp stopped before the address followed: the last server isn't sent it.
        harness.defaults.set(SyncHarness.endpoint, forKey: "sync.webdav.endpoint")
        #expect(await passwordsSent(harness, by: relaunched(harness)) == [])
    }

    @Test(arguments: ["elsewhere.invalid/dav/", "", "ftp://elsewhere.invalid/", "https://elsewhere.invalid:65536/"])
    func aPasswordIsNotKeptBesideAnAddressWithNoServer(_ address: String) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        controller.typedEndpoint = address
        controller.typedPassword = "theirs"
        #expect(!controller.saveTypedDetails() && controller.errorMessage != nil)
        #expect(controller.typedPassword == "theirs" && controller.typedEndpoint == address)
        #expect(harness.passwords.writes.isEmpty)
        #expect(await passwordsSent(harness) == [SyncHarness.password])
        controller.typedEndpoint = Self.elsewhere
        #expect(controller.saveTypedDetails())
        #expect(await passwordsSent(harness) == ["theirs"])
    }

    /// Kept by an earlier version, with the address gone by the time this one
    /// opened: nobody can say whose it is.
    @Test(arguments: ["", "lamp.invalid/dav/"])
    func aPasswordNobodyCanPlaceIsAskedForAgain(_ address: String) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.defaults.removeObject(forKey: "sync.webdav.unnamedPasswordServer")
        harness.defaults.set(address, forKey: "sync.webdav.endpoint")
        let controller = relaunched(harness)
        controller.endpoint = Self.elsewhere
        #expect(await passwordsSent(harness, by: controller) == [])
        #expect(await passwordsSent(harness, by: relaunched(harness)) == [])
    }

    @Test(arguments: [true, false])
    func aPasswordThatCouldNotBeForgottenGoesToNoOtherServer(namesItsServer: Bool) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        if namesItsServer { #expect(controller.updateWebDAVPassword(SyncHarness.password)) }
        harness.passwords.refusesToStore = true
        controller.forgetSyncDetails()
        #expect(controller.errorMessage != nil, "the reader is told it is still there")
        controller.username = SyncHarness.username
        controller.endpoint = Self.elsewhere
        controller.provider = .webDAV
        #expect(await passwordsSent(harness) == [])
    }

    @Test func thePromptIsAboutTheAddressShown() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        await controller.askWhetherPasswordIsStored()
        controller.typedEndpoint = Self.elsewhere
        #expect(controller.passwordPrompt == "Needed for this server")
        controller.typedUsername = ""
        #expect(controller.passwordPrompt == "Not set")
        controller.typedEndpoint = SyncHarness.endpoint
        #expect(controller.passwordPrompt == "••••••••")
        controller.forgetSyncDetails()
        #expect(controller.passwordPrompt == "Not set")
    }

    /// An address that parses to nowhere would leave the sources behind too.
    @Test(arguments: ["https://lamp.invalid:bad/dav/", ""])
    func aLockedAddressCannotBeSpoiled(_ address: String) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        harness.defaults.set(try JSONEncoder().encode(OffloadLock(
            source: SyncHarness.source, account: "user:" + SyncHarness.username)), forKey: "sync.offloadLock")
        controller.endpoint = address
        #expect(controller.endpoint == SyncHarness.endpoint && controller.errorMessage != nil)
    }

    /// Another copy of Lamp shares these settings, and can change the address
    /// while this one waits for the keychain.
    @Test func thePasswordIsJudgedByTheAddressItIsSentTo() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        nonisolated(unsafe) let defaults = harness.defaults
        harness.defaults.set(true, forKey: "sync.automatic")
        harness.controller.remoteCheckQuiet = 0
        for probing in [false, true] {
            harness.controller.endpoint = Self.elsewhere
            harness.passwords.onRead = { defaults.set(SyncHarness.endpoint, forKey: "sync.webdav.endpoint") }
            if probing {
                _ = await harness.controller.syncRemoteChangesIfAny(library: harness.library)
            } else {
                _ = await harness.controller.sync(library: harness.library)
            }
            harness.passwords.onRead = nil
        }
        let elsewhere = harness.server.connections.filter { $0.url.absoluteString == Self.elsewhere }
        #expect(elsewhere.allSatisfy { $0.password == nil })
    }

    /// The keychain refuses a password for one server, and the reader goes
    /// back to the last with it still in its field.
    @Test func aPasswordNotSavedForOneServerIsNotSavedForAnother() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        controller.typedEndpoint = Self.elsewhere
        controller.typedPassword = "theirs"
        harness.passwords.refusesToStore = true
        #expect(!controller.saveTypedDetails())
        harness.passwords.refusesToStore = false
        controller.typedEndpoint = SyncHarness.endpoint
        controller.finishTypedDetails()
        #expect(harness.passwords.writes.isEmpty && controller.typedPassword.isEmpty)
        #expect(await passwordsSent(harness) == [SyncHarness.password])
        // Saved again for the server it was typed for, or typed again, it is.
        for typesItAgain in [false, true] {
            controller.typedEndpoint = Self.elsewhere
            controller.typedPassword = "theirs"
            harness.passwords.refusesToStore = true
            #expect(!controller.saveTypedDetails())
            harness.passwords.refusesToStore = false
            if typesItAgain {
                controller.typedEndpoint = SyncHarness.endpoint
                controller.typedPassword = "mine"
            }
            #expect(controller.saveTypedDetails())
            #expect(await passwordsSent(harness) == [typesItAgain ? "mine" : "theirs"])
        }
    }

    /// The keychain can hold a second item, from a restored one.
    @Test func afterForgettingAnUnnamedPasswordHasNoServer() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.controller.forgetSyncDetails()
        harness.passwords.password = "another"
        let controller = relaunched(harness)
        controller.username = SyncHarness.username
        controller.endpoint = SyncHarness.endpoint
        controller.provider = .webDAV
        #expect(await passwordsSent(harness, by: controller) == [])
    }
    /// A source is removed here on this answer.
    @Test func aLookIsOverWhereTheAddressChangesAsThePasswordIsRead() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        try #require(await controller.sync(library: harness.library))
        let look = try #require(controller.offloadObservation())
        #expect(controller.isStillTheLook(look))
        nonisolated(unsafe) let defaults = harness.defaults
        harness.passwords.onRead = { defaults.set("https://lamp.invalid/other/", forKey: "sync.webdav.endpoint") }
        #expect(!controller.isStillTheLook(look))
    }

    /// Sync Now stops rather than going on without the password it was shown.
    @Test func syncNowDoesNotGoOnWithoutARefusedPassword() async throws {
        let harness = try SyncHarness(username: "", password: nil)
        defer { harness.tearDown() }
        let controller = harness.controller!
        harness.passwords.refusesToStore = true
        controller.typedPassword = "theirs"
        #expect(!controller.saveTypedDetails())
        controller.typedEndpoint = Self.elsewhere
        #expect(!controller.saveTypedDetails())
        #expect(controller.errorMessage?.contains("elsewhere.invalid") == true)
        #expect(controller.typedPassword.isEmpty && controller.endpoint == SyncHarness.endpoint)
        #expect(controller.saveTypedDetails(), "with the field now empty, the reader can go on")
        #expect(controller.endpoint == Self.elsewhere)
    }
}
