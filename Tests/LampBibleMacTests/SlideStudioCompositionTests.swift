import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Slide Studio on a composed slide (core record 0058), which draws a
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

    /// A picture added beside the words where one is already beside them,
    /// and none behind, goes behind, so both are drawn.
    @Test func aPictureAddedBesideAnotherGoesBehindWhereThatIsFree() {
        let side = LampPresentationBlock(kind: .image, assetPath: "Assets/s.jpg", altText: "S")
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [side, Self.words])
        let picture = LampPresentationBlock(kind: .image)
        #expect(SlideStudioView.placement(for: picture, on: slide) == .background)
        // With nothing beside the words yet, it goes there.
        #expect(SlideStudioView.placement(for: picture, on: LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words])) == nil)
        // With both taken, beside, where it takes the still's place.
        var full = slide
        full.blocks.append(.init(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background))
        #expect(SlideStudioView.placement(for: picture, on: full) == nil)
        #expect(SlideStudioView.stillTaking(picture, on: full) == side.id)
        // On an image slide the picture is the slide, so a new one takes its
        // place rather than going behind it.
        let imageSlide = LampPresentationSlide(layout: .image, blocks: [side])
        #expect(SlideStudioView.placement(for: picture, on: imageSlide) == nil)
        // A clip takes the place of a clip beside the words, since a slide
        // plays one, the one behind first; beside a still or a chart, or
        // beside a looping video, it goes behind where that is free.
        var clip = picture
        clip.clip = .init(source: "Assets/c.mp4")
        var sideClip = side
        sideClip.clip = .init(source: "Assets/s.mp4")
        #expect(SlideStudioView.placement(for: clip, on: LampPresentationSlide(layout: .titleAndBody, blocks: [sideClip, Self.words])) == nil)
        #expect(SlideStudioView.placement(for: clip, on: slide) == .background)
        let chart = LampPresentationSlide(layout: .titleAndBody, blocks: [.init(kind: .chart), Self.words])
        #expect(SlideStudioView.placement(for: clip, on: chart) == .background)
        var loop = picture
        loop.video = "Assets/l.mp4"
        #expect(SlideStudioView.placement(for: loop, on: LampPresentationSlide(layout: .titleAndBody, blocks: [sideClip, Self.words])) == .background)
        // A picture beside the words carrying a clip and a loop plays the
        // clip, so a new loop doesn't take its place.
        var both = sideClip
        both.video = "Assets/sl.mp4"
        #expect(SlideStudioView.placement(for: loop, on: LampPresentationSlide(layout: .titleAndBody, blocks: [both, Self.words])) == .background)
        var sideLoop = side
        sideLoop.video = "Assets/sl.mp4"
        #expect(SlideStudioView.placement(for: loop, on: LampPresentationSlide(layout: .titleAndBody, blocks: [sideLoop, Self.words])) == nil)
        // One whose movie Lamp can't play shows its still, which a new loop
        // doesn't take the place of.
        var unplayable = side
        unplayable.video = "Assets/old.webm"
        #expect(SlideStudioView.placement(for: loop, on: LampPresentationSlide(layout: .titleAndBody, blocks: [unplayable, Self.words])) == .background)
        // Nor one whose clip Lamp can't play beside a loop it could: Lamp
        // plays a picture's loop only where it has no clip.
        var stuck = sideLoop
        stuck.clip = .init(source: "https://example.com/not-a-clip")
        #expect(SlideStudioView.placement(for: loop, on: LampPresentationSlide(layout: .titleAndBody, blocks: [stuck, Self.words])) == .background)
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

extension SlideStudioCompositionTests {
    /// The caption a replaced picture leaves behind is found, so Studio can
    /// show it to the author: the composed slide's credit of the picture
    /// behind it, and a layout's caption under its picture.
    @Test func aReplacedPicturesCreditIsFound() {
        let behind = LampPresentationBlock(kind: .image, assetPath: "Assets/old.jpg", altText: "Old", placement: .background)
        let credit = LampPresentationBlock(kind: .caption, text: "Photo: someone")
        var composed = LampPresentationSlide(layout: .titleAndBody, blocks: [behind, LampPresentationBlock(kind: .body, text: "Words"), credit])
        composed.composition = .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.5)])
        #expect(SlideStudioView.credit(of: behind.id, on: composed) == "Photo: someone")
        var uncredited = composed
        uncredited.blocks.removeLast()
        #expect(SlideStudioView.credit(of: behind.id, on: uncredited) == nil)
        let plain = LampPresentationSlide(layout: .title, blocks: [behind, LampPresentationBlock(kind: .title, text: "Grace"), credit])
        #expect(SlideStudioView.credit(of: behind.id, on: plain) == "Photo: someone")
    }
}

/// `render_deck` judges a frame's type by the size its words to be read are
/// drawn at: a title larger than the frame's prose, a citation not counted.
@MainActor
struct DeckPreviewFrameSizeTests {
    private static func placed(_ kinds: [LampPresentationBlockKind]) -> LampPresentationComposedPlan.Placed {
        .init(
            frame: .init(name: "f", x: 0, y: 0, width: 1, height: 1, size: 21),
            blocks: kinds.map { LampPresentationBlock(kind: $0, text: "Words") }
        )
    }

    @Test func aFramesTypeIsJudgedAtTheSizeItsWordsAreDrawn() throws {
        // A title alone at 21 is drawn at 33.6: not small.
        let title = try #require(LampDeckPreview.readingSize(of: Self.placed([.title]), at: 21))
        #expect(title > LampDeckPreview.smallestComfortableFrameSize)
        #expect(LampDeckPreview.readingSize(of: Self.placed([.title, .body]), at: 21) == 21)
        #expect(LampDeckPreview.readingSize(of: Self.placed([.citation, .caption]), at: 21) == nil)
    }
}
