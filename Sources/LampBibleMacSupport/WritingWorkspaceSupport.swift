import Foundation
import LampCore
import LampModuleKit

public typealias DevotionalAgentRevisionKind = LampDevotionalAgentRevisionKind
public typealias DevotionalAgentRevision = LampDevotionalAgentRevision
public typealias DevotionalAgentRevisionCompactor = LampDevotionalAgentRevisionCompactor
public typealias DevotionalAgentRevisionHistory = LampDevotionalAgentRevisionHistory
public typealias DevotionalAgentRevisionStore = LampDevotionalAgentRevisionStore

/// What the writing editor has open and selected, as the writing chat is
/// told it.
///
/// A Chat message is sent with it. A Terminal session is handed it with each
/// message by a hook (see `AgentTerminalLaunchPlanner.contextCommand`), which
/// reads it from `stateURL(in:)`, where the editor keeps it current.
public struct WritingEditorFocus: Equatable, Sendable {
    /// The file, from the workspace: `draft.md` for the writing's own prose.
    public var documentPath: String
    /// What the editor calls it: "Main Prose", or the file's name.
    public var documentName: String
    public var isVisual: Bool
    public var selectedText: String?
    /// Where the selection is, by line, on the Markdown surface. The visual
    /// editor shows no lines.
    public var selectedLines: ClosedRange<Int>?

    public init(
        documentPath: String,
        documentName: String,
        isVisual: Bool,
        selectedText: String? = nil,
        selectedLines: ClosedRange<Int>? = nil
    ) {
        self.documentPath = documentPath
        self.documentName = documentName
        self.isVisual = isVisual
        self.selectedText = selectedText.flatMap { $0.isEmpty ? nil : $0 }
        self.selectedLines = selectedLines
    }

    /// The Markdown surface, from its text and selection. Nothing is counted
    /// unless something is selected, so a caret moving as the writer types
    /// costs nothing.
    public static func markdown(
        documentPath: String,
        documentName: String,
        text: String,
        selection: NSRange
    ) -> WritingEditorFocus {
        let string = text as NSString
        let range = NSIntersectionRange(selection, NSRange(location: 0, length: string.length))
        guard range.length > 0 else {
            return WritingEditorFocus(documentPath: documentPath, documentName: documentName, isVisual: false)
        }
        func line(at location: Int) -> Int {
            string.substring(to: location).utf16.lazy.filter { $0 == 0x0A }.count + 1
        }
        let first = line(at: range.location)
        let last = line(at: NSMaxRange(range) - 1)
        return WritingEditorFocus(
            documentPath: documentPath,
            documentName: documentName,
            isVisual: false,
            selectedText: string.substring(with: range),
            selectedLines: first...last
        )
    }

    /// The most of a selection the chat is sent. The agent can read the file.
    static let maximumSelectionCharacters = 8_000

    public var contextText: String {
        let surface = isVisual ? "the visual editor" : "the Markdown editor"
        var lines = [
            "Lamp's writing editor, as it was when this message was sent:",
            "Open: `\(documentPath)` (\(documentName)), in \(surface).",
        ]
        guard let selectedText else {
            lines.append("Nothing is selected.")
            return lines.joined(separator: "\n")
        }
        if let selectedLines {
            let place = selectedLines.count == 1
                ? "line \(selectedLines.lowerBound)"
                : "lines \(selectedLines.lowerBound)–\(selectedLines.upperBound)"
            lines.append("Selected, \(place) as the editor has it:")
        } else {
            lines.append("Selected, as the visual editor shows it (without its Markdown marks):")
        }
        let shown = selectedText.count > Self.maximumSelectionCharacters
            ? String(selectedText.prefix(Self.maximumSelectionCharacters))
                + "… (the selection runs on; the file has the rest)"
            : selectedText
        lines.append("\"\"\"\n\(shown)\n\"\"\"")
        return lines.joined(separator: "\n")
    }

    /// A Chat message as the provider is sent it.
    public func prompt(for message: String) -> String {
        "\(contextText)\n\nThe user's message:\n\(message)"
    }

    /// Where the editor keeps this for a Terminal session to be handed.
    /// Under `.lamp`, which sync leaves alone and Lamp does not open as a tab.
    public static func stateURL(in workspace: URL) -> URL {
        workspace
            .appendingPathComponent(".lamp", isDirectory: true)
            .appendingPathComponent("editor.md")
    }

    /// What `stateURL(in:)` holds: this, and after it what of the writing is
    /// still marked for the writer to read (`reviewNote`, nil while marks
    /// are off). A Terminal session is told the marks only from here, as a
    /// Chat message is told them with the message.
    public func stateText(reviewNote: String? = nil) -> String {
        guard let reviewNote else { return contextText + "\n" }
        return "\(contextText)\n\n\(reviewNote)\n"
    }

    public func write(to workspace: URL, reviewNote: String? = nil) throws {
        let url = Self.stateURL(in: workspace)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try stateText(reviewNote: reviewNote).write(to: url, atomically: true, encoding: .utf8)
    }
}

/// How a workspace's chat files are named, and which of them are
/// transcripts: here, where both the app and `lamp-mcp` (which reads
/// transcripts without the chat stores) are built with it.
public enum AgentChatFileNames {
    public static let transcriptPrefix = "native-chat-"
    public static let queuePrefix = "native-chat-queue-"

    /// `native-chat-<provider>.json`, with a provider name of letters,
    /// digits, hyphens and underscores only. Sync uses this to decide which
    /// incoming names to accept, so it admits nothing that could address
    /// another path.
    ///
    /// Never a waiting-message queue (`native-chat-queue-<provider>.json`),
    /// told apart by its name, not by whether it decodes: one holding only
    /// sent steers decodes as an empty transcript, and synced as one it would
    /// replace another Mac's queue. Everything that lists transcripts asks
    /// here.
    public static func isTranscript(_ name: String) -> Bool {
        guard name.hasPrefix(transcriptPrefix), name.hasSuffix(".json"), !name.hasPrefix(queuePrefix)
        else { return false }
        let provider = name.dropFirst(transcriptPrefix.count).dropLast(".json".count)
        guard !provider.isEmpty else { return false }
        return provider.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
                || scalar == "-" || scalar == "_"
        }
    }
}

/// Lamp's own record of its chats — reader chats and writings' assistant
/// chats — for an agent asked about another conversation.
///
/// Read from Lamp's transcripts, whichever provider carried each chat, so
/// asking works the same from every provider and never touches a CLI's own
/// session files. Chats are personal, so the tools that use this answer to
/// the same setting as personal writing.
///
/// Self-contained, because the helper's own build compiles this file and
/// not the chat stores: it reads Lamp's transcript files with a decoder of
/// its own, and `LampAgentChatHistoryTests` writes them with the real store
/// so the two cannot drift apart unnoticed.
public enum LampAgentChatHistory {
    /// Where `AgentChatTranscriptStore` keeps a workspace's transcripts and
    /// how it names them, and where reader chats' workspaces are.
    static let transcriptFolder = ".lamp"
    static let transcriptPrefix = "native-chat-"
    static let readerFolder = "AgentWorkspaces/Reader"

    private struct StoredTranscript: Decodable {
        struct Message: Decodable {
            let role: String
            let text: String
            let date: Date
        }
        let messages: [Message]
    }
    public struct Summary: Codable, Equatable, Sendable {
        /// `reader:<id>` or `writing:<writing id>`: what `read_chat` takes.
        public let chatID: String
        public let kind: String
        /// How the reader would know it: a reader chat by its opening
        /// question, a writing's chat by the writing's title.
        public let title: String
        public let providers: [String]
        public let messageCount: Int
        public let lastSpoken: Date?
        /// The chat this question is being asked in.
        public let isThisChat: Bool

        // In the tools' own spelling: `read_chat` takes a `chat_id`.
        enum CodingKeys: String, CodingKey {
            case chatID = "chat_id", kind, title, providers
            case messageCount = "message_count", lastSpoken = "last_spoken", isThisChat = "is_this_chat"
        }
    }

    public struct Line: Codable, Equatable, Sendable {
        public let role: String
        public let text: String
        public let date: Date
    }

    public struct Reading: Codable, Equatable, Sendable {
        public let chatID: String
        public let title: String
        public let provider: String
        public let providers: [String]
        public let totalMessages: Int
        /// Where `messages` starts in the conversation, counted from its
        /// first message; ask again with a smaller offset for earlier ones.
        public let offset: Int
        public let messages: [Line]

        enum CodingKeys: String, CodingKey {
            case chatID = "chat_id", title, provider, providers
            case totalMessages = "total_messages", offset, messages
        }
    }

    public enum Failure: Error, Equatable {
        case unknownChat(String)
        case noSuchProvider(String)
    }

    /// The longest a single message is given back, so one long reply can't
    /// crowd out the rest of the window.
    static let longestMessage = 4000

    public static func list(
        libraryRootURL: URL,
        thisReaderChat: UUID? = nil,
        thisWorkspace: URL? = nil,
        kind: String? = nil,
        limit: Int = 30
    ) -> [Summary] {
        // Ordered by when each chat's transcripts were last written, from
        // the files' dates alone, so only the chats returned are read.
        var candidates: [(chatID: String, kind: String, workspace: URL, isThisChat: Bool, newest: Date)] = []
        if kind == nil || kind == "reader" {
            let folder = libraryRootURL.appendingPathComponent(readerFolder, isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard let id = UUID(uuidString: name) else { continue }
                let workspace = folder.appendingPathComponent(name, isDirectory: true)
                guard let newest = newestTranscript(in: workspace) else { continue }
                candidates.append(("reader:\(id.uuidString)", "reader", workspace, id == thisReaderChat, newest))
            }
        }
        if kind == nil || kind == "writing" {
            let root = LampWritingWorkspace.root(libraryRootURL: libraryRootURL)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
                let workspace = root.appendingPathComponent(name, isDirectory: true)
                guard let writingID = writingID(in: workspace),
                      let newest = newestTranscript(in: workspace) else { continue }
                let isThis = thisWorkspace.map {
                    $0.standardizedFileURL.path == workspace.standardizedFileURL.path
                } ?? false
                candidates.append(("writing:\(writingID)", "writing", workspace, isThis, newest))
            }
        }
        candidates.sort { $0.newest > $1.newest }
        // Read newest first until enough have something in them: a chat that
        // was cleared has a fresh file and no messages, and must not take the
        // place of an older one that has.
        var summaries: [Summary] = []
        for candidate in candidates where summaries.count < max(1, limit) {
            let transcripts = transcripts(in: candidate.workspace)
            guard !transcripts.isEmpty else { continue }
            summaries.append(Summary(
                chatID: candidate.chatID,
                kind: candidate.kind,
                title: candidate.kind == "writing"
                    ? writingTitle(in: candidate.workspace) ?? "Untitled writing"
                    : opening(of: transcripts) ?? "Reader chat",
                providers: transcripts.map(\.provider),
                messageCount: transcripts.reduce(0) { $0 + $1.transcript.messages.count },
                lastSpoken: transcripts.compactMap { $0.transcript.messages.last?.date }.max(),
                isThisChat: candidate.isThisChat
            ))
        }
        return summaries
    }

    /// When a workspace's newest transcript file was written, or nil if it
    /// has none.
    private static func newestTranscript(in workspace: URL) -> Date? {
        let folder = workspace.appendingPathComponent(transcriptFolder, isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter(AgentChatFileNames.isTranscript)
            .compactMap { LampFileModification.date(of: folder.appendingPathComponent($0)) }
            .max()
    }

    /// The writing a workspace holds, from its identifier file.
    private static func writingID(in workspace: URL) -> String? {
        guard let text = try? String(
            contentsOf: workspace.appendingPathComponent(LampWritingWorkspace.identifierFilename), encoding: .utf8
        ) else { return nil }
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    /// The writing's own title, from the brief Lamp writes into its
    /// workspace from the library (`- Title: …`), else what its draft calls
    /// itself.
    static func writingTitle(in workspace: URL) -> String? {
        if let brief = try? String(
            contentsOf: workspace.appendingPathComponent(LampWritingWorkspace.contextFilename), encoding: .utf8
        ) {
            for line in brief.split(separator: "\n").prefix(12) where line.hasPrefix("- Title: ") {
                let title = line.dropFirst("- Title: ".count).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return title }
            }
        }
        return draftTitle(in: workspace)
    }

    private static func draftTitle(in workspace: URL) -> String? {
        let draft = (try? String(
            contentsOf: workspace.appendingPathComponent(LampWritingWorkspace.draftFilename), encoding: .utf8
        )) ?? ""
        return LampWritingWorkspace.title(ofDraft: draft)
    }

    /// A window of one chat's conversation with one provider: by default the
    /// most recent messages, or from `offset` counted from the first.
    public static func read(
        chatID: String,
        provider: String? = nil,
        libraryRootURL: URL,
        offset: Int? = nil,
        limit: Int = 30
    ) throws -> Reading {
        guard let workspace = workspace(for: chatID, libraryRootURL: libraryRootURL) else {
            throw Failure.unknownChat(chatID)
        }
        let transcripts = transcripts(in: workspace)
        guard !transcripts.isEmpty else { throw Failure.unknownChat(chatID) }
        let chosen: (provider: String, transcript: StoredTranscript)
        if let provider {
            guard let match = transcripts.first(where: { $0.provider == provider }) else {
                throw Failure.noSuchProvider(provider)
            }
            chosen = match
        } else {
            // The provider spoken with last, when the reader doesn't say.
            chosen = transcripts.max {
                ($0.transcript.messages.last?.date ?? .distantPast) < ($1.transcript.messages.last?.date ?? .distantPast)
            }!
        }
        let messages = chosen.transcript.messages
        let size = min(max(1, limit), 100)
        let start = min(max(0, offset ?? max(0, messages.count - size)), messages.count)
        let window = messages[start..<min(messages.count, start + size)]
        return Reading(
            chatID: chatID,
            title: title(chatID: chatID, libraryRootURL: libraryRootURL, transcripts: transcripts),
            provider: chosen.provider,
            providers: transcripts.map(\.provider),
            totalMessages: messages.count,
            offset: start,
            messages: window.map { message in
                Line(
                    role: message.role,
                    text: message.text.count > longestMessage
                        ? String(message.text.prefix(longestMessage)) + " …"
                        : message.text,
                    date: message.date
                )
            }
        )
    }

    /// The workspace a chat ID names, or nil when it names none. Reader
    /// chats by a UUID, writings by an identifier the writing workspaces
    /// list, so no caller can steer this at an arbitrary folder.
    static func workspace(for chatID: String, libraryRootURL: URL) -> URL? {
        if chatID.hasPrefix("reader:"), let id = UUID(uuidString: String(chatID.dropFirst("reader:".count))) {
            return libraryRootURL.appendingPathComponent(readerFolder, isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
        }
        if chatID.hasPrefix("writing:") {
            // The workspace this ID derives, holding this ID: no scan of
            // every writing, and nothing an argument can steer elsewhere.
            let writingID = String(chatID.dropFirst("writing:".count))
            guard !writingID.isEmpty else { return nil }
            let workspace = LampWritingWorkspace.url(libraryRootURL: libraryRootURL, writingID: writingID)
            return self.writingID(in: workspace) == writingID ? workspace : nil
        }
        return nil
    }

    private static func title(
        chatID: String, libraryRootURL: URL,
        transcripts: [(provider: String, transcript: StoredTranscript)]
    ) -> String {
        if chatID.hasPrefix("writing:"),
           let workspace = workspace(for: chatID, libraryRootURL: libraryRootURL) {
            return writingTitle(in: workspace) ?? "Untitled writing"
        }
        return opening(of: transcripts) ?? "Reader chat"
    }

    /// The first thing the reader said, over every provider's transcript.
    private static func opening(of transcripts: [(provider: String, transcript: StoredTranscript)]) -> String? {
        transcripts.flatMap(\.transcript.messages)
            .filter { $0.role == "user" }.min { $0.date < $1.date }
            .map { String($0.text.prefix(120)) }
    }

    /// Each provider's transcript in a workspace that holds any messages.
    private static func transcripts(in workspace: URL) -> [(provider: String, transcript: StoredTranscript)] {
        let folder = workspace.appendingPathComponent(transcriptFolder, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // The store's own test of a transcript's name (a provider of letters,
        // digits, hyphens and underscores, and never the queue's file).
        return names.filter(AgentChatFileNames.isTranscript).sorted().compactMap { name in
            let provider = String(name.dropFirst(transcriptPrefix.count).dropLast(".json".count))
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let transcript = try? JSONDecoder().decode(StoredTranscript.self, from: data),
                  !transcript.messages.isEmpty
            else { return nil }
            return (provider, transcript)
        }
    }
}
