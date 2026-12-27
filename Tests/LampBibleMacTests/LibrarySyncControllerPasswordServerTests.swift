import Foundation
import LampBibleMacSupport
import LampCore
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
        // Nor by a probe, a move, or Lamp opened again.
        let before = harness.server.connections.count
        _ = await controller.syncRemoteChangesIfAny(library: harness.library)
        #expect(await passwordsSent(harness, by: relaunched(harness)) == [])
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

    @Test(arguments: ["https://lamp.invalid/other/", "https://Lamp.Invalid:443/dav/"])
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
        harness.controller.endpoint = Self.elsewhere
        #expect(harness.controller.passwordPrompt == "Not set")
        #expect(await passwordsSent(harness) == ["none"])
    }

    /// One saved before any address is for the first one given.
    @Test func aPasswordSavedBeforeTheAddressIsForTheFirstOne() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        controller.forgetSyncDetails()
        #expect(controller.updateWebDAVPassword("early"))
        controller.username = SyncHarness.username
        controller.provider = .webDAV
        controller.endpoint = Self.elsewhere
        #expect(await passwordsSent(harness) == ["early"])
        controller.endpoint = SyncHarness.endpoint
        #expect(await passwordsSent(harness) == [])
    }
}
