import Foundation

/// Whether an agent CLI has a newer version out, and how to tell
/// (`decisions/0064` in lamp-bible-core).
///
/// Each CLI is updated by its own documented command; Lamp never installs
/// anything. Lamp only says whether a newer version is out, and only where
/// the CLI's install method has a public version source the CLI itself
/// reads: npm, GitHub or Homebrew. Antigravity has none that its terms
/// allow, and no CLI's private cache is read.

/// A version as the CLIs and their sources write it: numbers, then an
/// optional prerelease after a hyphen.
public struct AgentCLIVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let core: [Int]
    public let prerelease: [String]

    /// From `0.172.0`, `v2.4.2`, `rust-v0.172.0`, `1.5.19,4821…` (a cask's
    /// build after the comma) or `2.0.0-beta.1+build`.
    public init?(_ text: String) {
        var token = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let comma = token.firstIndex(of: ",") { token = token[..<comma] }
        if let plus = token.firstIndex(of: "+") { token = token[..<plus] }
        if token.hasPrefix("rust-v") { token = token.dropFirst(6) }
        if token.hasPrefix("v") { token = token.dropFirst() }
        let parts = token.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let numbers = parts.first else { return nil }
        // `2.5.0-` names no prerelease and no release.
        guard parts.count == 1 || !parts[1].isEmpty else { return nil }
        let core = numbers.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !core.isEmpty, core.allSatisfy({ $0 != nil }) else { return nil }
        self.core = core.compactMap { $0 }
        self.prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
    }

    /// The version a CLI's `--version` prints, wherever it stands in the
    /// line: `codex-cli 0.170.0`, `2.1.332 (Claude Code)`, `opencode v2.0.32`.
    public static func installed(fromVersionOutput output: String) -> AgentCLIVersion? {
        for word in output.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" }) {
            let candidate = word.hasPrefix("v") ? word.dropFirst() : word
            guard candidate.first?.isNumber == true, candidate.contains(".") else { continue }
            if let version = AgentCLIVersion(String(word)) { return version }
        }
        return nil
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        core.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let count = max(lhs.core.count, rhs.core.count)
        for index in 0..<count {
            let left = index < lhs.core.count ? lhs.core[index] : 0
            let right = index < rhs.core.count ? rhs.core[index] : 0
            if left != right { return left < right }
        }
        // A prerelease sorts below its release.
        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true): return false
        case (false, true): return true
        case (true, false): return false
        case (false, false):
            for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
                switch (Int(left), Int(right)) {
                case let (l?, r?):
                    // `01` and `1` are the same number.
                    if l == r { continue }
                    return l < r
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return left < right
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    public func hash(into hasher: inout Hasher) {
        var trimmed = core
        while trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
        // Numbers by value, as they compare.
        hasher.combine(prerelease.map { Int($0).map(String.init) ?? $0 })
    }
}

/// How a CLI was installed, read from where its executable really is.
public enum AgentCLIInstallMethod: Equatable, Sendable {
    case native
    case npm(package: String)
    case homebrewCask(String)
    case homebrewFormula(String)
    case unknown

    /// `resolved` is the executable with every link followed; `launch` the
    /// path Lamp runs, before that.
    public static func of(
        _ provider: AgentChatWireProvider, resolved: String, launch: String
    ) -> AgentCLIInstallMethod {
        let parts = resolved.split(separator: "/").map(String.init)
        if let last = parts.lastIndex(of: "node_modules"), last + 1 < parts.count {
            let first = parts[last + 1]
            let name = first.hasPrefix("@") && last + 2 < parts.count ? "\(first)/\(parts[last + 2])" : first
            return .npm(package: name)
        }
        if let caskroom = parts.firstIndex(of: "Caskroom"), caskroom + 1 < parts.count {
            return .homebrewCask(parts[caskroom + 1])
        }
        if let cellar = parts.firstIndex(of: "Cellar"), cellar + 1 < parts.count {
            return .homebrewFormula(parts[cellar + 1])
        }
        switch provider {
        case .claude where resolved.contains("/.local/share/claude/versions/"): return .native
        case .codex where resolved.contains("/packages/standalone/releases/"): return .native
        case .openCode where launch.hasSuffix("/.opencode/bin/opencode") || resolved.hasSuffix("/.opencode/bin/opencode"):
            return .native
        default: return .unknown
        }
    }
}

/// Claude Code's update channel (`autoUpdatesChannel`).
public enum AgentCLIChannel: String, Sendable {
    case latest, stable

    /// From `~/.claude/settings.json`: absent is `latest`; a file that can't
    /// be read says nothing.
    public static func claude(settingsData: Data?) -> AgentCLIChannel? {
        guard let settingsData else { return .latest }
        guard let object = try? JSONSerialization.jsonObject(with: settingsData) as? [String: Any] else { return nil }
        guard let value = object["autoUpdatesChannel"] else { return .latest }
        return (value as? String).flatMap(AgentCLIChannel.init(rawValue:))
    }
}

/// Where a CLI's newest version is published, for one install method.
public struct AgentCLIVersionSource: Equatable, Sendable {
    public enum Field: Equatable, Sendable {
        /// npm's `dist-tags`, by tag.
        case distTag(String)
        /// GitHub's latest release, refused where it is a draft or a
        /// prerelease.
        case gitHubTag
        /// A Homebrew cask's `version`.
        case caskVersion
        /// A Homebrew formula's `versions.stable`.
        case formulaStable
    }

    public let url: URL
    public let field: Field

    /// Names the source, so a cached answer from another is not trusted.
    public var id: String { "\(url.absoluteString)#\(field)" }

    public static func npm(_ package: String, tag: String = "latest") -> Self {
        .init(url: URL(string: "https://registry.npmjs.org/-/package/\(package)/dist-tags")!, field: .distTag(tag))
    }

    /// The source for a provider installed this way, or nil where none is
    /// public and allowed.
    public static func `for`(
        _ provider: AgentChatWireProvider,
        method: AgentCLIInstallMethod,
        installed: AgentCLIVersion?,
        claudeChannel: AgentCLIChannel? = .latest
    ) -> AgentCLIVersionSource? {
        switch (provider, method) {
        case (.claude, .native), (.claude, .npm("@anthropic-ai/claude-code")):
            guard let claudeChannel else { return nil }
            return .npm("@anthropic-ai/claude-code", tag: claudeChannel.rawValue)
        case (.claude, .homebrewCask(let cask)) where cask == "claude-code" || cask == "claude-code@latest":
            return .init(url: URL(string: "https://formulae.brew.sh/api/cask/\(cask).json")!, field: .caskVersion)
        case (.codex, .native):
            return .init(url: URL(string: "https://api.github.com/repos/openai/codex/releases/latest")!, field: .gitHubTag)
        case (.codex, .npm("@openai/codex")):
            return .npm("@openai/codex")
        case (.codex, .homebrewCask("codex")):
            return .init(url: URL(string: "https://formulae.brew.sh/api/cask/codex.json")!, field: .caskVersion)
        case (.openCode, .native), (.openCode, .npm("@opencode/cli")):
            // OpenCode 1 is another package: never compared with 2.
            guard let installed, installed.core.first ?? 0 >= 2 else { return nil }
            return .npm("@opencode/cli")
        case (.openCode, .homebrewFormula("opencode")):
            guard let installed, installed.core.first ?? 0 >= 2 else { return nil }
            return .init(url: URL(string: "https://formulae.brew.sh/api/formula/opencode.json")!, field: .formulaStable)
        case (.openCode, .homebrewFormula("opencode-v2")):
            // OpenCode's own tap, `anomalyco/tap/opencode-v2`, which Homebrew's
            // API doesn't serve: its releases are npm's, which it may trail.
            guard let installed, installed.core.first ?? 0 >= 2 else { return nil }
            return .npm("@opencode/cli")
        default:
            return nil
        }
    }

    /// The newest version in a response from this source, or nil for one
    /// that can't be read or names a prerelease.
    public func latest(in data: Data) -> AgentCLIVersion? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let text: String?
        switch field {
        case .distTag(let tag): text = object[tag] as? String
        case .gitHubTag:
            guard object["draft"] as? Bool != true, object["prerelease"] as? Bool != true else { return nil }
            text = object["tag_name"] as? String
        case .caskVersion: text = object["version"] as? String
        case .formulaStable: text = (object["versions"] as? [String: Any])?["stable"] as? String
        }
        guard let version = text.flatMap(AgentCLIVersion.init), !version.isPrerelease else { return nil }
        return version
    }
}

extension AgentCLIInstallMethod {
    /// The documented way to update a CLI installed this way, on the
    /// executable at `path`: the package manager's own command for a cask or
    /// a formula — a Homebrew Claude answers `claude update` with "up to
    /// date" — and the CLI's own otherwise. Homebrew's `brew` is the one in
    /// the prefix the CLI was found under (`resolvedPath`), not whichever a
    /// shell's PATH finds: a Mac can hold two.
    public func updateCommand(
        _ provider: AgentChatWireProvider, executablePath path: String, resolvedPath: String,
        brewIsAt: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        func brew() -> String? {
            // The prefix the CLI is linked from, `<prefix>/bin/<cli>`, where
            // its `brew` is too; else the one its real path is under. A
            // Cellar linked to another volume keeps its prefix's brew.
            let launch = URL(fileURLWithPath: path).deletingLastPathComponent()
            var prefix: String?
            for marker in ["/Caskroom/", "/Cellar/"] {
                if let range = resolvedPath.range(of: marker) { prefix = String(resolvedPath[..<range.lowerBound]) }
            }
            if launch.lastPathComponent == "bin", brewIsAt(launch.path + "/brew") {
                prefix = launch.deletingLastPathComponent().path
            }
            guard let prefix else { return nil }
            let brew = Self.typed(prefix + "/bin/brew")
            // An Intel Homebrew on Apple silicon runs under Rosetta, or it
            // refuses.
            return prefix == "/usr/local" && Self.isAppleSilicon ? "arch -x86_64 \(brew)" : brew
        }
        switch self {
        case .homebrewCask(let cask): return brew().map { "\($0) upgrade --cask \(cask)" }
        case .homebrewFormula("opencode-v2"): return brew().map { "\($0) upgrade anomalyco/tap/opencode-v2" }
        case .homebrewFormula(let formula): return brew().map { "\($0) upgrade \(formula)" }
        case .native, .npm, .unknown:
            let arguments = provider == .openCode ? "upgrade" : "update"
            return "\(Self.typed(path)) \(arguments)"
        }
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }

    /// A path as typed into whatever shell the terminal runs. Plain, where
    /// it holds nothing a shell reads — which also suits fish, whose single
    /// quotes read backslashes otherwise than a POSIX shell's — and quoted
    /// for a POSIX shell where it must be.
    static func typed(_ path: String) -> String {
        let plain = path.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "/._-+@".unicodeScalars.contains($0)
        }
        return plain ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// What the Settings row says of a CLI's version.
public enum AgentCLIUpdateStatus: Equatable, Sendable {
    public enum Unchecked: Equatable, Sendable {
        /// Antigravity: no source its terms allow.
        case noSource
        /// An install Lamp doesn't recognise, so it can't tell what's newer.
        case unknownInstall
        /// OpenCode 1, a different package from OpenCode 2.
        case openCodeOne
        /// Its source is known but hasn't been asked yet.
        case notAskedYet
    }

    case available(installed: AgentCLIVersion, latest: AgentCLIVersion)
    case upToDate(installed: AgentCLIVersion, stableChannel: Bool)
    case checkFailed(installed: AgentCLIVersion, reason: String)
    case unchecked(installed: AgentCLIVersion, why: Unchecked)
    case versionUnreadable

    /// Available only where the newest is newer: never a downgrade, which a
    /// stable channel or a pinned minimum can make look "newer".
    public static func compare(
        installed: AgentCLIVersion, latest: AgentCLIVersion, stableChannel: Bool = false
    ) -> AgentCLIUpdateStatus {
        latest > installed
            ? .available(installed: installed, latest: latest)
            : .upToDate(installed: installed, stableChannel: stableChannel)
    }

    /// The line under the provider's status.
    public var line: String {
        switch self {
        case .available(let installed, let latest): "Version \(installed) · \(latest) available"
        case .upToDate(let installed, let stable):
            stable ? "Version \(installed) · up to date on the stable channel" : "Version \(installed) · up to date"
        case .checkFailed(let installed, _): "Version \(installed) · couldn’t check for updates"
        case .unchecked(let installed, _): "Version \(installed)"
        case .versionUnreadable: "Couldn’t read the version"
        }
    }

    /// The button beside the line, or nil for none: "Update…" where a newer
    /// version is out, "Check for Update…" where Lamp can't tell.
    public var buttonTitle: String? {
        switch self {
        case .available: "Update…"
        case .upToDate: nil
        case .checkFailed, .unchecked, .versionUnreadable: "Check for Update…"
        }
    }

    /// Why the line says what it does, where it needs saying.
    public var explanation: String? {
        switch self {
        case .checkFailed(_, let reason): reason
        case .unchecked(_, .noSource):
            "Antigravity doesn’t tell other apps what its newest version is. It normally updates itself; Check for Update asks it to now."
        case .unchecked(_, .unknownInstall):
            "Lamp doesn’t recognise how this copy was installed, so it can’t tell whether a newer one is out."
        case .unchecked(_, .openCodeOne):
            "OpenCode 1 is a different package from OpenCode 2, so Lamp doesn’t compare them."
        case .unchecked(_, .notAskedYet):
            "Lamp hasn’t looked for a newer version yet. Refresh looks now."
        default: nil
        }
    }
}
