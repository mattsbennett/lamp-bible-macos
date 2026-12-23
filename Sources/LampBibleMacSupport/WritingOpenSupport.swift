import Foundation
import LampCore
import LampModuleKit

/// Writings an agent in one of Lamp's chats has asked Lamp to open.
///
/// `open_writing` runs in `lamp-mcp`, a process of its own, and Lamp has the
/// windows. As with a writing asked to be started, the helper writes down
/// what was asked for, and Lamp opens it when the reply that asked has
/// finished: in a writing window of its own, never in place of an editor
/// already open.
///
/// Each request is a file of its own, named by the turn it is for and its
/// id (`fileName`), which the helper writes once and never replaces or
/// removes; a turn reads only the files whose names could be its own. The
/// turn that owns it takes it: records its line, saves, then removes the
/// file (`remove`). A native turn's helper is started with a token Lamp
/// made for that turn (`LampAgentMCPConfiguration.HelperTurn`), and the
/// turn's end takes exactly the requests bearing it (`take`). A helper with
/// no token (a Terminal's, an OpenCode chat's, which reads its settings
/// from a file, or a CLI run by hand) can't say which turn asked: it is
/// told that nothing opens, an app outside Lamp is given a link, and
/// neither writes anything.
///
/// In Application Support beside the descriptor, outside the library, so a
/// request never syncs.
public enum LampWritingOpens {
    public static let directoryName = "WritingOpens"

    /// The line the asking chat keeps, with its button to open the writing
    /// again. Its `name` is the writing's identifier, and its id the
    /// request's, so a turn read twice records it once. Kept by a Lamp that
    /// has no name for it, as every event kind is, and drawn by none that
    /// hasn't.
    public static let eventKind = "openWriting"

    /// The chat that asked, as the helper was told it when it started:
    /// never something the agent supplies.
    public enum Asker: Hashable, Sendable {
        /// A reader chat, by its identifier.
        case readerChat(UUID)
        /// A writing's chat, by its workspace's folder name, which both the
        /// helper (`--workspace`) and the chat know without reading anything.
        case writing(workspaceFolder: String)

        public static func writing(workspace: URL) -> Asker {
            .writing(workspaceFolder: workspace.standardizedFileURL.lastPathComponent)
        }
    }

    /// One request, as the helper writes it.
    public struct Request: Codable, Equatable, Sendable {
        /// Its own, and its file's name.
        public let id: UUID
        /// The writing to open, as the agent gave it; nil where the chat
        /// asked for its own writing, open already where it asked. Written
        /// all the same, so the last asked for in a turn is what opens.
        public let writingID: String?
        /// The reader chat that asked, or nil.
        public let readerChatID: UUID?
        /// The folder of the writing whose chat asked, or nil.
        public let writingWorkspaceFolder: String?
        /// The token Lamp started the helper with, for the turn it serves.
        public let turn: UUID
        /// Counted by the helper that wrote it, from 0: which of two asked
        /// in the same millisecond came last.
        public let sequence: Int
        public let askedAt: Date

        public init(
            id: UUID = UUID(), writingID: String?, asker: Asker, turn: UUID,
            sequence: Int = 0, askedAt: Date = Date()
        ) {
            self.id = id
            self.writingID = writingID
            switch asker {
            case .readerChat(let chat):
                readerChatID = chat
                writingWorkspaceFolder = nil
            case .writing(let folder):
                readerChatID = nil
                writingWorkspaceFolder = folder
            }
            self.turn = turn
            self.sequence = sequence
            self.askedAt = askedAt
        }

        /// Who asked, or nil for a file that names neither.
        public var asker: Asker? {
            if let readerChatID { return .readerChat(readerChatID) }
            if let writingWorkspaceFolder { return .writing(workspaceFolder: writingWorkspaceFolder) }
            return nil
        }

        /// What it opens, if anything.
        public var open: Open? {
            writingID.map { Open(requestID: id, writingID: $0) }
        }
    }

    /// What a turn's end carries: the writing the last request it took
    /// asked for, and that request.
    public struct Open: Equatable, Sendable {
        public let requestID: UUID
        public let writingID: String

        public init(requestID: UUID, writingID: String) {
            self.requestID = requestID
            self.writingID = writingID
        }
    }

    public static func directoryURL(inApplicationSupport root: URL) -> URL {
        LampAgentDescriptorStore.directoryURL(inApplicationSupport: root)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// The most a request's file holds: far more than any the helper
    /// writes. A file over it is skipped and removed unread.
    public static let largestFile = 16 * 1024

    /// A request's file name, `<token>.<id>.json`, which says whose it is,
    /// so a turn reads only files that could be its own.
    static func fileName(of request: Request) -> String {
        "\(request.turn.uuidString).\(request.id.uuidString).json"
    }

    static func url(inApplicationSupport root: URL, request: Request) -> URL {
        directoryURL(inApplicationSupport: root).appendingPathComponent(fileName(of: request))
    }

    /// A request larger than `largestFile`, which no turn would read.
    public struct TooLarge: Error, Equatable {}

    /// Writes the request down under its own id: whole, and never over a
    /// file already there. One larger than `largestFile` is refused
    /// (`TooLarge`), unwritten.
    @discardableResult
    public static func write(
        _ request: Request,
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard request.asker != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        let destination = url(inApplicationSupport: root, request: request)
        let data = try encoded(request)
        guard data.count <= largestFile else { throw TooLarge() }
        let directory = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Written beside it under a name no reader lists, then moved into
        // place, which fails rather than replace a request.
        let staged = directory.appendingPathComponent(".\(request.id.uuidString).\(UUID().uuidString).tmp")
        try data.write(to: staged)
        do {
            try fileManager.moveItem(at: staged, to: destination)
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
        return destination
    }

    /// The request as its file holds it.
    static func encoded(_ request: Request) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(request)
    }

    /// Every request waiting.
    public static func requests(inApplicationSupport root: URL, fileManager: FileManager = .default) -> [Request] {
        requests(named: "", inApplicationSupport: root, fileManager: fileManager)
    }

    /// The requests whose file names begin with `prefix`, oldest first. A
    /// file that cannot be read, or whose name is not the one its request
    /// gives (`fileName`), is none; one larger than `largestFile` is
    /// removed unread.
    static func requests(
        named prefix: String, inApplicationSupport root: URL, fileManager: FileManager = .default
    ) -> [Request] {
        let directory = directoryURL(inApplicationSupport: root)
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return names.compactMap { name -> Request? in
            guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
            let file = directory.appendingPathComponent(name)
            guard let size = (try? fileManager.attributesOfItem(atPath: file.path))?[.size] as? Int,
                  size <= largestFile else {
                try? fileManager.removeItem(at: file)
                return nil
            }
            guard let data = try? Data(contentsOf: file), data.count <= largestFile,
                  let request = try? decoder.decode(Request.self, from: data),
                  fileName(of: request) == name, request.asker != nil
            else { return nil }
            return request
        }
        .sorted(by: isEarlier)
    }

    /// Whether `a` was asked before `b`: by the time, then by the helper's
    /// count, then by id so the order is the same at every read.
    static func isEarlier(_ a: Request, _ b: Request) -> Bool {
        if a.askedAt != b.askedAt { return a.askedAt < b.askedAt }
        if a.sequence != b.sequence { return a.sequence < b.sequence }
        return a.id.uuidString < b.id.uuidString
    }

    /// What one turn's requests open: the last asked for, which may be
    /// nothing.
    public static func opened(by requests: [Request]) -> Open? {
        requests.max(by: isEarlier)?.open
    }

    /// What one turn's end takes, in this chat: the requests bearing its
    /// token, whatever else ran beside it, and what they open: the last
    /// asked for, which may be nothing. The taker removes them once its
    /// line is saved (`remove`).
    public static func take(
        turn token: UUID,
        by asker: Asker,
        inApplicationSupport root: URL
    ) -> (open: Open?, requests: [Request]) {
        let mine = requests(named: "\(token.uuidString).", inApplicationSupport: root)
            .filter { $0.turn == token && $0.asker == asker }
        return (opened(by: mine), mine)
    }

    /// Removes these requests' files: by whoever took them, once their line
    /// is saved.
    public static func remove(
        _ requests: [Request], inApplicationSupport root: URL, fileManager: FileManager = .default
    ) {
        for request in requests {
            try? fileManager.removeItem(at: url(inApplicationSupport: root, request: request))
        }
    }

    /// Every request, gone: at launch, when each was asked in a reply that
    /// ended with an earlier run of Lamp, and opening a window for it now
    /// would come out of nowhere.
    public static func forgetAll(
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) {
        try? fileManager.removeItem(at: directoryURL(inApplicationSupport: root))
    }
}
