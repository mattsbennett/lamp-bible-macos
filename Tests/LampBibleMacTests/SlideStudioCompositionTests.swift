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
        // A movie is placed by the slide it makes (record 0069). A clip
        // takes the place of a clip beside the words, since a slide plays
        // one, the one behind first; beside a still or a chart, or beside a
        // looping video, it goes behind where that is free.
        var clip = picture
        clip.clip = .init(source: "Assets/c.mp4")
        var sideClip = side
        sideClip.clip = .init(source: "Assets/s.mp4")
        #expect(Self.placing(clip, on: [sideClip, Self.words]).replaced == sideClip.id)
        #expect(Self.placing(clip, on: slide.blocks).placement == .background)
        #expect(Self.placing(clip, on: [.init(kind: .chart), Self.words]).placement == .background)
        var loop = picture
        loop.video = "Assets/l.mp4"
        #expect(Self.placing(loop, on: [sideClip, Self.words]).placement == .background)
        // A picture beside the words carrying a clip and a loop plays the
        // clip, so a new loop doesn't take its place.
        var both = sideClip
        both.video = "Assets/sl.mp4"
        #expect(Self.placing(loop, on: [both, Self.words]).placement == .background)
        var sideLoop = side
        sideLoop.video = "Assets/sl.mp4"
        #expect(Self.placing(loop, on: [sideLoop, Self.words]).replaced == sideLoop.id)
        // One whose movie Lamp can't play shows its still, which a new loop
        // doesn't take the place of.
        var unplayable = side
        unplayable.video = "Assets/old.webm"
        #expect(Self.placing(loop, on: [unplayable, Self.words]).placement == .background)
        // Nor one whose clip Lamp can't play beside a loop it could: Lamp
        // plays a picture's loop only where it has no clip.
        var stuck = sideLoop
        stuck.clip = .init(source: "https://example.com/not-a-clip")
        #expect(Self.placing(loop, on: [stuck, Self.words]).placement == .background)
    }

    /// Where `picture`, a new movie, goes on a title-and-body slide of
    /// `blocks`, every file there: the new picture's placement, or the
    /// picture whose place it took.
    private static func placing(
        _ picture: LampPresentationBlock, on blocks: [LampPresentationBlock]
    ) -> (placement: LampPresentationImagePlacement?, replaced: String?) {
        let placed = SlideStudioView.placing(
            picture, on: LampPresentationSlide(layout: .titleAndBody, blocks: blocks),
            locate: { URL(fileURLWithPath: "/deck/\($0.assetPath ?? "")") }, exists: { _ in true }
        )
        let block = placed.slide.blocks.first { $0.id == placed.pictureID }
        return (placed.replaced == nil ? block?.placement : nil, placed.replaced)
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
    /// On an arranged slide whose frame holds the picture beside its words
    /// (core record 0080), a new picture is placed by what core says it
    /// draws: beside the words, where a still takes the held one's place
    /// and keeps its frame, or behind; a movie never in the frame, which
    /// draws a still, but in place of the picture behind.
    @Test func aNewPictureOnAnArrangedSlideThatHoldsOneFollowsCore() throws {
        let held = LampPresentationBlock(kind: .image, assetPath: "Assets/held.jpg", altText: "Held", frame: "picture")
        let caption = LampPresentationBlock(kind: .caption, text: "Photo: someone")
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words, held, caption])
        slide.composition = .init(frames: [
            .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5),
            .init(name: "picture", x: 0.55, y: 0.1, width: 0.4, height: 0.5),
        ])
        #expect(slide.composedPlan?.heldPicture?.id == held.id)
        let picture = LampPresentationBlock(kind: .image)
        #expect(!SlideStudioView.placesBehind(picture, on: slide))
        // Beside is taken and nothing is behind: behind, so both are drawn.
        #expect(SlideStudioView.placement(for: picture, on: slide) == .background)
        // Both taken: beside, taking the held still's place.
        var full = slide
        let behind = LampPresentationBlock(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background)
        full.blocks.append(behind)
        #expect(SlideStudioView.placement(for: picture, on: full) == nil)
        #expect(SlideStudioView.stillTaking(picture, on: full) == held.id)
        #expect(SlideStudioView.credit(of: held.id, on: full) == "Photo: someone")
        // A clip would stop the held picture being held, so it takes the
        // picture behind's place instead.
        var clip = picture
        clip.clip = .init(source: "Assets/c.mp4")
        let placed = SlideStudioView.placing(
            clip, on: full, locate: { URL(fileURLWithPath: "/deck/\($0.assetPath ?? "")") }, exists: { _ in true }
        )
        #expect(placed.replaced == behind.id)
        #expect(placed.slide.composedPlan?.heldPicture?.id == held.id)
    }

    /// A held picture moved behind the slide with the Placement control can
    /// be moved back with it, and is held again; the slide meanwhile draws
    /// no picture beside its words (Codex, round 2).
    @Test func aHeldPicturesPlacementGoesBehindAndBack() throws {
        let held = LampPresentationBlock(kind: .image, assetPath: "Assets/held.jpg", altText: "Held", frame: "picture")
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words, held])
        slide.composition = .init(frames: [
            .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5),
            .init(name: "picture", x: 0.55, y: 0.1, width: 0.4, height: 0.5),
        ])
        #expect(SlideStudioView.offersBeside(held.id, on: slide))
        // Behind, as the control sets it.
        slide.blocks[1].placement = .background
        #expect(!slide.drawsPictureBeside && slide.pictureBehind?.id == held.id)
        #expect(SlideStudioView.offersBeside(held.id, on: slide))
        // And back.
        slide.blocks[1].placement = nil
        #expect(slide.composedPlan?.heldPicture?.id == held.id)
        // A picture no frame would hold is offered behind alone.
        var unframed = slide
        unframed.blocks[1].frame = nil
        unframed.blocks[1].placement = .background
        #expect(!SlideStudioView.offersBeside(held.id, on: unframed))
    }

    /// A held still offers no video or clip of its own: the movie would
    /// stop the frame holding it, and the slide would draw neither (Codex,
    /// round 2). A picture behind, or one a layout draws, still does.
    @Test func aHeldStillOffersNoVideoOfItsOwn() throws {
        let held = LampPresentationBlock(kind: .image, assetPath: "Assets/held.jpg", altText: "Held", frame: "picture")
        let behind = LampPresentationBlock(kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background)
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words, held, behind])
        slide.composition = .init(frames: [
            .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5),
            .init(name: "picture", x: 0.55, y: 0.1, width: 0.4, height: 0.5),
        ])
        #expect(!SlideStudioView.addsVideo(to: held.id, on: slide))
        #expect(SlideStudioView.addsVideo(to: behind.id, on: slide))
        #expect(SlideStudioView.addsVideo(to: held.id, on: slide.removingArrangement()))
        // What the action would have done: the picture undrawn, nothing played.
        var moved = slide
        moved.blocks[1].video = "Assets/loop.mp4"
        #expect(!moved.draws(moved.blocks[1]))
    }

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

/// Where Studio puts a new movie (record 0069), over every picture behind
/// a slide and beside its words, each movie's file here or not, laid out and
/// arranged: wherever it goes, the slide it makes draws the new picture,
/// plays its movie and stops no movie that was playing but the one it
/// replaces.
/// A caption drawn in a frame it only inherits stays words there when the
/// first movie goes behind an arranged slide, rather than becoming the
/// movie's credit at the foot (Codex).
struct SlideStudioFramedCaptionTests {
    @Test func aFramedCaptionStaysInItsFrameWhenAMovieGoesBehind() throws {
        let slide = LampPresentationSlide(layout: .image, blocks: [
            .init(id: "t", kind: .title, text: "Heading", frame: "f"),
            .init(id: "cap", kind: .caption, text: "Words under the heading"),
        ], composition: .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.6, height: 0.6)]))
        #expect(slide.composedPlan?.blocks(in: "f").map(\.id) == ["t", "cap"])
        let movie = LampPresentationBlock(
            id: "movie", kind: .image, assetPath: "Assets/still.jpg", altText: "Sea", video: "Assets/sea.mp4"
        )
        let placing = SlideStudioView.placing(movie, on: slide, locate: { _ in nil }, exists: { _ in false })
        let placed = try #require(placing.slide.blocks.first { $0.id == "movie" })
        #expect(placed.placement == .background)
        let plan = try #require(placing.slide.composedPlan)
        #expect(plan.credit == nil)
        #expect(plan.blocks(in: "f").map(\.id) == ["t", "cap"])
        #expect(placing.slide.blocks.first { $0.id == "cap" }?.frame == "f")
    }
}

struct SlideStudioMoviePlacementTests {
    enum Kind: CaseIterable, Sendable {
        case none, still, loop, fileClip, streamedClip, unplayableClip, unplayableLoop, chart
    }

    struct Case: Sendable, CustomStringConvertible {
        var behind: Kind
        var beside: Kind
        var behindHere: Bool
        var besideHere: Bool
        var arranged: Bool
        var newClip: Bool
        var layout: LampPresentationSlideLayout = .titleAndBody
        var description: String {
            "new \(newClip ? "clip" : "loop") on \(layout.rawValue), behind \(behind)\(behindHere ? "" : " (missing)"), "
                + "beside \(beside)\(besideHere ? "" : " (missing)")\(arranged ? ", arranged" : "")"
        }
    }

    static func block(_ kind: Kind, slot: String) -> LampPresentationBlock? {
        var picture = LampPresentationBlock(
            id: slot, kind: .image, assetPath: "Assets/\(slot).jpg", altText: slot,
            placement: slot == "behind" ? .background : nil
        )
        switch kind {
        case .none: return nil
        case .still: break
        case .loop: picture.video = "Assets/\(slot)-loop.mp4"
        case .fileClip: picture.clip = .init(source: "Assets/\(slot)-clip.mp4")
        case .streamedClip: picture.clip = .init(source: "https://youtu.be/dQw4w9WgXcQ")
        case .unplayableClip: picture.clip = .init(source: "https://example.com/not-a-clip")
        case .unplayableLoop: picture.video = "Assets/\(slot)-loop.webm"
        case .chart: return LampPresentationBlock(id: slot, kind: .chart)
        }
        return picture
    }

    static let cases: [Case] = Kind.allCases.filter { $0 != .chart }.flatMap { behind in
        Kind.allCases.flatMap { beside in
            [true, false].flatMap { behindHere in
                [true, false].flatMap { besideHere in
                    [false, true].flatMap { arranged in
                        [true, false].flatMap { newClip in
                            // An image slide, whose picture is the slide, too
                            // (Codex: an arranged one took no movie).
                            [LampPresentationSlideLayout.titleAndBody, .image].map {
                                Case(behind: behind, beside: beside, behindHere: behindHere, besideHere: besideHere,
                                     arranged: arranged, newClip: newClip, layout: $0)
                            }
                        }
                    }
                }
            }
        }
    }

    @Test(arguments: cases)
    func aNewMovieIsDrawnPlaysAndStopsNoOther(_ c: Case) throws {
        var blocks = [Self.block(c.behind, slot: "behind"), Self.block(c.beside, slot: "beside")].compactMap { $0 }
        blocks.append(.init(id: "words", kind: .body, text: "Words", frame: c.arranged ? "f" : nil))
        let slide = LampPresentationSlide(
            layout: c.layout, blocks: blocks,
            composition: c.arranged ? .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.5)]) : nil
        )
        var movie = LampPresentationBlock(id: "new", kind: .image, assetPath: "Assets/new.jpg", altText: "New")
        if c.newClip { movie.clip = .init(source: "Assets/new-clip.mp4") } else { movie.video = "Assets/new-loop.mp4" }
        let locate = { (block: LampPresentationBlock) in URL(fileURLWithPath: "/deck/\(block.assetPath ?? "")") }
        let exists = { (url: URL) -> Bool in
            let name = url.lastPathComponent
            if name.hasPrefix("behind-") { return c.behindHere }
            if name.hasPrefix("beside-") { return c.besideHere }
            return true
        }
        let placed = SlideStudioView.placing(movie, on: slide, locate: locate, exists: exists)
        let picture = try #require(placed.slide.blocks.first { $0.id == placed.pictureID }, "\(c)")
        #expect(placed.slide.draws(picture), "\(c)")
        let before = slide.playback(locate: locate, exists: exists)
        let after = placed.slide.playback(locate: locate, exists: exists)
        if c.newClip {
            #expect(after.clip?.blockID == placed.pictureID, "\(c)")
        } else {
            #expect(after.loop?.blockID == placed.pictureID, "\(c)")
        }
        if let clip = before.clip, clip.blockID != placed.pictureID {
            #expect(after.clip?.blockID == clip.blockID, "\(c)")
        }
        if let loop = before.loop, loop.blockID != placed.pictureID {
            #expect(after.loop?.blockID == loop.blockID, "\(c)")
        }
    }
}

