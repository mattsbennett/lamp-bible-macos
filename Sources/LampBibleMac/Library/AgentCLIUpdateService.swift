#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import Foundation

/// Whether each installed agent CLI has a newer version out, for the
/// provider rows in Settings (`decisions/0064` in lamp-bible-core).
///
/// Asked only when those rows appear, or Refresh is pressed: Lamp makes no
/// request the reader did not occasion. An answer is kept for six hours, and
/// a failed one is not asked again for fifteen minutes. After an update the
/// installed version is read again with no request: versions only rise, so
/// the answer already held still says whether the new one is the newest.
@MainActor
final class AgentCLIUpdateService: ObservableObject {
    static let shared = AgentCLIUpdateService()

    /// Each installed provider's status; none for one not installed.
    @Published private(set) var statuses: [AIProviderCLI: AgentCLIUpdateStatus] = [:]
    /// Where each installed provider's executable is, as Lamp launches it:
    /// what its update runs.
    private(set) var launchPaths: [AIProviderCLI: URL] = [:]

    struct Installation: Sendable {
        let launch: URL
        let resolved: URL
        let versionOutput: String
    }

    /// A GET's body and status.
    typealias Fetch = @Sendable (URL) async throws -> (Data, Int)

    static let freshFor: TimeInterval = 6 * 60 * 60
    static let failureWait: TimeInterval = 15 * 60

    private let defaults: UserDefaults
    private let fetch: Fetch
    private let installation: @Sendable (AIProviderCLI) async -> Installation?
    private let claudeSettings: @Sendable () -> Data?
    private let now: () -> Date
    private var failedAt: [AIProviderCLI: Date] = [:]

    init(
        defaults: UserDefaults = .standard,
        fetch: @escaping Fetch = AgentCLIUpdateService.publicFetch,
        installation: @escaping @Sendable (AIProviderCLI) async -> Installation? = AgentCLIUpdateService.installed,
        claudeSettings: @escaping @Sendable () -> Data? = AgentCLIUpdateService.claudeSettingsFile,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.fetch = fetch
        self.installation = installation
        self.claudeSettings = claudeSettings
        self.now = now
    }

    /// What was last learned from a source, kept per provider and per Mac.
    private struct Answer: Codable {
        let source: String
        let latest: String
        let checkedAt: Date
    }

    private func key(_ provider: AIProviderCLI) -> String { "agent.cliUpdate.\(provider.rawValue)" }

    private func answer(_ provider: AIProviderCLI, from source: AgentCLIVersionSource) -> (AgentCLIVersion, Date)? {
        guard let data = defaults.data(forKey: key(provider)),
              let answer = try? JSONDecoder().decode(Answer.self, from: data),
              answer.source == source.id,
              let latest = AgentCLIVersion(answer.latest)
        else { return nil }
        return (latest, answer.checkedAt)
    }

    /// Checks one provider: reads what is installed, then asks its source
    /// unless a recent answer holds. `force` asks even so; `asking: false`
    /// never asks, for the read after an update.
    func check(_ provider: AIProviderCLI, force: Bool = false, asking: Bool = true) async {
        guard let installed = await installation(provider) else {
            statuses[provider] = nil
            launchPaths[provider] = nil
            return
        }
        launchPaths[provider] = installed.launch
        guard let version = AgentCLIVersion.installed(fromVersionOutput: installed.versionOutput) else {
            statuses[provider] = .versionUnreadable
            return
        }
        let wire = provider.wireProvider
        let method = AgentCLIInstallMethod.of(wire, resolved: installed.resolved.path, launch: installed.launch.path)
        let channel: AgentCLIChannel? = provider == .claude ? AgentCLIChannel.claude(settingsData: claudeSettings()) : .latest
        guard let source = AgentCLIVersionSource.for(wire, method: method, installed: version, claudeChannel: channel) else {
            let why: AgentCLIUpdateStatus.Unchecked = switch provider {
            case .antigravity: .noSource
            case .openCode where (version.core.first ?? 0) < 2: .openCodeOne
            default: .unknownInstall
            }
            statuses[provider] = .unchecked(installed: version, why: why)
            return
        }
        let stable = channel == .stable
        let held = answer(provider, from: source)
        let fresh = held.map { now().timeIntervalSince($0.1) < Self.freshFor } ?? false
        let waiting = failedAt[provider].map { now().timeIntervalSince($0) < Self.failureWait } ?? false
        if let held, fresh && !force || !asking || waiting && !force {
            statuses[provider] = .compare(installed: version, latest: held.0, stableChannel: stable)
            return
        }
        guard asking, !(waiting && !force) else {
            statuses[provider] = .checkFailed(installed: version, reason: "Lamp will try again shortly.")
            return
        }
        do {
            let (data, status) = try await fetch(source.url)
            guard status == 200 else { throw AnswerError.status(status, source.url.host() ?? "") }
            guard let latest = source.latest(in: data) else { throw AnswerError.unreadable(source.url.host() ?? "") }
            failedAt[provider] = nil
            if let encoded = try? JSONEncoder().encode(
                Answer(source: source.id, latest: latest.description, checkedAt: now())
            ) {
                defaults.set(encoded, forKey: key(provider))
            }
            statuses[provider] = .compare(installed: version, latest: latest, stableChannel: stable)
        } catch {
            failedAt[provider] = now()
            // A newer version found before is newer still: versions only
            // rise. "Up to date" is not kept, since it may no longer be.
            if let held, held.0 > version {
                statuses[provider] = .available(installed: version, latest: held.0)
            } else {
                statuses[provider] = .checkFailed(installed: version, reason: (error as? AnswerError)?.reason
                    ?? "The request didn’t go through: \(error.localizedDescription)")
            }
        }
    }

    private enum AnswerError: Error {
        case status(Int, String)
        case unreadable(String)

        var reason: String {
            switch self {
            case .status(let code, let host): "\(Self.name(host)) didn’t answer (\(code))."
            case .unreadable(let host): "\(Self.name(host)) answered with something Lamp couldn’t read."
            }
        }

        private static func name(_ host: String) -> String {
            switch host {
            case "api.github.com": "GitHub"
            case "registry.npmjs.org": "npm"
            case "formulae.brew.sh": "Homebrew"
            default: host
            }
        }
    }

    // MARK: The real world

    /// A plain GET: no cookies, no cache, no credentials, and a User-Agent
    /// that names the app and nothing about the person (GitHub refuses a
    /// request with none).
    nonisolated static let publicFetch: Fetch = { url in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["User-Agent": "LampBible"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The CLI as Lamp launches it: found the way a chat finds it, asked
    /// `--version`, off the main thread.
    nonisolated static let installed: @Sendable (AIProviderCLI) async -> Installation? = { provider in
        await Task.detached(priority: .utility) {
            let runner = AgentCLIProcessRunner()
            guard let found = runner.versionOutput(ofExecutableNamed: provider.executable) else { return nil }
            return Installation(launch: found.url, resolved: found.url.resolvingSymlinksInPath(), versionOutput: found.output)
        }.value
    }

    /// Claude Code's documented settings file, for its update channel.
    nonisolated static let claudeSettingsFile: @Sendable () -> Data? = {
        try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json"))
    }
}

extension AIProviderCLI {
    /// The CLI's own documented update command's arguments.
    var updateArguments: String {
        switch self {
        case .openCode: "upgrade"
        case .codex, .claude, .antigravity: "update"
        }
    }
}
