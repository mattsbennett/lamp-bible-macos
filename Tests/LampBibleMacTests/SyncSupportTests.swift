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
