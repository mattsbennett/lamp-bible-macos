import CoreGraphics
import CryptoKit
import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// Studio's still goes into the library's `Presentations/Assets` (the slide
/// design layer plan's item 10, commit 4), written by `render_design`'s
/// encoder and naming: the same drawing is the same file, under the same
/// name, whichever wrote it.
@MainActor
struct StudioStillTests {
    /// A picture of a few colours, as a drawing gives back.
    static func picture() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for (index, color) in [(0.1, 0.2, 0.3), (0.8, 0.6, 0.2), (0.2, 0.7, 0.4)].enumerated() {
            context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            context.fill(CGRect(x: index * 107, y: 0, width: 107, height: 180))
        }
        return try #require(context.makeImage())
    }

    @Test func studiosStillIsRenderDesignsFileUnderRenderDesignsName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-studio-still-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try Self.picture()
        let size = LampDesignRenderer.Size(width: 320, height: 180)
        // The library's Assets, not there yet: made.
        let assets = root.appendingPathComponent("Presentations/Assets", isDirectory: true)
        // Written off the main thread, as Studio's drawings land on it.
        final class Told: @unchecked Sendable { var onMain: [Bool] = [] }
        let told = Told()
        let path = try await LampStudioStill.$writing.withValue({ told.onMain.append($0) }) {
            try await LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: assets)
        }
        #expect(told.onMain == [false])
        let name = String(path.dropFirst("Assets/".count))
        let bytes = try Data(contentsOf: assets.appendingPathComponent(name))
        #expect(bytes == (try LampDesignTool.stillJPEG(image, size: size)))
        // Sixteen hex digits of the bytes' SHA-256: a name that stands for
        // them (core record 0136).
        let hex = SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
        #expect(name == "cards-\(hex).jpg", "\(name)")

        // render_design's still of a page of the same name: the same name
        // and bytes, beside the page in a workspace's Assets.
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        let folder = try LampDesignTool.PageFolder(page: "Assets/cards.html", in: workspace)
        let written = try LampDesignTool.write(image, besidePage: "Assets/cards.html", into: folder, in: workspace, size: size)
        #expect(written == path)
        #expect(try Data(contentsOf: workspace.appendingPathComponent(written)) == bytes)

        // Written again: the same name, one file, its bytes the same.
        let again = try await LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: assets)
        #expect(again == path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: assets.path) == [name])
        #expect(try Data(contentsOf: assets.appendingPathComponent(name)) == bytes)
    }

    /// A still's name is a pure function of the lowered stem and the bytes:
    /// a page named in capitals gives a lowercase name, the same as its
    /// lowercase twin's.
    @Test func aMixedCaseStemGivesALowercaseName() throws {
        let bytes = Data("a still".utf8)
        let name = LampDesignTool.stillName(stem: "Word-Study", bytes: bytes)
        #expect(name == LampDesignTool.stillName(stem: "word-study", bytes: bytes))
        #expect(name.hasPrefix("word-study-") && name == name.lowercased(), "\(name)")
    }

    /// A stem too long for the name is cut at a character, so the name
    /// stays under 255 bytes and whole characters, and such a still is
    /// written: staged under a short name of its own (Codex, round 4 on item
    /// 10's fourth commit).
    @Test func aLongStemIsCutAtACharacterAndTheStillIsWritten() throws {
        for stem in [String(repeating: "é", count: 200), String(repeating: "e\u{0301}", count: 150), String(repeating: "a", count: 300)] {
            let name = LampDesignTool.stillName(stem: stem, bytes: Data("a still".utf8))
            #expect(name.utf8.count < 255, "\(name.utf8.count)")
            let kept = String(name.dropLast("-0123456789abcdef.jpg".count))
            #expect(stem.lowercased().hasPrefix(kept) && !kept.isEmpty)
            #expect(Set(kept).count == 1, "cut inside a character: \(kept.unicodeScalars.suffix(3))")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-studio-still-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(folder >= 0)
        defer { close(folder) }
        let name = try LampDesignTool.writeStill(
            try Self.picture(), stem: String(repeating: "a", count: 300), size: .init(width: 320, height: 180), into: folder
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [name])
    }

    /// A write asked for by a task already cancelled never starts, so it
    /// places nothing and leaves nothing staged. Its work, detached, ran
    /// whatever the cancellation, and in a full run once got to the end
    /// before the cancellation reached it, placing the still.
    @Test(arguments: [false, true])
    func aCancelledWritePublishesNothing(encodedFirst: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-studio-still-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets", isDirectory: true)
        let image = try Self.picture()
        let size = LampDesignRenderer.Size(width: 320, height: 180)
        let bytes = try LampDesignTool.stillJPEG(image, size: size)
        final class Began: @unchecked Sendable { var count = 0 }
        let began = Began()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LampStudioStill.$writing.withValue({ _ in began.count += 1 }) {
                encodedFirst
                    ? try await LampStudioStill.write(bytes: bytes, page: "lamp/kit/templates/cards.html", assets: assets)
                    : try await LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: assets)
            }
        }
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        // Its work never began: whether it would have reached the publisher
        // before the cancellation is not left to the machine's load.
        #expect(began.count == 0)
        #expect(!FileManager.default.fileExists(atPath: assets.path))
    }
}
