import Foundation
import LampCore


public struct LampAgentMCPConfiguration: Equatable, Sendable {
    public let helperExecutableURL: URL
    public let libraryRootURL: URL
    public let bundledModulesArchiveURL: URL?
    public let policyURL: URL
    /// The agent workspace this server serves, when it serves one.
    ///
    /// It is what lets `writing_changes` answer: the history of the writing
    /// lives in the workspace, and a server told nothing about one has nothing
    /// to report. A reader chat has no writing, so it passes none.
    public let workspaceURL: URL?
    /// The folder whose installed skills `read_skill` serves, when it is not
    /// the workspace.
    ///
    /// A reader chat's skills are installed in its own folder, and it has no
    /// writing workspace to name, so it names this instead. Started with
    /// neither, `read_skill` has nothing to read: every reader chat was in
    /// that position until this was passed, told by its instructions to call
    /// a tool that could only refuse.
    public let skillsURL: URL?
    /// The reader chat this server answers in, when it answers in one.
    ///
    /// What lets `start_writing` bring the conversation along: the agent
    /// asking is the one in that chat, and it has no way to name the chat
    /// itself, nor should it be trusted to.
    public let readerChatID: UUID?

    public init(
        helperExecutableURL: URL,
        libraryRootURL: URL,
        bundledModulesArchiveURL: URL? = nil,
        policyURL: URL,
        workspaceURL: URL? = nil,
        skillsURL: URL? = nil,
        readerChatID: UUID? = nil
    ) {
        self.helperExecutableURL = helperExecutableURL
        self.libraryRootURL = libraryRootURL
        self.bundledModulesArchiveURL = bundledModulesArchiveURL
        self.policyURL = policyURL
        self.workspaceURL = workspaceURL
        self.skillsURL = skillsURL
        self.readerChatID = readerChatID
    }

    /// How a helper is started: by a native turn of Lamp's, with that
    /// turn's arguments, or by whatever reads a settings file Lamp wrote.
    /// No default, so every launch path says which it is.
    public enum HelperTurn: Equatable, Sendable {
        /// Started for one turn, which made this token: the requests its
        /// helper writes bear it, and the turn's end takes exactly those
        /// (`LampWritingOpens`).
        case turn(UUID)
        /// Started from a file: a Terminal's, or an OpenCode chat's, which
        /// reads its settings from the workspace. No token.
        case file
    }

    /// This configuration as one provider's helper is started with it, for
    /// one turn or from a file: the only way to its settings, so each
    /// launch path names the provider and the turn.
    public func answering(provider providerID: String, turn: HelperTurn) -> Answering {
        Answering(configuration: self, providerID: providerID, turn: turn)
    }

    /// Writes the same files as `writeProviderConfigurations`, confined to
    /// the workspace: each folder on the way must be a real folder, not a
    /// link, and each file is written whole and renamed into place. Throws on
    /// any failure, so a Terminal never opens over a half-restored set.
    ///
    /// `only`: the providers whose files are written, where not every
    /// provider's is wanted (an OpenCode turn writes OpenCode's alone, so
    /// another's file it can't write doesn't stop it).
    public func restoreProviderConfigurations(in workspace: URL, only: Set<AgentChatWireProvider>? = nil) throws {
        try LampWorkspaceFile.writeConfined(
            writingProviderFiles.filter { only?.contains($0.provider) ?? true }.map { ($0.path, Data($0.content.utf8)) },
            in: workspace
        )
    }

    /// The provider files a writing's workspace is given, each as its
    /// provider's helper is started: the files `restoreProviderConfigurations`
    /// writes, by their paths in the workspace.
    public var writingProviderFiles: [(provider: AgentChatWireProvider, path: String, content: String)] {
        [
            (.codex, ".codex/config.toml", answering(provider: AgentChatWireProvider.codex.rawValue, turn: .file).codexTOML),
            (.claude, ".mcp.json", answering(provider: AgentChatWireProvider.claude.rawValue, turn: .file).claudeJSON),
            (.openCode, "opencode.json", answering(provider: AgentChatWireProvider.openCode.rawValue, turn: .file).openCodeJSON),
        ]
    }

    /// The paths of `writingProviderFiles`, which need no configuration to name.
    public static let writingProviderPaths = [".codex/config.toml", ".mcp.json", "opencode.json"]

    /// `readerInstructions` makes the set a reader chat's: read-only, with
    /// OpenCode's agent told what the chat's own instruction files say, in
    /// the shape `openCodeMajorVersion` reads (`readOnlyOpenCodeJSON`).
    public func writeProviderConfigurations(
        to workspace: URL, readerInstructions: String? = nil, openCodeMajorVersion: Int? = nil
    ) throws {
        let fileManager = FileManager.default
        let codexDirectory = workspace.appendingPathComponent(".codex", isDirectory: true)
        try fileManager.createDirectory(at: codexDirectory, withIntermediateDirectories: true)
        // Each file is read by one provider only, so each names that one.
        try answering(provider: AgentChatWireProvider.codex.rawValue, turn: .file).codexTOML.write(
            to: codexDirectory.appendingPathComponent("config.toml"),
            atomically: true,
            encoding: .utf8
        )
        try answering(provider: AgentChatWireProvider.claude.rawValue, turn: .file).claudeJSON.write(
            to: workspace.appendingPathComponent(".mcp.json"),
            atomically: true,
            encoding: .utf8
        )
        let openCode = answering(provider: AgentChatWireProvider.openCode.rawValue, turn: .file)
        try (readerInstructions.map { openCode.readOnlyOpenCodeJSON(instructions: $0, openCodeMajorVersion: openCodeMajorVersion) }
            ?? openCode.openCodeJSON).write(
            to: workspace.appendingPathComponent("opencode.json"),
            atomically: true,
            encoding: .utf8
        )
    }

    /// A reader chat's `opencode.json` alone, made for `openCodeMajorVersion`
    /// and written only where it differs. Whether it was written.
    @discardableResult
    public func writeReaderOpenCodeConfiguration(
        to workspace: URL, instructions: String, openCodeMajorVersion: Int?
    ) throws -> Bool {
        let url = workspace.appendingPathComponent("opencode.json")
        let content = answering(provider: AgentChatWireProvider.openCode.rawValue, turn: .file)
            .readOnlyOpenCodeJSON(instructions: instructions, openCodeMajorVersion: openCodeMajorVersion)
        if (try? String(contentsOf: url, encoding: .utf8)) == content { return false }
        try content.write(to: url, atomically: true, encoding: .utf8)
        return true
    }

    /// Everything denied, then Lamp's own tools allowed; in order, since the
    /// last matching rule wins.
    static let readerPermissions: [[String: String]] = [
        ["action": "*", "resource": "*", "effect": "deny"],
        ["action": "lamp_*", "resource": "*", "effect": "allow"],
    ]

    fileprivate static func quoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    fileprivate static func prettyJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return "{}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

extension LampAgentMCPConfiguration {
    /// One provider's helper, as a launch path starts it: the settings
    /// Lamp gives that provider, telling the helper whose conversation it
    /// serves and, for a native turn, the turn's token.
    public struct Answering: Equatable, Sendable {
        public let configuration: LampAgentMCPConfiguration
        public let providerID: String
        public let turn: HelperTurn

        public var helperExecutableURL: URL { configuration.helperExecutableURL }

        public var arguments: [String] {
            var result = ["--library-root", configuration.libraryRootURL.path]
            if let bundledModulesArchiveURL = configuration.bundledModulesArchiveURL {
                result += ["--bundled-modules-archive", bundledModulesArchiveURL.path]
            }
            result += ["--policy", configuration.policyURL.path]
            if let workspaceURL = configuration.workspaceURL {
                result += ["--workspace", workspaceURL.path]
            }
            if let skillsURL = configuration.skillsURL {
                result += ["--skills", skillsURL.path]
            }
            if let readerChatID = configuration.readerChatID {
                result += ["--reader-chat", readerChatID.uuidString, "--reader-chat-provider", providerID]
            }
            if case .turn(let token) = turn {
                result += ["--turn", token.uuidString]
            }
            return result
        }

        /// Ten minutes for a call: a workspace's tools include making an
        /// animation and preparing a video, which encode, and may wait their
        /// turn at the encoder (`decisions/0026`).
        ///
        /// `"auto"` here: the Codex terminal reads this file in a workspace the
        /// person trusted, and can ask them. Lamp's own headless chats, which
        /// cannot, are given the server approved on their command line
        /// (`codexCommandLineOverrides`, `codexWritingOverrides`).
        public var codexTOML: String {
            let encodedArguments = arguments.map(LampAgentMCPConfiguration.quoted).joined(separator: ", ")
            return """
            # Generated by Lamp Bible. Recreated when this agent workspace opens.
            [mcp_servers.lamp]
            command = \(LampAgentMCPConfiguration.quoted(helperExecutableURL.path))
            args = [\(encodedArguments)]
            required = true
            startup_timeout_sec = 15
            tool_timeout_sec = \(LampCodexLimits.toolTimeoutSeconds)
            default_tools_approval_mode = "auto"
            """ + "\n"
        }

        public var codexCommandLineOverrides: [String] {
            [
                // Replace the server table so a reader session cannot inherit unrelated
                // writable MCP tools from the user's global coding configuration.
                "-c", "mcp_servers={lamp={command=\(LampAgentMCPConfiguration.quoted(helperExecutableURL.path)),args=[\(arguments.map(LampAgentMCPConfiguration.quoted).joined(separator: ", "))],required=true,tool_timeout_sec=\(LampCodexLimits.toolTimeoutSeconds),default_tools_approval_mode=\"approve\"}}",
            ]
        }

        /// Lamp's server for a headless Codex writing chat, on its command line.
        ///
        /// Codex reads a project's own `.codex/config.toml` only in a folder the
        /// person trusted, and no writing workspace is one, so a Codex writing
        /// chat had none of Lamp's tools (tried, 2026-11-26). Built from this
        /// configuration, which Lamp makes, never from a file in the workspace,
        /// which the agent can change: a server named there would be started
        /// outside the sandbox. Approved, since `codex exec` cannot ask: under
        /// `"auto"` it refused every Lamp tool marked as changing anything. Set
        /// as one server, so the person's others stay.
        public var codexWritingOverrides: [String] {
            [
                "-c", "mcp_servers.lamp={command=\(LampAgentMCPConfiguration.quoted(helperExecutableURL.path)),args=[\(arguments.map(LampAgentMCPConfiguration.quoted).joined(separator: ", "))],required=true,startup_timeout_sec=15,tool_timeout_sec=\(LampCodexLimits.toolTimeoutSeconds),default_tools_approval_mode=\"approve\"}",
            ]
        }

        public var claudeJSON: String {
            LampAgentMCPConfiguration.prettyJSON([
                "mcpServers": [
                    "lamp": [
                        "type": "stdio",
                        "command": helperExecutableURL.path,
                        "args": arguments,
                    ] as [String: Any],
                ],
            ])
        }

        public var openCodeJSON: String {
            LampAgentMCPConfiguration.prettyJSON(openCodeConfiguration)
        }

        /// A reader chat's OpenCode settings: Lamp's server, and an agent that
        /// may use its tools and nothing else.
        ///
        /// For version 2 and later, V2's documented shape: the server under `mcp.servers`
        /// with `codemode` off, and the agent under `agents` with `system` and a
        /// `permissions` list, where the last matching rule wins. In V1's shape
        /// OpenCode 2.0.32 still starts the server, but in Code Mode, whose tools
        /// are reached only through `execute`; the agent's deny of everything
        /// denies that too, and a reader chat had no Lamp tools at all. With
        /// `codemode` off its tools are listed by name (`lamp_<tool>`), and they
        /// are all the agent is offered: no `execute`, whose code may `fetch`,
        /// and no shell, edit or web tools (tried 2026-11-29 against a fake
        /// model, with the person's own settings allowing everything). An
        /// unknown version gets V1's, which OpenCode 2 still runs, without the
        /// tools; V2's would fail OpenCode 1's validation outright.
        public func readOnlyOpenCodeJSON(instructions: String, openCodeMajorVersion: Int? = nil) -> String {
            guard (openCodeMajorVersion ?? 1) < 2 else {
                return LampAgentMCPConfiguration.prettyJSON([
                    "$schema": "https://opencode.ai/config.json",
                    "mcp": [
                        "servers": [
                            "lamp": [
                                "type": "local",
                                "command": [helperExecutableURL.path] + arguments,
                                "codemode": false,
                            ] as [String: Any],
                        ],
                    ],
                    "agents": [
                        "lamp-reader": [
                            "description": "Discuss scripture using read-only Lamp module tools",
                            "mode": "primary",
                            "system": instructions,
                            "permissions": LampAgentMCPConfiguration.readerPermissions,
                        ] as [String: Any],
                    ],
                ])
            }
            var configuration = openCodeConfiguration
            configuration["agent"] = [
                "lamp-reader": [
                    "description": "Discuss scripture using read-only Lamp module tools",
                    "mode": "primary",
                    "prompt": instructions,
                    "permission": ["*": "deny", "lamp_*": "allow"],
                ] as [String: Any],
            ]
            return LampAgentMCPConfiguration.prettyJSON(configuration)
        }

        private var openCodeConfiguration: [String: Any] {
            [
                "$schema": "https://opencode.ai/config.json",
                "mcp": [
                    "lamp": [
                        "type": "local",
                        "command": [helperExecutableURL.path] + arguments,
                        "enabled": true,
                    ] as [String: Any],
                ],
            ]
        }
    }
}

extension LampWorkspaceFile {
    /// Writes each file whole, confined to the workspace (`openFolder`,
    /// making missing folders), to a new name and renamed into place.
    /// Throws at the first that can't be, having written those before it; a
    /// file that is a link or anything other than a plain file is not
    /// replaced.
    public static func writeConfined(_ files: [(path: String, bytes: Data)], in workspace: URL) throws {
        func refuse(_ words: String) -> Error {
            CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: words])
        }
        for (relative, content) in files {
            let folder: Int32, name: String
            switch openFolder(of: relative, in: workspace, creating: true) {
            case .success(let opened): (folder, name) = opened
            case .failure(.missing):
                throw refuse("Lamp couldn’t open this writing’s folder, so Lamp wrote nothing.")
            case .failure(.notAPlainFolder(let part)):
                throw refuse("\(part) in this writing is not a plain folder, so Lamp did not write into it.")
            case .failure(.failed(let part)):
                throw refuse("Lamp couldn’t make \(part) in this writing.")
            }
            defer { close(folder) }
            var info = stat()
            if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT != S_IFREG {
                throw refuse("\(relative) in this writing is not a plain file, so Lamp did not replace it.")
            }
            let draft = ".\(name).lamp-\(UUID().uuidString)"
            let out = openat(folder, draft, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard out >= 0 else { throw refuse("Lamp couldn’t write \(relative) in this writing.") }
            let wrote = content.withUnsafeBytes { write(out, $0.baseAddress, $0.count) }
            close(out)
            guard wrote == content.count, renameat(folder, draft, folder, name) == 0 else {
                unlinkat(folder, draft, 0)
                throw refuse("Lamp couldn’t write \(relative) in this writing.")
            }
        }
    }
}
