import Foundation
import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// When the provider rows ask a version source, and what they say after
/// (`decisions/0064`).
@MainActor
struct AgentCLIUpdateServiceTests {
    final class World: @unchecked Sendable {
        let temporary = TemporaryDefaults("lamp.cliupdate.")
        private let lock = NSLock()
        private var made: [URL] = []
        /// Asked from the fetch, off the main actor, and read on it.
        var requests: [URL] { lock.withLock { made } }
        func record(_ url: URL) { lock.withLock { made.append(url) } }
        var response: (Data, Int) = (Data(#"{"tag_name":"rust-v0.172.0"}"#.utf8), 200)
        var failure: Error?
        var versionOutput: String? = "codex-cli 0.170.0"
        var resolved = "/Users/someone/.codex/packages/standalone/releases/0.170.0-aarch64-apple-darwin/bin/codex"
        var claudeSettings: Data?
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func service(_ world: World) throws -> AgentCLIUpdateService {
        let defaults = world.temporary.defaults
        return AgentCLIUpdateService(
            defaults: defaults,
            fetch: { url in
                world.record(url)
                if let failure = world.failure { throw failure }
                return world.response
            },
            installation: { _ in
                world.versionOutput.map {
                    .init(launch: URL(fileURLWithPath: "/Users/someone/.local/bin/x"),
                          resolved: URL(fileURLWithPath: world.resolved), versionOutput: $0)
                }
            },
            claudeSettings: { world.claudeSettings },
            now: { world.now }
        )
    }

    @Test func aFreshAnswerAsksNothingAStaleOneAsksOnceAndRefreshForces() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        await service.check(.codex)
        #expect(world.requests.map(\.absoluteString) == ["https://api.github.com/repos/openai/codex/releases/latest"])
        #expect(service.statuses[.codex]?.line == "Version 0.170.0 · 0.172.0 available")

        await service.check(.codex)
        #expect(world.requests.count == 1, "held for six hours")
        world.now += AgentCLIUpdateService.freshFor + 1
        await service.check(.codex)
        #expect(world.requests.count == 2, "asked again once stale")
        await service.check(.codex, force: true)
        #expect(world.requests.count == 3, "Refresh asks")
    }

    @Test func anotherSourceIsNotTakenAtItsWord() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        await service.check(.codex)
        // The same CLI now found in a Homebrew cask: GitHub's answer is not
        // that source's.
        world.resolved = "/opt/homebrew/Caskroom/codex/0.151.0/codex"
        world.response = (Data(#"{"version":"0.172.0"}"#.utf8), 200)
        await service.check(.codex)
        #expect(world.requests.last?.absoluteString == "https://formulae.brew.sh/api/cask/codex.json")
    }

    /// Versions only rise: a newer one found before is still newer when a
    /// check fails. "Up to date" is not kept.
    @Test func aFailureKeepsAvailableButNotUpToDate() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        await service.check(.codex)
        world.failure = URLError(.notConnectedToInternet)
        await service.check(.codex, force: true)
        #expect(service.statuses[.codex]?.buttonTitle == "Update…")

        let other = World()
        defer { other.temporary.remove() }
        other.response = (Data(#"{"tag_name":"rust-v0.170.0"}"#.utf8), 200)
        let second = try self.service(other)
        await second.check(.codex)
        #expect(second.statuses[.codex]?.line == "Version 0.170.0 · up to date")
        other.failure = URLError(.notConnectedToInternet)
        await second.check(.codex, force: true)
        #expect(second.statuses[.codex]?.line == "Version 0.170.0 · couldn’t check for updates")
        await second.check(.codex)
        #expect(other.requests.count == 2, "a failure is not asked again straight away")
    }

    /// A forced check that failed stays failed through the next ordinary
    /// one, which waits out the failure rather than going back to an old
    /// "up to date".
    @Test func aFailureIsNotTurnedBackIntoUpToDate() async throws {
        let world = World()
        defer { world.temporary.remove() }
        world.response = (Data(#"{"tag_name":"rust-v0.170.0"}"#.utf8), 200)
        let service = try service(world)
        await service.check(.codex)
        world.failure = URLError(.notConnectedToInternet)
        await service.check(.codex, force: true)
        await service.check(.codex)
        #expect(service.statuses[.codex]?.line == "Version 0.170.0 · couldn’t check for updates")
        #expect(world.requests.count == 2)
    }

    /// The read after an update never asks, and never says a check failed
    /// that was never made.
    @Test func aReadWithoutAskingClaimsNoFailure() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        await service.check(.codex, asking: false)
        #expect(world.requests.isEmpty)
        #expect(service.statuses[.codex] == .unchecked(installed: try #require(AgentCLIVersion("0.170.0")), why: .notAskedYet))
    }

    /// Two checks at once: the second waits for the first, finds its
    /// answer and asks nothing; both end with the answer shown.
    @Test func overlappingChecksAskOnce() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let gate = Gate()
        let defaults = world.temporary.defaults
        let service = AgentCLIUpdateService(
            defaults: defaults,
            fetch: { url in
                world.record(url)
                await gate.wait()
                return world.response
            },
            installation: { _ in
                .init(launch: URL(fileURLWithPath: "/Users/someone/.local/bin/codex"),
                      resolved: URL(fileURLWithPath: world.resolved), versionOutput: "codex-cli 0.170.0")
            },
            claudeSettings: { nil }, now: { world.now }
        )
        let first = Task { await service.check(.codex) }
        while world.requests.isEmpty { await Task.yield() }
        let second = Task { await service.check(.codex) }
        for _ in 0..<20 { await Task.yield() }
        await gate.open()
        await first.value
        await second.value
        #expect(world.requests.count == 1)
        #expect(service.statuses[.codex]?.line == "Version 0.170.0 · 0.172.0 available")
    }

    /// The cask's own update, from its own Homebrew.
    @Test func aCaskIsUpdatedByItsOwnHomebrew() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        world.resolved = "/opt/homebrew/Caskroom/claude-code/2.1.326/claude"
        world.versionOutput = "2.1.326 (Claude Code)"
        world.response = (Data(#"{"version":"2.1.326"}"#.utf8), 200)
        await service.check(.claude)
        #expect(service.updateCommand(for: .claude) == "/opt/homebrew/bin/brew upgrade --cask claude-code")
        #expect(service.statuses[.claude]?.line == "Version 2.1.326 · up to date on the stable channel",
                "the stable cask is the stable channel, whatever the settings say")
    }

    /// After an update, the version installed now, against the newest
    /// already learned, with no request.
    @Test func theReadAfterAnUpdateAsksNothing() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        await service.check(.codex)
        world.versionOutput = "codex-cli 0.172.0"
        world.resolved = "/Users/someone/.codex/packages/standalone/releases/0.172.0-aarch64-apple-darwin/bin/codex"
        await service.check(.codex, asking: false)
        #expect(world.requests.count == 1)
        #expect(service.statuses[.codex]?.line == "Version 0.172.0 · up to date")
    }

    @Test func antigravityAndACLINotInstalledAreNeverAsked() async throws {
        let world = World()
        defer { world.temporary.remove() }
        world.versionOutput = "1.5.14"
        world.resolved = "/Users/someone/.local/bin/agy"
        let service = try service(world)
        await service.check(.antigravity, force: true)
        #expect(world.requests.isEmpty)
        #expect(service.statuses[.antigravity] == .unchecked(installed: try #require(AgentCLIVersion("1.5.14")), why: .noSource))

        world.versionOutput = nil
        await service.check(.codex, force: true)
        #expect(world.requests.isEmpty)
        #expect(service.statuses[.codex] == nil)
    }

    /// Claude on its stable channel: the stable tag, and an older stable
    /// version is not offered as an update.
    actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// A native Claude on its stable channel is offered no update — it
    /// updates itself, and `claude update` could move it down — even after
    /// a check fails.
    @Test func aStableClaudeIsNeverOfferedAnUpdate() async throws {
        let world = World()
        defer { world.temporary.remove() }
        world.versionOutput = "2.1.332 (Claude Code)"
        world.resolved = "/Users/someone/.local/share/claude/versions/2.1.332"
        world.claudeSettings = Data(#"{"autoUpdatesChannel":"stable"}"#.utf8)
        world.response = (Data(#"{"stable":"2.1.326","latest":"2.1.332"}"#.utf8), 200)
        let service = try service(world)
        await service.check(.claude)
        world.failure = URLError(.notConnectedToInternet)
        await service.check(.claude, force: true)
        #expect(service.statuses[.claude]?.buttonTitle != nil, "the row says the check failed")
        #expect(service.updateCommand(for: .claude) == nil, "and still offers nothing to run")
    }

    /// After the wait, a failure newer than the answer held asks again.
    @Test func aFailureNewerThanTheAnswerAsksAgainAfterTheWait() async throws {
        let world = World()
        defer { world.temporary.remove() }
        let service = try service(world)
        await service.check(.codex)
        world.failure = URLError(.notConnectedToInternet)
        await service.check(.codex, force: true)
        world.failure = nil
        world.now += AgentCLIUpdateService.failureWait + 1
        await service.check(.codex)
        #expect(world.requests.count == 3)
        #expect(service.statuses[.codex]?.line == "Version 0.170.0 · 0.172.0 available")
    }

    @Test func claudesStableChannelNeverOffersADowngrade() async throws {
        let world = World()
        defer { world.temporary.remove() }
        world.versionOutput = "2.1.332 (Claude Code)"
        world.resolved = "/Users/someone/.local/share/claude/versions/2.1.332"
        world.claudeSettings = Data(#"{"autoUpdatesChannel":"stable"}"#.utf8)
        world.response = (Data(#"{"stable":"2.1.326","latest":"2.1.332"}"#.utf8), 200)
        let service = try service(world)
        await service.check(.claude)
        #expect(service.statuses[.claude]?.line == "Version 2.1.332 · up to date on the stable channel")
    }
}
