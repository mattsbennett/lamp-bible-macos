import Foundation
import LampCore
import LampModuleKit

/// A commentary module, compiled as a publisher's would be, whose one volume
/// names `pictures` in its `media_json`.
enum CommentaryFixture {
    static func lamp(id: String, pictures: [String], in directory: URL) throws -> URL {
        let media = pictures.enumerated().map { index, name in
            ["id": "m\(index)", "type": "image", "filename": name, "mimeType": "image/png"]
        }
        let volume: [String: Any] = [
            "meta": [
                "schemaVersion": "2.3", "id": id, "type": "commentary",
                "seriesAbbrev": id, "seriesFull": "A study of John", "title": "John",
            ],
            "book": "John", "bookNumber": 43,
            "media": media,
            "chapters": [[
                "chapter": 1,
                "sections": [[
                    "id": "prologue", "title": "Prologue", "sv": 43_001_001,
                    "blocks": [
                        ["type": "image", "mediaId": "m0"],
                        ["type": "paragraph", "content": ["text": "In the beginning."]],
                    ] as [[String: Any]],
                ]],
            ]],
        ]
        // Named by its ID, as the compiler requires, in a folder of its own.
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("\(id).lamp")
        _ = try LampModuleCompiler().compile(
            data: try JSONSerialization.data(withJSONObject: volume),
            sourceFilename: "\(id).json",
            destinationURL: destination
        )
        return destination
    }
}
