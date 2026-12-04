import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// The skill ships a Python validator an agent runs before Lamp ever sees the
/// deck, and Lamp validates again in Swift. Two implementations of one rule set
/// drift, and when they do an agent is told a deck is fine and then watches it
/// behave differently. These hold them to the same answers.
struct DeckValidatorAgreementTests {
    private var scriptURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/LampBibleMacSupport/Resources/AgentSkills/build-lamp-deck/scripts/validate_deck.py"
            )
    }

    /// Warning locations only: the two phrase their advice differently, and
    /// holding them to identical prose would be a test of wording, not rules.
    private func pythonWarningPaths(for deck: LampPresentationDeck) throws -> Set<String> {
        try pythonWarningPaths(forJSON: try JSONEncoder().encode(deck))
    }

    private func pythonWarningPaths(forJSON json: Data) throws -> Set<String> {
        Set(try pythonWarnings(forJSON: json).compactMap { line in
            line.split(separator: ":").first.map(String.init)
        })
    }

    /// The script's warnings, each `<path>: <message>`, with `files` beside
    /// the deck.
    private func pythonWarnings(
        forJSON json: Data, files: [String: Data] = [:], grow: [String: (Data, UInt64)] = [:]
    ) throws -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let deckURL = directory.appendingPathComponent("presentation.lampdeck")
        try json.write(to: deckURL)
        for (path, data) in files {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        // Written, then lengthened without writing: a large file that costs
        // no disk.
        for (path, (data, size)) in grow {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: size)
            try handle.close()
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path, deckURL.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("WARNING ") }
            .map { String($0.dropFirst("WARNING ".count)) }
    }

    private func swiftWarningPaths(for deck: LampPresentationDeck) -> Set<String> {
        // The script looks for each image beside the deck, which it is handed
        // in an empty folder, so here too no image is there.
        Set(
            LampPresentationDeckValidator.validate(deck, assetExists: { _ in false })
                .filter { $0.severity == .warning }
                .map(\.path)
        )
    }

    /// A box: size, type, body.
    private static func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        withUnsafeBytes(of: UInt32(8 + body.count).bigEndian, Array.init) + Array(type.utf8) + body
    }

    /// A movie of one enabled video track whose entries are `codecs`, an
    /// H.264 one with `profile` in its `avcC`, its media `padding` bytes.
    private static func movie(_ codecs: String..., profile: UInt8? = nil, padding: Int = 0) -> Data {
        let handler = box("hdlr", [UInt8](repeating: 0, count: 8) + Array("vide".utf8) + [UInt8](repeating: 0, count: 13))
        let entries = codecs.flatMap { codec -> [UInt8] in
            let body: [UInt8] = profile.map { [UInt8](repeating: 0, count: 78) + box("avcC", [1, $0, 0, 30]) }
                ?? [UInt8](repeating: 0, count: 8)
            return withUnsafeBytes(of: UInt32(8 + body.count).bigEndian, Array.init) + Array(codec.utf8) + body
        }
        let stsd = box("stsd", [0, 0, 0, 0] + withUnsafeBytes(of: UInt32(codecs.count).bigEndian, Array.init) + entries)
        let tkhd = box("tkhd", [0, 0, 0, 1] + [UInt8](repeating: 0, count: 80))
        let trak = box("trak", tkhd + box("mdia", handler + box("minf", box("stbl", stsd))))
        return Data(box("ftyp", Array("isom".utf8) + [0, 0, 2, 0]) + box("moov", trak) + box("mdat", [UInt8](repeating: 0, count: padding)))
    }

    /// A video too big for a deck, or in a codec not every device plays:
    /// both validators warn at the same place, in the same words, and say
    /// nothing of one that fits.
    @Test func bothValidatorsWarnOfAVideoThatIsTooBigOrNotForEveryDevice() throws {
        let json = #"""
        {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"D","aspectRatio":"widescreen",
         "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB","typeface":"system-serif"},
         "source":{"id":"60910124-99b3-48ca-9310-11c63ed118c1","kind":"devotional"},
         "slides":[
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"image","isHidden":false,"speakerNotes":"",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd64","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A",
             "video":"Assets/loop.mp4"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc9","layout":"image","isHidden":false,"speakerNotes":"",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd65","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A",
             "clip":{"source":"Assets/clip.mov","starts":"click"}}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cca","layout":"image","isHidden":false,"speakerNotes":"",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd66","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A",
             "video":"Assets/fine.mp4"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862ccb","layout":"image","isHidden":false,"speakerNotes":"",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd67","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A",
             "video":"Assets/ten.mp4"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862ccc","layout":"image","isHidden":false,"speakerNotes":"",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd68","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A",
             "video":"Assets/second.mp4"}]}]}
        """#
        let files: [String: Data] = [
            "Assets/a.jpg": Data("jpeg".utf8),
            // Lengthened past a loop's 100 MB below.
            "Assets/loop.mp4": Self.movie("avc1"),
            "Assets/clip.mov": Self.movie("apcn"),
            "Assets/fine.mp4": Self.movie("hvc1", padding: 64),
            "Assets/ten.mp4": Self.movie("avc1", profile: 110),
            "Assets/second.mp4": Self.movie("avc1", "av01"),
        ]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let loop = try FileHandle(forWritingTo: folder.appendingPathComponent("Assets/loop.mp4"))
        try loop.truncate(atOffset: 100_000_001)
        try loop.close()
        // The same files for the script, the large one grown the same way.
        var scriptFiles = files
        scriptFiles["Assets/loop.mp4"] = nil
        let deck = try LampPresentationDeckStore.decodeUnvalidated(Data(json.utf8))
        let fromSwift = LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .filter { $0.message.contains("prepare_video") }
            .map { "\($0.path): \($0.message)" }
        let fromPython = try pythonWarnings(forJSON: Data(json.utf8), files: scriptFiles, grow: ["Assets/loop.mp4": (Self.movie("avc1"), 100_000_001)])
            .filter { $0.contains("prepare_video") }
        #expect(Set(fromPython) == Set(fromSwift), "python said \(fromPython), swift said \(fromSwift)")
        // A video reached through a linked folder is no one's to read.
        let linked = folder.appendingPathComponent("Linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: folder.appendingPathComponent("Assets"))
        let throughLink = json.replacingOccurrences(of: "Assets/clip.mov", with: "Linked/clip.mov")
        #expect(!LampDeckTools.validate(deckJSON: Data(throughLink.utf8), workspace: folder).issues
            .contains { $0.message.contains("ProRes") })
        let linkedDeck = folder.appendingPathComponent("presentation.lampdeck")
        try Data(throughLink.utf8).write(to: linkedDeck)
        let script = Process()
        let output = Pipe()
        script.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        script.arguments = ["python3", scriptURL.path, linkedDeck.path]
        script.standardOutput = output
        script.standardError = FileHandle.nullDevice
        try script.run()
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        script.waitUntilExit()
        #expect(printed.contains("Valid Lamp deck"), "\(printed)")
        #expect(!printed.contains("ProRes"))
        #expect(Set(fromSwift) == [
            "slides[0].blocks[0].video: 'Assets/loop.mp4' is 101 MB, over the 100 MB a deck carries for a moving background. Bring it in with prepare_video, which makes it smaller; if it is still over, shorten it.",
            "slides[1].blocks[0].clip: 'Assets/clip.mov' is ProRes video, which an iPhone or iPad may not play. Bring it in with prepare_video, which saves it as HEVC.",
            "slides[3].blocks[0].video: 'Assets/ten.mp4' is H.264 High 10 video, which an iPhone or iPad may not play. Bring it in with prepare_video, which saves it as HEVC.",
            "slides[4].blocks[0].video: 'Assets/second.mp4' is AV1 video, which an iPhone or iPad may not play. Bring it in with prepare_video, which saves it as HEVC.",
        ])
        _ = deck
    }

    /// A video's range (record 0072): both validators warn at the same
    /// places of one out of order, past 0 to 1, lacking its bytes, of a shape
    /// Lamp can't read, on a block that plays no file Lamp plays, with bytes
    /// it can't read, and measured from a file of another size than the one
    /// there now; and of none that fits.
    @Test func bothValidatorsWarnAlikeOfAVideosRange() throws {
        let movie = Self.movie("hvc1", padding: 64)
        let size = movie.count
        func slide(_ index: Int, _ fields: String) -> String {
            #"{"id":"3b184129-31c5-48c8-962e-fe79e2862c\#(String(format: "%02x", index))","layout":"image","isHidden":false,"speakerNotes":"","blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd\#(String(format: "%02x", index))","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A"\#(fields)}]}"#
        }
        let slides = [
            slide(0, #","video":"Assets/v.mp4","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size)}"#),
            slide(1, #","video":"Assets/v.mp4","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size + 1)}"#),
            slide(2, #","video":"Assets/v.mp4","videoRange":{"low":0.7,"high":0.6,"bytes":\#(size)}"#),
            slide(3, #","video":"Assets/v.mp4","videoRange":{"low":-0.1,"high":0.6,"bytes":\#(size)}"#),
            slide(4, #","video":"Assets/v.mp4","videoRange":{"low":0.2,"high":0.6}"#),
            slide(5, #","video":"Assets/v.mp4","videoRange":[0.2,0.6]"#),
            slide(6, #","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size)}"#),
            slide(7, #","clip":{"source":"https://youtu.be/dQw4w9WgXcQ"},"videoRange":{"low":0.2,"high":0.6,"bytes":\#(size)}"#),
            slide(8, #","clip":{"source":"Assets/v.mp4"},"videoRange":{"low":0.2,"high":0.6,"bytes":\#(size + 5)}"#),
            slide(9, #","video":"Assets/v.mp4","videoRange":{"low":"dark","high":0.6,"bytes":\#(size)}"#),
            // Bytes written with a point are the same count; with a fraction,
            // or past what 64 bits hold, unreadable, and no file's size is
            // compared with them.
            slide(10, #","video":"Assets/v.mp4","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size).0}"#),
            slide(11, #","video":"Assets/v.mp4","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size).4}"#),
            slide(12, #","video":"Assets/v.mp4","videoRange":{"low":0.2,"high":0.6,"bytes":1e19}"#),
            // A loop Lamp won't play, and a block that isn't a picture.
            slide(13, #","video":"Assets/v.gif","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size)}"#),
            slide(14, #","videoRange":{"low":0.2,"high":0.6,"bytes":\#(size)}"#)
                .replacingOccurrences(of: #""kind":"image","text":"""#, with: #""kind":"body","text":"Words""#)
                .replacingOccurrences(of: #""videoRange""#, with: #""video":"Assets/v.mp4","videoRange""#),
        ]
        let json = ##"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"D","aspectRatio":"widescreen","theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"slides":["##
            + slides.joined(separator: ",") + "]}"
        let files: [String: Data] = ["Assets/a.jpg": Data("jpeg".utf8), "Assets/v.mp4": movie]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let swiftIssues = LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .filter { $0.path.hasSuffix(".videoRange") }
        let pythonLines = try pythonWarnings(forJSON: Data(json.utf8), files: files)
            .filter { $0.split(separator: ":").first?.hasSuffix(".videoRange") == true }
        let fromSwift = Set(swiftIssues.map(\.path))
        let fromPython = Set(pythonLines.compactMap { line in line.split(separator: ":").first.map(String.init) })
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(fromSwift == Set([1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14].map { "slides[\($0)].blocks[0].videoRange" }))
        // A changed file is said of the two whose counts are read, and no
        // other: never of a count Lamp can't read.
        let staleSwift = Set(swiftIssues.filter { $0.message.contains("has changed since") }.map(\.path))
        let stalePython = Set(pythonLines.filter { $0.contains("has changed since") }
            .compactMap { line in line.split(separator: ":").first.map(String.init) })
        #expect(staleSwift == ["slides[1].blocks[0].videoRange", "slides[8].blocks[0].videoRange"])
        #expect(stalePython == staleSwift, "python said \(pythonLines)")
        // Of the unused, each says so.
        for index in [6, 13, 14] {
            let path = "slides[\(index)].blocks[0].videoRange"
            #expect(swiftIssues.contains { $0.path == path && $0.message.contains("is unused") })
            #expect(pythonLines.contains { $0.hasPrefix(path) && $0.contains("is unused") })
        }
        // None stops the deck opening.
        #expect(!LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .contains { $0.path.hasSuffix("videoRange") && $0.severity == .error })
    }

    /// A picture's wash (record 0111): both validators warn at the same
    /// places, in the same words, of one that isn't a number (a true
    /// included), one outside 0 to 1, and one on a block that isn't the
    /// picture behind; and of none that fits, a null among them.
    @Test func bothValidatorsWarnAlikeOfAWash() throws {
        func slide(_ index: Int, _ fields: String, kind: String = "image") -> String {
            let block = kind == "image"
                ? #""kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A""#
                : #""kind":"\#(kind)","text":"Words""#
            return #"{"id":"3b184129-31c5-48c8-962e-fe79e2862d\#(String(format: "%02x", index))","layout":"title","isHidden":false,"speakerNotes":"","blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949be\#(String(format: "%02x", index))",\#(block)\#(fields)}]}"#
        }
        let behind = #","placement":"background""#
        let slides = [
            slide(0, behind + #","wash":0.4"#),
            slide(1, behind + #","wash":1.5"#),
            slide(2, behind + #","wash":-0.1"#),
            slide(3, behind + #","wash":true"#),
            slide(4, behind + #","wash":"dark""#),
            slide(5, behind + #","wash":null"#),
            slide(6, #","wash":0.4"#),
            slide(7, #","wash":0.4"#, kind: "title"),
            slide(8, behind + #","wash":0"#),
            slide(9, behind + #","wash":1"#),
            slide(10, #","wash":2"#),
            slide(11, behind + #","wash":[0.4]"#),
        ]
        let json = ##"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c1","title":"D","aspectRatio":"widescreen","theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"slides":["##
            + slides.joined(separator: ",") + "]}"
        let files: [String: Data] = ["Assets/a.jpg": Data("jpeg".utf8)]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        // Each said as `path: message`, the first letter and a closing stop
        // set aside, as the script writes its own.
        func said(_ path: String, _ message: String) -> String {
            var message = message
            if message.hasSuffix(".") { message.removeLast() }
            return "\(path): " + message.prefix(1).lowercased() + message.dropFirst()
        }
        let fromSwift = Set(LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .filter { $0.path.hasSuffix(".wash") }
            .map { said($0.path, $0.message) })
        let fromPython = Set(try pythonWarnings(forJSON: Data(json.utf8), files: files)
            .filter { $0.split(separator: ":").first?.hasSuffix(".wash") == true })
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        let paths = Set(fromSwift.compactMap { $0.split(separator: ":").first.map(String.init) })
        #expect(paths == Set([1, 2, 3, 4, 6, 7, 10, 11].map { "slides[\($0)].blocks[0].wash" }))
        // None stops the deck opening.
        #expect(!LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .contains { $0.path.hasSuffix(".wash") && $0.severity == .error })
    }

    /// Frames sized together (record 0142): both validators warn at the same
    /// places, in the same words, of a `sizeWith` that isn't text (a number,
    /// a true, a list) and of one on a frame holding a picture or a chart;
    /// and of none on a group of frames of words, an empty one or a null.
    @Test func bothValidatorsWarnAlikeOfASizeWith() throws {
        func slide(_ index: Int, words: String, held: String? = nil, behind: Bool = false) -> String {
            let id = String(format: "%02x", index)
            var blocks = [
                #"{"id":"a\#(id)","kind":"body","text":"One","frame":"a"}"#,
                #"{"id":"b\#(id)","kind":"body","text":"Two","frame":"b"}"#,
            ]
            if let held { blocks.append(held) }
            if behind {
                blocks.append(#"{"id":"g\#(id)","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A","placement":"background"}"#)
            }
            return #"{"id":"3b184129-31c5-48c8-962e-fe79e2862d\#(id)","layout":"title-and-body","isHidden":false,"speakerNotes":"","blocks":["#
                + blocks.joined(separator: ",") + #"],"composition":{"frames":["# + words + "]}}"
        }
        func frame(_ name: String, _ x: Double, _ y: Double, _ sizeWith: String) -> String {
            #"{"name":"\#(name)","x":\#(x),"y":\#(y),"width":0.3,"height":0.3"# + (sizeWith.isEmpty ? "" : #","sizeWith":\#(sizeWith)"#) + "}"
        }
        let picture = #"{"id":"p0","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A","frame":"held"}"#
        let chart = #"{"id":"c0","kind":"chart","text":"Love by book","chart":{"source":{"strongs":"G26","translationID":"BSB"},"by":"book"},"frame":"held"}"#
        let holder = #"{"name":"held","x":0.55,"y":0.3,"width":0.42,"height":0.68,"sizeWith":"cells"}"#
        let slides = [
            slide(0, words: [frame("a", 0.05, 0.05, #""cells""#), frame("b", 0.4, 0.05, #""cells""#)].joined(separator: ",")),
            slide(1, words: [frame("a", 0.05, 0.05, "7"), frame("b", 0.4, 0.05, "true")].joined(separator: ",")),
            slide(2, words: [frame("a", 0.05, 0.05, #"["cells"]"#), frame("b", 0.4, 0.05, #""""#)].joined(separator: ",")),
            slide(3, words: [frame("a", 0.05, 0.05, "null"), frame("b", 0.05, 0.4, #""cells""#), holder].joined(separator: ","), held: picture),
            slide(4, words: [frame("a", 0.05, 0.05, #""cells""#), frame("b", 0.05, 0.4, #""cells""#), holder].joined(separator: ","), held: chart, behind: true),
        ]
        let json = ##"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c2","title":"D","aspectRatio":"widescreen","theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"slides":["##
            + slides.joined(separator: ",") + "]}"
        let files: [String: Data] = ["Assets/a.jpg": Data("jpeg".utf8)]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func said(_ path: String, _ message: String) -> String {
            var message = message
            if message.hasSuffix(".") { message.removeLast() }
            return "\(path): " + message.prefix(1).lowercased() + message.dropFirst()
        }
        let fromSwift = Set(LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .filter { $0.path.hasSuffix(".sizeWith") }
            .map { said($0.path, $0.message) })
        let fromPython = Set(try pythonWarnings(forJSON: Data(json.utf8), files: files)
            .filter { $0.split(separator: ":").first?.hasSuffix(".sizeWith") == true })
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        let paths = Set(fromSwift.compactMap { $0.split(separator: ":").first.map(String.init) })
        #expect(paths == [
            "slides[1].composition.frames[0].sizeWith", "slides[1].composition.frames[1].sizeWith",
            "slides[2].composition.frames[0].sizeWith",
            "slides[3].composition.frames[2].sizeWith", "slides[4].composition.frames[2].sizeWith",
        ])
        #expect(fromSwift.contains { $0.hasPrefix("slides[4].composition.frames[2].sizeWith: this frame holds a chart") })
        // None stops the deck opening.
        #expect(!LampDeckTools.validate(deckJSON: Data(json.utf8), workspace: folder).issues
            .contains { $0.path.hasSuffix(".sizeWith") && $0.severity == .error })
    }

    /// A way of starting a clip this app does not know, which only a deck's
    /// text can carry: both validators say how it is read.
    @Test func bothValidatorsSayAnUnknownStartIsReadAsAClick() throws {
        let json = #"""
        {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"D","aspectRatio":"widescreen",
         "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB","typeface":"system-serif"},
         "source":{"id":"60910124-99b3-48ca-9310-11c63ed118c1","kind":"devotional"},
         "slides":[{"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"image","isHidden":false,"speakerNotes":"",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd64","kind":"image","text":"","assetPath":"Assets/a.jpg","altText":"A",
             "clip":{"source":"Assets/a.mp4","starts":"sometimes"}}]}]}
        """#
        let deck = try LampPresentationDeckStore.decodeUnvalidated(Data(json.utf8))
        let fromPython = try pythonWarningPaths(forJSON: Data(json.utf8))
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(fromSwift.contains("slides[0].blocks[0].clip"))
        // And each says it, not only something at the same place.
        #expect(try pythonWarnings(forJSON: Data(json.utf8)).contains { $0.contains("'sometimes' is read as click") })
        #expect(LampPresentationDeckValidator.validate(deck).contains { $0.message.contains("'sometimes' is read as click") })
        // A starts left empty is no way of starting at all, to either.
        let empty = json.replacingOccurrences(of: #""starts":"sometimes""#, with: #""starts":null"#)
        #expect(try !pythonWarnings(forJSON: Data(empty.utf8)).contains { $0.contains("is read as click") })
        let emptyDeck = try LampPresentationDeckStore.decodeUnvalidated(Data(empty.utf8))
        #expect(!LampPresentationDeckValidator.validate(emptyDeck).contains { $0.message.contains("is read as click") })
    }

    @Test(arguments: [
        // A heading on a layout that is set without one.
        LampPresentationDeck(title: "Heading", slides: [
            .init(layout: .scripture, blocks: [
                .init(kind: .title, text: "A heading"),
                .init(kind: .scripture, text: "In the beginning was the Word."),
            ]),
        ]),
        // A fifth column, and a caption with no picture.
        LampPresentationDeck(title: "Spill", slides: [
            .init(layout: .twoColumn, blocks: [
                .init(kind: .title, text: "Five ideas"),
                .init(kind: .body, text: "First"),
                .init(kind: .body, text: "Second"),
                .init(kind: .body, text: "Third"),
                .init(kind: .body, text: "Fourth"),
                .init(kind: .body, text: "Fifth"),
            ]),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Body"),
                .init(kind: .caption, text: "Stranded"),
            ]),
        ]),
        // Headed columns with their citations, then what four columns cannot
        // hold: a fifth column, and a citation with nothing to attribute.
        LampPresentationDeck(title: "Columns", slides: [
            .init(layout: .twoColumn, blocks: [
                .init(kind: .title, text: "Two searches"),
                .init(kind: .subtitle, text: "The Preacher"),
                .init(kind: .scripture, text: "to seek wisdom and the scheme of things"),
                .init(kind: .citation, text: "Ecclesiastes 7:25"),
                .init(kind: .subtitle, text: "Mankind"),
                .init(kind: .scripture, text: "they have sought out many schemes."),
                .init(kind: .citation, text: "Ecclesiastes 7:29"),
            ]),
            .init(layout: .twoColumn, blocks: [
                .init(kind: .citation, text: "Stranded"),
                .init(kind: .subtitle, text: "One"),
                .init(kind: .body, text: "First"),
                .init(kind: .subtitle, text: "Two"),
                .init(kind: .body, text: "Second"),
                .init(kind: .citation, text: "Its source"),
                .init(kind: .citation, text: "A second source"),
                .init(kind: .subtitle, text: "Three"),
                .init(kind: .body, text: "Third"),
                .init(kind: .subtitle, text: "Four"),
                .init(kind: .body, text: "Fourth"),
                .init(kind: .subtitle, text: "Five"),
                .init(kind: .body, text: "Fifth"),
            ]),
        ]),
        // A word slide draws its transliteration and its gloss, each once;
        // a second gloss is not drawn. A statement and a comparison on the
        // wrong layout are drawn plain.
        LampPresentationDeck(title: "Forms", slides: [
            .init(layout: .title, blocks: [
                .init(kind: .title, text: "ἀγάπη"),
                .init(kind: .subtitle, text: "agapē"),
                .init(kind: .body, text: "love"),
                .init(kind: .body, text: "a second gloss"),
            ], variant: .word),
            .init(layout: .scripture, blocks: [
                .init(kind: .scripture, text: "In the beginning was the Word."),
            ], variant: .statement),
            .init(layout: .title, blocks: [
                .init(kind: .title, text: "A title"),
                .init(kind: .subtitle, text: "One line"),
                .init(kind: .body, text: "Not drawn"),
            ], variant: .comparison),
            // A comparison with only one column to compare.
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: "Alone"),
            ], variant: .comparison),
        ]),
        // Two credited passages under each heading, which both validators
        // now draw in full, and a trailing passage with no citation.
        LampPresentationDeck(title: "Paired", slides: [
            .init(layout: .twoColumn, blocks: [
                .init(kind: .title, text: "Two attitudes"),
                .init(kind: .subtitle, text: "Resignation"),
                .init(kind: .quotation, text: "Nothing to be done."),
                .init(kind: .citation, text: "Beckett"),
                .init(kind: .scripture, text: "We will not walk in it."),
                .init(kind: .citation, text: "Jeremiah 6:16"),
                .init(kind: .subtitle, text: "Expectancy"),
                .init(kind: .scripture, text: "yet I shall again look upon your holy temple."),
                .init(kind: .citation, text: "Jonah 2:4"),
                .init(kind: .body, text: "And a thought of my own."),
            ]),
        ]),
        // Pictures behind slides: one on a title slide credited by its
        // caption, one under a column slide whose caption has nothing to
        // credit once a second caption arrives, and a second background
        // that has nowhere to go.
        LampPresentationDeck(title: "Backgrounds", slides: [
            .init(layout: .title, blocks: [
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A city", placement: .background),
                .init(kind: .title, text: "Title"),
                .init(kind: .caption, text: "Thomas Cole"),
            ]),
            .init(layout: .twoColumn, blocks: [
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A city", placement: .background),
                .init(kind: .body, text: "First"),
                .init(kind: .body, text: "Second"),
                .init(kind: .caption, text: "A credit"),
                .init(kind: .caption, text: "A second credit"),
            ]),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A city", placement: .background),
                .init(kind: .title, text: "Title"),
                .init(kind: .body, text: "Body"),
                .init(kind: .image, assetPath: "Assets/b.jpg", altText: "A cover"),
                .init(kind: .image, assetPath: "Assets/c.jpg", altText: "Another", placement: .background),
            ]),
        ]),
        // A slide carrying more than it can show.
        LampPresentationDeck(title: "Crowded", slides: [
            .init(layout: .quotation, blocks: [
                .init(
                    kind: .quotation,
                    text: String(repeating: "Every word competing for the same room. ", count: 30)
                ),
            ]),
        ]),
        // Notes promised from a manuscript that no slide anchors.
        LampPresentationDeck(
            title: "Unanchored",
            source: .init(kind: .devotional, id: "abc"),
            slides: [
                .init(layout: .titleAndBody, blocks: [
                    .init(kind: .title, text: "Heading"),
                    .init(kind: .body, text: "Body"),
                ]),
            ],
            speakerNotesSource: .manuscript
        ),
        // Notes following a source that holds no prose.
        LampPresentationDeck(
            title: "Wrong source",
            source: .init(kind: .scripture, id: "john"),
            slides: [
                .init(
                    layout: .titleAndBody,
                    blocks: [.init(kind: .body, text: "Body")],
                    notesAnchor: "Somewhere"
                ),
            ],
            speakerNotesSource: .manuscript
        ),
        // A skip marker on content nobody checks.
        LampPresentationDeck(
            title: "Pointless skip",
            source: .init(kind: .devotional, id: "abc"),
            slides: [
                .init(
                    layout: .titleAndBody,
                    blocks: [
                        .init(kind: .body, text: "Body", manuscriptCheck: .skip),
                    ],
                    notesAnchor: "Somewhere"
                ),
            ],
            speakerNotesSource: .manuscript
        ),
        // Several passages sharing one attribution.
        LampPresentationDeck(title: "Pooled", slides: [
            .init(layout: .scripture, blocks: [
                .init(kind: .scripture, text: "then the LORD God formed the man of dust"),
                .init(kind: .scripture, text: "The first man was from the earth"),
                .init(kind: .citation, text: "Genesis 2:7; 1 Corinthians 15:47"),
            ]),
        ]),
        // Quotation marks the author typed, which Lamp would double.
        LampPresentationDeck(title: "Typed marks", slides: [
            .init(layout: .quotation, blocks: [
                .init(kind: .quotation, text: "\u{201C}A whole sentence.\u{201D}"),
                .init(kind: .citation, text: "A source"),
            ]),
        ]),
        // Each passage attributed on its own: nothing to say.
        LampPresentationDeck(title: "Paired", slides: [
            .init(layout: .scripture, blocks: [
                .init(kind: .scripture, text: "then the LORD God formed the man of dust"),
                .init(kind: .citation, text: "Genesis 2:7"),
                .init(kind: .scripture, text: "The first man was from the earth"),
                .init(kind: .citation, text: "1 Corinthians 15:47"),
            ]),
        ]),
        // A list beside one quotation: one thing quoted, not two.
        LampPresentationDeck(title: "List and quote", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "The three dials"),
                .init(kind: .body, text: "Capacity\nAttention\nRestraint", listStyle: .unordered),
                .init(kind: .quotation, text: "A single quoted sentence from somewhere."),
                .init(kind: .citation, text: "A source"),
            ]),
        ]),
        // Every way an emphasised phrase fails to draw as written, beside
        // entries that draw, and a highlight too dim for the background.
        LampPresentationDeck(
            title: "Emphasis",
            theme: .init(
                id: "lamp-dark",
                backgroundColor: "#111827",
                foregroundColor: "#F9FAFB",
                accentColor: "#F59E0B",
                highlights: ["grace": "#60A5FA", "dim": "#1E3A8A"]
            ),
            slides: [
                .init(layout: .scripture, blocks: [
                    .init(kind: .scripture, text: "the law and the law, by grace", emphasis: [
                        .init(text: "grace", highlight: "grace"),
                        .init(text: ""),
                        .init(text: "mercy"),
                        .init(text: "Law"),
                        .init(text: "law", occurrence: 0),
                        .init(text: "law", occurrence: 3),
                        .init(text: "law", highlight: "torah", occurrence: 2),
                        .init(text: "the law"),
                        .init(text: "aw"),
                    ]),
                    .init(kind: .citation, text: "A source"),
                ]),
                .init(layout: .image, blocks: [
                    .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A city", emphasis: [.init(text: "city")]),
                ]),
            ]
        ),
        // Where Swift's characters and Python's code points part: a composed
        // phrase in decomposed text, which matches; a word running on past a
        // combining mark, which does not; and pointed Hebrew, which matches.
        LampPresentationDeck(title: "Unicode", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "the cafe\u{0301} door", emphasis: [.init(text: "caf\u{00E9}")]),
                .init(kind: .body, text: "grace\u{0301}d", emphasis: [.init(text: "grace")]),
                .init(
                    kind: .body,
                    text: "\u{05D1}\u{05B0}\u{05BC}\u{05E8}\u{05B5}\u{05D0}\u{05E9}\u{05B4}\u{05C1}\u{05D9}\u{05EA} \u{05D1}\u{05B8}\u{05BC}\u{05E8}\u{05B8}\u{05D0}",
                    emphasis: [
                        .init(text: "\u{05D1}\u{05B0}\u{05BC}\u{05E8}\u{05B5}\u{05D0}\u{05E9}\u{05B4}\u{05C1}\u{05D9}\u{05EA}"),
                        .init(text: "\u{05D1}"),
                    ]
                ),
            ]),
        ]),
        // Passages under a title: one drawn as it should be; two sharing a
        // citation, beside a second line the heading has no room for; and a
        // closing slide whose passage crowds it.
        LampPresentationDeck(title: "Epigraph", slides: [
            .init(layout: .title, blocks: [
                .init(kind: .title, text: "Has Mankind Evolved?"),
                .init(kind: .subtitle, text: "A talk"),
                .init(kind: .scripture, text: "But where shall wisdom be found?"),
                .init(kind: .citation, text: "Job 28:12 (ESV)"),
            ]),
            .init(layout: .title, blocks: [
                .init(kind: .title, text: "Title"),
                .init(kind: .subtitle, text: "One line"),
                .init(kind: .body, text: "Another"),
                .init(kind: .scripture, text: "But where shall wisdom be found?"),
                .init(kind: .scripture, text: "Behold, the fear of the Lord, that is wisdom"),
                .init(kind: .citation, text: "Job 28 (ESV)"),
            ]),
            .init(layout: .closing, blocks: [
                .init(kind: .title, text: "Closing"),
                .init(kind: .body, text: "A line under the heading"),
                .init(kind: .scripture, text: String(repeating: "wisdom ", count: 80)),
                .init(kind: .citation, text: "Job 28 (ESV)"),
            ]),
        ]),
        // Charts: every rule the two hold a chart to, the new kinds among
        // them, beside charts of each kind that draw as written.
        LampPresentationDeck(title: "Charts", slides: {
            let one = [LampPresentationChart.Value(label: "One", value: 1)]
            let source = LampPresentationChart.Source(strongs: "G26", translationID: "T")
            func slide(_ chart: LampPresentationChart) -> LampPresentationSlide {
                .init(layout: .image, blocks: [.init(kind: .chart, chart: chart)])
            }
            return [
                // No values yet, and a filter keeping one value of the feature charted.
                slide(.init(
                    source: .init(
                        strongs: "G26", translationID: "T",
                        filter: .init(grammar: .init(feature: .grammaticalCase, value: "Genitive"))
                    ),
                    by: .grammar, feature: .grammaticalCase
                )),
                // The Hebrew and Greek texts let into a chart that is not a
                // comparison, which cannot hold them back or let them in.
                slide(.init(
                    source: .init(
                        strongs: "G26", translationID: "T", includesOriginalLanguages: true
                    ),
                    by: .book, values: one
                )),
                // And asked for where it is read, which says nothing.
                slide(.init(
                    source: .init(
                        strongs: "G26", translationID: "", includesOriginalLanguages: true
                    ),
                    by: .translation, values: one
                )),
                // A feature and a list of translations that a chart by book reads neither of.
                slide(.init(
                    source: .init(strongs: "G26", translationID: "T", translations: ["U"]),
                    by: .book, feature: .tense, values: one
                )),
                // A rate a companion does not read.
                slide(.init(source: source, by: .companion, measure: .perThousandWords, values: one)),
                // A headword only a card draws.
                slide(.init(
                    source: source, by: .book, values: one,
                    headword: .init(occurrences: 1, verses: 1, books: 1, bookCount: 1, perThousandWords: 1, translation: "T")
                )),
                // Figures only a card prints, a figure neither knows, and a
                // fourth figure no card has room for.
                slide(.init(source: source, by: .book, figures: ["verses"], values: one)),
                slide(.init(
                    source: source, by: .book, style: .card,
                    figures: ["verses", "wingspan", "forms", "commonest"], values: one
                )),
                // A ring of nine slices, at a rate.
                slide(.init(
                    source: source, by: .rendering, measure: .perThousandWords, style: .share,
                    values: Array(repeating: one[0], count: 9)
                )),
                // A filter naming nothing, and one keeping the one rendering charted.
                slide(.init(source: .init(strongs: "G26", translationID: "T", filter: .init(form: " ")), by: .book, values: one)),
                slide(.init(source: .init(strongs: "G26", translationID: "T", filter: .init(rendering: "love")), by: .rendering, values: one)),
                // Drawn as written.
                slide(.init(source: source, by: .book, style: .card, values: one)),
                slide(.init(
                    source: source, by: .book, style: .card,
                    figures: ["commonest", "chapters"], values: one
                )),
                slide(.init(source: .init(strongs: "G26", translationID: "", translations: ["T", "U"]), by: .translation, values: one)),
                slide(.init(source: .init(strongs: "G26", translationID: "T", filter: .init(rendering: "love")), by: .section, values: one)),
                slide(.init(source: source, by: .grammar, feature: .tense, style: .share, values: one)),
            ]
        }()),
        // Timelines zoomed and not: too crowded unzoomed, a zoom too wide, a
        // stretch outside the timeline, a stretch backwards, a zoom on a
        // structure, and one well-formed.
        {
            func timeline(_ count: Int, zoom: LampPresentationTimelineZoom?) -> LampPresentationBlock {
                .init(
                    kind: .body,
                    text: (1...count).map { "\($0) AD \u{2014} Event \($0)" }.joined(separator: "\n"),
                    figure: .timeline,
                    zoom: zoom
                )
            }
            var chiasm = timeline(5, zoom: .init())
            chiasm.figure = .chiasm
            return LampPresentationDeck(title: "Zoom", slides: [
                timeline(12, zoom: nil),
                timeline(12, zoom: .init(span: 12)),
                timeline(4, zoom: .init(span: 4)),
                timeline(12, zoom: .init(span: 4, from: 0, through: 13)),
                timeline(12, zoom: .init(span: 4, from: 8, through: 3)),
                timeline(41, zoom: .init()),
                chiasm,
                timeline(20, zoom: .init(span: 5, from: 3, through: 9)),
                // Long, but only four events show at once: not crowded.
                {
                    var long = timeline(24, zoom: .init())
                    long.text = (1...24).map { "\($0) AD \u{2014} The church gathers in a new city" }
                        .joined(separator: "\n")
                    return long
                }(),
            ].map { .init(layout: .titleAndBody, blocks: [.init(kind: .title, text: "When"), $0]) }
            + [
                // Emphasis only in a zoomed timeline, lit throughout, leaves
                // nothing to light last; nor does a slide with none at all.
                {
                    var block = timeline(12, zoom: .init())
                    block.emphasis = [.init(text: "Event 3")]
                    return .init(layout: .titleAndBody, blocks: [block], revealsEmphasis: true)
                }(),
                .init(layout: .titleAndBody, blocks: [.init(kind: .body, text: "Plain.")], revealsEmphasis: true),
            ])
        }(),
        // Maps: places found, one unknown, one shared by two places, one
        // uncertain, too many, options on a list, and a map on a layout
        // that draws none.
        {
            func map(_ lines: [String], route: Bool? = nil) -> LampPresentationBlock {
                .init(kind: .body, text: lines.joined(separator: "\n"), figure: .map, map: .init(route: route))
            }
            var list = LampPresentationBlock(kind: .body, text: "A\nB", map: .init(route: true))
            list.listStyle = .unordered
            return LampPresentationDeck(title: "Maps", slides: [
                .init(layout: .titleAndBody, blocks: [map(["Jerusalem", "Antioch 2 \u{2014} Pisidian Antioch"], route: true)]),
                .init(layout: .titleAndBody, blocks: [map(["Atlantis"])]),
                .init(layout: .titleAndBody, blocks: [map(["Antioch"])]),
                .init(layout: .titleAndBody, blocks: [map(["Gog", "Magog"])]),
                .init(layout: .blank, blocks: [map((1...17).map { _ in "Ephesus" })]),
                .init(layout: .titleAndBody, blocks: [list]),
                .init(layout: .twoColumn, blocks: [map(["Rome"]), .init(kind: .body, text: "Beside")]),
                // A name more than one place goes by, counting other names.
                .init(layout: .titleAndBody, blocks: [map(["Kadesh", "Carmel"])]),
                // Places too close to draw apart.
                .init(layout: .titleAndBody, blocks: [map(["Jerusalem", "Ophel", "Bethany"])]),
                // A map's names are printed plain, so its emphasis lights
                // nothing.
                {
                    var block = map(["Jerusalem", "Bethlehem"])
                    block.emphasis = [.init(text: "Jerusalem")]
                    return .init(layout: .titleAndBody, blocks: [block], revealsEmphasis: true)
                }(),
            ])
        }(),
        // Drift: on pictures behind and beside the words, which is fine,
        // and on a body and a caption, which cannot drift.
        LampPresentationDeck(title: "Drift", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Words.", motion: .drift),
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A", placement: .background, motion: .drift),
            ]),
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", motion: .drift),
                .init(kind: .caption, text: "A credit", motion: .drift),
            ]),
        ]),
        // Video: played on a picture, not on words, not in a format Lamp
        // does not play.
        LampPresentationDeck(title: "Video", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Words.", video: "Assets/a.mp4"),
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A", placement: .background, video: "Assets/a.mov"),
            ]),
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", video: "Assets/b.webm"),
            ]),
            // A background Lamp cannot play leaves the framed one to play.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .image, assetPath: "Assets/e.jpg", altText: "E", placement: .background, video: "Assets/e.webm"),
                .init(kind: .image, assetPath: "Assets/f.jpg", altText: "F", video: "Assets/f.mp4"),
            ]),
            // Two videos: the one behind the slide plays, though it comes second.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .image, assetPath: "Assets/c.jpg", altText: "C", video: "Assets/c.mp4"),
                .init(kind: .image, assetPath: "Assets/d.jpg", altText: "D", placement: .background, video: "Assets/d.mp4"),
            ]),
        ]),
        // Clips: from a file, from YouTube and Vimeo, from a site Lamp does
        // not play, with a bad start, on words, beside a looping video, and
        // two on a slide, where the one behind it plays.
        LampPresentationDeck(title: "Clips", slides: [
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A", clip: .init(source: "Assets/a.mp4")),
            ]),
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B",
                      clip: .init(source: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", start: 10, end: 20)),
            ]),
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/c.jpg", altText: "C", clip: .init(source: "https://vimeo.com/76979871")),
            ]),
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/d.jpg", altText: "D", clip: .init(source: "https://example.com/talk")),
            ]),
            .init(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/e.jpg", altText: "E", clip: .init(source: "Assets/e.mp4", start: 30, end: 5)),
            ]),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Words.", clip: .init(source: "Assets/f.mp4")),
                .init(kind: .image, assetPath: "Assets/g.jpg", altText: "G", video: "Assets/g-loop.mp4",
                      clip: .init(source: "Assets/g.mp4")),
            ]),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .image, assetPath: "Assets/h.jpg", altText: "H", clip: .init(source: "Assets/h.mp4")),
                .init(kind: .image, assetPath: "Assets/i.jpg", altText: "I", placement: .background,
                      clip: .init(source: "https://youtu.be/dQw4w9WgXcQ")),
            ]),
        ]),
        // Composition (record 0058): frames named twice, off the slide, with
        // nothing in them or values Lamp doesn't draw; blocks naming a frame
        // that isn't there, or naming one when they aren't words; what a
        // composed slide leaves out, and what only its layout would.
        LampPresentationDeck(title: "Composition", slides: [
            .init(layout: .title, blocks: [
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A", placement: .background, frame: "top"),
                .init(kind: .title, text: "Heading", frame: "top"),
                .init(kind: .body, text: "First line."),
                .init(kind: .body, text: "Second line.", frame: "nowhere"),
                .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B"),
                .init(kind: .body, text: "1000 BC: David\n960 BC: Temple", figure: .timeline, frame: "top"),
                .init(kind: .caption, text: "Photo credit"),
            ], composition: .init(frames: [
                .init(name: "top", x: 0.05, y: 0.05, width: 0.6, height: 0.5),
                .init(name: "top", x: 0, y: 0, width: 0.2, height: 0.2),
                .init(x: -0.1, y: 0, width: 0, height: 0.5),
                .init(name: "edge", x: 0.7, y: 0.1, width: 0.5, height: 0.2),
                .init(name: "empty", x: 0.5, y: 0.6, width: 0.4, height: 0.3, align: "justified", anchor: "baseline", size: 200),
            ])),
            // No frame Lamp can draw: the layout draws the slide.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Words.", frame: "a"),
            ], composition: .init(frames: [.init(name: "a", x: 0.9, y: 0, width: 0.5, height: 0.5)])),
            // What a composed slide plays: only the picture behind it, so a
            // side picture's clip isn't warned of as shown still. And words
            // that are only a zero-width space are no words, to either.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/c.jpg", altText: "C", placement: .background,
                      clip: .init(source: "https://youtu.be/dQw4w9WgXcQ")),
                .init(kind: .image, assetPath: "Assets/d.jpg", altText: "D", clip: .init(source: "https://vimeo.com/76979871")),
                .init(kind: .title, text: "Heading", frame: "first"),
                .init(kind: .body, text: "\u{200B}", frame: "second"),
                .init(kind: .body, text: "Words."),
            ], composition: .init(frames: [
                .init(name: "first", x: 0.05, y: 0.05, width: 0.4, height: 0.4),
                .init(name: "second", x: 0.5, y: 0.5, width: 0.4, height: 0.4),
            ])),
            // The caption the layout gives a side picture goes with it, and
            // is never the credit of the picture behind.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/e.jpg", altText: "E", placement: .background),
                .init(kind: .image, assetPath: "Assets/f.jpg", altText: "F"),
                .init(kind: .caption, text: "Photo: the side picture's"),
                .init(kind: .body, text: "Words.", frame: "only"),
            ], composition: .init(frames: [.init(name: "only", x: 0.05, y: 0.05, width: 0.5, height: 0.5)])),
            // A frame named with no composition at all.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Words.", frame: "a"),
            ]),
        ]),
        // Readability per frame (record 0071): an ink, a backing and a rule
        // with words and numbers Lamp doesn't draw, an ink that reads on
        // neither ground, and one that is well formed throughout.
        LampPresentationDeck(title: "Readability", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "A", frame: "a"),
                .init(kind: .title, text: "B", frame: "b"),
                .init(kind: .title, text: "C", frame: "c"),
            ], composition: .init(frames: [
                .init(name: "a", x: 0, y: 0, width: 0.3, height: 0.3, ink: "silver",
                      backing: .init(form: "glass", fit: "page", padding: 80, radius: 60, color: "#12345", opacity: 1.5),
                      rule: .init(edge: "trailing", weight: 20)),
                .init(name: "b", x: 0.35, y: 0, width: 0.3, height: 0.3, ink: "#7A7A7A",
                      backing: .init(padding: -1, radius: 49, opacity: -0.1), rule: .init(weight: 0.5)),
                .init(name: "c", x: 0.7, y: 0, width: 0.3, height: 0.3, ink: "foreground",
                      backing: .init(form: "plate", fit: "text", padding: 64, radius: 0, color: "accent", opacity: 1),
                      rule: .init(edge: "bottom", weight: 16)),
                // A backing over another frame, and one that only touches it.
                .init(name: "d", x: 0.2, y: 0.2, width: 0.3, height: 0.3, backing: .init(form: "shade")),
                .init(name: "e", x: 0.7, y: 0.3, width: 0.3, height: 0.3, backing: .init()),
                // A fit on a shade, which only a plate keeps (record 0071).
                .init(name: "g", x: 0, y: 0.7, width: 0.3, height: 0.3, backing: .init(form: "shade", fit: "frame")),
            ])),
        ]),
        // A slide's own theme (record 0065) and type tokens (record 0066):
        // colours that aren't, or don't read on the slide's ground; a blank
        // typeface; highlights unnamed, faint or only the slide's; and type
        // Lamp draws otherwise, on the deck, a slide and a frame.
        DeckValidatorAgreementTests.themedDeck,
        // Over a picture, only a frame whose backing always lays a cover
        // (a shade, a plate, an opacity above 0) is warned of overlapping
        // another; Lamp's own cover is left to the drawing (record 0106).
        LampPresentationDeck(title: "Covers", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/a.jpg", altText: "A", placement: .background),
                .init(kind: .title, text: "A", frame: "a"),
                .init(kind: .title, text: "B", frame: "b"),
                .init(kind: .title, text: "C", frame: "c"),
                .init(kind: .title, text: "D", frame: "d"),
            ], composition: .init(frames: [
                .init(name: "a", x: 0, y: 0, width: 0.5, height: 0.5),
                .init(name: "b", x: 0.4, y: 0.4, width: 0.3, height: 0.3, backing: .init(opacity: 0.3)),
                .init(name: "c", x: 0.45, y: 0, width: 0.3, height: 0.3, backing: .init(form: "auto", opacity: 0)),
                .init(name: "d", x: 0.65, y: 0.6, width: 0.3, height: 0.3, backing: .init(form: "glass", opacity: 2)),
            ])),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "A", frame: "a"),
                .init(kind: .title, text: "B", frame: "b"),
            ], composition: .init(frames: [
                .init(name: "a", x: 0, y: 0, width: 0.5, height: 0.5),
                .init(name: "b", x: 0.4, y: 0.4, width: 0.3, height: 0.3),
            ])),
        ]),
        // A slide's highlight replacing the deck's of the same name spelled
        // decomposed, which Swift keys as one: the frame's ink is the
        // slide's, which reads, not the deck's mid-grey (Codex, round 3).
        DeckValidatorAgreementTests.canonicalDeck,
        // Attribution's edges (record 0070): an arranged blank slide with a
        // citation, two-column headings stored before their passages, one
        // citation for passages in two frames, and two quotations whose
        // only citation has no words.
        DeckValidatorAgreementTests.attributionDeck,
        // A frame holding the picture its layout draws beside the words
        // (record 0080), and each reason one can't.
        DeckValidatorAgreementTests.heldPictureDeck,
        // A frame holding a chart (record 0094), each reason one can't, and
        // the three warnings of a held chart's frame.
        DeckValidatorAgreementTests.heldChartDeck,
        // The same on a standard slide, whose grid is 1,200 across.
        { var deck = DeckValidatorAgreementTests.heldChartDeck; deck.aspectRatio = .standard; return deck }(),
        // Comparisons with a column of more than 500 words, which mark
        // nothing in any mode and are warned of, against a long column or a
        // short one (record 0105).
        LampPresentationDeck(title: "Long columns", slides: [
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: (0..<600).map { "word\($0)" }.joined(separator: " ")),
                .init(kind: .body, text: (0..<600).map { "other\($0)" }.joined(separator: " ")),
            ], variant: .comparison),
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: (0..<600).map { "word\($0)" }.joined(separator: " ")),
                .init(kind: .body, text: "his Son"),
            ], variant: .comparison),
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: "his Son"),
                .init(kind: .body, text: (0..<600).map { "word\($0)" }.joined(separator: " ")),
                .init(kind: .body, text: (0..<600).map { "other\($0)" }.joined(separator: " ")),
            ], variant: .comparison, compare: .each),
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: "his Son"),
                .init(kind: .body, text: (0..<600).map { "word\($0)" }.joined(separator: " ")),
                .init(kind: .body, text: (0..<600).map { "other\($0)" }.joined(separator: " ")),
            ], variant: .comparison, compare: .first),
        ]),
        // Nothing to say about a well-formed deck.
        LampPresentationDeck(title: "Clean", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "One focused idea."),
                .init(kind: .citation, text: "A source"),
            ]),
        ]),
    ])
    func bothValidatorsPointAtTheSameBlocks(deck: LampPresentationDeck) throws {
        let fromPython = try pythonWarningPaths(for: deck)
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(
            fromPython == fromSwift,
            "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())"
        )
    }

    /// A held picture's missing file is said, by both, to be drawn as a
    /// placeholder only where its frame leaves it room, since its caption
    /// may leave none (Codex, round 2).
    @Test func bothValidatorsQualifyAHeldPicturesPlaceholder() throws {
        let deck = LampPresentationDeck(title: "Held", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading", frame: "words"),
                .init(kind: .body, text: "Words."),
                .init(kind: .image, assetPath: "Assets/p.jpg", altText: "P", frame: "picture"),
                .init(kind: .caption, text: "Photo: someone"),
            ], composition: .init(frames: [
                .init(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.35),
                .init(name: "picture", x: 0.55, y: 0.1, width: 0.35, height: 0.35),
            ])),
        ])
        #expect(deck.slides[0].composedPlan?.heldPicture?.assetPath == "Assets/p.jpg")
        let held = "slides[0].blocks[2].assetPath"
        let python = try pythonWarnings(forJSON: try JSONEncoder().encode(deck)).first { $0.hasPrefix(held) }
        let swift = LampPresentationDeckValidator.validate(deck, assetExists: { _ in false }).first { $0.path == held }
        for message in [python, swift?.message] {
            #expect(message?.contains("where the frame leaves it room") == true, "\(String(describing: message))")
            #expect(message?.contains("renders a placeholder") == false, "\(String(describing: message))")
        }
    }

    /// A held picture plays as a layout's picture beside the words does
    /// (core record 0069, amended): both validators hold it, say nothing of
    /// its video alone, and beside a picture behind that plays one say the
    /// held one is shown still, at the same block. A picture behind with a
    /// clip and a video plays the clip, never the loop, so the held loop
    /// plays and is said to be shown still by neither, arranged or laid out
    /// (Codex, round 1 on step 3).
    @Test func bothValidatorsPlayAHeldPicturesMovieAlike() throws {
        let frames = LampPresentationComposition(frames: [
            .init(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.35),
            .init(name: "picture", x: 0.55, y: 0.1, width: 0.35, height: 0.35),
        ])
        func slide(behind: Bool, clip: Bool = false, arranged: Bool = true) -> LampPresentationSlide {
            var blocks: [LampPresentationBlock] = [
                .init(kind: .title, text: "Heading", frame: "words"),
                .init(kind: .image, assetPath: "Assets/p.jpg", altText: "P", video: "Assets/p.mp4", frame: "picture"),
            ]
            if arranged {
                blocks.append(.init(kind: .image, assetPath: "Assets/c.jpg", altText: "C", clip: .init(source: "Assets/c.mp4")))
            }
            if behind {
                blocks.append(.init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background,
                                    video: "Assets/b.mp4", clip: clip ? .init(source: "Assets/b-clip.mp4") : nil))
            }
            return LampPresentationSlide(layout: .titleAndBody, blocks: blocks, composition: arranged ? frames : nil)
        }
        let deck = LampPresentationDeck(title: "Held movies", slides: [
            slide(behind: false), slide(behind: true), slide(behind: true, clip: true),
            slide(behind: true, clip: true, arranged: false),
        ])
        #expect(deck.slides.prefix(3).allSatisfy { $0.composedPlan?.heldPicture?.assetPath == "Assets/p.jpg" })
        let looped = deck.slides.dropFirst(2).map {
            $0.playback(locate: { URL(fileURLWithPath: "/deck/\($0.assetPath ?? "")") }, exists: { _ in true }).loop?.url.lastPathComponent
        }
        #expect(looped == ["p.mp4", "p.mp4"])
        let python = try pythonWarnings(forJSON: try JSONEncoder().encode(deck))
            .filter { $0.contains("a slide plays one") }.compactMap { $0.split(separator: ":").first.map(String.init) }
        let swift = LampPresentationDeckValidator.validate(deck)
            .filter { $0.message.hasPrefix("A slide plays one") }.map(\.path)
        // The second picture, which no frame holds, plays nothing, so is
        // never said to be shown still.
        #expect(python == ["slides[1].blocks[1].video"], "\(python)")
        #expect(swift == ["slides[1].blocks[1].video"], "\(swift)")
    }

    /// A held picture, and a slide for each reason a frame can't hold one:
    /// words in its frame, a frame overlapping it or within a rule's reach,
    /// a chart, a second picture, a frame not drawn, no
    /// frame, a layout with no place beside the words; a picture behind the
    /// slide naming a frame; a frame holding only a picture, and one left
    /// empty when its picture isn't held. A held picture playing a video
    /// or clip, alone and beside a picture behind that plays one, which is
    /// played first (core record 0069, amended).
    static var heldPictureDeck: LampPresentationDeck {
        let words = LampPresentationFrame(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.35)
        let picture = LampPresentationFrame(name: "picture", x: 0.55, y: 0.1, width: 0.35, height: 0.35)
        let still = LampPresentationBlock(kind: .image, assetPath: "Assets/p.jpg", altText: "P", frame: "picture")
        func slide(
            _ layout: LampPresentationSlideLayout = .titleAndBody, picture side: LampPresentationBlock = still,
            frames: [LampPresentationFrame] = [words, picture], extra: [LampPresentationBlock] = [],
            caption: String? = "picture"
        ) -> LampPresentationSlide {
            var blocks: [LampPresentationBlock] = [
                .init(kind: .title, text: "Heading", frame: "words"),
                .init(kind: .body, text: "Words."),
                side,
            ] + extra
            if let caption { blocks.append(.init(kind: .caption, text: "Photo: someone", frame: caption)) }
            return LampPresentationSlide(layout: layout, blocks: blocks, composition: .init(frames: frames))
        }
        var video = still
        video.video = "Assets/p.mp4"
        var clip = still
        clip.clip = .init(source: "Assets/p.mp4")
        var undrawn = still
        undrawn.frame = "elsewhere"
        var unframed = still
        unframed.frame = nil
        var behind = still
        behind.placement = .background
        // Emphasis on a held picture lights nothing, so a slide revealing
        // emphasis with only that is warned of by both (Codex).
        var emphasised = still
        emphasised.emphasis = [.init(text: "P")]
        var lightsNothing = slide(picture: emphasised)
        lightsNothing.revealsEmphasis = true
        return LampPresentationDeck(title: "Held pictures", slides: [
            lightsNothing,
            // Its own rule reaching the words' frame.
            slide(frames: [words, .init(name: "picture", x: 0.42, y: 0.1, width: 0.35, height: 0.35, rule: .init(weight: 16))]),
            // Strays told where they went: a held caption naming a missing
            // frame, and words with the picture's frame listed first.
            slide(frames: [picture, words], extra: [.init(kind: .body, text: "Stray.", frame: "nowhere")], caption: "missing"),
            // Rules no words stand beside refuse nothing: the picture
            // frame's own with no caption, and an empty neighbour's.
            slide(frames: [words, .init(name: "picture", x: 0.42, y: 0.1, width: 0.35, height: 0.35, rule: .init(weight: 16))],
                  caption: nil),
            slide(frames: [words, picture, .init(name: "ruled", x: 0.2, y: 0.5, width: 0.33, height: 0.3, rule: .init(weight: 16))]),
            slide(frames: [words, picture, .init(name: "ruled", x: 0.2, y: 0.5, width: 0.33, height: 0.3, rule: .init(weight: 16))],
                  extra: [.init(kind: .body, text: "More words.", frame: "ruled")]),
            // Edges that meet after 0.1 + 0.2 only touch; a design unit
            // over still overlaps (Codex, round 3).
            slide(frames: [.init(name: "words", x: 0.1, y: 0.1, width: 0.2, height: 0.35),
                           .init(name: "picture", x: 0.3, y: 0.1, width: 0.35, height: 0.35)]),
            slide(frames: [.init(name: "words", x: 0.1, y: 0.1, width: 0.2 + 1.0 / 1_600, height: 0.35),
                           .init(name: "picture", x: 0.3, y: 0.1, width: 0.35, height: 0.35)]),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
                .init(kind: .title, text: "A", frame: "a"),
                .init(kind: .body, text: "B", frame: "b"),
            ], composition: .init(frames: [
                .init(name: "a", x: 0.1, y: 0.1, width: 0.2, height: 0.35),
                .init(name: "b", x: 0.3, y: 0.1, width: 0.35, height: 0.35),
            ])),
            // A framed picture on a title slide with no frame drawn.
            slide(.title, frames: [.init(name: "off", x: 0.9, y: 0.1, width: 0.5, height: 0.3)]),
            slide(),
            slide(caption: nil),
            slide(caption: "words"),
            slide(extra: [.init(kind: .body, text: "More words.", frame: "picture")]),
            slide(frames: [picture]),
            slide(frames: [words, picture, .init(name: "over", x: 0.6, y: 0.3, width: 0.3, height: 0.3)]),
            slide(frames: [
                .init(name: "words", x: 0.17, y: 0.1, width: 0.35, height: 0.35, rule: .init(weight: 16)), picture,
            ]),
            slide(frames: [
                .init(name: "words", x: 0.15, y: 0.1, width: 0.35, height: 0.35, rule: .init(weight: 16)), picture,
            ]),
            slide(picture: video),
            slide(picture: clip),
            slide(picture: .init(kind: .chart, frame: "picture")),
            slide(extra: [.init(kind: .image, assetPath: "Assets/q.jpg", altText: "Q", frame: "picture")]),
            slide(picture: undrawn),
            slide(picture: unframed),
            slide(.title),
            slide(.twoColumn),
            slide(.blank),
            slide(.image),
            slide(picture: behind),
        ] + heldMovieSlides { slide(picture: $0, extra: $1) })
    }

    /// A held picture playing a video or clip beside a picture behind the
    /// slide that plays one, which is played first (core record 0069,
    /// amended), each slide made by `slide` from the held picture and what
    /// else it carries.
    private static func heldMovieSlides(
        _ slide: (LampPresentationBlock, [LampPresentationBlock]) -> LampPresentationSlide
    ) -> [LampPresentationSlide] {
        var video = LampPresentationBlock(kind: .image, assetPath: "Assets/p.jpg", altText: "P", frame: "picture")
        video.video = "Assets/p.mp4"
        var clip = video
        clip.video = nil
        clip.clip = .init(source: "Assets/p.mp4")
        func behind(video: String? = nil, clip: String? = nil) -> LampPresentationBlock {
            .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background, video: video,
                  clip: clip.map { .init(source: $0) })
        }
        return [
            slide(video, [behind(video: "Assets/b.mp4")]),
            slide(clip, [behind(clip: "https://youtu.be/dQw4w9WgXcQ")]),
            // Behind with a clip, held with a loop: one of each plays.
            slide(video, [behind(clip: "Assets/b.mp4")]),
            // Behind with a clip and a loop, held with a loop: the clip
            // behind and the loop held play (Codex, round 1 on step 3).
            slide(video, [behind(video: "Assets/b.mp4", clip: "Assets/b-clip.mp4")]),
        ]
    }

    /// A chart held as a picture is (record 0094), over a picture and on
    /// the plain ground, and each reason a frame can't hold one; its
    /// frame's backing fields the plate doesn't read, given and unreadable;
    /// a frame smaller than a layout's room for a chart (an unreadable
    /// field, which isn't written back, is held apart); a chart's stray
    /// video; its emphasis, which lights nothing; and a stray caption told
    /// it stands under the chart.
    static var heldChartDeck: LampPresentationDeck {
        let words = LampPresentationFrame(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.35)
        // Room for the chart inside the plate's padding over a picture.
        let frame = LampPresentationFrame(name: "chart", x: 0.5, y: 0.1, width: 0.42, height: 0.75)
        let chart = LampPresentationBlock(
            kind: .chart, chart: .init(source: .init(strongs: "G26", translationID: "BSB"), by: .book), frame: "chart"
        )
        func slide(
            _ layout: LampPresentationSlideLayout = .titleAndBody, chart side: LampPresentationBlock = chart,
            frames: [LampPresentationFrame] = [words, frame], extra: [LampPresentationBlock] = [],
            caption: String? = nil, behind: Bool = false
        ) -> LampPresentationSlide {
            var blocks: [LampPresentationBlock] = [
                .init(kind: .title, text: "Heading", frame: "words"),
                .init(kind: .body, text: "Words."),
                side,
            ] + extra
            blocks.append(.init(kind: .caption, text: "Counted in the BSB", frame: caption))
            if behind {
                blocks.append(.init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background))
            }
            return LampPresentationSlide(layout: layout, blocks: blocks, composition: .init(frames: frames))
        }
        func backed(_ backing: LampPresentationFrameBacking, width: Double = 0.42, height: Double = 0.75) -> [LampPresentationFrame] {
            [words, .init(name: "chart", x: 0.5, y: 0.1, width: width, height: height, backing: backing)]
        }
        var moving = chart
        moving.video = "Assets/c.mp4"
        var emphasised = chart
        emphasised.text = "Love by book"
        emphasised.emphasis = [.init(text: "Love")]
        var lightsNothing = slide(chart: emphasised)
        lightsNothing.revealsEmphasis = true
        var undrawn = chart
        undrawn.frame = "elsewhere"
        var unframed = chart
        unframed.frame = nil
        return LampPresentationDeck(title: "Held charts", slides: [
            slide(),
            slide(behind: true),
            lightsNothing,
            slide(chart: moving),
            slide(frames: backed(.init(form: "plate", fit: "text", padding: 30, color: "accent", opacity: 0.4)), behind: true),
            // Words Lamp can't read, and a fit on a shade: said once, by
            // the chart's warning, not as advice for any frame.
            slide(frames: backed(.init(form: "glass", fit: "frame", opacity: 4)), behind: true),
            // Padding that leaves the chart too little room on its plate.
            slide(frames: backed(.init(padding: 64)), behind: true),
            // Room enough on a widescreen slide's 1,600 units, not on a
            // standard one's 1,200 (Codex, round 2 on 0094).
            slide(frames: backed(.init(), width: 0.395), behind: true),
            // A plate colour no ink of the theme reads on gives way to the
            // theme's background, said by both (Codex, round 3 on 0094); one
            // that reads, or on the plain ground, isn't.
            slide(frames: backed(.init(color: "#777777")), behind: true),
            slide(frames: backed(.init(color: "#203A5C")), behind: true),
            slide(frames: backed(.init(color: "#777777"))),
            // The grey stands where black reads on it, named by the frame or
            // as the slide's own words' colour (Codex, round 4 on 0094).
            slide(frames: { var frames = backed(.init(color: "#777777")); frames[1].ink = "#000000"; return frames }(), behind: true),
            { var inked = slide(frames: backed(.init(color: "#777777")), behind: true)
              inked.theme = .init(foregroundColor: "#000000"); return inked }(),
            slide(frames: backed(.init(padding: 30, radius: 8, color: "accent")), behind: true),
            slide(frames: backed(.init(form: "plate", fit: "text", padding: 30, color: "accent", opacity: 0.4))),
            slide(frames: backed(.init(), width: 0.35)),
            // Below and at the least room down, title-and-body's chart slot,
            // 574 of 900 rows (Codex, round 8 on 0094); 0.6, room enough at
            // the old least, half the slide, is not now.
            slide(frames: backed(.init(), height: 0.6)),
            slide(frames: backed(.init(), height: 573.0 / 900)),
            slide(frames: backed(.init(), width: 0.36, height: 574.0 / 900)),
            slide(caption: "missing"),
            slide(caption: "words"),
            slide(extra: [.init(kind: .body, text: "More words.", frame: "chart")]),
            slide(frames: [words, frame, .init(name: "over", x: 0.6, y: 0.3, width: 0.3, height: 0.3)]),
            slide(frames: [.init(name: "words", x: 0.05, y: 0.1, width: 0.42, height: 0.35, rule: .init(weight: 16)), frame]),
            slide(frames: [words, .init(name: "chart", x: 0.42, y: 0.1, width: 0.4, height: 0.55, rule: .init(weight: 16))]),
            slide(extra: [.init(kind: .image, assetPath: "Assets/q.jpg", altText: "Q", frame: "chart")]),
            slide(chart: undrawn),
            slide(chart: unframed),
            slide(.title),
            slide(.twoColumn),
            slide(.blank),
            slide(.image),
        ] + heldChartRuleSlides)
    }

    /// A rule held on a held chart's plate (after Codex's fifth to seventh
    /// rounds): the padding grown, the radius cut, both, neither, on the
    /// plain ground; and a frame of a layout's room at 24 units of padding,
    /// too small at the rule's reach. Kept apart, so a test can word them
    /// alone.
    static var heldChartRuleSlides: [LampPresentationSlide] {
        func slide(
            _ backing: LampPresentationFrameBacking, weight: Double? = nil, width: Double = 0.5, height: Double = 0.8,
            behind: Bool = true
        ) -> LampPresentationSlide {
            var blocks: [LampPresentationBlock] = [
                .init(kind: .title, text: "Heading", frame: "words"),
                .init(kind: .body, text: "Words."),
                .init(kind: .chart, chart: .init(source: .init(strongs: "G26", translationID: "BSB"), by: .book), frame: "chart"),
                .init(kind: .caption, text: "Counted in the BSB"),
            ]
            if behind {
                blocks.append(.init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background))
            }
            return LampPresentationSlide(layout: .titleAndBody, blocks: blocks, composition: .init(frames: [
                .init(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.35),
                .init(name: "chart", x: 0.48, y: 0.1, width: width, height: height, backing: backing, rule: .init(weight: weight)),
            ]))
        }
        return [
            slide(.init(), width: 0.42, height: 0.8),
            slide(.init(), width: 0.41, height: 0.7),
            slide(.init(padding: 40, radius: 30), weight: 16),
            slide(.init(padding: 64, radius: 10), weight: 1),
            slide(.init(), width: 0.42, height: 0.8, behind: false),
        ]
    }

    /// Both say where a held chart's plate grows its padding or cuts its
    /// radius to hold its rule, in the same words, and the size that then
    /// follows (after Codex's fifth to seventh rounds).
    @Test func bothValidatorsWordAHeldChartsRuleAlike() throws {
        let deck = LampPresentationDeck(title: "Ruled", slides: Self.heldChartRuleSlides)
        let python = try pythonWarnings(forJSON: try JSONEncoder().encode(deck)).filter { $0.contains("holds a chart") }
        let swift = LampPresentationDeckValidator.validate(deck, assetExists: { _ in false })
            .filter { $0.message.contains("holds a chart") }
            .map { "\($0.path): \($0.message.prefix(1).lowercased())\($0.message.dropFirst().dropLast())" }
        #expect(python == [
            "slides[0].composition.frames[1]: this frame holds a chart over the picture behind the slide, on a solid plate "
                + "that holds its rule and the room the rule is read in, so its padding is drawn at 38 design units and its "
                + "radius at 0",
            "slides[1].composition.frames[1]: this frame holds a chart over the picture behind the slide, on a solid plate "
                + "that holds its rule and the room the rule is read in, so its padding is drawn at 38 design units and its "
                + "radius at 0",
            "slides[1].composition.frames[1]: this frame holds a chart, whose type is set for the room a layout gives one, "
                + "so its labels can crowd or be cut where the frame, inside its backing's padding, is narrower than 0.36 of "
                + "the slide or lower than 0.64 of it. Make the frame at least that size, with its padding",
            "slides[2].composition.frames[1]: this frame holds a chart over the picture behind the slide, on a solid plate "
                + "that holds its rule and the room the rule is read in, so its padding is drawn at 48 design units and its "
                + "radius at 0",
        ], "\(python)")
        #expect(Set(python) == Set(swift), "python said \(python), swift said \(swift)")
    }

    /// Both say a held chart's frame's three warnings in the same words.
    @Test func bothValidatorsWordAHeldChartsFrameAlike() throws {
        let deck = Self.heldChartDeck
        let python = try pythonWarnings(forJSON: try JSONEncoder().encode(deck)).filter { $0.contains("holds a chart") }
        let swift = LampPresentationDeckValidator.validate(deck, assetExists: { _ in false })
            .filter { $0.message.contains("holds a chart") }
            .map { "\($0.path): \($0.message.prefix(1).lowercased())\($0.message.dropFirst().dropLast())" }
        #expect(python.count == 10, "\(python)")
        #expect(Set(python) == Set(swift), "python said \(python), swift said \(swift)")
    }

    /// An opacity Lamp can't read is one given, to both, read from the same
    /// file: Swift doesn't write an unreadable value back. Apart from the
    /// test above, whose frame with this in it, and the deck grown, left a
    /// debug build's validation of a two-column slide past a test thread's
    /// stack.
    @Test func bothValidatorsReadAHeldChartsUnreadableOpacityAlike() throws {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(kind: .title, text: "Heading", frame: "words"),
            .init(kind: .chart, chart: .init(source: .init(strongs: "G26", translationID: "BSB"), by: .book), frame: "chart"),
            .init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
        ], composition: .init(frames: [
            .init(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.35),
            .init(name: "chart", x: 0.5, y: 0.1, width: 0.42, height: 0.75, backing: .init(padding: 30, opacity: 0.4)),
        ]))
        let text = String(decoding: try JSONEncoder().encode(LampPresentationDeck(title: "D", slides: [slide])), as: UTF8.self)
        #expect(text.contains(#""opacity":0.4"#))
        let json = Data(text.replacingOccurrences(of: #""opacity":0.4"#, with: #""opacity":"solid""#).utf8)
        let read = try LampPresentationDeckStore.decodeUnvalidated(json)
        let unreadPython = try pythonWarnings(forJSON: json).filter { $0.contains("holds a chart") }
        let unreadSwift = LampPresentationDeckValidator.validate(read, assetExists: { _ in false })
            .filter { $0.message.contains("holds a chart") }
            .map { "\($0.path): \($0.message.prefix(1).lowercased())\($0.message.dropFirst().dropLast())" }
        #expect(unreadPython.count == 1 && unreadPython.first?.contains("opacity is not read") == true, "\(unreadPython)")
        #expect(unreadPython == unreadSwift, "python said \(unreadPython), swift said \(unreadSwift)")
    }

    static var attributionDeck: LampPresentationDeck {
        let two = LampPresentationComposition(frames: [
            .init(name: "a", x: 0.05, y: 0.1, width: 0.4, height: 0.8),
            .init(name: "b", x: 0.5, y: 0.1, width: 0.4, height: 0.8),
        ])
        return LampPresentationDeck(title: "Attribution", slides: [
            .init(layout: .blank, blocks: [
                .init(kind: .title, text: "Heading", frame: "a"),
                .init(kind: .quotation, text: "A saying", frame: "b"),
                .init(kind: .citation, text: "Source", frame: "b"),
            ], composition: two),
            .init(layout: .twoColumn, blocks: [
                .init(kind: .subtitle, text: "Matthew", frame: "a"),
                .init(kind: .subtitle, text: "Luke", frame: "b"),
                .init(kind: .quotation, text: "Blessed are the poor in spirit", frame: "a"),
                .init(kind: .citation, text: "Matthew 5:3", frame: "a"),
                .init(kind: .quotation, text: "Blessed are you who are poor", frame: "b"),
                .init(kind: .citation, text: "Luke 6:20", frame: "b"),
            ], composition: two),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .quotation, text: "First", frame: "a"),
                .init(kind: .quotation, text: "Second", frame: "b"),
                .init(kind: .citation, text: "Source", frame: "b"),
            ], composition: two),
            .init(layout: .scripture, blocks: [
                .init(kind: .scripture, text: "First verse"),
                .init(kind: .scripture, text: "Second verse"),
                .init(kind: .citation, text: "   "),
            ]),
            // An arranged image slide, read as its projection, title and
            // body: two quotations sharing one citation.
            .init(layout: .image, blocks: [
                .init(kind: .quotation, text: "First", frame: "a"),
                .init(kind: .quotation, text: "Second", frame: "a"),
                .init(kind: .citation, text: "Source", frame: "a"),
            ], composition: two),
            // An unheaded frame's body stored after another frame's heading
            // and passage, which takes it into its column.
            .init(layout: .twoColumn, blocks: [
                .init(kind: .subtitle, text: "Luke", frame: "b"),
                .init(kind: .quotation, text: "Blessed are you who are poor", frame: "b"),
                .init(kind: .citation, text: "Luke 6:20", frame: "b"),
                .init(kind: .body, text: "An unheaded column", frame: "a"),
            ], composition: two),
            // Each passage's citation in the other's frame.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .quotation, text: "First", frame: "a"),
                .init(kind: .citation, text: "First source", frame: "b"),
                .init(kind: .quotation, text: "Second", frame: "b"),
                .init(kind: .citation, text: "Second source", frame: "a"),
            ], composition: two),
        ])
    }

    static var canonicalDeck: LampPresentationDeck {
        var theme = LampPresentationTheme.lampDark
        theme.highlights = ["cafe\u{0301}": "#777777"]
        return LampPresentationDeck(title: "Canonical", theme: theme, slides: [
            .init(layout: .titleAndBody, blocks: [.init(kind: .title, text: "Heading", frame: "f")],
                  composition: .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.6, height: 0.6, ink: "caf\u{00E9}")]),
                  theme: .init(highlights: ["caf\u{00E9}": "#FFFFFF"])),
        ])
    }

    static var themedDeck: LampPresentationDeck {
        var theme = LampPresentationTheme.lampDark
        theme.highlights = ["grace": "#60A5FA"]
        theme.type = .init(
            heading: .init(weight: "black", textCase: "title", tracking: 0.4, leading: 0.2),
            body: .init(weight: "bold", textCase: "uppercase", tracking: 0.1, leading: 0.8),
            // A label takes a case, spacing and leading, within their
            // ranges, and no bold (record 0104).
            label: .init(weight: "bold", textCase: "small-caps", tracking: 0.4, leading: 0.9),
            citation: .init(weight: "semibold", textCase: "small-caps", tracking: -0.5),
            scale: 4
        )
        return LampPresentationDeck(title: "Theme and type", theme: theme, slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading"),
                .init(kind: .body, text: "Grace and faith and law", emphasis: [
                    .init(text: "faith", highlight: "faith"), .init(text: "law", highlight: "law"),
                    .init(text: "Grace", highlight: "grace"),
                ]),
            ], theme: .init(
                foregroundColor: "#333333", accentColor: "blue", typeface: " ", headingTypeface: "Georgia",
                highlights: ["faith": "#C4B5FD", "law": "#12345", "dim": "#1F2937", " ": "#FFFFFF"],
                type: .init(heading: .init(weight: "heavy"), body: .init(weight: "semibold"), scale: 0.5)
            )),
            // On its own ground: one the deck's ink can't read on, though
            // the slide's does, which a phone that knows no slide theme
            // draws in the deck's; and one both read on.
            .init(layout: .title, blocks: [.init(kind: .title, text: "Heading")], backgroundColor: "#777777",
                  theme: .init(foregroundColor: "#000000", accentColor: "#F9FAFB")),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Heading")], backgroundColor: "#F4EBD8",
                  theme: .init(foregroundColor: "#29221B", accentColor: "#8B4513", highlights: ["grace": "#1E5A8C"])),
            // A frame naming colours only the slide's theme gives, and
            // emphasis naming a highlight the slide's theme spells composed
            // and the block decomposed, which Swift compares as one.
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading", frame: "g"),
                .init(kind: .body, text: "Grace upon grace", emphasis: [.init(text: "Grace", highlight: "cafe\u{0301}")]),
            ], composition: .init(frames: [
                .init(name: "g", x: 0.1, y: 0.1, width: 0.6, height: 0.6, ink: "glow",
                      backing: .init(form: "plate", color: "shadow")),
            ]), theme: .init(highlights: [
                "glow": "#F9FAFB", "shadow": "#0B0F19", "caf\u{00E9}": "#60A5FA",
                // A name of only a zero-width space is blank to Swift.
                "\u{200B}": "#60A5FA",
            ])),
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Heading", frame: "f"),
                .init(kind: .citation, text: "John 1:1"),
            ], composition: .init(frames: [
                .init(name: "f", x: 0.1, y: 0.1, width: 0.6, height: 0.6, type: .init(
                    heading: .init(weight: "semibold", textCase: "uppercase", tracking: 0.1),
                    body: .init(leading: 0.6),
                    label: .init(weight: "medium", textCase: "uppercase", tracking: 0.05, leading: 0.2),
                    citation: .init(weight: "heavy", textCase: "none", leading: 0.1),
                    scale: 3.6
                )),
            ])),
        ])
    }

    /// Generated arranged slides, as core's attribution property test makes
    /// them (record 0070): any framed kinds, in any order, in two or three
    /// frames, some naming none or one that isn't drawn, on any layout and
    /// form. Both validators warn of each frame that contradicts the stored
    /// order's pairing at the same places.
    @Test func bothValidatorsWarnAlikeWhereFramesContradictAttribution() throws {
        var state: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let kinds: [LampPresentationBlockKind] = [
            .title, .subtitle, .body, .scripture, .quotation, .citation, .citation, .scripture, .caption,
        ]
        let layouts: [LampPresentationSlideLayout] = [.title, .titleAndBody, .scripture, .quotation, .twoColumn, .closing, .blank]
        let variants: [LampPresentationSlideVariant?] = [nil, nil, .word, .statement]
        var decks: [LampPresentationDeck] = []
        for deckIndex in 0..<4 {
            let slides = (0..<30).map { slideIndex -> LampPresentationSlide in
                let frameCount = 2 + next(2)
                let frames = (0..<frameCount).map { index in
                    LampPresentationFrame(name: "f\(index)", x: 0.05 + 0.3 * Double(index), y: 0.1, width: 0.28, height: 0.8)
                }
                let blocks = (0..<(2 + next(7))).map { index -> LampPresentationBlock in
                    let kind = kinds[next(kinds.count)]
                    let pick = next(frameCount + 2)
                    let frame = pick < frameCount ? "f\(pick)" : (pick == frameCount ? nil : "missing")
                    return .init(id: "d\(deckIndex)s\(slideIndex)b\(index)", kind: kind, text: "\(kind.rawValue) \(index)", frame: frame)
                }
                return LampPresentationSlide(
                    id: "d\(deckIndex)s\(slideIndex)", layout: layouts[next(layouts.count)], blocks: blocks,
                    variant: variants[next(variants.count)], composition: .init(frames: frames)
                )
            }
            decks.append(LampPresentationDeck(title: "Generated \(deckIndex)", slides: slides))
        }
        var attributionWarnings = 0
        for deck in decks {
            let fromPython = try pythonWarningPaths(for: deck)
            let fromSwift = swiftWarningPaths(for: deck)
            #expect(fromPython == fromSwift, "\(deck.title): python said \(fromPython.subtracting(fromSwift).sorted()), swift said \(fromSwift.subtracting(fromPython).sorted())")
            attributionWarnings += LampPresentationDeckValidator.validate(deck)
                .filter { $0.message.contains("Reorder the blocks") }.count
        }
        // The corpus holds frames that contradict attribution, or the test
        // proves nothing.
        #expect(attributionWarnings > 20)
    }

    /// A comparison's `compare` (record 0105): read on a comparison only, and
    /// a mode Lamp doesn't know, or a value of the wrong shape, read as
    /// `first`. Both validators warn in the same places, and Lamp opens the
    /// deck.
    @Test func bothValidatorsReadACompareAlike() throws {
        func slide(_ index: Int, layout: String, variant: String?, compare: String) -> String {
            let form = variant.map { #""variant":"\#($0)","# } ?? ""
            return #"{"id":"s\#(index)","layout":"\#(layout)","isHidden":false,"speakerNotes":"",\#(form)"compare":\#(compare),"blocks":[{"id":"a\#(index)","kind":"body","text":"his only Son"},{"id":"b\#(index)","kind":"body","text":"his one Son"},{"id":"c\#(index)","kind":"body","text":"his Son"}]}"#
        }
        let slides = [
            slide(0, layout: "two-column", variant: "comparison", compare: #""majority""#),
            slide(1, layout: "two-column", variant: "comparison", compare: #""each""#),
            slide(2, layout: "two-column", variant: "comparison", compare: #""most""#),
            slide(3, layout: "two-column", variant: "comparison", compare: "5"),
            slide(4, layout: "two-column", variant: nil, compare: #""first""#),
            slide(5, layout: "two-column", variant: "comparison", compare: "null"),
            // A comparison on a layout without one is drawn plain.
            slide(6, layout: "title-and-body", variant: "comparison", compare: #""each""#),
            slide(7, layout: "two-column", variant: "statement", compare: #""most""#),
        ]
        let json = #"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c1","title":"D","aspectRatio":"widescreen","#
            + ##""theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"##
            + #""slides":["# + slides.joined(separator: ",") + "]}"
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        let fromPython = try pythonWarningPaths(forJSON: Data(json.utf8))
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        let compares = fromSwift.filter { $0.hasSuffix(".compare") }
        #expect(compares == [
            "slides[2].compare", "slides[3].compare", "slides[4].compare", "slides[6].compare", "slides[7].compare",
        ])
        #expect(LampPresentationDeckValidator.validate(deck).allSatisfy { $0.severity == .warning })
        #expect(try pythonExitStatus(forJSON: Data(json.utf8)) == 0)
    }

    /// A still below Assets doesn't sync, so both validators say so, with
    /// the file there for both, and say nothing of one directly in Assets
    /// (Codex, round 6 on item 8).
    @Test func bothValidatorsSayAStillBelowAssetsDoesntSync() throws {
        func slide(_ index: Int, _ still: String) -> String {
            #"{"id":"s\#(index)","layout":"title","isHidden":false,"speakerNotes":"","design":{"page":"Assets/p.html","still":"\#(still)","drawn":{"with":"w","frames":[]}},"blocks":[{"id":"t\#(index)","kind":"title","text":"Heading"}]}"#
        }
        let json = #"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c2","title":"D","aspectRatio":"widescreen","#
            + ##""theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"##
            + #""slides":[\#(slide(0, "Assets/sub/deep.png")),\#(slide(1, "Assets/flat.png"))]}"#
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let python = try pythonWarnings(
            forJSON: Data(json.utf8), files: ["Assets/sub/deep.png": png, "Assets/flat.png": png]
        ).filter { $0.contains("directly in Assets") }
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        let swift = LampPresentationDeckValidator.validate(deck, assetExists: { _ in true })
            .filter { $0.severity == .warning && $0.message.contains("directly in Assets") }
        #expect(python.map { String($0.split(separator: ":").first ?? "") } == ["slides[0].design.still"], "\(python)")
        #expect(swift.map(\.path) == ["slides[0].design.still"], "\(swift.map(\.message))")
    }

    /// A design's still is checked as Lamp's workspace walk opens it,
    /// following no link: a still that is a link, or under a linked folder,
    /// draws the theme's ground in `render_deck`, so the script says it's
    /// missing; a plain file beside the deck isn't (Codex, round 5 on item
    /// 8).
    @Test func aDesignsStillReachedThroughALinkIsMissing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let assets = directory.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: assets.appendingPathComponent("real.png"))
        try FileManager.default.createSymbolicLink(
            at: assets.appendingPathComponent("link.png"), withDestinationURL: assets.appendingPathComponent("real.png")
        )
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("Linked"), withDestinationURL: assets
        )
        func slide(_ index: Int, _ still: String) -> String {
            #"{"id":"s\#(index)","layout":"title","isHidden":false,"speakerNotes":"","design":{"still":"\#(still)","drawn":{"with":"w","frames":[]}},"blocks":[{"id":"t\#(index)","kind":"title","text":"Heading"}]}"#
        }
        let json = #"{"title":"Links","slides":[\#(slide(0, "Assets/real.png")),\#(slide(1, "Assets/link.png")),\#(slide(2, "Linked/real.png"))]}"#
        let deckURL = directory.appendingPathComponent("presentation.lampdeck")
        try Data(json.utf8).write(to: deckURL)
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path, deckURL.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let missing = Set(output.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("WARNING ") && $0.contains("design.still: no file") }
            .compactMap { $0.dropFirst("WARNING ".count).split(separator: ":").first.map(String.init) })
        #expect(missing == ["slides[1].design.still", "slides[2].design.still"], "\(output)")
    }

    /// A slide's design (core record 0127), read from the deck's raw JSON:
    /// one that isn't an object, each field of a shape Lamp can't read, one
    /// naming no still, a framed one with its still as a block and no
    /// composition, a still a frame's clip plays beside, pictures behind
    /// that aren't the still, and stills not delivered. Both validators
    /// warn in the same places, and Lamp opens the deck.
    @Test func bothValidatorsReadADesignAlike() throws {
        let long = String(repeating: "x", count: 201)
        func slide(_ index: Int, design: String, blocks: [String], composition: String? = nil) -> String {
            let arranged = composition.map { #""composition":\#($0),"# } ?? ""
            return #"{"id":"s\#(index)","layout":"title-and-body","isHidden":false,"speakerNotes":"",\#(arranged)"design":\#(design),"blocks":[\#(blocks.joined(separator: ","))]}"#
        }
        func title(_ id: String, frame: String? = nil) -> String {
            #"{"id":"\#(id)","kind":"title","text":"Heading"\#(frame.map { #","frame":"\#($0)""# } ?? "")}"#
        }
        func behind(_ id: String, _ path: String, extra: String = "") -> String {
            #"{"id":"\#(id)","kind":"image","text":"","assetPath":"\#(path)","altText":"A","placement":"background"\#(extra)}"#
        }
        let frames = #"[{"name":"f","x":0.1,"y":0.1,"width":0.5,"height":0.3}]"#
        let composition = #"{"frames":[{"name":"f","x":0.1,"y":0.1,"width":0.4,"height":0.3},{"name":"p","x":0.6,"y":0.1,"width":0.35,"height":0.6}]}"#
        let clip = #","clip":{"source":"https://www.youtube.com/watch?v=dQw4w9WgXcQ"}"#
        let slides = [
            slide(0, design: #""steps""#, blocks: [title("t0")]),
            slide(1, design: #"{"page":3,"still":"../x.png","settings":{"a":[1],"b":true,"c":"\#(long)","d":null,"e":2.5},"drawn":{"with":2,"frames":{}},"later":1}"#,
                  blocks: [title("t1")]),
            slide(2, design: #"{"still":"Assets/s2.png","settings":"x","drawn":"y"}"#, blocks: [title("t2")]),
            slide(3, design: #"{"page":"Assets/p.html","still":null}"#, blocks: [title("t3")]),
            // Framed, its still also a block, a picture behind that isn't
            // it, and no composition.
            slide(4, design: #"{"still":"Assets/s4.png","drawn":{"with":"w","frames":\#(frames)}}"#,
                  blocks: [behind("other4", "Assets/other.png"), title("t4"), behind("old4", "Assets/s4.png"),
                           #"{"id":"c4","kind":"caption","text":"Credit"}"#]),
            // Composed: the still's block carries a clip, and a frame holds
            // a picture with another, which is the one played.
            slide(5, design: #"{"still":"Assets/s5.png","drawn":{"with":"w","frames":\#(frames)}}"#,
                  blocks: [behind("old5", "Assets/s5.png", extra: clip), title("t5", frame: "f"),
                           #"{"id":"h5","kind":"image","text":"","assetPath":"Assets/h5.png","altText":"H","frame":"p"\#(clip)}"#],
                  composition: composition),
            // Composed, no block naming the still: every picture behind is
            // left out, and the caption credits the still.
            slide(6, design: #"{"still":"Assets/s6.png","drawn":{"with":"w","frames":[]}}"#,
                  blocks: [behind("a6", "Assets/a.png"), behind("b6", "Assets/b.png"), title("t6", frame: "f"),
                           #"{"id":"c6","kind":"caption","text":"Credit"}"#],
                  composition: composition),
            // Frameless, its still a block for an old phone: only its file.
            slide(7, design: #"{"still":"Assets/s7.png","drawn":{"with":"w","frames":[]}}"#,
                  blocks: [behind("old7", "Assets/s7.png"), title("t7")]),
            // A picture behind with a clip displaced by the still, and the
            // picture beside the words with one, which is played (Codex,
            // round 2 on item 8).
            slide(8, design: #"{"still":"Assets/s8.png","drawn":{"with":"w","frames":[]}}"#,
                  blocks: [behind("old8", "Assets/other.png", extra: clip), title("t8"),
                           #"{"id":"side8","kind":"image","text":"","assetPath":"Assets/side.png","altText":"S"\#(clip)}"#]),
            // A number too large for a Double, and 101 flags, each one
            // character to Swift (Codex, round 2 on item 8).
            slide(9, design: #"{"still":"Assets/s9.png","settings":{"big":1\#(String(repeating: "0", count: 400)),"flags":"\#(String(repeating: "🇺🇸", count: 101))","family":"\#(String(repeating: "👨‍👩‍👧", count: 201))","headshake":"\#(String(repeating: "🙂‍↔️", count: 200))","blackbird":"\#(String(repeating: "🐦‍⬛", count: 201))","thai":"\#(String(repeating: "\u{0E19}\u{0E49}\u{0E33}", count: 200))","lao":"\#(String(repeating: "\u{0E99}\u{0EC9}\u{0EB3}", count: 201))"}}"#,
                  blocks: [title("t9")]),
            // Indic conjuncts at the limit, each one character to Swift
            // (GB9c): `क्ष` 200 times, and with a joiner after the virama;
            // one over, in Bengali; and a vowel sign before the virama,
            // which ends the conjunct, so 101 are 202 (Codex, round 3 on
            // item 8).
            slide(10, design: #"{"still":"Assets/s10.png","settings":{"conjunct":"\#(String(repeating: "\u{0915}\u{094D}\u{0937}", count: 200))","joined":"\#(String(repeating: "\u{0915}\u{094D}\u{200D}\u{0937}", count: 200))","over":"\#(String(repeating: "\u{0995}\u{09CD}\u{09B7}", count: 201))","broken":"\#(String(repeating: "\u{0915}\u{093E}\u{094D}\u{0937}", count: 101))"}}"#,
                  blocks: [title("t10")]),
            // A number sign before a digit, one character to Swift
            // (GB9b), at the limit and one over (Codex, round 3 on the
            // Mac's item 8); and, two characters each to Swift, so 202, a
            // line break then a mark (GB4), a letter with a skin tone and a
            // joiner, then a man (no emoji before the joiner, GB11), and a man, a spacing mark,
            // a joiner and a heart (no extend between, GB11).
            slide(11, design: #"{"still":"Assets/s11.png","settings":{"prepended":"\#(String(repeating: "\u{0600}1", count: 200))","over":"\#(String(repeating: "\u{0600}1", count: 201))","controls":"\#(String(repeating: "\\n\u{0301}", count: 101))","modifier":"\#(String(repeating: "a\u{1F3FB}\u{200D}\u{1F468}", count: 101))","spaced":"\#(String(repeating: "\u{1F468}\u{093E}\u{200D}\u{2764}", count: 101))"}}"#,
                  blocks: [title("t11")]),
            // A framed design's still named by a block spelled decomposed:
            // one still to Swift, so the block is said to be the still's.
            slide(12, design: #"{"still":"Assets/caf\u00e9.png","drawn":{"with":"w","frames":\#(frames)}}"#,
                  blocks: [behind("old12", "Assets/cafe\u{0301}.png"), title("t12", frame: "f")],
                  composition: composition),
            // A title slide drawing a design, with a picture it leaves out
            // and a caption: the caption credits the still.
            #"{"id":"s13","layout":"title","isHidden":false,"speakerNotes":"","design":{"still":"Assets/s13.png","drawn":{"with":"w","frames":[]}},"blocks":[{"id":"t13","kind":"title","text":"Heading"},{"id":"p13","kind":"image","text":"","assetPath":"Assets/p13.png","altText":"P"},{"id":"c13","kind":"caption","text":"Photo: someone"}]}"#,
            // A still below Assets, which sync doesn't carry (Codex, round 6
            // on item 8).
            slide(30, design: #"{"still":"Assets/sub/deep.png","drawn":{"with":"w","frames":[]}}"#, blocks: [title("t30")]),
            // A drawn design with its page and fingerprint: neither is
            // warned of (core record 0140).
            slide(31, design: #"{"page":"Assets/p.html","still":"Assets/s31.png","drawn":{"with":"w","frames":[]}}"#,
                  blocks: [title("t31")]),
            // A still Lamp can't draw: warned of as such, and not for its
            // page or fingerprint (Codex, on item 10's ninth commit).
            slide(32, design: #"{"still":23}"#, blocks: [title("t32")]),
            slide(33, design: #"{"still":""}"#, blocks: [title("t33")])
        ]
        let json = #"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c1","title":"D","aspectRatio":"widescreen","#
            + ##""theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"##
            + #""slides":["# + slides.joined(separator: ",") + "]}"
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        let fromPython = try pythonWarningPaths(forJSON: Data(json.utf8))
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(fromSwift.isSuperset(of: [
            "slides[0].design",
            "slides[1].design.page", "slides[1].design.still", "slides[1].design.settings.a",
            "slides[1].design.settings.c", "slides[1].design.settings.d", "slides[1].design.drawn.with",
            "slides[1].design.drawn.frames",
            "slides[2].design.settings", "slides[2].design.drawn", "slides[2].design.still",
            "slides[3].design.still",
            "slides[4].blocks[2]", "slides[4].design", "slides[4].blocks[0]",
            "slides[6].blocks[0]", "slides[6].blocks[1]",
            "slides[7].design.still", "slides[14].design.still",
        ]), "\(fromSwift.sorted())")
        #expect(!fromSwift.contains("slides[1].design.settings.b") && !fromSwift.contains("slides[1].design.settings.e"))
        // A drawn design with no page or no drawn.with is warned of at each;
        // one with no still, or with both, isn't (core record 0140).
        #expect(fromSwift.isSuperset(of: ["slides[4].design.page", "slides[9].design.page", "slides[9].design.drawn.with"]))
        #expect(!fromSwift.contains("slides[4].design.drawn.with") && !fromSwift.contains("slides[3].design.page"))
        #expect(!fromSwift.contains("slides[15].design.page") && !fromSwift.contains("slides[15].design.drawn.with"))
        #expect(fromSwift.contains("slides[16].design.still") && fromSwift.contains("slides[17].design.still"))
        #expect(!["slides[16].design.page", "slides[16].design.drawn.with", "slides[17].design.page", "slides[17].design.drawn.with"]
            .contains { fromSwift.contains($0) })
        #expect(!fromSwift.contains("slides[5].blocks[2].clip"))
        #expect(!fromSwift.contains("slides[8].blocks[2].clip"))
        #expect(fromSwift.contains("slides[9].design.settings.big") && fromSwift.contains("slides[9].design.settings.family"))
        #expect(!fromSwift.contains("slides[9].design.settings.flags"))
        #expect(!fromSwift.contains("slides[10].design.settings.conjunct") && !fromSwift.contains("slides[10].design.settings.joined"))
        #expect(fromSwift.contains("slides[10].design.settings.over") && fromSwift.contains("slides[10].design.settings.broken"))
        #expect(!fromSwift.contains("slides[11].design.settings.prepended") && fromSwift.contains("slides[11].design.settings.over"))
        #expect(["controls", "modifier", "spaced"].allSatisfy { fromSwift.contains("slides[11].design.settings.\($0)") })
        #expect(fromSwift.contains("slides[12].blocks[0]") && !fromSwift.contains("slides[13].blocks[2]"))
        let pythonSaid = try pythonWarnings(forJSON: Data(json.utf8))
        #expect(pythonSaid.contains { $0.hasPrefix("slides[12].blocks[0]:") && $0.contains("this picture is the design's still") },
                "\(pythonSaid.filter { $0.hasPrefix("slides[12]") })")
        #expect(LampPresentationDeckValidator.validate(deck).allSatisfy { $0.severity == .warning })
        #expect(try pythonExitStatus(forJSON: Data(json.utf8)) == 0)
    }

    /// A file whose name is longer than the file system takes, a design's
    /// still or a picture's, is said to be missing, and the check goes on,
    /// in both validators: asking for it raised an error that stopped the
    /// script (Codex, round 3 on item 8). Python 3.13 and before raise
    /// there, as macOS's own does; 3.14's `is_file` answers false.
    @Test func aNameTooLongToAskOfIsMissingInBothValidators() throws {
        let long = "Assets/" + String(repeating: "x", count: 256) + ".png"
        let json = #"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c2","title":"D","aspectRatio":"widescreen","#
            + ##""theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"##
            + #""slides":[{"id":"s0","layout":"title-and-body","isHidden":false,"speakerNotes":"","design":{"still":"\#(long)","drawn":{"with":"w","frames":[]}},"blocks":[{"id":"t0","kind":"title","text":"Heading"}]},"#
            + #"{"id":"s1","layout":"title-and-body","isHidden":false,"speakerNotes":"","blocks":[{"id":"p1","kind":"image","text":"","assetPath":"\#(long)","altText":"A"},{"id":"t1","kind":"title","text":"Heading"}]}]}"#
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        // The Assets folder is there, so the name itself is asked of.
        let warnings = try pythonWarnings(forJSON: Data(json.utf8), files: ["Assets/here.png": Data([0])])
        let fromPython = Set(warnings.compactMap { $0.split(separator: ":").first.map(String.init) })
        #expect(fromPython.isSuperset(of: ["slides[0].design.still", "slides[1].blocks[0].assetPath"]), "\(warnings)")
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromSwift.isSuperset(of: ["slides[0].design.still", "slides[1].blocks[0].assetPath"]), "\(fromSwift.sorted())")
    }

    /// Both validators count a comparison's words alike in pointed Hebrew,
    /// whose combining marks no composed form takes in: a column of 500
    /// words is compared, and one of 501 is too long to (record 0105).
    @Test func bothValidatorsCountPointedHebrewWordsAlike() throws {
        func slide(_ words: Int) -> LampPresentationSlide {
            .init(layout: .twoColumn, blocks: [
                .init(kind: .scripture, text: Array(repeating: "בְּרֵאשִׁית", count: words).joined(separator: " ")),
                .init(kind: .scripture, text: "בְּרֵאשִׁית בָּרָא"),
            ], variant: .comparison)
        }
        let deck = LampPresentationDeck(title: "Hebrew", slides: [slide(500), slide(501)])
        let fromPython = try pythonWarningPaths(for: deck)
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(!fromSwift.contains("slides[0].variant"))
        #expect(fromSwift.contains("slides[1].variant"))
    }

    /// Both validators read a word holding a joiner, a non-joiner or a
    /// variation selector as one, as Swift's characters keep each with the
    /// letter before it: Persian's می‌رود, a ZWJ, and a VS16, each at 500
    /// words and 501 (Codex, round 3 on item 3).
    @Test func bothValidatorsCountJoinedWordsAlike() throws {
        func slide(_ word: String, _ count: Int) -> LampPresentationSlide {
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: Array(repeating: word, count: count).joined(separator: " ")),
                .init(kind: .body, text: word),
            ], variant: .comparison)
        }
        let words = ["می\u{200C}رود", "ab\u{200D}cd", "ab\u{FE0F}cd"]
        let deck = LampPresentationDeck(title: "Joined", slides: words.flatMap { [slide($0, 500), slide($0, 501)] })
        let fromPython = try pythonWarningPaths(for: deck)
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        for index in words.indices {
            #expect(!fromSwift.contains("slides[\(2 * index)].variant"))
            #expect(fromSwift.contains("slides[\(2 * index + 1)].variant"))
        }
    }

    /// A comparison with a column too long to mark lights nothing on its
    /// last step, so `revealsEmphasis` with no emphasis of the author's is
    /// warned of by both validators; under the bound it lights the marks,
    /// and neither does (Codex, round 3 on item 3).
    @Test func bothValidatorsSayALongComparisonHasNothingToLight() throws {
        func slide(_ count: Int) -> LampPresentationSlide {
            .init(layout: .twoColumn, blocks: [
                .init(kind: .body, text: (0..<count).map { "word\($0)" }.joined(separator: " ")),
                .init(kind: .body, text: "word0 other"),
            ], revealsEmphasis: true, variant: .comparison)
        }
        let deck = LampPresentationDeck(title: "Light", slides: [slide(500), slide(501)])
        let fromPython = try pythonWarningPaths(for: deck)
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(!fromSwift.contains("slides[0].revealsEmphasis"))
        #expect(fromSwift.contains("slides[1].revealsEmphasis"))
    }

    /// A slide's theme and a type of shapes Lamp doesn't read: Lamp opens
    /// the deck and reads each as absent, and both validators say so in the
    /// same places (records 0065, 0066).
    @Test func bothValidatorsReadAMalformedThemeAndTypeAlike() throws {
        let json = #"""
        {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"D","aspectRatio":"widescreen",
         "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB",
                  "type":{"heading":"bold","body":{"weight":5,"case":[],"leading":true},"citation":{"tracking":"wide","case":7},"scale":"big"}},
         "slides":[
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "theme":"dark",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd64","kind":"title","text":"Heading"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc9","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "theme":{"foregroundColor":5,"accentColor":null,"typeface":[],"highlights":{"a":1,"b":"#60A5FA"},"type":"big",
                    "backgroundColor":"#000000","later":{"x":1}},
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd65","kind":"title","text":"Heading"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cca","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "theme":{"highlights":"blue","headingTypeface":true,"type":{"heading":{"weight":"bold","case":"uppercase"},"label":"small","later":1}},
           "composition":{"frames":[{"name":"f","x":0,"y":0,"width":1,"height":1,"type":[1]},
                                    {"name":"g","x":0,"y":0,"width":0.5,"height":0.5,"type":{"heading":{"tracking":false}}}]},
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd66","kind":"title","text":"Heading","frame":"f"},
                     {"id":"3921b8a7-335a-4424-945b-bcb9d949bd67","kind":"body","text":"Words","frame":"g"}]}]}
        """#
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        let fromPython = try pythonWarningPaths(forJSON: Data(json.utf8))
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(fromSwift.isSuperset(of: [
            "theme.type.heading", "theme.type.body.weight", "theme.type.body.case", "theme.type.body.leading",
            "theme.type.citation.tracking", "theme.type.citation.case", "theme.type.scale",
            "slides[0].theme",
            "slides[1].theme.foregroundColor", "slides[1].theme.typeface", "slides[1].theme.highlights.a",
            "slides[1].theme.type", "slides[1].theme.backgroundColor",
            "slides[2].theme.highlights", "slides[2].theme.headingTypeface", "slides[2].theme.type.label",
            "slides[2].composition.frames[0].type", "slides[2].composition.frames[1].type.heading.tracking",
        ]))
        #expect(LampPresentationDeckValidator.validate(deck).allSatisfy { $0.severity == .warning })
        #expect(try pythonExitStatus(forJSON: Data(json.utf8)) == 0)
    }

    /// A composition of a shape Lamp doesn't read, and a frame that isn't an
    /// object: Lamp opens the deck and draws the slide by its layout, and
    /// both validators say so in the same places.
    @Test func bothValidatorsReadAMalformedCompositionAlike() throws {
        let json = #"""
        {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"D","aspectRatio":"widescreen",
         "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},
         "slides":[
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "composition":"grid",
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd64","kind":"title","text":"Heading"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc9","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "composition":{"frames":["not a frame",{"name":"f","x":0,"y":0,"width":1,"height":1,"align":5,"anchor":[],"size":"big"}]},
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd65","kind":"title","text":"Heading","frame":7}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cca","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "composition":{"frames":[{"name":"caf\u00e9","x":0,"y":0,"width":0.5,"height":0.5},
                                    {"name":" cafe\u0301 ","x":0.5,"y":0.5,"width":0.5,"height":0.5}]},
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd66","kind":"title","text":"Heading","frame":"cafe\u0301"}]},
          {"id":"3b184129-31c5-48c8-962e-fe79e2862ccb","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "composition":{"frames":[{"name":"title","x":0,"y":0,"width":0.5,"height":0.5},
                                    {"name":"title\u200b","x":0.5,"y":0.5,"width":0.5,"height":0.5},
                                    {"name":"huge","x":1000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000,"y":0,"width":0.1,"height":0.1}]},
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd67","kind":"title","text":"Heading","frame":"title"}]}]}
        """#
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        let fromPython = try pythonWarningPaths(forJSON: Data(json.utf8))
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        #expect(fromSwift.isSuperset(of: [
            "slides[0].composition", "slides[1].blocks[0].frame", "slides[1].composition.frames[1].align",
            "slides[1].composition.frames[1].anchor", "slides[1].composition.frames[1].size",
            "slides[2].composition.frames[1].name", "slides[3].composition.frames[1].name",
            "slides[3].composition.frames[2].x",
        ]))
        // Both open it: nothing here is an error to either.
        #expect(LampPresentationDeckValidator.validate(deck).allSatisfy { $0.severity == .warning })
        #expect(try pythonExitStatus(forJSON: Data(json.utf8)) == 0)
    }

    /// A frame's ink, backing and rule of shapes Lamp doesn't read, a
    /// highlight named with its accent composed apart, and words for
    /// numbers: Lamp opens the deck, and both validators warn in the same
    /// places (record 0071).
    @Test func bothValidatorsReadMalformedReadabilityAlike() throws {
        let json = #"""
        {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"D","aspectRatio":"widescreen",
         "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB",
                  "highlights":{"caf\u00e9":"#FBBF24"}},
         "slides":[
          {"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"title-and-body","isHidden":false,"speakerNotes":"",
           "composition":{"frames":[
             {"name":"a","x":0,"y":0,"width":0.5,"height":0.5,"ink":7,"backing":"plate","rule":[6]},
             {"name":"b","x":0.5,"y":0,"width":0.5,"height":0.5,"ink":"cafe\u0301",
              "backing":{"form":3,"fit":null,"padding":"wide","radius":true,"color":{},"opacity":"half"},
              "rule":{"edge":false,"weight":"heavy"}},
             {"name":"c","x":0,"y":0.5,"width":0.5,"height":0.5,"ink":"#ABCDEF\n","backing":{"color":"Accent"},"rule":{}}]},
           "blocks":[{"id":"3921b8a7-335a-4424-945b-bcb9d949bd64","kind":"title","text":"A","frame":"a"},
                     {"id":"3921b8a7-335a-4424-945b-bcb9d949bd65","kind":"title","text":"B","frame":"b"},
                     {"id":"3921b8a7-335a-4424-945b-bcb9d949bd66","kind":"title","text":"C","frame":"c"}]}]}
        """#
        let deck = try JSONDecoder().decode(LampPresentationDeck.self, from: Data(json.utf8))
        let fromPython = try pythonWarningPaths(forJSON: Data(json.utf8))
        let fromSwift = swiftWarningPaths(for: deck)
        #expect(fromPython == fromSwift, "python said \(fromPython.sorted()), swift said \(fromSwift.sorted())")
        let a = "slides[0].composition.frames[0]"
        let b = "slides[0].composition.frames[1]"
        let c = "slides[0].composition.frames[2]"
        #expect(fromSwift.isSuperset(of: [
            "\(a).ink", "\(a).backing", "\(a).rule",
            "\(b).backing.form", "\(b).backing.padding", "\(b).backing.radius", "\(b).backing.color",
            "\(b).backing.opacity", "\(b).rule.edge", "\(b).rule.weight",
            "\(c).ink", "\(c).backing.color",
        ]))
        // A highlight is named however its accent is composed.
        #expect(!fromSwift.contains("\(b).ink"))
        #expect(LampPresentationDeckValidator.validate(deck).allSatisfy { $0.severity == .warning })
        #expect(try pythonExitStatus(forJSON: Data(json.utf8)) == 0)
    }

    /// A deck highlight's name made only of what Swift trims, a zero-width
    /// space among it, is no name to either validator; one Swift keeps, a
    /// file separator, is a name to both.
    @Test func aDeckHighlightIsBlankWhereSwiftTrimsIt() throws {
        for (name, blank) in [("\u{200B}", true), ("\u{1C}", false)] {
            var theme = LampPresentationTheme.lampDark
            theme.highlights = [name: "#60A5FA"]
            let deck = LampPresentationDeck(title: "Blank", theme: theme, slides: [
                .init(layout: .titleAndBody, blocks: [
                    .init(kind: .title, text: "Heading"),
                    .init(kind: .body, text: "One focused idea."),
                ]),
            ])
            let swiftBlank = LampPresentationDeckValidator.validate(deck, assetExists: { _ in false })
                .contains { $0.severity == .error && $0.path == "theme.highlights" }
            #expect(swiftBlank == blank, "\(name.unicodeScalars.map(\.value))")
            #expect(try (pythonExitStatus(forJSON: JSONEncoder().encode(deck)) != 0) == blank, "\(name.unicodeScalars.map(\.value))")
        }
    }

    /// The script trims exactly what Lamp trims, Foundation's
    /// whitespacesAndNewlines, wherever it trims, never Python's own
    /// `strip()`, which keeps a zero-width space and takes away the
    /// information separators. So `Assets/` and a zero-width space names no
    /// file to either, a clip's `.mp4` and a file separator is no movie to
    /// either, and so on at each place: both say each case, or neither does.
    /// What they count beside a trim, they count as Swift does too, in
    /// characters, and a path neither can read two ways is safe to neither.
    @Test func bothValidatorsTrimWhatLampTrims() throws {
        let zeroWidth = "\u{200B}", separator = "\u{1C}"
        func picture(_ block: LampPresentationBlock) -> LampPresentationDeck {
            LampPresentationDeck(title: "Trim", slides: [.init(layout: .image, blocks: [block])])
        }
        func chart(_ strongs: String) -> LampPresentationDeck {
            picture(.init(kind: .chart, chart: .init(
                source: .init(strongs: strongs, translationID: "T"), by: .book,
                values: [.init(label: "One", value: 1)]
            )))
        }
        func quotation(_ text: String) -> LampPresentationDeck {
            LampPresentationDeck(title: "Trim", slides: [
                .init(layout: .quotation, blocks: [.init(kind: .quotation, text: text)]),
            ])
        }
        func path(_ assetPath: String) -> LampPresentationDeck {
            picture(.init(kind: .image, assetPath: assetPath, altText: "A"))
        }
        let block = "slides[0].blocks[0]"
        let strongs = "\(block).chart.source.strongs"
        // The name, the deck, what is said and where, words the saying holds
        // (lowercased), and whether both say it.
        let cases: [(String, LampPresentationDeck, LampPresentationDeckIssue.Severity, String, String, Bool)] = [
            ("a picture's path", path("Assets/" + zeroWidth), .error, "\(block).assetPath", "", true),
            ("a picture's video", picture(.init(
                kind: .image, assetPath: "Assets/a.jpg", altText: "A", video: "Assets/" + zeroWidth
            )), .error, "\(block).video", "", true),
            // Not one Lamp plays, rather than one missing, which either says
            // of a playable file not there.
            ("a clip's file", picture(.init(
                kind: .image, assetPath: "Assets/a.jpg", altText: "A",
                clip: .init(source: "Assets/c.mp4" + separator)
            )), .warning, "\(block).clip", "plays clips from", true),
            ("typed quotation marks", quotation(zeroWidth + "\u{201C}Quoted words.\u{201D}"),
             .warning, "\(block).text", "quotation marks", true),
            ("a Strong's key Lamp trims", chart(zeroWidth + "G26"), .warning, strongs, "", false),
            ("a Strong's key Lamp keeps", chart(separator + "G26"), .warning, strongs, "", true),
            // A G with a mark or a spacing vowel sign on it is no G, nor a
            // quotation mark with a mark on it a quotation mark.
            ("a Strong's key's marked G", chart("G\u{301}26"), .warning, strongs, "", true),
            ("a Strong's key's G and a vowel sign", chart("G\u{E33}26"), .warning, strongs, "", true),
            ("a marked quotation mark", quotation(zeroWidth + "\u{201C}\u{301}Quoted words.\u{201D}"),
             .warning, "\(block).text", "quotation marks", false),
            // A path's length is its characters, not its code points.
            ("a long path of 1,024 characters", path("Assets/" + String(repeating: "e\u{301}", count: 1_013) + ".jpg"),
             .error, "\(block).assetPath", "", false),
            ("a long path of 1,025 characters", path("Assets/" + String(repeating: "e\u{301}", count: 1_014) + ".jpg"),
             .error, "\(block).assetPath", "", true),
            // Path syntax with a mark on it or joined to what precedes it, or
            // a mark first, is no safe path to either: read by characters
            // and split by code points, it would be read apart.
            ("a mark after a slash", path("Assets/\u{301}x.jpg"), .error, "\(block).assetPath", "", true),
            ("a mark at the start", path("\u{301}Assets/x.jpg"), .error, "\(block).assetPath", "", true),
            ("a leading dot with a mark", path("Assets/.\u{301}x.jpg"), .error, "\(block).assetPath", "", true),
            ("a slash joined to a prepended mark", path("Assets\u{600}/../x.jpg"), .error, "\(block).assetPath", "", true),
            ("a notes anchor", LampPresentationDeck(
                title: "Trim", source: .init(kind: .devotional, id: "abc"),
                slides: [.init(
                    layout: .titleAndBody, blocks: [.init(kind: .body, text: "Body")], notesAnchor: zeroWidth
                )],
                speakerNotesSource: .manuscript
            ), .warning, "slides", "notesanchor", true),
        ]
        for (name, deck, severity, path, words, said) in cases {
            let swift = LampPresentationDeckValidator.validate(deck, assetExists: { _ in false })
                .filter { $0.severity == severity && $0.path == path }.map { $0.message.lowercased() }
            let python = try pythonIssues(forJSON: JSONEncoder().encode(deck), severity)
                .filter { $0.path == path }.map { $0.message.lowercased() }
            // Swift's `contains("")` is false.
            #expect(swift.contains { words.isEmpty || $0.contains(words) } == said, "\(name): swift said \(swift)")
            #expect(python.contains { words.isEmpty || $0.contains(words) } == said, "\(name): python said \(python)")
        }

        // An anchor of nothing Lamp keeps is no anchor, which the script
        // alone says is an error, and one that isn't a string is said to be
        // one, not a crash of the script.
        let anchored = #"{"schemaVersion":1,"id":"d","title":"Trim","aspectRatio":"widescreen","#
            + ##""theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"##
            + #""source":{"kind":"devotional","id":"abc"},"speakerNotesSource":"manuscript","#
            + #""slides":[{"id":"s","layout":"title-and-body","isHidden":false,"speakerNotes":"","notesAnchor":ANCHOR,"#
            + #""blocks":[{"id":"b","kind":"body","text":"Body"}]}]}"#
        for anchor in [#""​""#, "true"] {
            let errors = try pythonIssues(forJSON: Data(anchored.replacingOccurrences(of: "ANCHOR", with: anchor).utf8), .error)
            #expect(errors.map(\.path) == ["slides[0].notesAnchor"], "\(anchor): \(errors)")
        }
    }

    /// The script's warnings, or its errors, each its path and its message.
    private func pythonIssues(
        forJSON json: Data, _ severity: LampPresentationDeckIssue.Severity
    ) throws -> [(path: String, message: String)] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let deckURL = directory.appendingPathComponent("presentation.lampdeck")
        try json.write(to: deckURL)
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path, deckURL.path]
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let prefix = severity == .error ? "ERROR " : "WARNING "
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix(prefix) }
            .map { line in
                let said = line.dropFirst(prefix.count)
                let colon = said.firstIndex(of: ":") ?? said.endIndex
                return (String(said[..<colon]), String(said[colon...]))
            }
    }

    /// The script's exit status for the deck `json`.
    private func pythonExitStatus(forJSON json: Data) throws -> Int32 {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let deckURL = directory.appendingPathComponent("presentation.lampdeck")
        try json.write(to: deckURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path, deckURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The deck skill checks map lines against its own copy of the places,
    /// which must be the ones Lamp draws.
    @Test func theSkillsPlacesAreTheOnesLampDraws() throws {
        let copy = scriptURL.deletingLastPathComponent().appendingPathComponent("places.json")
        let shipped = try #require(LampMapPlaces.resourceURL)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: shipped))
    }
}
