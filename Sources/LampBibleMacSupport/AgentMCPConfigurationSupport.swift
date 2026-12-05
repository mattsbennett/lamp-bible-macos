import CryptoKit
import Foundation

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
    /// Which provider the reader chat's helper answers for. A chat can hold a
    /// conversation with each provider, and a writing started from one must
    /// take the conversation that asked for it, not whichever the chat has
    /// moved on to by the time Lamp makes the writing.
    public let readerChatProviderID: String?

    public init(
        helperExecutableURL: URL,
        libraryRootURL: URL,
        bundledModulesArchiveURL: URL? = nil,
        policyURL: URL,
        workspaceURL: URL? = nil,
        skillsURL: URL? = nil,
        readerChatID: UUID? = nil,
        readerChatProviderID: String? = nil
    ) {
        self.helperExecutableURL = helperExecutableURL
        self.libraryRootURL = libraryRootURL
        self.bundledModulesArchiveURL = bundledModulesArchiveURL
        self.policyURL = policyURL
        self.workspaceURL = workspaceURL
        self.skillsURL = skillsURL
        self.readerChatID = readerChatID
        self.readerChatProviderID = readerChatProviderID
    }

    /// This configuration as one provider's helper is started with it: the
    /// same, telling a reader chat's helper whose conversation it serves.
    public func answering(provider providerID: String) -> LampAgentMCPConfiguration {
        guard readerChatID != nil else { return self }
        return LampAgentMCPConfiguration(
            helperExecutableURL: helperExecutableURL,
            libraryRootURL: libraryRootURL,
            bundledModulesArchiveURL: bundledModulesArchiveURL,
            policyURL: policyURL,
            workspaceURL: workspaceURL,
            skillsURL: skillsURL,
            readerChatID: readerChatID,
            readerChatProviderID: providerID
        )
    }

    public var arguments: [String] {
        var result = ["--library-root", libraryRootURL.path]
        if let bundledModulesArchiveURL {
            result += ["--bundled-modules-archive", bundledModulesArchiveURL.path]
        }
        result += ["--policy", policyURL.path]
        if let workspaceURL {
            result += ["--workspace", workspaceURL.path]
        }
        if let skillsURL {
            result += ["--skills", skillsURL.path]
        }
        if let readerChatID {
            result += ["--reader-chat", readerChatID.uuidString]
            if let readerChatProviderID {
                result += ["--reader-chat-provider", readerChatProviderID]
            }
        }
        return result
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
            (.codex, ".codex/config.toml", answering(provider: AgentChatWireProvider.codex.rawValue).codexTOML),
            (.claude, ".mcp.json", answering(provider: AgentChatWireProvider.claude.rawValue).claudeJSON),
            (.openCode, "opencode.json", answering(provider: AgentChatWireProvider.openCode.rawValue).openCodeJSON),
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
        try answering(provider: AgentChatWireProvider.codex.rawValue).codexTOML.write(
            to: codexDirectory.appendingPathComponent("config.toml"),
            atomically: true,
            encoding: .utf8
        )
        try answering(provider: AgentChatWireProvider.claude.rawValue).claudeJSON.write(
            to: workspace.appendingPathComponent(".mcp.json"),
            atomically: true,
            encoding: .utf8
        )
        let openCode = answering(provider: AgentChatWireProvider.openCode.rawValue)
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
        let content = answering(provider: AgentChatWireProvider.openCode.rawValue)
            .readOnlyOpenCodeJSON(instructions: instructions, openCodeMajorVersion: openCodeMajorVersion)
        if (try? String(contentsOf: url, encoding: .utf8)) == content { return false }
        try content.write(to: url, atomically: true, encoding: .utf8)
        return true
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
        let encodedArguments = arguments.map(Self.quoted).joined(separator: ", ")
        return """
        # Generated by Lamp Bible. Recreated when this agent workspace opens.
        [mcp_servers.lamp]
        command = \(Self.quoted(helperExecutableURL.path))
        args = [\(encodedArguments)]
        required = true
        startup_timeout_sec = 15
        tool_timeout_sec = 600
        default_tools_approval_mode = "auto"
        """ + "\n"
    }

    public var codexCommandLineOverrides: [String] {
        [
            // Replace the server table so a reader session cannot inherit unrelated
            // writable MCP tools from the user's global coding configuration.
            "-c", "mcp_servers={lamp={command=\(Self.quoted(helperExecutableURL.path)),args=[\(arguments.map(Self.quoted).joined(separator: ", "))],required=true,tool_timeout_sec=600,default_tools_approval_mode=\"approve\"}}",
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
            "-c", "mcp_servers.lamp={command=\(Self.quoted(helperExecutableURL.path)),args=[\(arguments.map(Self.quoted).joined(separator: ", "))],required=true,startup_timeout_sec=15,tool_timeout_sec=600,default_tools_approval_mode=\"approve\"}",
        ]
    }

    public var claudeJSON: String {
        Self.prettyJSON([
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
        Self.prettyJSON(openCodeConfiguration)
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
            return Self.prettyJSON([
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
                        "permissions": Self.readerPermissions,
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
        return Self.prettyJSON(configuration)
    }

    /// Everything denied, then Lamp's own tools allowed; in order, since the
    /// last matching rule wins.
    static let readerPermissions: [[String: String]] = [
        ["action": "*", "resource": "*", "effect": "deny"],
        ["action": "lamp_*", "resource": "*", "effect": "allow"],
    ]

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

    private static func quoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private static func prettyJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return "{}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

/// One of Lamp's own files in a workspace, read and written without following
/// a link: what a writing's files are compared with after a turn, and how
/// they are put back. A file is named by its path in the workspace, and each
/// folder on the way is opened from the one before it, never through a link,
/// starting at the writing's library (`<library>/AgentWorkspaces/Writing/<folder>`),
/// so neither a folder in the writing nor one between it and the library
/// made a link can lead a read or a write out of the writing.
///
/// Limits, a sentence each:
/// - The library folder itself is opened as it is, a link included: where
///   the library lives is the person's choice, not the agent's.
/// - Preparing a workspace finds its folder plain from the library down
///   before writing, then writes most of its files (the identifier, the
///   draft, the brief, the skill copies) by path, so a folder above made a
///   link in the moment between would take those writes with it.
/// - Each file is checked as it is reached, so something swapped in after
///   that and before the rename that replaces it is replaced along with it,
///   never written through.
/// - A file inside a skill's copy is read by its path once the copy's
///   folders were found plain (`digest(of:budget:)`), so a folder in a copy
///   swapped for a link between the listing and the read can lead that one
///   read elsewhere; it is only read, within the check's budget, and the
///   copy is replaced.
/// - The sources a skill copy is compared with, Lamp's bundle and the
///   library's catalogue, are read outside the budget: they are not the
///   workspace's, and the agent doesn't write them.
/// - Once a check's budget is spent, what is left is told by size, identity
///   and date, so a copy Lamp made can be counted as changed and replaced,
///   and a file the turn left alone can be named as changed by it.
/// - A writing's skill selection is read whole, outside the budget, as
///   everywhere else it is read.
/// - Finding the writings' folder first moves an earlier library's
///   `Devotionals` folder to `Writing` by path, once per process, before
///   anything here is opened, so that move follows a link.
public enum LampWorkspaceFile {
    /// Past this size a file is told by its size, identity and date rather
    /// than read: none of Lamp's comes near it, so it is never one Lamp
    /// wrote, and reading it whole at each turn's start and end would cost
    /// what the agent chose.
    public static let digestByteLimit: Int64 = 16 << 20

    /// How much of a workspace one check may read: what Lamp makes there is
    /// far less, and without a bound an agent's files could make each turn's
    /// start and end read as much as it chose. Once spent, a file is told by
    /// size, identity and date, as one past `digestByteLimit` is, which never
    /// matches anything Lamp made, so a copy holding it is replaced. Used by
    /// one check, on one actor, at a time.
    public final class ReadBudget: @unchecked Sendable {
        /// 32 MiB. Lamp's bundled skills come to about 616 KB, copied into
        /// two provider folders and each copy read once per check: about
        /// 1.2 MB, with the instructions and launch files a few KB more. A
        /// writer's own skills are made in Lamp's editor, a file of at most
        /// 256 KB. So 32 MiB leaves room for many of those, and bounds a
        /// check that could otherwise read some 64 GiB (4,096 entries a
        /// copy, each up to `digestByteLimit`).
        public static let perCheck: Int64 = 32 << 20
        public private(set) var remaining: Int64
        public private(set) var spent: Int64 = 0
        public init(_ bytes: Int64 = perCheck) { remaining = bytes }
        func spend(_ bytes: Int64) {
            spent += bytes
            remaining -= bytes
        }
    }

    /// Why a file's folder couldn't be opened.
    public enum FolderRefusal: Error, Equatable {
        /// A folder on the way isn't there (and wasn't to be made).
        case missing
        /// A folder on the way is a link, or not a folder.
        case notAPlainFolder(String)
        /// Anything else, with the part it happened at.
        case failed(String)
    }

    /// Where a workspace's folders are opened from, and the parts from there
    /// down to it: a writing's from its library, through `AgentWorkspaces`
    /// and `Writing`; any other folder from the one it is in.
    static func chain(of workspace: URL) -> (root: String, parts: [String]) {
        let folder = workspace.standardizedFileURL
        guard AgentChatAccessRule.isWritingWorkspace(folder) else {
            return (folder.deletingLastPathComponent().path, [folder.lastPathComponent])
        }
        let parts = Array(folder.pathComponents.suffix(3))
        return (folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path, parts)
    }

    /// The workspace's own folder, opened from its library one part at a
    /// time with no link followed (`chain(of:)`); with `creating`, missing
    /// folders on the way are made. The caller closes the descriptor.
    public static func openWorkspace(_ workspace: URL, creating: Bool) -> Result<Int32, FolderRefusal> {
        let (root, parts) = chain(of: workspace)
        let start = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard start >= 0 else { return .failure(errno == ENOENT ? .missing : .failed(root)) }
        return walk(from: start, through: parts, creating: creating)
    }

    /// Opens each of `parts` in turn from `folder`, which it takes over,
    /// never following a link.
    private static func walk(from folder: Int32, through parts: [String], creating: Bool) -> Result<Int32, FolderRefusal> {
        var folder = folder
        for part in parts {
            guard !part.isEmpty, part != ".", part != ".." else { close(folder); return .failure(.failed(part)) }
            var next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT {
                guard creating else { close(folder); return .failure(.missing) }
                guard mkdirat(folder, part, 0o755) == 0 || errno == EEXIST else { close(folder); return .failure(.failed(part)) }
                next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            close(folder)
            guard next >= 0 else { return .failure(.notAPlainFolder(part)) }
            folder = next
        }
        return .success(folder)
    }

    /// The folder `relative` is in, opened from the writing's library one
    /// part at a time with no link followed (`openWorkspace`), and the
    /// file's name in it. With `creating`, a missing folder on the way is
    /// made. The caller closes the descriptor.
    public static func openFolder(
        of relative: String, in workspace: URL, creating: Bool
    ) -> Result<(folder: Int32, name: String), FolderRefusal> {
        var parts = relative.split(separator: "/").map(String.init)
        guard let name = parts.popLast(), !parts.contains(".."), name != "..", name != "." else { return .failure(.failed(relative)) }
        switch openWorkspace(workspace, creating: creating) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let start):
            return walk(from: start, through: parts, creating: creating).map { ($0, name) }
        }
    }

    /// Whether the file at `relative` in `workspace` is a plain file holding
    /// exactly `bytes`. A link, a folder, a missing file, or one behind a
    /// linked folder holds nothing; a file of another size is not read.
    public static func holds(_ bytes: Data, at relative: String, in workspace: URL) -> Bool {
        guard case .success(let (folder, name)) = openFolder(of: relative, in: workspace, creating: false) else { return false }
        defer { close(folder) }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == bytes.count else { return false }
        // Not blocking: what is there may have been swapped for a pipe.
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        var read = Data(count: bytes.count)
        let count = read.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, bytes.count) }
        guard count == bytes.count else { return false }
        // One more byte read is a file that grew meanwhile.
        var extra: UInt8 = 0
        return Darwin.read(file, &extra, 1) == 0 && read == bytes
    }

    /// What is at `relative` in `workspace`, as a digest (`digest(in:named:budget:)`);
    /// behind a folder that is a link, a value saying so. Nil where nothing
    /// is there.
    public static func digest(at relative: String, in workspace: URL, budget: ReadBudget? = nil) -> String? {
        switch openFolder(of: relative, in: workspace, creating: false) {
        case .success(let (folder, name)):
            defer { close(folder) }
            return digest(in: folder, named: name, budget: budget)
        case .failure(.missing): return nil
        case .failure(let refusal): return "unreachable:\(refusal)"
        }
    }

    /// What is at `url`, as `digest(in:named:budget:)` reads it, its folders
    /// taken as they are: for entries inside a folder already found plain.
    public static func digest(of url: URL, budget: ReadBudget? = nil) -> String? {
        let folder = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        return digest(in: folder, named: url.lastPathComponent, budget: budget)
    }

    /// What is at `name` in `folder`, as a digest: of the bytes of a plain
    /// file, read in pieces, up to `digestByteLimit` and what is left of
    /// `budget`, and told by size, identity and date past either; of where
    /// a link points; or of the kind of anything else. Nil where nothing is
    /// there.
    static func digest(in folder: Int32, named name: String, budget: ReadBudget? = nil) -> String? {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        let limit = min(digestByteLimit, budget?.remaining ?? digestByteLimit)
        switch info.st_mode & S_IFMT {
        case S_IFREG where Int64(info.st_size) > limit:
            return large(info)
        case S_IFREG:
            // Not blocking: what is there may have been swapped for a pipe.
            let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { return "unreadable" }
            defer { close(file) }
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return "kind:\(info.st_mode & S_IFMT)" }
            var hasher = SHA256()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            var total: Int64 = 0
            defer { budget?.spend(total) }
            while true {
                // Never more than one byte past the limit, which says the
                // file grew past it as it was read.
                let wanted = Int(min(Int64(buffer.count), limit + 1 - total))
                let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, wanted) }
                if count < 0 { return "unreadable" }
                if count == 0 { break }
                total += Int64(count)
                if total > limit { return fstat(file, &info) == 0 ? large(info) : "unreadable" }
                hasher.update(data: buffer[0..<count])
            }
            return "file:" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
        case S_IFLNK:
            var target = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let count = readlinkat(folder, name, &target, Int(PATH_MAX))
            let bytes = count > 0 ? Data(bytes: target, count: count) : Data()
            return "link:" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        default:
            return "kind:\(info.st_mode & S_IFMT)"
        }
    }

    private static func large(_ info: stat) -> String {
        "large:\(info.st_size):\(info.st_ino):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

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
