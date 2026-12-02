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

    @Test func studiosStillIsRenderDesignsFileUnderRenderDesignsName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-studio-still-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try Self.picture()
        let size = LampDesignRenderer.Size(width: 320, height: 180)
        // The library's Assets, not there yet: made.
        let assets = root.appendingPathComponent("Presentations/Assets", isDirectory: true)
        let path = try LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: assets)
        let name = String(path.dropFirst("Assets/".count))
        #expect(path.hasPrefix("Assets/cards-") && path.hasSuffix(".jpg"), "\(path)")
        let bytes = try Data(contentsOf: assets.appendingPathComponent(name))
        #expect(bytes == (try LampDesignTool.stillJPEG(image, size: size)))
        let hex = SHA256.hash(data: bytes).prefix(4).map { String(format: "%02x", $0) }.joined()
        #expect(name == "cards-\(hex).jpg")

        // render_design's still of a page of the same name: the same name
        // and bytes, beside the page in a workspace's Assets.
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        let folder = try LampDesignTool.PageFolder(page: "Assets/cards.html", in: workspace)
        let written = try LampDesignTool.write(image, besidePage: "Assets/cards.html", into: folder, in: workspace, size: size)
        #expect(written == path)
        #expect(try Data(contentsOf: workspace.appendingPathComponent(written)) == bytes)

        // Written again: the same file, left as it was, one of it.
        let held = try FileManager.default.attributesOfItem(atPath: assets.appendingPathComponent(name).path)[.systemFileNumber]
        #expect(try LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: assets) == path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: assets.path).filter { !$0.hasPrefix(".") } == [name])
        #expect(try FileManager.default.attributesOfItem(atPath: assets.appendingPathComponent(name).path)[.systemFileNumber] as? Int
            == held as? Int)
    }

    /// Another picture already under the still's name, eight hex digits
    /// shared, is never written over: the still takes sixteen (Codex, on
    /// item 10's fourth commit).
    @Test func aStillNeverWritesOverAnotherPicture() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-studio-still-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try Self.picture()
        let size = LampDesignRenderer.Size(width: 320, height: 180)
        let bytes = try LampDesignTool.stillJPEG(image, size: size)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let assets = root.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let other = Data("another picture".utf8)
        try other.write(to: assets.appendingPathComponent("cards-\(digest.prefix(8)).jpg"))
        let path = try LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: assets)
        #expect(path == "Assets/cards-\(digest.prefix(16)).jpg")
        #expect(try Data(contentsOf: assets.appendingPathComponent("cards-\(digest.prefix(8)).jpg")) == other)
        #expect(try Data(contentsOf: root.appendingPathComponent(path)) == bytes)

        // Another writer taking the name between its being found free and
        // the still's placing: its file stays, and the still goes on to a
        // longer name (Codex round 2 on item 10's fourth commit).
        let racing = root.appendingPathComponent("Racing", isDirectory: true)
        try FileManager.default.createDirectory(at: racing, withIntermediateDirectories: true)
        let taken = racing.appendingPathComponent("cards-\(digest.prefix(8)).jpg")
        let raced = try LampDesignTool.$beforePlacingStill.withValue({
            if !FileManager.default.fileExists(atPath: taken.path) { try? other.write(to: taken) }
        }) {
            try LampStudioStill.write(image, page: "lamp/kit/templates/cards.html", size: size, assets: racing)
        }
        #expect(raced == "Assets/cards-\(digest.prefix(16)).jpg")
        #expect(try Data(contentsOf: taken) == other)
    }
}
