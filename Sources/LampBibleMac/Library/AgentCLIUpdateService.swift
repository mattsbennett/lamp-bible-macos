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
    /// How each was installed, which decides how it is updated.
    private(set) var methods: [AIProviderCLI: AgentCLIInstallMethod] = [:]
    /// The latest check of each provider: an earlier one finishing after it
    /// says nothing.
    private var checkIDs: [AIProviderCLI: Int] = [:]
    /// Providers a source is being asked about now, so a second check
    /// doesn't ask again.
    private var asking: Set<AIProviderCLI> = []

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

    /// The command that updates a provider, on the copy Lamp launches, or
    /// nil until Lamp knows where that is.
    func updateCommand(for provider: AIProviderCLI) -> String? {
        guard let launch = launchPaths[provider], let method = methods[provider] else { return nil }
        return method.updateCommand(provider.wireProvider, executablePath: launch.path)
    }

    /// Checks one provider: reads what is installed, then asks its source
    /// unless a recent answer holds. `force` asks even so — Refresh, which the
    /// reader pressed; `asking: false` never asks, for the read after an
    /// update.
    func check(_ provider: AIProviderCLI, force: Bool = false, asking askSource: Bool = true) async {
        let checkID = (checkIDs[provider] ?? 0) + 1
        checkIDs[provider] = checkID
        func isLatest() -> Bool { checkIDs[provider] == checkID }

        let found = await installation(provider)
        guard isLatest() else { return }
        guard let installed = found else {
            statuses[provider] = nil
            launchPaths[provider] = nil
            methods[provider] = nil
            return
        }
        launchPaths[provider] = installed.launch
        let wire = provider.wireProvider
        let method = AgentCLIInstallMethod.of(wire, resolved: installed.resolved.path, launch: installed.launch.path)
        methods[provider] = method
        guard let version = AgentCLIVersion.installed(fromVersionOutput: installed.versionOutput) else {
            statuses[provider] = .versionUnreadable
            return
        }
        let channel: AgentCLIChannel?
        switch (provider, method) {
        // A cask's channel is its name, whatever the settings say.
        case (.claude, .homebrewCask(let cask)): channel = cask == "claude-code" ? .stable : .latest
        case (.claude, _): channel = AgentCLIChannel.claude(settingsData: claudeSettings())
        default: channel = .latest
        }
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
        let coolingDown = failedAt[provider].map { now().timeIntervalSince($0) < Self.failureWait } ?? false

        // What can be said without asking.
        func standing() -> AgentCLIUpdateStatus {
            if coolingDown {
                // A newer version found before is newer still; "up to date"
                // is not kept after a failure.
                if let held, held.0 > version { return .available(installed: version, latest: held.0) }
                return .checkFailed(installed: version, reason: lastFailure[provider] ?? "Lamp will try again shortly.")
            }
            if let held { return .compare(installed: version, latest: held.0, stableChannel: stable) }
            return .unchecked(installed: version, why: .notAskedYet)
        }
        guard askSource, force || !(fresh || coolingDown), !self.asking.contains(provider) else {
            statuses[provider] = fresh && !coolingDown && held != nil
                ? .compare(installed: version, latest: held!.0, stableChannel: stable)
                : standing()
            return
        }
        self.asking.insert(provider)
        defer { self.asking.remove(provider) }
        do {
            let (data, status) = try await fetch(source.url)
            guard status == 200 else { throw AnswerError.status(status, source.url.host() ?? "") }
            guard let latest = source.latest(in: data) else { throw AnswerError.unreadable(source.url.host() ?? "") }
            failedAt[provider] = nil
            lastFailure[provider] = nil
            if let encoded = try? JSONEncoder().encode(
                Answer(source: source.id, latest: latest.description, checkedAt: now())
            ) {
                defaults.set(encoded, forKey: key(provider))
            }
            guard isLatest() else { return }
            statuses[provider] = .compare(installed: version, latest: latest, stableChannel: stable)
        } catch {
            failedAt[provider] = now()
            lastFailure[provider] = (error as? AnswerError)?.reason
                ?? "The request didn’t go through: \(error.localizedDescription)"
            guard isLatest() else { return }
            if let held, held.0 > version {
                statuses[provider] = .available(installed: version, latest: held.0)
            } else {
                statuses[provider] = .checkFailed(installed: version, reason: lastFailure[provider] ?? "")
            }
        }
    }

    private var lastFailure: [AIProviderCLI: String] = [:]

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
        // No cookie kept or sent, a redirect's included.
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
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
    /// Absent is nil, read as the default channel; there but unreadable is
    /// empty data, which reads as no channel at all, so no claim is made.
    nonisolated static let claudeSettingsFile: @Sendable () -> Data? = {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (try? Data(contentsOf: url)) ?? Data()
    }
}
