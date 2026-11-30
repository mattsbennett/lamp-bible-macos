import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Slide Studio offers a picture only the choices that keep what the slide
/// draws (record 0084), and says what isn't drawn in core's words.
struct SlideStudioPictureChoicesTests {
    typealias Choices = SlideStudioPictureChoices

    private static let words = LampPresentationBlock(id: "words", kind: .body, text: "Words", frame: "f")
    private static let frames = LampPresentationComposition(frames: [
        .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5),
        .init(name: "picture", x: 0.55, y: 0.1, width: 0.4, height: 0.5),
    ])

    private static func held(_ blocks: [LampPresentationBlock] = []) -> LampPresentationSlide {
        LampPresentationSlide(
            layout: .titleAndBody,
            blocks: [words, .init(id: "held", kind: .image, assetPath: "Assets/held.jpg", altText: "Held", frame: "picture")]
                + blocks,
            composition: frames
        )
    }

    /// `slide` with `choice` made on `blockID`, as the row's control makes it.
    private static func choosing(_ choice: Choices.Choice, on blockID: String, in slide: LampPresentationSlide)
        -> LampPresentationSlide {
        var edited = slide
        guard let index = edited.blocks.firstIndex(where: { $0.id == blockID }) else { return edited }
        switch choice {
        case .beside: edited.blocks[index].placement = nil
        case .behind: edited.blocks[index].placement = .background
        case .video: edited.blocks[index].video = "Assets/m.mp4"; edited.blocks[index].clip = nil
        case .clip: edited.blocks[index].clip = .init(source: "Assets/m.mp4"); edited.blocks[index].video = nil
        }
        return edited
    }

    // MARK: - A property

    /// Over generated slides, laid out and arranged: every choice a picture
    /// is offered leaves the slide drawing every picture and chart it drew.
    @Test func everyOfferedChoiceLosesNothing() {
        var state: UInt64 = 0x5eed
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let layouts: [LampPresentationSlideLayout] = [.titleAndBody, .title, .blank, .image, .twoColumn, .scripture]
        let frameNames: [String?] = [nil, "picture", "f", "nowhere"]
        var checked = 0
        var withheld = 0
        for _ in 0..<1_500 {
            var blocks: [LampPresentationBlock] = [
                .init(id: "t", kind: .title, text: "Heading", frame: "f"),
                .init(id: "b", kind: .body, text: "Words"),
            ]
            for index in 0..<(1 + next(3)) {
                var picture = LampPresentationBlock(
                    id: "p\(index)", kind: .image, assetPath: "Assets/\(index).jpg", altText: "P",
                    placement: next(2) == 0 ? nil : .background, frame: frameNames[next(frameNames.count)]
                )
                switch next(5) {
                case 0: picture.video = "Assets/\(index).mp4"
                case 1: picture.clip = .init(source: "Assets/\(index).mp4")
                default: break
                }
                blocks.insert(picture, at: next(blocks.count + 1))
            }
            if next(4) == 0 { blocks.append(.init(id: "chart", kind: .chart, frame: next(2) == 0 ? "picture" : nil)) }
            if next(2) == 0 { blocks.append(.init(id: "cap", kind: .caption, text: "Photo")) }
            let ruled = next(3) == 0
            let slide = LampPresentationSlide(
                layout: layouts[next(layouts.count)], blocks: blocks,
                composition: next(4) == 0 ? nil : .init(frames: [
                    .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5,
                          rule: ruled ? .init(weight: 16) : nil),
                    .init(name: "picture", x: next(2) == 0 ? 0.55 : 0.4, y: 0.1, width: 0.4, height: 0.5),
                ])
            )
            for block in slide.blocks where block.kind == .image {
                let offers = Choices.offers(for: block.id, on: slide)
                for choice in Choices.Choice.allCases {
                    guard offers.offers(choice) else {
                        withheld += 1
                        continue
                    }
                    let edited = Self.choosing(choice, on: block.id, in: slide)
                    let lost = Choices.lost(from: slide, to: edited)
                    // The current value is offered whatever it costs: it
                    // changes nothing.
                    let current = edited == slide
                    #expect(current || lost.isEmpty, "\(choice) on \(block.id): \(lost.map(\.block.id)) of \(slide)")
                    checked += 1
                }
            }
        }
        #expect(checked > 3_000)
        #expect(withheld > 300)
    }

    // MARK: - Round 3's two, named

    /// A background picture isn't offered Beside while another picture is
    /// held: the slide it would make draws neither beside, and holds
    /// neither (Codex, round 3).
    @Test func aPictureBehindIsNotOfferedBesideWhileAnotherIsHeld() throws {
        let slide = Self.held([
            .init(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
        ])
        #expect(slide.composedPlan?.frames.contains { $0.picture?.id == "held" } == true)
        let offers = Choices.offers(for: "behind", on: slide)
        #expect(!offers.offers(.beside))
        #expect(offers.offers(.behind))
        #expect(!Choices.lost(from: slide, to: Self.choosing(.beside, on: "behind", in: slide)).isEmpty)
    }

    /// A chart a frame holds (record 0085) is lost as a held picture is:
    /// a picture behind the slide, listed before it and naming the chart's
    /// frame, isn't offered Beside, where it would take the chart's place,
    /// and the line says it would hide the chart, by its heading.
    @Test func aHeldChartIsNamedWhereAChoiceWouldHideIt() throws {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            Self.words,
            .init(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background, frame: "picture"),
            .init(id: "chart", kind: .chart, text: "Love by book", frame: "picture"),
        ], composition: Self.frames)
        #expect(slide.composedPlan?.heldPicture?.id == "chart")
        let offers = Choices.offers(for: "behind", on: slide)
        #expect(offers.reason(.beside)
            == "Putting it beside the text would hide this slide's chart (“Love by book”); move or remove that one first.")
        let lost = Choices.lost(from: slide, to: Self.choosing(.beside, on: "behind", in: slide))
        #expect(lost.map(\.block.id) == ["chart"] && lost.first?.refusal == .notBeside)
    }

    /// An import that finishes onto a block that became a held still while
    /// it was prepared is dropped, with core's reason, rather than leaving
    /// the slide drawing neither (Codex, round 3).
    @Test func anImportFinishingOntoABlockNowHeldIsDropped() throws {
        // Chosen while the picture was behind the slide...
        var chosen = Self.held()
        chosen.blocks[1].placement = .background
        #expect(Choices.offers(for: "held", on: chosen).offers(.video))
        // ...and finished after it was put beside the words, and held.
        let now = Self.held()
        var finished = now.blocks[1]
        finished.video = "Assets/m.mp4"
        guard case .dropped(let reason) = Choices.attaching(finished, to: now) else {
            Issue.record("The import was attached to a held still")
            return
        }
        #expect(reason == Self.heldVideoReason, "\(reason)")
        // Onto the picture behind, it is attached in place.
        var behind = finished
        behind.placement = .background
        var onBehind = now
        onBehind.blocks[1].placement = .background
        #expect(Choices.attaching(behind, to: onBehind) == .inPlace({ var s = onBehind; s.blocks[1] = behind; return s }()))
        // A new picture is placed by the slide each way makes.
        #expect(Choices.attaching(.init(kind: .image), to: now) == .added)
    }

    // MARK: - What Studio says of a picture not drawn

    /// For every reason core gives, Studio's line is core's sentence, and
    /// render_deck's note is the same.
    @Test func studiosLineIsCoresSentenceAndRenderDecks() async throws {
        let still = LampPresentationBlock(id: "pic", kind: .image, assetPath: "Assets/p.jpg", altText: "P", frame: "picture")
        func slide(_ picture: LampPresentationBlock = still, layout: LampPresentationSlideLayout = .titleAndBody,
                   frames: LampPresentationComposition = Self.frames, extra: [LampPresentationBlock] = []) -> LampPresentationSlide {
            LampPresentationSlide(layout: layout, blocks: [Self.words] + extra + [picture], composition: frames)
        }
        var moving = still
        moving.video = "Assets/p.mp4"
        var undrawn = still
        undrawn.frame = "elsewhere"
        var unframed = still
        unframed.frame = nil
        let overlapped = LampPresentationComposition(frames: Self.frames.frames + [
            .init(name: "over", x: 0.6, y: 0.3, width: 0.3, height: 0.3),
        ])
        let reached = LampPresentationComposition(frames: [
            .init(name: "f", x: 0.17, y: 0.1, width: 0.35, height: 0.5, rule: .init(weight: 16)), Self.frames.frames[1],
        ])
        let reaching = LampPresentationComposition(frames: [
            Self.frames.frames[0], .init(name: "picture", x: 0.47, y: 0.1, width: 0.4, height: 0.5, rule: .init(weight: 16)),
        ])
        let cases: [(LampPresentationComposedPlan.Refusal, LampPresentationSlide)] = [
            (.unframed, slide(unframed)),
            (.undrawnFrame("elsewhere"), slide(undrawn)),
            (.wordsInFrame("picture"), slide(extra: [.init(id: "more", kind: .body, text: "More", frame: "picture")])),
            (.overlaps("over"), slide(frames: overlapped)),
            (.withinRuleReach("f"), slide(frames: reached)),
            (.ruleReaches("f"), slide(frames: reaching, extra: [.init(id: "cap", kind: .caption, text: "Photo")])),
            (.moving, slide(moving)),
            // A chart is refused as a picture is (record 0085).
            (.unframed, slide(.init(id: "pic", kind: .chart))),
            (.notBeside, slide(extra: [.init(id: "first", kind: .image, assetPath: "Assets/f.jpg", altText: "F")])),
            (.noSideSlot, slide(layout: .title)),
        ]
        let deck = LampPresentationDeck(title: "D", slides: cases.map(\.1))
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(deck), manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 400, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let notes = try #require(report["slides"] as? [[String: Any]]).map { ($0["notes"] as? [String]) ?? [] }
        for (index, (refusal, slide)) in cases.enumerated() {
            let composed = try #require(slide.composedPlan)
            #expect(composed.refusals["pic"] == refusal, "\(refusal): \(String(describing: composed.refusals["pic"]))")
            let block = try #require(slide.blocks.first { $0.id == "pic" })
            let line = Choices.reason(for: "pic", on: slide)
            #expect(line == composed.undrawnMessage(for: block), "\(refusal)")
            #expect(line.map { notes[index].contains($0) } == true, "\(refusal): \(notes[index])")
        }
    }

    // MARK: - A held picture's own choices

    /// A held still is offered no video or clip of its own, with core's
    /// reason; behind the slide it can go, and come back.
    @Test func aHeldStillIsOfferedNoMovieAndGoesBehindAndBack() throws {
        var slide = Self.held()
        let offers = Choices.offers(for: "held", on: slide)
        #expect(!offers.offers(.video) && !offers.offers(.clip))
        // Said as what adding one would do, not as the slide it would make
        // (Codex, round 4).
        #expect(offers.reason(.video) == Self.heldVideoReason)
        #expect(offers.reason(.video)?.contains("is not drawn") == false)
        #expect(offers.offers(.beside) && offers.offers(.behind))
        slide.blocks[1].placement = .background
        #expect(Choices.offers(for: "held", on: slide).offers(.beside))
        slide.blocks[1].placement = nil
        #expect(slide.composedPlan?.frames.contains { $0.picture?.id == "held" } == true)
    }

    static let heldVideoReason =
        "Adding a video here would hide this picture: a frame draws its picture still. Move it behind the slide to play one."

    /// A place withheld while both pictures are shown is explained under
    /// the Placement, with what to move or remove first, though the slide
    /// draws the picture (Codex, round 4).
    @Test func aWithheldPlacementIsExplained() {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "t", kind: .title, text: "Heading"),
            .init(id: "side", kind: .image, assetPath: "Assets/s.jpg", altText: "S"),
            .init(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
        ])
        #expect(Choices.reason(for: "behind", on: slide) == nil)
        let lines = Choices.placementLines(offers: Choices.offers(for: "behind", on: slide), undrawnReason: nil)
        #expect(lines == [
            "Putting it beside the text would hide this picture: this slide shows one picture there already. Move or "
                + "remove that one first.",
        ])
        let side = Choices.placementLines(offers: Choices.offers(for: "side", on: slide), undrawnReason: nil)
        // Behind, the other is the one hidden, and named.
        #expect(side == ["Putting it behind the slide would hide this slide's other picture (“B”); move or remove that one first."])
        // On a layout with no room beside the words, it says so.
        var title = slide
        title.layout = .title
        title.blocks.removeAll { $0.id == "side" }
        #expect(Choices.placementLines(offers: Choices.offers(for: "behind", on: title), undrawnReason: nil)
            == ["Putting it beside the text would hide this picture: this slide's layout shows no picture beside its "
                + "words. Choose a layout with room for one."])
        // Where the slide doesn't draw it, why is said instead.
        #expect(Choices.placementLines(offers: .init(), undrawnReason: "Not drawn.") == ["Not drawn."])
    }

    // MARK: - Laid out: one rule

    /// On a laid-out slide too, a picture behind isn't offered Beside while
    /// another stands beside the words, nor one beside offered Behind while
    /// another is behind: the other would no longer be shown (record 0084).
    @Test func aLaidOutSlidesPictureKeepsTheOtherShown() {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "t", kind: .title, text: "Heading"),
            .init(id: "side", kind: .image, assetPath: "Assets/s.jpg", altText: "S"),
            .init(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
        ])
        #expect(!Choices.offers(for: "behind", on: slide).offers(.beside))
        #expect(!Choices.offers(for: "side", on: slide).offers(.behind))
        #expect(Choices.offers(for: "side", on: slide).offers(.video))
        // Alone, each may go either way.
        var alone = slide
        alone.blocks.removeAll { $0.id == "side" }
        #expect(Choices.offers(for: "behind", on: alone).offers(.beside))
    }

    // MARK: - Asked in one place

    /// Only the choices' file reads what core says of a picture beside the
    /// words; every other Studio file asks it.
    @Test func onlyTheChoicesFileReadsWhatAFrameHolds() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { file in
                file.pathExtension == "swift"
                    && ["SlideStudio", "PresentationStudio"].contains { file.lastPathComponent.contains($0) }
            }
        #expect(files.contains { $0.lastPathComponent == "SlideStudioPictureChoices.swift" })
        #expect(files.contains { $0.lastPathComponent == "SlideStudioView.swift" })
        var named: [String] = []
        for file in files where file.lastPathComponent != "SlideStudioPictureChoices.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in ["heldPicture", "refusals", "drawsPictureBeside"] where text.contains(name) {
                named.append("\(file.lastPathComponent): \(name)")
            }
        }
        #expect(named.isEmpty, "\(named)")
    }
}
