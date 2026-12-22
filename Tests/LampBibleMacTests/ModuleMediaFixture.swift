import CryptoKit
import Foundation
import LampCore
import LampModuleKit
import SQLite3

/// A `.lamp` being shared with its own pictures inside it, in a
/// `module_media` table, as core takes one in (`LampModuleMedia`): one row
/// per file, its path in the module's media folder, its size, the SHA-256
/// of its bytes, and the bytes.
///
/// Built here, not by the Mac's export (`LampExportWithMedia`), so that an
/// import's tests can carry a file the export would never write: the module
/// unpacked, the table added, and packed again with core's own codec.
enum ModuleMediaFixture {
    static let one = Data("the first picture".utf8)
    static let two = Data("the second picture".utf8)

    /// A book compiled as a publisher's would be, whose media names
    /// `pictures`.
    static func book(id: String, pictures: [String], in directory: URL) throws -> URL {
        let media = pictures.enumerated().map { index, name in
            ["id": "m\(index)", "type": "image", "filename": name, "mimeType": "image/png"]
        }
        let book: [String: Any] = [
            "meta": ["schemaVersion": "1.0", "id": id, "type": "book", "title": "Pictures", "language": "en"],
            "sections": [[
                "id": "one", "type": "chapter", "title": "One",
                "content": [["type": "paragraph", "content": ["text": "With pictures"]]],
            ] as [String: Any]],
            "media": media,
        ]
        return try compiled(JSONSerialization.data(withJSONObject: book), id: id, in: directory)
    }

    /// A translation of one verse to a chapter: a kind this version places no media for.
    static func translation(
        id: String, in directory: URL, books: [(name: String, number: Int, chapters: Int)] = [("John", 43, 1)]
    ) throws -> URL {
        let books = books.map { book in
            let chapters = (1...book.chapters).map { chapter -> String in
                #"{"chapter":\#(chapter),"verses":[{"v":1,"content":{"text":"In the beginning"}}]}"#
            }
            return #"{"id":"\#(book.name)","name":"\#(book.name)","number":\#(book.number),"testament":"NT","chapters":[\#(chapters.joined(separator: ","))]}"#
        }
        let json = #"""
        {"meta":{"schemaVersion":"1.0","id":"\#(id)","type":"translation","name":"\#(id)","abbreviation":"\#(id)","language":"en","versification":"eng"},
         "books":[\#(books.joined(separator: ","))]}
        """#
        return try compiled(Data(json.utf8), id: id, in: directory)
    }

    private static func compiled(_ json: Data, id: String, in directory: URL) throws -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("\(id).lamp")
        _ = try LampModuleCompiler().compile(data: json, sourceFilename: "\(id).json", destinationURL: destination)
        return destination
    }

    /// `module` with a `module_media` table carrying `files`, written under
    /// the same name in a folder of its own in `directory`.
    static func carrying(_ module: URL, files: [(path: String, bytes: Data)], in directory: URL) throws -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = folder.appendingPathComponent("module.sqlite")
        try LampZlib.decompress(fileAt: module, to: database)
        var db: OpaquePointer?
        guard sqlite3_open(database.path, &db) == SQLITE_OK, let db else { throw Failure.sqlite("open") }
        defer { sqlite3_close(db) }
        try execute("""
            CREATE TABLE module_media (
                path TEXT NOT NULL PRIMARY KEY, size INTEGER NOT NULL,
                sha256 TEXT NOT NULL, bytes BLOB NOT NULL)
            """, in: db)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for file in files {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO module_media VALUES (?, ?, ?, ?)", -1, &statement, nil)
                == SQLITE_OK else { throw Failure.sqlite("prepare") }
            defer { sqlite3_finalize(statement) }
            let digest = SHA256.hash(data: file.bytes).map { String(format: "%02x", $0) }.joined()
            sqlite3_bind_text(statement, 1, file.path, -1, transient)
            sqlite3_bind_int64(statement, 2, Int64(file.bytes.count))
            sqlite3_bind_text(statement, 3, digest, -1, transient)
            _ = file.bytes.withUnsafeBytes {
                sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32($0.count), transient)
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.sqlite("insert") }
        }
        let output = folder.appendingPathComponent(module.lastPathComponent)
        try LampZlib.compress(fileAt: database, to: output)
        try FileManager.default.removeItem(at: database)
        return output
    }

    /// The tables in the module whose packed bytes are `data`.
    static func tables(inModule data: Data) throws -> [String] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-media-tables-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("module.sqlite")
        try LampZlib.decompress(data, to: database)
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw Failure.sqlite("open")
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type = 'table'", -1, &statement, nil)
            == SQLITE_OK else { throw Failure.sqlite("prepare") }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            names.append(String(cString: sqlite3_column_text(statement, 0)))
        }
        return names
    }

    /// The one module file a library holds in `Modules`.
    static func storedModule(in libraryRoot: URL) throws -> URL? {
        try FileManager.default.contentsOfDirectory(
            at: libraryRoot.appendingPathComponent("Modules", isDirectory: true), includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "lamp" }
    }

    private static func execute(_ sql: String, in db: OpaquePointer) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.sqlite(sql) }
    }

    enum Failure: Error {
        case sqlite(String)
    }
}
