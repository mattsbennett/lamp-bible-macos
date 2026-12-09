import AppKit
import Foundation
import LampCore
import LampPresentationUI
import SwiftUI
import Testing
@testable import LampBibleMac

/// Slide Studio's strip shows each slide as a picture drawn once and kept
/// while the slide, its files and the strip's size are unchanged, so a slide
/// scrolled back into view isn't laid out again.
///
/// Each test keeps its pictures on a shelf of its own, which lets none go:
/// on the strip's, shared and an NSCache, the system or another test could
/// take a picture between drawing and looking.
@MainActor
struct SlideThumbnailPicturesTests {
    private let shelf = SlideThumbnailPictures.Shelf()

    private func library() throws -> (store: LampPresentationDeckStore, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-thumbs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Presentations/Assets"), withIntermediateDirectories: true
        )
        return (LampPresentationDeckStore(rootURL: root), root)
    }

    private func request(_ slide: LampPresentationSlide, width: CGFloat = 224) -> SlideThumbnailPictures.Request {
        .init(
            slide: slide, style: .init(theme: LampPresentationTheme.builtIn[0], aspectRatio: .widescreen),
            size: CGSize(width: width, height: width * 9 / 16), scale: 2, direction: .leftToRight
        )
    }

    @Test func aSlideIsDrawnOnceWhileItIsUnchanged() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        var slide = LampPresentationSlide(layout: .title, blocks: [.init(kind: .title, text: "Kept")])
        let before = shelf.drawn
        let first = try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf))
        #expect(first.width == 448 && first.height == 252)
        #expect(shelf.drawn == before + 1)
        // Asked again, as a row scrolled back into view asks: kept.
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) === first)
        #expect(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf) === first)
        #expect(shelf.drawn == before + 1)
        // Changed, or at another size: drawn again.
        slide.blocks[0].text = "Changed"
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil)
        _ = SlideThumbnailPictures.picture(request(slide), store: store, on: shelf)
        _ = SlideThumbnailPictures.picture(request(slide, width: 260), store: store, on: shelf)
        #expect(shelf.drawn == before + 3)
    }

    /// A design's still is among the files a thumbnail watches (core
    /// record 0125), though no block names it; its page isn't.
    @Test func aDesignsStillIsWatched() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let slide = LampPresentationSlide(
            layout: .title, blocks: [.init(kind: .title, text: "Designed")],
            design: .init(page: "Assets/page.html", still: "Assets/still.png", drawn: .init(with: "w"))
        )
        #expect(Set(SlideThumbnailPictures.Files(of: slide, store: store).states.keys) == ["Assets/still.png"])
    }

    /// A slide in view is drawn again when its picture arrives, and again
    /// when the picture is replaced, with no edit to the slide; with no
    /// change it isn't drawn again (Codex, round 1). Look by look, as the
    /// watch takes them (`watch` looks once a second): a watch run on its
    /// clock was waited on with sleeps and a deadline.
    @Test func aSlideInViewIsDrawnAgainWhenItsPictureArrivesOrIsReplaced() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let slide = LampPresentationSlide(layout: .title, blocks: [
            .init(kind: .image, assetPath: "Assets/watched.png", altText: "W", placement: .background),
            .init(kind: .title, text: "Watched"),
        ])
        let request = request(slide)
        var drawnFrom = SlideThumbnailPictures.Files(of: slide, store: store)
        #expect(drawnFrom.states["Assets/watched.png"]?.modified == nil, "drawn while the picture is missing")
        func look() -> CGImage? { SlideThumbnailPictures.look(request, store: store, since: &drawnFrom, on: shelf) }
        // Nothing changed: nothing drawn.
        #expect(look() == nil && shelf.drawn == 0)

        let file = root.appendingPathComponent("Presentations/Assets/watched.png")
        try Self.png(.systemTeal).write(to: file)
        let arrived = try #require(look(), "drawn again as the picture arrived")
        #expect(shelf.drawn == 1)
        #expect(look() == nil && shelf.drawn == 1)

        try Self.png(.systemOrange).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: file.path)
        let replaced = try #require(look(), "drawn again as the picture was replaced")
        #expect(shelf.drawn == 2 && replaced !== arrived)
        #expect(SlideThumbnailPictures.kept(request, store: store, on: shelf) === replaced)
    }

    private static func png(_ colour: NSColor) throws -> Data {
        let image = NSImage(size: NSSize(width: 32, height: 18), flipped: false) { rect in
            colour.setFill()
            rect.fill()
            return true
        }
        return try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:]))
    }

    /// A picture whose file isn't there yet is drawn without it and kept
    /// under that, so it is drawn again once the file arrives; one whose
    /// file is replaced is drawn again.
    @Test func aSlideIsDrawnAgainWhenItsFileArrivesOrChanges() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let slide = LampPresentationSlide(layout: .title, blocks: [
            .init(kind: .image, assetPath: "Assets/arriving.png", altText: "A", placement: .background),
            .init(kind: .title, text: "Over a picture"),
        ])
        let before = shelf.drawn
        let missing = try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf))
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) === missing)
        #expect(shelf.drawn == before + 1)

        let file = root.appendingPathComponent("Presentations/Assets/arriving.png")
        try Self.png(.systemTeal).write(to: file)
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil, "the file arrived")
        let arrived = try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf))
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) === arrived)
        #expect(shelf.drawn == before + 2)

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path
        )
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil)
    }

    /// With one of its files still missing, a slide is drawn again when
    /// another of them is replaced: each file is watched on its own, not
    /// the slide's all at once (Codex, round 2).
    @Test func aChangeIsSeenWhileAnotherFileIsMissing() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let side = root.appendingPathComponent("Presentations/Assets/side.png")
        try Self.png(.systemTeal).write(to: side)
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(kind: .image, assetPath: "Assets/behind.png", altText: "B", placement: .background),
            .init(kind: .title, text: "Words"),
            .init(kind: .image, assetPath: "Assets/side.png", altText: "S"),
        ])
        let drawn = try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf))
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) === drawn)
        try Self.png(.systemOrange).write(to: side)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(90)], ofItemAtPath: side.path)
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil, "the side picture was replaced")
    }

    /// The file the picture behind plays is watched too, and by its size
    /// as well as its date: the canvas trusts the tones measured from it
    /// only while the file is there at the size measured (core 85a0e44,
    /// Codex round 2).
    @Test func thePictureBehindsVideoIsWatchedByPresenceAndSize() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let still = root.appendingPathComponent("Presentations/Assets/still.png")
        try Self.png(.systemTeal).write(to: still)
        let slide = LampPresentationSlide(layout: .title, blocks: [
            .init(kind: .image, assetPath: "Assets/still.png", altText: "S", placement: .background,
                  video: "Assets/loop.mp4"),
            .init(kind: .title, text: "Over a loop"),
        ])
        #expect(slide.blocks[0].movingFile.map { slide.blocks[0].assetPaths.contains($0) } == true)
        let drawn = try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf))
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) === drawn)

        // The video arrives later.
        let video = root.appendingPathComponent("Presentations/Assets/loop.mp4")
        try Data(repeating: 1, count: 100).write(to: video)
        let date = Date().addingTimeInterval(-600)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: video.path)
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil, "the video arrived")
        let arrived = try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf))
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) === arrived)

        // Another size, the same date.
        try Data(repeating: 1, count: 200).write(to: video)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: video.path)
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil, "the video's size changed")
    }

    /// A picture replaced by a file of another size that kept the old one's
    /// date is drawn as the new picture: the strip knows the file changed,
    /// and core's image cache, which the canvas reads, knows it too (Codex,
    /// round 4). Drawn straight after the replacement, before core reads
    /// the revision it keeps on the main thread again: the strip's picture
    /// is not drawn again when it does.
    @Test func aReplacementKeepingItsDateIsDrawnAsTheNewPicture() throws {
        let (store, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Presentations/Assets/kept-date.png")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let slide = LampPresentationSlide(layout: .blank, blocks: [
            .init(kind: .image, assetPath: "Assets/kept-date.png", altText: "K", placement: .background),
        ])
        func centre(_ image: CGImage) throws -> (r: Int, b: Int) {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(
                data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let offset = ((image.height / 2) * image.width + image.width / 2) * 4
            return (Int(bytes[offset]), Int(bytes[offset + 2]))
        }
        let red = try Self.png(.systemRed, side: 24)
        let blue = try Self.png(.systemBlue, side: 48)
        #expect(red.count != blue.count)
        try red.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let before = try centre(try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf)))
        #expect(before.r > 180 && before.b < 120, "drawn red: \(before)")
        try blue.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        #expect(SlideThumbnailPictures.kept(request(slide), store: store, on: shelf) == nil)
        let after = try centre(try #require(SlideThumbnailPictures.picture(request(slide), store: store, on: shelf)))
        #expect(after.b > 180 && after.r < 120, "drawn blue: \(after)")
    }

    private static func png(_ colour: NSColor, side: Int) throws -> Data {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            colour.setFill()
            rect.fill()
            return true
        }
        return try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:]))
    }
}
