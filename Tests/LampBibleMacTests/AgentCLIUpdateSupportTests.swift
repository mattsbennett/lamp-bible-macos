import Foundation
import Testing
@testable import LampBibleMacSupport

struct AgentCLIUpdateSupportTests {
    private func version(_ text: String) throws -> AgentCLIVersion { try #require(AgentCLIVersion(text)) }

    /// What each CLI's `--version` printed on the owner's Mac, 2026-11-28.
    @Test func theInstalledVersionIsReadFromEachCLIsOwnOutput() throws {
        #expect(AgentCLIVersion.installed(fromVersionOutput: "codex-cli 0.170.0") == (try version("0.170.0")))
        #expect(AgentCLIVersion.installed(fromVersionOutput: "2.1.332 (Claude Code)\n") == (try version("2.1.332")))
        #expect(AgentCLIVersion.installed(fromVersionOutput: "opencode v2.0.32") == (try version("2.0.32")))
        #expect(AgentCLIVersion.installed(fromVersionOutput: "1.5.14") == (try version("1.5.14")))
        #expect(AgentCLIVersion.installed(fromVersionOutput: "command not found") == nil)
    }

    @Test func versionsCompareAsTheirSourcesWriteThem() throws {
        #expect(try version("rust-v0.172.0") > version("0.170.0"))
        #expect(try version("1.5.19,4821414830800896") == version("1.5.19"))
        #expect(try version("2.4") == version("2.4.0"))
        #expect(try version("2.0.0-beta.1") < version("2.0.0"))
        #expect(try version("2.0.0-beta.2") > version("2.0.0-beta.1"))
        #expect(try version("2.1.326") < version("2.1.332"))
        #expect(AgentCLIVersion("latest") == nil)
    }

    /// This Mac's own installs, and the shapes the others take.
    @Test func theInstallIsReadFromWhereTheExecutableIs() {
        let home = "/Users/someone"
        #expect(AgentCLIInstallMethod.of(.claude, resolved: "\(home)/.local/share/claude/versions/2.1.332", launch: "\(home)/.local/bin/claude") == .native)
        #expect(AgentCLIInstallMethod.of(.codex, resolved: "\(home)/.codex/packages/standalone/releases/0.170.0-aarch64-apple-darwin/bin/codex", launch: "\(home)/.local/bin/codex") == .native)
        #expect(AgentCLIInstallMethod.of(.openCode, resolved: "\(home)/.opencode/bin/opencode", launch: "\(home)/.opencode/bin/opencode") == .native)
        #expect(AgentCLIInstallMethod.of(.codex, resolved: "/opt/homebrew/Caskroom/codex/0.151.0/codex-aarch64-apple-darwin", launch: "/opt/homebrew/bin/codex") == .homebrewCask("codex"))
        #expect(AgentCLIInstallMethod.of(.openCode, resolved: "/opt/homebrew/Cellar/opencode/2.4.1/bin/opencode", launch: "/opt/homebrew/bin/opencode") == .homebrewFormula("opencode"))
        #expect(AgentCLIInstallMethod.of(.codex, resolved: "/usr/local/lib/node_modules/@openai/codex/bin/codex.js", launch: "/usr/local/bin/codex") == .npm(package: "@openai/codex"))
        #expect(AgentCLIInstallMethod.of(.antigravity, resolved: "\(home)/.local/bin/agy", launch: "\(home)/.local/bin/agy") == .unknown)
    }

    @Test func eachInstallHasItsOwnSourceOrNone() throws {
        let claude = AgentCLIVersionSource.for(.claude, method: .native, installed: nil, claudeChannel: .stable)
        #expect(claude?.url.absoluteString == "https://registry.npmjs.org/-/package/@anthropic-ai/claude-code/dist-tags")
        #expect(claude?.field == .distTag("stable"))
        #expect(AgentCLIVersionSource.for(.claude, method: .native, installed: nil, claudeChannel: nil) == nil,
                "an unreadable channel makes no claim")
        #expect(AgentCLIVersionSource.for(.codex, method: .native, installed: nil)?.field == .gitHubTag)
        #expect(AgentCLIVersionSource.for(.codex, method: .homebrewCask("codex"), installed: nil)?.field == .caskVersion)
        #expect(AgentCLIVersionSource.for(.openCode, method: .native, installed: try version("2.0.32"))?.url.absoluteString
                == "https://registry.npmjs.org/-/package/@opencode/cli/dist-tags")
        #expect(AgentCLIVersionSource.for(.openCode, method: .native, installed: try version("1.19.6")) == nil,
                "OpenCode 1 is another package")
        #expect(AgentCLIVersionSource.for(.antigravity, method: .unknown, installed: nil) == nil)
        #expect(AgentCLIVersionSource.for(.antigravity, method: .native, installed: nil) == nil)
    }

    /// Each response's shape, as captured on 2026-11-28, and broken ones.
    @Test func eachResponseIsRead() throws {
        let npm = AgentCLIVersionSource.npm("@opencode/cli")
        #expect(npm.latest(in: Data(#"{"latest":"2.4.2","beta":"2.5.0-beta.1"}"#.utf8)) == (try version("2.4.2")))
        let github = try #require(AgentCLIVersionSource.for(.codex, method: .native, installed: nil))
        #expect(github.latest(in: Data(#"{"tag_name":"rust-v0.172.0","draft":false,"prerelease":false}"#.utf8)) == (try version("0.172.0")))
        #expect(github.latest(in: Data(#"{"tag_name":"rust-v0.173.0-alpha.1","prerelease":true}"#.utf8)) == nil)
        let cask = try #require(AgentCLIVersionSource.for(.codex, method: .homebrewCask("codex"), installed: nil))
        #expect(cask.latest(in: Data(#"{"version":"0.172.0"}"#.utf8)) == (try version("0.172.0")))
        let formula = try #require(AgentCLIVersionSource.for(.openCode, method: .homebrewFormula("opencode"), installed: try version("2.0.0")))
        #expect(formula.latest(in: Data(#"{"versions":{"stable":"2.4.1"}}"#.utf8)) == (try version("2.4.1")))
        #expect(npm.latest(in: Data("<html>".utf8)) == nil)
        #expect(npm.latest(in: Data(#"{"latest":"2.5.0-rc.1"}"#.utf8)) == nil, "a prerelease is not offered")
    }

    /// Each install updates its own documented way, on the copy found.
    @Test func eachInstallIsUpdatedItsOwnWay() {
        // brew from the prefix the CLI was found under, not the shell's PATH.
        #expect(AgentCLIInstallMethod.homebrewCask("claude-code").updateCommand(
            .claude, executablePath: "/opt/homebrew/bin/claude", resolvedPath: "/opt/homebrew/Caskroom/claude-code/2.1.326/claude"
        ) == "/opt/homebrew/bin/brew upgrade --cask claude-code")
        #expect(AgentCLIInstallMethod.homebrewFormula("opencode-v2").updateCommand(
            .openCode, executablePath: "/usr/local/bin/opencode", resolvedPath: "/usr/local/Cellar/opencode-v2/2.4.2/bin/opencode"
        ) == (AgentCLIInstallMethod.isAppleSilicon ? "arch -x86_64 " : "") + "/usr/local/bin/brew upgrade anomalyco/tap/opencode-v2",
           "Intel Homebrew runs under Rosetta on Apple silicon")
        #expect(AgentCLIInstallMethod.homebrewFormula("opencode").updateCommand(
            .openCode, executablePath: "/opt/homebrew/bin/opencode", resolvedPath: "/Volumes/Tools/Cellar/opencode/2.4.1/bin/opencode",
            brewIsAt: { $0 == "/opt/homebrew/bin/brew" }
        ) == "/opt/homebrew/bin/brew upgrade opencode", "a Cellar on another volume keeps its prefix's brew")
        #expect(AgentCLIInstallMethod.homebrewCask("codex").updateCommand(
            .codex, executablePath: "/Users/a/.local/bin/codex", resolvedPath: "/opt/homebrew/Caskroom/codex/0.151.0/codex",
            brewIsAt: { _ in false }
        ) == "/opt/homebrew/bin/brew upgrade --cask codex", "a link from a folder with no brew in it is not a prefix")
        #expect(AgentCLIInstallMethod.native.updateCommand(
            .openCode, executablePath: "/Users/a/.opencode/bin/opencode", resolvedPath: "/Users/a/.opencode/bin/opencode"
        ) == "/Users/a/.opencode/bin/opencode upgrade")
        #expect(AgentCLIInstallMethod.native.updateCommand(
            .codex, executablePath: "/Users/O'Brien/My Tools/codex", resolvedPath: "/x"
        ) == "'/Users/O'\\''Brien/My Tools/codex' update")
        #expect(AgentCLIVersionSource.for(.openCode, method: .homebrewFormula("opencode-v2"), installed: AgentCLIVersion("2.0.0"))
                == .npm("@opencode/cli"), "the official tap, against npm")
    }

    @Test func prereleaseNumbersCompareAndHashByValue() throws {
        let a = try version("2.0.0-01.1"), b = try version("2.0.0-1.2")
        #expect(a < b)
        #expect(try version("2.0.0-01") == version("2.0.0-1"))
        #expect(Set([try version("2.0.0-01"), try version("2.0.0-1")]).count == 1)
        #expect(AgentCLIVersion("2.5.0-") == nil)
    }

    @Test func theChannelIsReadFromClaudesSettings() {
        #expect(AgentCLIChannel.claude(settingsData: nil) == .latest)
        #expect(AgentCLIChannel.claude(settingsData: Data(#"{"model":"opus"}"#.utf8)) == .latest)
        #expect(AgentCLIChannel.claude(settingsData: Data(#"{"autoUpdatesChannel":"stable"}"#.utf8)) == .stable)
        #expect(AgentCLIChannel.claude(settingsData: Data("{ not json".utf8)) == nil)
    }

    /// Never a downgrade, and each state's words.
    @Test func eachStateSaysWhatItIs() throws {
        let installed = try version("2.1.332")
        #expect(AgentCLIUpdateStatus.compare(installed: installed, latest: try version("2.1.326"), stableChannel: true)
                == .upToDate(installed: installed, stableChannel: true))
        let available = AgentCLIUpdateStatus.compare(installed: try version("0.170.0"), latest: try version("0.172.0"))
        #expect(available.line == "Version 0.170.0 · 0.172.0 available")
        #expect(available.buttonTitle == "Update…")
        #expect(AgentCLIUpdateStatus.upToDate(installed: installed, stableChannel: false).buttonTitle == nil)
        let antigravity = AgentCLIUpdateStatus.unchecked(installed: try version("1.5.14"), why: .noSource)
        #expect(antigravity.line == "Version 1.5.14")
        #expect(antigravity.buttonTitle == "Check for Update…")
        #expect(antigravity.explanation?.contains("updates itself") == true)
    }
}
