import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// Slide Studio on a composed slide (core record 0054), which draws a
/// picture only behind its frames: a picture or video added there goes
/// behind it, where it is seen, not beside the words, where it never is.
struct SlideStudioCompositionTests {
    private static let words = LampPresentationBlock(kind: .body, text: "Words")

    @Test func aPictureAddedToAComposedSlideGoesBehindIt() {
        let plain = LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words])
        var composed = plain
        composed.composition = .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.5)])
        let picture = LampPresentationBlock(kind: .image, assetPath: "Assets/a.jpg", altText: "A")
        // Beside the words is where a title-and-body slide draws one.
        #expect(!SlideStudioView.placesBehind(picture, on: plain))
        #expect(SlideStudioView.placesBehind(picture, on: composed))
        // And, placed so, the composed slide draws it.
        var behind = picture
        behind.placement = .background
        #expect(SlideStudioView.drawn(behind, on: composed))
        #expect(!SlideStudioView.drawn(picture, on: composed))
    }

    /// A picture added where the slide already draws one takes its place,
    /// rather than becoming a second that is never drawn; one with a video
    /// or clip is left alone.
    @Test func aPictureAddedWhereOneIsDrawnTakesItsPlace() {
        let existing = LampPresentationBlock(kind: .image, assetPath: "Assets/old.jpg", altText: "Old", placement: .background)
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: [existing, Self.words])
        slide.composition = .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.5)])
        var picture = LampPresentationBlock(kind: .image)
        picture.placement = .background
        #expect(SlideStudioView.stillTaking(picture, on: slide) == existing.id)
        // With nothing behind it yet, the picture is simply added.
        var bare = slide
        bare.blocks.removeFirst()
        #expect(SlideStudioView.stillTaking(picture, on: bare) == nil)
        var playing = slide
        playing.blocks[0].video = "Assets/loop.mp4"
        #expect(SlideStudioView.stillTaking(picture, on: playing) == nil)
    }
}
