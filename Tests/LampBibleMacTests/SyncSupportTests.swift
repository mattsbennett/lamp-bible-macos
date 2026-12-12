import Foundation
import LampCore
import LampBibleMacSupport
import LampModuleKit
import SQLite3
import Testing

@Suite struct SyncSupportTests {
    @Test func archivesAndExtractsNestedPortableBackup() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-sync-support-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let nested = source.appendingPathComponent("Study/Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let data = Data("{\"note\":true}".utf8)
        try data.write(to: nested.appendingPathComponent("notes.json"))

        let archive = try LampSyncArchive.create(from: source)
        #expect(archive.formatVersion == LampSyncArchive.currentFormatVersion)
        #expect(archive.entries.map(\.path) == ["Study/Notes/notes.json"])
        let decoded = try LampSyncArchive.decode(compressedData: archive.compressedData())
        #expect(decoded.entries.first?.data == data)

        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try decoded.extract(to: destination)
        #expect(try Data(contentsOf: destination.appendingPathComponent("Study/Notes/notes.json")) == data)
    }

    @Test func buildsAuthenticatedWebDAVRequests() throws {
        let client = LampWebDAVClient(
            baseURL: try #require(URL(string: "https://dav.example.com/Lamp Bible/")),
            credentials: LampWebDAVCredentials(username: "reader", password: "secret")
        )
        let request = try client.makeRequest(method: "PUT", filename: "library.lampsync")

        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://dav.example.com/Lamp%20Bible/library.lampsync")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic cmVhZGVyOnNlY3JldA==")
        #expect(throws: LampSyncError.self) {
            _ = try client.makeRequest(method: "GET", filename: "../secrets")
        }
        #expect(throws: LampSyncError.self) {
            _ = try client.makeRequest(method: "GET", filename: "folder/\u{301}library.lampsync")
        }
    }

    @Test func rewritesPersonalArchiveModuleIDForIOS() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-ios-archive-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let sourceURL = root.appendingPathComponent("source.sqlite")
        var sourceDatabase: OpaquePointer?
        #expect(sqlite3_open(sourceURL.path, &sourceDatabase) == SQLITE_OK)
        let setup = """
            CREATE TABLE module_format (module_id TEXT NOT NULL);
            CREATE TABLE module_meta (id TEXT NOT NULL);
            CREATE TABLE note_entries (id TEXT NOT NULL, module_id TEXT NOT NULL);
            CREATE TABLE highlight_meta (id TEXT NOT NULL);
            INSERT INTO module_format VALUES ('personal-notes');
            INSERT INTO module_meta VALUES ('personal-notes');
            INSERT INTO note_entries VALUES ('note-1', 'personal-notes');
            INSERT INTO highlight_meta VALUES ('set-1');
            """
        #expect(sqlite3_exec(sourceDatabase, setup, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(sourceDatabase)

        let sourceData = try Data(contentsOf: sourceURL)
        let compressed = try #require(
            try? (sourceData as NSData).compressed(using: .zlib) as Data
        )
        #expect(try LampWebDAVPersonalArchiveAdapter.highlightSetID(in: compressed) == "set-1")
        let adapted = try LampWebDAVPersonalArchiveAdapter.archive(
            compressed,
            replacingModuleIDWith: "notes",
            kind: .notes
        )
        let databaseData = try #require(
            try? (adapted as NSData).decompressed(using: .zlib) as Data
        )
        let adaptedURL = root.appendingPathComponent("adapted.sqlite")
        try databaseData.write(to: adaptedURL)
        var adaptedDatabase: OpaquePointer?
        #expect(sqlite3_open_v2(adaptedURL.path, &adaptedDatabase, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(adaptedDatabase) }

        func value(_ sql: String) -> String? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(adaptedDatabase, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement else { return nil }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let text = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: text)
        }

        #expect(value("SELECT module_id FROM module_format") == "notes")
        #expect(value("SELECT id FROM module_meta") == "notes")
        #expect(value("SELECT module_id FROM note_entries") == "notes")
    }


    /// The per-file sync publishes writing workspaces under
    /// `Workspaces/Writing`, and takes them in from there; a backup keeps
    /// `Workspaces/Devotionals`, which every backup already made holds.
    @Test func aWorkspaceTravelsUnderEachLayoutsOwnFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-workspace-folders-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let workspace = source.appendingPathComponent("AgentWorkspaces/Writing/talk", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("Outline".utf8).write(to: workspace.appendingPathComponent("outline.md"))

        let perFile = root.appendingPathComponent("PerFile", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: source, to: perFile, writingFolder: .perFile)
        #expect(FileManager.default.fileExists(atPath: perFile.appendingPathComponent("Workspaces/Writing/talk/Documents/outline.md").path))
        #expect(!FileManager.default.fileExists(atPath: perFile.appendingPathComponent("Workspaces/Devotionals").path))

        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: source, to: backup)
        #expect(FileManager.default.fileExists(atPath: backup.appendingPathComponent("Workspaces/Devotionals/talk/Documents/outline.md").path))

        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try await LampWorkspaceSync.importPortableWorkspaces(from: perFile, into: destination, writingFolder: .perFile)
        #expect(try String(
            contentsOf: destination.appendingPathComponent("AgentWorkspaces/Writing/talk/outline.md"), encoding: .utf8
        ) == "Outline")
    }

    @Test func exportsAndImportsPortableWorkspaceContent() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-workspace-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceLibrary = root.appendingPathComponent("Source Library", isDirectory: true)
        let workspace = sourceLibrary
            .appendingPathComponent("AgentWorkspaces/Writing/talk-123", isDirectory: true)
        let context = workspace.appendingPathComponent("context/Research", isDirectory: true)
        let customSkill = workspace.appendingPathComponent(
            ".agents/skills/series-planner/references",
            isDirectory: true
        )
        let bundledSkill = workspace.appendingPathComponent(
            ".agents/skills/build-lamp-deck",
            isDirectory: true
        )
        let revisions = workspace.appendingPathComponent(".lamp/revisions", isDirectory: true)
        for directory in [workspace, context, customSkill, bundledSkill, revisions] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        try Data("Outline".utf8).write(to: workspace.appendingPathComponent("outline.md"))
        try Data("Series notes".utf8).write(to: workspace.appendingPathComponent("series.txt"))
        try Data("Primary prose".utf8).write(to: workspace.appendingPathComponent("draft.md"))
        try Data("Generated context".utf8).write(
            to: workspace.appendingPathComponent("DEVOTIONAL_CONTEXT.md")
        )
        try Data("Generated instructions".utf8).write(to: workspace.appendingPathComponent("AGENTS.md"))
        try Data("Generated provider config".utf8).write(to: workspace.appendingPathComponent(".mcp.json"))
        try Data("Source material".utf8).write(to: context.appendingPathComponent("source.pdf"))
        try Data("Skill".utf8).write(
            to: customSkill.deletingLastPathComponent().appendingPathComponent("SKILL.md")
        )
        try Data("Reference".utf8).write(to: customSkill.appendingPathComponent("format.md"))
        try Data("Bundled".utf8).write(to: bundledSkill.appendingPathComponent("SKILL.md"))
        try Data("Revision".utf8).write(to: revisions.appendingPathComponent("123.json"))
        try Data("Internal state".utf8).write(
            to: revisions.deletingLastPathComponent().appendingPathComponent("draft-sync.json")
        )

        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        try await LampWorkspaceSync.prepareLibraryForSync(at: sourceLibrary)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: sourceLibrary, to: backup)
        let portableWorkspace = backup.appendingPathComponent(
            "Workspaces/Devotionals/talk-123",
            isDirectory: true
        )
        #expect(try String(
            contentsOf: portableWorkspace.appendingPathComponent("Documents/outline.md"),
            encoding: .utf8
        ) == "Outline")
        #expect(try String(
            contentsOf: portableWorkspace.appendingPathComponent("Context/Research/source.pdf"),
            encoding: .utf8
        ) == "Source material")
        #expect(try String(
            contentsOf: backup.appendingPathComponent("Workspaces/Skills/series-planner/SKILL.md"),
            encoding: .utf8
        ) == "Skill")
        let exportedSelection = try JSONDecoder().decode(
            WorkspaceSkillSelection.self,
            from: Data(contentsOf: portableWorkspace.appendingPathComponent("EnabledSkills.json"))
        )
        #expect(exportedSelection.names == ["series-planner"])
        #expect(try String(
            contentsOf: portableWorkspace.appendingPathComponent("Revisions/123.json"),
            encoding: .utf8
        ) == "Revision")
        #expect(!FileManager.default.fileExists(
            atPath: portableWorkspace.appendingPathComponent("Documents/draft.md").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: portableWorkspace.appendingPathComponent("Documents/AGENTS.md").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: backup.appendingPathComponent("Workspaces/Skills/build-lamp-deck/SKILL.md").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: portableWorkspace.appendingPathComponent("Revisions/draft-sync.json").path
        ))

        // The portable names are intentionally non-hidden so the WebDAV archive
        // includes canonical skills and revisions.
        let archivedPaths = try LampSyncArchive.create(from: backup).entries.map(\.path)
        #expect(archivedPaths.contains("Workspaces/Skills/series-planner/SKILL.md"))
        #expect(archivedPaths.contains("Workspaces/Devotionals/talk-123/EnabledSkills.json"))
        #expect(archivedPaths.contains("Workspaces/Devotionals/talk-123/Revisions/123.json"))

        let destinationLibrary = root.appendingPathComponent("Destination Library", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationLibrary, withIntermediateDirectories: true)
        try await LampWorkspaceSync.importPortableWorkspaces(from: backup, into: destinationLibrary)
        let importedWorkspace = destinationLibrary.appendingPathComponent(
            "AgentWorkspaces/Writing/talk-123",
            isDirectory: true
        )
        #expect(try String(
            contentsOf: importedWorkspace.appendingPathComponent("outline.md"),
            encoding: .utf8
        ) == "Outline")
        #expect(try String(
            contentsOf: importedWorkspace.appendingPathComponent("context/Research/source.pdf"),
            encoding: .utf8
        ) == "Source material")
        #expect(try String(
            contentsOf: importedWorkspace.appendingPathComponent(
                ".agents/skills/series-planner/references/format.md"
            ),
            encoding: .utf8
        ) == "Reference")
        #expect(try String(
            contentsOf: importedWorkspace.appendingPathComponent(".lamp/revisions/123.json"),
            encoding: .utf8
        ) == "Revision")
        #expect(!FileManager.default.fileExists(
            atPath: importedWorkspace.appendingPathComponent("draft.md").path
        ))
        #expect(try String(
            contentsOf: importedWorkspace.appendingPathComponent(
                ".claude/skills/series-planner/references/format.md"
            ),
            encoding: .utf8
        ) == "Reference")
        #expect(try String(
            contentsOf: destinationLibrary.appendingPathComponent(
                "AgentSkills/series-planner/SKILL.md"
            ),
            encoding: .utf8
        ) == "Skill")
    }

    @Test func workspaceImportUsesNewestFileAndConvergesEqualTimestamps() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-workspace-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backupDocuments = root.appendingPathComponent(
            "Backup/Workspaces/Devotionals/talk-123/Documents",
            isDirectory: true
        )
        let localWorkspace = root.appendingPathComponent(
            "Library/AgentWorkspaces/Writing/talk-123",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: backupDocuments, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localWorkspace, withIntermediateDirectories: true)

        let remoteWins = backupDocuments.appendingPathComponent("remote-wins.md")
        let localRemoteWins = localWorkspace.appendingPathComponent("remote-wins.md")
        let localWins = backupDocuments.appendingPathComponent("local-wins.md")
        let localLocalWins = localWorkspace.appendingPathComponent("local-wins.md")
        let tied = backupDocuments.appendingPathComponent("tied.md")
        let localTied = localWorkspace.appendingPathComponent("tied.md")
        try Data("remote newer".utf8).write(to: remoteWins)
        try Data("local older".utf8).write(to: localRemoteWins)
        try Data("remote older".utf8).write(to: localWins)
        try Data("local newer".utf8).write(to: localLocalWins)
        try Data("zeta".utf8).write(to: tied)
        try Data("alpha".utf8).write(to: localTied)

        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let new = old.addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: remoteWins.path)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: localRemoteWins.path)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: localWins.path)
        try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: localLocalWins.path)
        try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: tied.path)
        try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: localTied.path)

        try await LampWorkspaceSync.importPortableWorkspaces(
            from: root.appendingPathComponent("Backup", isDirectory: true),
            into: root.appendingPathComponent("Library", isDirectory: true)
        )
        #expect(try String(contentsOf: localRemoteWins, encoding: .utf8) == "remote newer")
        #expect(try String(contentsOf: localLocalWins, encoding: .utf8) == "local newer")
        #expect(try String(contentsOf: localTied, encoding: .utf8) == "zeta")
    }

    @Test func importsLegacyPerWorkspaceSkillsIntoTheSharedCatalog() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-legacy-skills-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacySkill = root.appendingPathComponent(
            "Backup/Workspaces/Devotionals/talk-123/Skills/lesson-builder",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: legacySkill, withIntermediateDirectories: true)
        try """
        ---
        name: lesson-builder
        description: "Builds lessons"
        ---

        Build a lesson.
        """.write(
            to: legacySkill.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )

        let library = root.appendingPathComponent("Library", isDirectory: true)
        try await LampWorkspaceSync.importPortableWorkspaces(
            from: root.appendingPathComponent("Backup", isDirectory: true),
            into: library
        )

        let workspace = library.appendingPathComponent(
            "AgentWorkspaces/Writing/talk-123",
            isDirectory: true
        )
        #expect(FileManager.default.fileExists(
            atPath: library.appendingPathComponent("AgentSkills/lesson-builder/SKILL.md").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: workspace.appendingPathComponent(
                ".agents/skills/lesson-builder/SKILL.md"
            ).path
        ))
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: workspace,
            libraryRootURL: library
        ) == Set(["lesson-builder"]))
    }

    @Test func uploadsDownloadsAndHandlesMissingWebDAVArchive() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let baseURL = try #require(URL(string: "https://dav.example.com/sync/"))
        let client = LampWebDAVClient(baseURL: baseURL, session: session)
        let payload = Data("archive".utf8)

        TestURLProtocol.handler = { request in
            if request.httpMethod == "PUT" {
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
            }
            let status = request.httpMethod == "PUT" ? 201 : 200
            let body = request.httpMethod == "GET" ? payload : Data()
            return (HTTPURLResponse(
                url: try #require(request.url),
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!, body)
        }
        try await client.upload(payload, filename: "lamp-bible.lampsync")
        #expect(try await client.download(filename: "lamp-bible.lampsync") == payload)

        TestURLProtocol.handler = { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET" {
                return (HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["ETag": "\"archive-v1\""]
                )!, payload)
            }
            #expect(request.httpMethod == "PUT")
            #expect(request.value(forHTTPHeaderField: "If-Match") == "\"archive-v1\"")
            return (HTTPURLResponse(
                url: url, statusCode: 412, httpVersion: nil, headerFields: nil
            )!, Data())
        }
        let remote = try #require(try await client.read(path: "lamp-bible.lampsync"))
        #expect(remote.revision == "\"archive-v1\"")
        do {
            _ = try await client.write(
                payload, to: "lamp-bible.lampsync",
                condition: .ifRevision(try #require(remote.revision))
            )
            Issue.record("Expected the stale archive write to fail")
        } catch LampSyncError.remoteChanged {
            // The archive changed between the read and write.
        }

        TestURLProtocol.handler = { request in
            #expect(request.httpMethod == "PROPFIND")
            #expect(request.url?.absoluteString == "https://dav.example.com/sync/Notes/")
            let body = Data(#"""
                <?xml version="1.0" encoding="UTF-8"?>
                <d:multistatus xmlns:d="DAV:">
                  <d:response><d:href>/sync/Notes/</d:href></d:response>
                  <d:response><d:href>/sync/Notes/notes.lamp</d:href></d:response>
                  <d:response><d:href>/sync/Notes/My%20Study.lamp</d:href></d:response>
                  <d:response><d:href>/sync/Notes/readme.txt</d:href></d:response>
                  <d:response><d:href>/sync/Notes/folder.lamp/</d:href>
                    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
                  </d:response>
                </d:multistatus>
                """#.utf8)
            return (HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 207,
                httpVersion: nil,
                headerFields: nil
            )!, body)
        }
        #expect(try await client.listModuleFilenames(directory: "Notes") == ["notes.lamp", "My Study.lamp"])

        TestURLProtocol.handler = { request in
            #expect(request.url?.path == "/sync/Notes/notes.lamp")
            return (HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!, payload)
        }
        #expect(try await client.download(relativePath: "Notes/notes.lamp") == payload)
        #expect(throws: LampSyncError.self) {
            _ = try client.makeRequest(method: "GET", filename: "../secrets")
        }

        TestURLProtocol.handler = { request in
            (HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 404,
                httpVersion: nil,
                headerFields: nil
            )!, Data())
        }
        #expect(try await client.download(filename: "lamp-bible.lampsync") == nil)
    }
}

private final class TestURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let (response, data) = try Self.handler?(request)
                ?? { throw URLError(.badServerResponse) }()
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Two libraries standing in for two Macs, exchanging workspaces through a
/// portable backup the way a sync folder does.
struct WorkspaceConversationAndHistorySyncTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-conversation-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func workspace(in library: URL) throws -> URL {
        let workspace = library.appendingPathComponent(
            "AgentWorkspaces/Writing/talk-123",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return workspace
    }

    @Test func conversationsTravelAndTheirSessionsStayWithTheirMac() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = root.appendingPathComponent("Mac A", isDirectory: true)
        let macB = root.appendingPathComponent("Mac B", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)

        // Written before ownership was recorded, so it carries no install.
        let transcript = AgentChatTranscript(
            sessionID: "claude-session",
            messages: [AgentChatTranscript.Message(role: .user, text: "Tighten the opening", date: base)]
        )
        try AgentChatTranscriptStore.save(transcript, providerID: "claude", in: try workspace(in: macA))

        try await LampWorkspaceSync.exportPortableWorkspaces(from: macA, to: backup, installID: "mac-a")
        // The sync archive leaves out hidden paths; the transcript has to be
        // under a visible name to reach the other Mac at all.
        let archived = try LampSyncArchive.create(from: backup).entries.map(\.path)
        #expect(archived.contains("Workspaces/Devotionals/talk-123/Conversations/native-chat-claude.json"))

        _ = try workspace(in: macB)
        try await LampWorkspaceSync.importPortableWorkspaces(from: backup, into: macB)

        let arrived = AgentChatTranscriptStore.load(providerID: "claude", in: try workspace(in: macB))
        #expect(arrived.messages.map(\.text) == ["Tighten the opening"])
        #expect(arrived.sessionInstallID == "mac-a")
        #expect(arrived.resumableSessionID(forInstall: "mac-b") == nil)
        #expect(arrived.resumableSessionID(forInstall: "mac-a") == "claude-session")
    }

    @Test func conversationsContinuedOnBothMacsAreReconciledNotOverwritten() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = root.appendingPathComponent("Mac A", isDirectory: true)
        let macB = root.appendingPathComponent("Mac B", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        let conversation = UUID()
        let shared = AgentChatTranscript.Message(role: .user, text: "shared", date: base)

        try AgentChatTranscriptStore.save(
            AgentChatTranscript(
                conversationID: conversation, sessionID: "a", sessionInstallID: "mac-a",
                messages: [shared, .init(role: .user, text: "from a", date: base.addingTimeInterval(20))]
            ),
            providerID: "codex",
            in: try workspace(in: macA)
        )
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(
                conversationID: conversation, sessionID: "b", sessionInstallID: "mac-b",
                messages: [shared, .init(role: .user, text: "from b", date: base.addingTimeInterval(10))]
            ),
            providerID: "codex",
            in: try workspace(in: macB)
        )

        try await LampWorkspaceSync.exportPortableWorkspaces(from: macA, to: backup, installID: "mac-a")
        try await LampWorkspaceSync.importPortableWorkspaces(from: backup, into: macB)

        let merged = AgentChatTranscriptStore.load(providerID: "codex", in: try workspace(in: macB))
        #expect(merged.messages.map(\.text) == ["shared", "from b", "from a"])
        #expect(merged.sessionID == nil)
    }

    // The old raw-value decoder rejects an entire file for a new kind.
    // These are the fields that reader used for the single edits below.
    private struct LegacyEdit: Decodable {
        enum Kind: String, Decodable { case agentEdit, userEdit, restoration }
        let id: UUID
        let kind: Kind
        let createdAt: Date
        let documentPath: String?
        let beforeMarkdown: String
        let afterMarkdown: String

        var revision: DevotionalAgentRevision {
            DevotionalAgentRevision(
                id: id, createdAt: createdAt, kind: DevotionalAgentRevisionKind(rawValue: kind.rawValue)!,
                documentPath: documentPath, beforeMarkdown: beforeMarkdown, afterMarkdown: afterMarkdown
            )
        }
    }

    @Test func protectedHistorySurvivesAnOlderCompactorAndWorkspaceSync() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let older = root.appendingPathComponent("Older")
        let destination = root.appendingPathComponent("Destination")
        let folder = try workspace(in: source)
        let event = UUID()
        try DevotionalAgentRevisionStore.record(
            kind: .incomingChange, before: "A", after: "B", eventID: event, in: folder, createdAt: base
        )
        let name = "\(Int64(base.timeIntervalSince1970 * 1000))-\(event.uuidString).json"
        let path = ".lamp/revisions/" + name
        let original = try Data(contentsOf: folder.appendingPathComponent(path))

        func transfer(_ from: URL, to target: URL) async throws {
            let backup = root.appendingPathComponent(UUID().uuidString)
            try await LampWorkspaceSync.exportPortableWorkspaces(from: from, to: backup, installID: "mac")
            try await LampWorkspaceSync.importPortableWorkspaces(from: backup, into: target)
        }
        try await transfer(source, to: older)
        let other = try workspace(in: older)
        let directory = other.appendingPathComponent(".lamp/revisions")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        for index in 0..<2 {
            let edit = DevotionalAgentRevision(
                createdAt: base.addingTimeInterval(Double(index + 1)), kind: .userEdit,
                beforeMarkdown: "typing \(index)", afterMarkdown: "typing \(index + 1)"
            )
            try encoder.encode(edit).write(to: directory.appendingPathComponent(edit.id.uuidString + ".json"))
        }
        // As in the old store, compact and retire only the decoded files.
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let readable = try files.compactMap { url -> (URL, DevotionalAgentRevision)? in
            let bytes = try Data(contentsOf: url)
            guard let edit = try? decoder.decode(LegacyEdit.self, from: bytes) else { return nil }
            return (url, edit.revision)
        }
        #expect(files.count == 3 && readable.count == 2)
        let kept = DevotionalAgentRevisionCompactor.compact(readable.map { $0.1 }, now: base.addingTimeInterval(3))
        #expect(kept.count == 1)
        for edit in kept {
            try encoder.encode(edit).write(to: directory.appendingPathComponent(edit.id.uuidString + ".json"))
        }
        for (url, edit) in readable where !kept.contains(where: { $0.id == edit.id }) {
            try FileManager.default.removeItem(at: url)
        }
        #expect(try Data(contentsOf: other.appendingPathComponent(path)) == original)
        try await transfer(older, to: destination)
        let reloaded = try workspace(in: destination)
        #expect(try Data(contentsOf: reloaded.appendingPathComponent(path)) == original)
        let history = try DevotionalAgentRevisionStore.revisions(in: reloaded)
        #expect(history.first { $0.id == event }?.afterMarkdown == "B")
        #expect(history.first { $0.kind == .userEdit }?.beforeMarkdown == "typing 0")
        #expect(history.first { $0.kind == .userEdit }?.afterMarkdown == "typing 2")
    }

    @Test func compactedHistoryStaysCompactedOnBothMacs() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = root.appendingPathComponent("Mac A", isDirectory: true)
        let macB = root.appendingPathComponent("Mac B", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)

        // Both Macs hold the same keystroke-level history from before
        // compaction existed — the case that grew one workspace to 32 MB.
        let originals = (0..<30).map { index in
            DevotionalAgentRevision(
                createdAt: base.addingTimeInterval(Double(index) * 5),
                kind: .userEdit,
                documentPath: "draft.md",
                beforeMarkdown: "draft \(index)",
                afterMarkdown: "draft \(index + 1)"
            )
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        for library in [macA, macB] {
            let directory = try workspace(in: library)
                .appendingPathComponent(".lamp/revisions", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for revision in originals {
                try encoder.encode(revision).write(
                    to: directory.appendingPathComponent("\(revision.id.uuidString).json")
                )
            }
        }

        // Mac A compacts and publishes; Mac B pulls. The union merge hands Mac B
        // the merged revision on top of its own thirty originals.
        try await LampWorkspaceSync.prepareLibraryForSync(at: macA)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: macA, to: backup, installID: "mac-a")
        try await LampWorkspaceSync.importPortableWorkspaces(from: backup, into: macB)

        func revisionFiles(_ library: URL) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(
                at: try workspace(in: library).appendingPathComponent(".lamp/revisions", isDirectory: true),
                includingPropertiesForKeys: nil
            )
        }
        #expect(try revisionFiles(macA).count == 1)
        #expect(try revisionFiles(macB).count == 1)
        #expect(try revisionFiles(macA).map(\.lastPathComponent) == revisionFiles(macB).map(\.lastPathComponent))

        let history = try DevotionalAgentRevisionStore.revisions(in: try workspace(in: macB))
        #expect(history.count == 1)
        #expect(history.first?.beforeMarkdown == "draft 0")
        #expect(history.first?.afterMarkdown == "draft 30")
    }

    /// A waiting-message queue never travels as a conversation: not sent,
    /// whether it is empty (which decodes as an empty transcript) or holds
    /// waiting messages, and not taken in from another Mac's export, where it
    /// would replace this Mac's queue.
    @Test func aQueueFileNeverSyncsAsAConversation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = root.appendingPathComponent("Mac A", isDirectory: true)
        let macB = root.appendingPathComponent("Mac B", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        let workspaceA = try workspace(in: macA)
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(messages: [AgentChatTranscript.Message(role: .user, text: "Build the deck", date: base)]),
            providerID: "codex", in: workspaceA
        )
        // A queue with nothing in it decodes as an empty transcript: the store
        // never writes one, but an older or interrupted writer can leave it.
        let emptyQueue = Data(#"{"messages":[]}"#.utf8)
        try emptyQueue.write(to: AgentChatQueueStore.url(providerID: "codex", in: workspaceA))
        try AgentChatQueueStore.save(AgentChatQueue(messages: [AgentChatQueue.Message(text: "Check the references")]), providerID: "claude", in: workspaceA)

        try await LampWorkspaceSync.exportPortableWorkspaces(from: macA, to: backup, installID: "mac-a")
        let archived = try LampSyncArchive.create(from: backup).entries.map(\.path)
        #expect(archived.contains("Workspaces/Devotionals/talk-123/Conversations/native-chat-codex.json"))
        #expect(!archived.contains { $0.contains("native-chat-queue-") }, "\(archived)")

        // Another Mac's export carrying one anyway.
        let conversations = backup.appendingPathComponent("Workspaces/Devotionals/talk-123/Conversations", isDirectory: true)
        try emptyQueue.write(to: conversations.appendingPathComponent("native-chat-queue-codex.json"))
        let workspaceB = try workspace(in: macB)
        let waiting = AgentChatQueue(messages: [AgentChatQueue.Message(text: "Add a map")])
        try AgentChatQueueStore.save(waiting, providerID: "codex", in: workspaceB)
        try await LampWorkspaceSync.importPortableWorkspaces(from: backup, into: macB)
        #expect(AgentChatQueueStore.load(providerID: "codex", in: workspaceB) == waiting)
        #expect(AgentChatTranscriptStore.load(providerID: "codex", in: workspaceB).messages.map(\.text) == ["Build the deck"])
    }
}
