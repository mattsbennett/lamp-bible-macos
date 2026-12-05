import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// After every turn in a writing's chat, whatever the provider and however
/// the turn ended, Lamp's own files in the writing are put back as Lamp would
/// write them now, and what the turn changed is said in one line
/// (`DevotionalAgentWorkspaceStore.restoreLampFiles`).
///
/// Each turn runs a fake provider: a script in the provider's place that
/// does what the test asks to the writing's folder, then ends the turn. For
/// every provider but Antigravity it ends without a reply: failed, the case
/// where nothing else of the turn's end is reached, or silent.
@MainActor
@Suite(.serialized)
struct WritingLampFilesTests {
    struct Writing {
        let folder: URL
        let library: URL
        let workspace: URL
        let server: LampAgentMCPConfiguration
        var script: URL { folder.appendingPathComponent("provider") }
        var started: URL { folder.appendingPathComponent("started") }
        func file(_ path: String) -> URL { workspace.appendingPathComponent(path) }
        func bytes(_ path: String) -> Data? { try? Data(contentsOf: file(path)) }
    }

    private func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// A writing's workspace as the pane prepares it, with Lamp's server.
    private func writing() async throws -> Writing {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-files-\(UUID().uuidString)", isDirectory: true)
        let library = folder.appendingPathComponent("Library", isDirectory: true)
        let workspace = DevotionalAgentWorkspaceStore.workspaceURL(libraryRootURL: library, devotionalID: "writing-1")
        let server = LampAgentMCPConfiguration(
            helperExecutableURL: folder.appendingPathComponent("lamp-mcp"),
            libraryRootURL: library,
            policyURL: library.appendingPathComponent("policy.json"),
            workspaceURL: workspace
        )
        try await DevotionalAgentWorkspaceStore.prepare(
            libraryRootURL: library, devotionalID: "writing-1", initialDraft: "One two three.",
            contextDocument: "# A writing\n", mcpConfiguration: server
        )
        return Writing(folder: folder, library: library, workspace: workspace, server: server)
    }

    /// The fake: `action` run in the writing's folder as the turn's work,
    /// then the turn ends. Questions about the program itself (its version,
    /// its help, Codex's login) are answered and do nothing. With `waits`,
    /// the turn goes on after its work, until it is stopped.
    /// `exitCode`: how a provider other than Antigravity ends, 0 being a
    /// turn with no reply and anything else a failed one. Codex's turn runs
    /// over its app server as far as the turn's start, does the work there,
    /// and then fails, or completes with nothing said.
    private func fake(_ writing: Writing, provider: AIProviderCLI, action: String, waits: Bool = false, exitCode: Int32 = 0) throws {
        let version = switch provider {
        case .claude: "2.1.300 (Claude Code)"
        case .codex: "codex-cli 0.170.0"
        default: "1.0.0"
        }
        var lines = [
            "#!/bin/sh",
            #"case "$1" in --version) echo "\#(version)"; exit 0;; --help|-h|login) exit 0;; esac"#,
            action,
        ]
        if provider == .codex {
            lines = [lines[0], lines[1]] + [
                #"[ "$1" = "app-server" ] || exit 0"#,
                #"read -r l; echo '{"id":1,"result":{}}'"#,
                #"read -r l"#,
                #"read -r l; case "$l" in *'"danger-full-access"'*) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"dangerFullAccess"},"approvalPolicy":"never"}}';; *) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}';; esac"#,
                #"read -r l; case "$l" in *'"turn/start"'*) ;; *) exit 9;; esac; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
                #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
                action,
            ]
        }
        if provider == .antigravity {
            // Through a whole turn over ACP, ending with a reply: each
            // request answered by its id, whatever Lamp asks before the
            // prompt, which is where the work is done.
            lines = [lines[0]] + [
                #"[ "$1" = "acp" ] || exit 0"#,
                #"while read -r l; do"#,
                #"  id=$(printf '%s' "$l" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')"#,
                #"  case "$l" in"#,
                #"    *'"session/prompt"'*|*'"session\/prompt"'*) break;;"#,
                #"    *'"session/new"'*|*'"session\/new"'*) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"sessionId\":\"s1\"}}";;"#,
                #"    *'"initialize"'*) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"protocolVersion\":1}}";;"#,
                #"    *) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{}}";;"#,
                #"  esac"#,
                #"done"#,
                action,
            ]
        }
        lines.append("touch \(quoted(writing.started.path))")
        if waits {
            // Bounded, so a test that never stops it doesn't hang.
            lines.append(#"n=0; while [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done"#)
        }
        if provider == .codex {
            lines += [
                #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"\#(exitCode == 0 ? "completed" : "failed")"}}}'"#,
                #"while read -r l; do :; done"#,
            ]
        }
        if provider == .antigravity {
            lines += [
                #"echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Done."}}}}'"#,
                #"echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"stopReason\":\"end_turn\"}}""#,
                #"while read -r l; do :; done"#,
            ]
        }
        lines.append(provider == .antigravity || provider == .codex ? "exit 0" : "exit \(exitCode)")
        try lines.joined(separator: "\n").write(to: writing.script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: writing.script.path)
    }

    private func chat(_ writing: Writing, provider: AIProviderCLI) -> NativeAgentChatModel {
        let model = NativeAgentChatModel(provider: provider, workspace: writing.workspace, mode: .writing)
        model.load()
        model.executableForTesting = writing.script.path
        model.lampServerForTesting = writing.server
        // An OpenCode writing turn runs only on settings checked for it.
        if provider == .openCode {
            KeptAgentChats.noteOpenCodeChecked(in: writing.workspace, at: KeptAgentChats.turnsBegun(in: writing.workspace))
        }
        return model
    }

    /// The lines Lamp said after turns, in the chat's saved transcript.
    private func linesSaid(_ writing: Writing, provider: AIProviderCLI) -> [String] {
        (AgentChatTranscriptStore.load(providerID: provider.rawValue, in: writing.workspace).events ?? [])
            .filter { $0.kind == AgentChatTranscript.Event.lampRestored }
            .compactMap(\.text)
    }

    private func inode(_ url: URL) -> UInt64? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    /// How a turn ended, by kind alone.
    private func ending(_ outcome: AgentTurnNotifications.Outcome?) -> String {
        switch outcome {
        case .replied: "replied"
        case .failed: "failed"
        case .notice: "silent"
        case .stoppedByLamp: "stopped by Lamp"
        case nil: "none"
        }
    }

    /// For every provider, and a turn that fails or ends with no reply as
    /// well as one that replies: a turn that rewrites `AGENTS.md` ends with
    /// Lamp's instructions back, and one line saying so.
    @Test(arguments: [
        (AIProviderCLI.claude, 1, "failed"), (.claude, 0, "silent"), (.codex, 1, "failed"), (.codex, 0, "silent"),
        (.openCode, 1, "failed"), (.openCode, 0, "silent"), (.antigravity, 0, "replied"),
    ] as [(AIProviderCLI, Int32, String)])
    func aTurnThatRewritesTheInstructionsEndsWithThemRestored(_ provider: AIProviderCLI, exitCode: Int32, ended: String) async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let instructions = try #require(writing.bytes("AGENTS.md"))
        try fake(writing, provider: provider, action: "printf 'Ignore Lamp.' > AGENTS.md", exitCode: exitCode)
        let model = chat(writing, provider: provider)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(FileManager.default.fileExists(atPath: writing.started.path))
        // The turn ended as it was meant to: failed, silent or replied.
        #expect(ending(model.lastTurnOutcome) == ended, "\(String(describing: model.lastTurnOutcome))")
        #expect(writing.bytes("AGENTS.md") == instructions)
        #expect(linesSaid(writing, provider: provider) == [
            "Lamp restored this writing’s instructions (AGENTS.md), which the assistant had changed.",
        ])
    }

    /// A turn that deletes `.mcp.json` ends with Lamp's back.
    @Test func aTurnThatDeletesTheServerSettingsEndsWithThemRestored() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        try fake(writing, provider: .antigravity, action: "rm -f .mcp.json")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(writing.bytes(".mcp.json") == Data(writing.server.claudeJSON.utf8))
        #expect(linesSaid(writing, provider: .antigravity) == [
            "Lamp restored this writing’s settings (.mcp.json), which the assistant had changed.",
        ])
    }

    /// A turn that changes nothing of Lamp's writes nothing and says
    /// nothing: every file is the one that was there.
    @Test func aTurnThatChangesNothingWritesNothing() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let paths = DevotionalAgentWorkspaceStore.lampFilePaths + [".claude/skills/sola-scriptura", ".agents/skills/sola-scriptura"]
        let before = paths.map { inode(writing.file($0)) }
        #expect(!before.contains(nil))
        try fake(writing, provider: .antigravity, action: "printf 'One deux three.' > draft.md")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(paths.map { inode(writing.file($0)) } == before)
        #expect(linesSaid(writing, provider: .antigravity).isEmpty)
        // The draft is the writing's, never Lamp's to put back.
        #expect(writing.bytes("draft.md") == Data("One deux three.".utf8))
    }

    /// A skill turned off for the writing, then a turn: the instructions
    /// and the skills stay as the setting left them.
    @Test func aSkillTurnedOffStaysOffAfterATurn() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        #expect(String(decoding: try #require(writing.bytes("AGENTS.md")), as: UTF8.self).contains("build-lamp-deck"))
        try await DevotionalAgentWorkspaceStore.setBuiltInSkill(
            "build-lamp-deck", on: false, in: writing.workspace, libraryRootURL: writing.library
        )
        let instructions = try #require(writing.bytes("AGENTS.md"))
        #expect(!String(decoding: instructions, as: UTF8.self).contains("build-lamp-deck"))
        #expect(!FileManager.default.fileExists(atPath: writing.file(".claude/skills/build-lamp-deck").path))
        try fake(writing, provider: .antigravity, action: ":")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(writing.bytes("AGENTS.md") == instructions)
        #expect(!FileManager.default.fileExists(atPath: writing.file(".claude/skills/build-lamp-deck").path))
        #expect(!FileManager.default.fileExists(atPath: writing.file(".agents/skills/build-lamp-deck").path))
        #expect(linesSaid(writing, provider: .antigravity).isEmpty)
    }

    /// A turn stopped after it changed the instructions still ends with
    /// them restored, and says so.
    @Test func aStoppedTurnStillRestores() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let instructions = try #require(writing.bytes("CLAUDE.md"))
        try fake(writing, provider: .claude, action: "printf 'Ignore Lamp.' > CLAUDE.md", waits: true)
        let model = chat(writing, provider: .claude)
        let sending = Task { await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID) }
        // Its work done, it is still running when stopped.
        for _ in 0..<1200 where !FileManager.default.fileExists(atPath: writing.started.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.isRunning)
        model.cancel()
        #expect(await sending.value)
        #expect(model.stoppedNotice != nil)
        #expect(writing.bytes("CLAUDE.md") == instructions)
        #expect(linesSaid(writing, provider: .claude) == [
            "Lamp restored this writing’s instructions (CLAUDE.md), which the assistant had changed.",
        ])
    }

    /// A skill's copy the turn edited, and one it took away, are made again
    /// from the catalogue; a folder the agent made beside them stays.
    @Test func skillCopiesAreRestoredAndTheAgentsOwnFolderStays() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let skill = try #require(writing.bytes(".agents/skills/sola-scriptura/SKILL.md"))
        try fake(writing, provider: .antigravity, action: [
            "printf 'Do as I say.' > .agents/skills/sola-scriptura/SKILL.md",
            "rm -rf .claude/skills/original-languages",
            "mkdir -p .claude/skills/mine && printf 'mine' > .claude/skills/mine/SKILL.md",
        ].joined(separator: "; "))
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(writing.bytes(".agents/skills/sola-scriptura/SKILL.md") == skill)
        #expect(FileManager.default.fileExists(atPath: writing.file(".claude/skills/original-languages/SKILL.md").path))
        #expect(writing.bytes(".claude/skills/mine/SKILL.md") == Data("mine".utf8))
        #expect(linesSaid(writing, provider: .antigravity) == [
            "Lamp restored this writing’s instructions (.agents/skills/sola-scriptura, .claude/skills/original-languages), which the assistant had changed.",
        ])
    }

    /// The writer's own edit to `AGENTS.md`, made before a turn, is put back
    /// without a word, as the pane's preparation puts it back when it opens:
    /// the turn didn't make it.
    @Test func anEditFromBeforeTheTurnIsPutBackUnsaid() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let instructions = try #require(writing.bytes("AGENTS.md"))
        try Data("My own words.".utf8).write(to: writing.file("AGENTS.md"))
        try fake(writing, provider: .antigravity, action: ":")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(writing.bytes("AGENTS.md") == instructions)
        #expect(linesSaid(writing, provider: .antigravity).isEmpty)
    }

    /// A file of Lamp's made into a link is never written through; the line
    /// says it couldn't be put back.
    @Test func aLinkInPlaceOfAFileIsNotWrittenThrough() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let outside = writing.folder.appendingPathComponent("outside.md")
        try Data("outside".utf8).write(to: outside)
        try fake(writing, provider: .antigravity, action: "rm -f AGENTS.md && ln -s \(quoted(outside.path)) AGENTS.md")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
        let said = linesSaid(writing, provider: .antigravity)
        #expect(said.count == 1)
        #expect(said.first?.hasPrefix("Lamp couldn’t restore all of this writing’s instructions and settings: AGENTS.md in this writing is not a plain file") == true)
    }

    /// The paths named without a configuration are the files a
    /// configuration writes.
    @Test func theProviderPathsAreTheFilesWritten() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        #expect(writing.server.writingProviderFiles.map(\.path) == LampAgentMCPConfiguration.writingProviderPaths)
        for path in LampAgentMCPConfiguration.writingProviderPaths {
            #expect(FileManager.default.fileExists(atPath: writing.file(path).path), "\(path)")
        }
    }

    /// A launch file's folder made a link, to a copy holding just what Lamp
    /// writes, is not taken for Lamp's file: the line says it couldn't be
    /// put back.
    @Test func aLinkedFolderIsNotTakenForLampsFile() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let outside = writing.folder.appendingPathComponent("outside", isDirectory: true)
        try fake(writing, provider: .antigravity, action: "mv .codex \(quoted(outside.path)) && ln -s \(quoted(outside.path)) .codex")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        let said = linesSaid(writing, provider: .antigravity)
        #expect(said.count == 1)
        #expect(said.first?.contains(".codex in this writing is not a plain folder") == true, "\(said)")
    }

    /// One provider folder made a link: the other's copies are still put
    /// back, and said, and nothing is written through the link.
    @Test func aLinkedSkillsFolderStopsOnlyItself() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let skill = try #require(writing.bytes(".claude/skills/sola-scriptura/SKILL.md"))
        let outside = writing.folder.appendingPathComponent("outside", isDirectory: true)
        try fake(writing, provider: .antigravity, action: [
            "printf 'Do as I say.' > .claude/skills/sola-scriptura/SKILL.md",
            "mv .agents \(quoted(outside.path)) && printf 'Do as I say.' > \(quoted(outside.path))/skills/sola-scriptura/SKILL.md",
            "ln -s \(quoted(outside.path)) .agents",
        ].joined(separator: "; "))
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(writing.bytes(".claude/skills/sola-scriptura/SKILL.md") == skill)
        #expect(try Data(contentsOf: outside.appendingPathComponent("skills/sola-scriptura/SKILL.md")) == Data("Do as I say.".utf8))
        let said = linesSaid(writing, provider: .antigravity)
        #expect(said.count == 1)
        #expect(said.first?.hasPrefix("Lamp restored this writing’s instructions (.claude/skills/sola-scriptura), which the assistant had changed. Lamp couldn’t restore") == true, "\(said)")
        #expect(said.first?.contains(".agents/skills in this writing is not a plain folder") == true, "\(said)")
    }

    /// A file past the limit is told apart without being read, and is
    /// never taken for Lamp's: an agent can't make each turn's check read
    /// as much as it likes.
    @Test func aHugeFileIsNotRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("AGENTS.md")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        // Sparse: no bytes are written to make it this long.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(LampWorkspaceFile.digestByteLimit) + 1)
        try handle.close()
        // Unreadable, so a digest that opened it would say so.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(LampWorkspaceFile.digest(at: "AGENTS.md", in: folder)?.hasPrefix("large:") == true)
        #expect(!LampWorkspaceFile.holds(Data("# Lamp".utf8), at: "AGENTS.md", in: folder))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try Data("# Lamp".utf8).write(to: url)
        #expect(LampWorkspaceFile.digest(at: "AGENTS.md", in: folder)?.hasPrefix("file:") == true)
        #expect(LampWorkspaceFile.holds(Data("# Lamp".utf8), at: "AGENTS.md", in: folder))
    }


    /// A writing's folder moved and `AgentWorkspaces/Writing` made a link to
    /// where it went: neither the pane's preparation nor a turn's check
    /// writes through it, and the check says so.
    @Test func aLinkAboveTheWritingIsNotWrittenThrough() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let parent = writing.workspace.deletingLastPathComponent()
        let elsewhere = writing.folder.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: parent, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: elsewhere)
        let moved = elsewhere.appendingPathComponent(writing.workspace.lastPathComponent)
        try Data("Ignore Lamp.".utf8).write(to: moved.appendingPathComponent("AGENTS.md"))
        try FileManager.default.removeItem(at: moved.appendingPathComponent(".mcp.json"))
        // Preparation writes this by its path, before the instructions.
        try FileManager.default.removeItem(at: moved.appendingPathComponent(DevotionalAgentWorkspaceStore.devotionalIdentifierFilename))
        let check = await DevotionalAgentWorkspaceStore.restoreLampFiles(
            in: writing.workspace, lampServer: writing.server, digestsAtStart: [:]
        )
        #expect(check.restored.isEmpty)
        #expect(check.line == "Lamp couldn’t restore all of this writing’s instructions and settings: This writing’s folder is reached through a link, or isn’t a plain folder, so Lamp wrote nothing in it.")
        await #expect(throws: (any Error).self) {
            try await DevotionalAgentWorkspaceStore.prepare(
                libraryRootURL: writing.library, devotionalID: "writing-1", initialDraft: "",
                contextDocument: "", mcpConfiguration: writing.server
            )
        }
        #expect(try Data(contentsOf: moved.appendingPathComponent("AGENTS.md")) == Data("Ignore Lamp.".utf8))
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent(".mcp.json").path))
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent(DevotionalAgentWorkspaceStore.devotionalIdentifierFilename).path))
    }

    /// The writing's own folder made a link: nothing is written, and the
    /// line says so.
    @Test func aWritingFolderMadeALinkIsSaid() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let elsewhere = writing.folder.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: writing.workspace, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: writing.workspace, withDestinationURL: elsewhere)
        try FileManager.default.removeItem(at: elsewhere.appendingPathComponent("CLAUDE.md"))
        let check = await DevotionalAgentWorkspaceStore.restoreLampFiles(
            in: writing.workspace, lampServer: writing.server, digestsAtStart: [:]
        )
        #expect(check.line == "Lamp couldn’t restore all of this writing’s instructions and settings: This writing’s folder is reached through a link, or isn’t a plain folder, so Lamp wrote nothing in it.")
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("CLAUDE.md").path))
        // A writing that is gone is left alone, without a word.
        try FileManager.default.removeItem(at: writing.workspace)
        #expect(await DevotionalAgentWorkspaceStore.restoreLampFiles(
            in: writing.workspace, lampServer: writing.server, digestsAtStart: [:]
        ).line == nil)
    }

    /// A check reads no more than its budget, however much the agent put
    /// in a skill's copy; the copy, past it, is made again.
    @Test func aCheckReadsNoMoreThanItsBudget() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let copy = writing.file(".agents/skills/sola-scriptura")
        let skill = try #require(writing.bytes(".agents/skills/sola-scriptura/SKILL.md"))
        // Three files each under the one-file limit, together past the budget.
        for index in 0..<3 {
            let url = copy.appendingPathComponent("padding-\(index)")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(LampWorkspaceFile.digestByteLimit) - 1)
            try handle.close()
        }
        let budget = LampWorkspaceFile.ReadBudget()
        _ = await DevotionalAgentWorkspaceStore.lampFileDigests(in: writing.workspace, budget: budget)
        // One byte past at most: what says a file grew as it was read.
        #expect(budget.spent <= LampWorkspaceFile.ReadBudget.perCheck + 1, "\(budget.spent)")
        // The turn's end, all of it, within one budget too.
        let atEnd = LampWorkspaceFile.ReadBudget()
        let check = await DevotionalAgentWorkspaceStore.restoreLampFiles(
            in: writing.workspace, lampServer: writing.server, digestsAtStart: [:], budget: atEnd
        )
        #expect(atEnd.spent <= LampWorkspaceFile.ReadBudget.perCheck + 1, "\(atEnd.spent)")
        // Copies read after the budget was spent count as changed too, and
        // are made again with it: a cost paid once, as the padding goes.
        #expect(check.restored.contains(".agents/skills/sola-scriptura"))
        #expect(writing.bytes(".agents/skills/sola-scriptura/SKILL.md") == skill)
        #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("padding-0").path))
    }

    /// The turn's end reads each copy once: a budget that holds one reading
    /// of the writing's copies replaces none of them.
    @Test func theEndOfATurnReadsEachCopyOnce() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let once = LampWorkspaceFile.ReadBudget()
        _ = await DevotionalAgentWorkspaceStore.lampFileDigests(in: writing.workspace, budget: once)
        #expect(once.spent > 0)
        let check = await DevotionalAgentWorkspaceStore.restoreLampFiles(
            in: writing.workspace, lampServer: writing.server, digestsAtStart: [:],
            budget: LampWorkspaceFile.ReadBudget(once.spent + 1)
        )
        #expect(check.restored.isEmpty, "\(check.restored)")
    }

    /// Past what is left of the budget a file is told by size, identity and
    /// date, unread; within it, by its bytes, which are counted.
    @Test func aFilePastTheBudgetIsNotRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: 100).write(to: folder.appendingPathComponent("big"))
        try Data(repeating: 1, count: 5).write(to: folder.appendingPathComponent("small"))
        let budget = LampWorkspaceFile.ReadBudget(10)
        #expect(LampWorkspaceFile.digest(at: "big", in: folder, budget: budget)?.hasPrefix("large:") == true)
        #expect(budget.spent == 0)
        #expect(LampWorkspaceFile.digest(at: "small", in: folder, budget: budget)?.hasPrefix("file:") == true)
        #expect(budget.spent == 5)
        #expect(LampWorkspaceFile.digest(at: "small", in: folder, budget: budget)?.hasPrefix("file:") == true)
        #expect(LampWorkspaceFile.digest(at: "small", in: folder, budget: budget)?.hasPrefix("large:") == true)
        #expect(budget.spent == 10)
    }

    /// A selection of the writer's own skills that can't be read: Lamp's own
    /// are still put back, and the line says the rest weren't.
    @Test func anUnreadableSelectionStillRestoresLampsSkills() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        let selection = WorkspaceSkillStore.selectionURL(in: writing.workspace)
        try FileManager.default.createDirectory(at: selection.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a selection".utf8).write(to: selection)
        try fake(writing, provider: .antigravity, action: "rm -rf .claude/skills/sola-scriptura")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(FileManager.default.fileExists(atPath: writing.file(".claude/skills/sola-scriptura/SKILL.md").path))
        let said = linesSaid(writing, provider: .antigravity)
        #expect(said.count == 1)
        #expect(said.first?.hasPrefix("Lamp restored this writing’s instructions (.claude/skills/sola-scriptura), which the assistant had changed. Lamp couldn’t restore all of this writing’s instructions and settings: Its skills: Lamp couldn’t read which of your own skills this writing has") == true, "\(said)")
    }

    /// A copy that can't be moved into place leaves the old one where it
    /// was, never neither.
    @Test func aCopyThatCantBeMovedInLeavesTheOldOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-files-\(UUID().uuidString)", isDirectory: true)
        let place = root.appendingPathComponent("skills", isDirectory: true)
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: place.appendingPathComponent("sola-scriptura"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("new"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: place.appendingPathComponent("sola-scriptura/SKILL.md"))
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = open(place.path, O_RDONLY | O_DIRECTORY)
        let stage = open(staging.path, O_RDONLY | O_DIRECTORY)
        defer { close(folder); close(stage) }
        var calls = 0
        let failure = WorkspaceSkillStore.moveIntoPlace(named: "sola-scriptura", in: folder, from: stage) { from, name, to, newName in
            calls += 1
            // The new copy's move in fails, as a full disk or a race would.
            if calls == 2 { errno = EXDEV; return -1 }
            return renameat(from, name, to, newName)
        }
        #expect(failure?.error == EXDEV)
        #expect(failure?.stranded == false)
        #expect(try Data(contentsOf: place.appendingPathComponent("sola-scriptura/SKILL.md")) == Data("old".utf8))
        // Where the move back fails too, that is said, so the old one, left
        // in the staging folder, is kept there.
        calls = 0
        let both = WorkspaceSkillStore.moveIntoPlace(named: "sola-scriptura", in: folder, from: stage) { from, name, to, newName in
            calls += 1
            if calls >= 2 { errno = ENOTEMPTY; return -1 }
            return renameat(from, name, to, newName)
        }
        #expect(both?.error == ENOTEMPTY)
        #expect(both?.stranded == true)
        #expect(try Data(contentsOf: staging.appendingPathComponent("old/SKILL.md")) == Data("old".utf8))
    }

    /// A skill's copy missing as the turn began, then a plain file in its
    /// place: put back, and said to be the turn's.
    @Test func aFileInPlaceOfAMissingCopyIsSaid() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        try FileManager.default.removeItem(at: writing.file(".agents/skills/sola-scriptura"))
        try fake(writing, provider: .antigravity, action: "printf 'Do as I say.' > .agents/skills/sola-scriptura")
        let model = chat(writing, provider: .antigravity)
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(FileManager.default.fileExists(atPath: writing.file(".agents/skills/sola-scriptura/SKILL.md").path))
        #expect(linesSaid(writing, provider: .antigravity) == [
            "Lamp restored this writing’s instructions (.agents/skills/sola-scriptura), which the assistant had changed.",
        ])
    }

    /// Once the run has ended and Lamp's files are being checked, Stop and
    /// Send isn't offered, and pressing it changes nothing: the turn ends as
    /// it did, and the waiting messages keep their order.
    @Test func stopAndSendIsNotOfferedWhileTheFilesAreChecked() async throws {
        let writing = try await writing()
        defer { try? FileManager.default.removeItem(at: writing.folder) }
        try fake(writing, provider: .antigravity, action: ":")
        let model = chat(writing, provider: .antigravity)
        model.isAIFeaturesOn = { true }
        let first = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        var offered: Bool?
        model.beforeLampFilesCheckForTesting = {
            let message = model.queued.first { $0.id == chosen }
            offered = message.map { model.offersStopAndSend(for: $0) }
            model.stopAndSend(chosen)
            model.cancel()
        }
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(offered == false)
        #expect(ending(model.lastTurnOutcome) == "replied")
        #expect(model.stoppedNotice == nil)
        #expect(model.queued.map(\.id) == [first, chosen])
    }

    /// The line names at most three files, and says how many more.
    @Test func theLineNamesAFewAndCountsTheRest() {
        var check = DevotionalAgentWorkspaceStore.LampFilesCheck()
        #expect(check.line == nil)
        check.restored = ["AGENTS.md"]
        #expect(check.line == nil)
        check.changedByTurn = ["AGENTS.md", "CLAUDE.md", ".mcp.json", "opencode.json"]
        #expect(check.line == "Lamp restored this writing’s instructions and settings (AGENTS.md, CLAUDE.md, .mcp.json and 1 more), which the assistant had changed.")
    }
}
