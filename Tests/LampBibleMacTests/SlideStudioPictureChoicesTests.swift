import Foundation
import LampCore
import LampPresentationUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Slide Studio offers a picture only the choices that keep what the slide
/// draws (record 0084), and says what isn't drawn in core's words.
/// On the main actor, as Studio asks: Add Chart and the Frame menu measure a
/// caption's line with AppKit's fonts (`LampHeldChartCaption`), and a first
/// font set up off it beside a render on it deadlocked a run.
@MainActor
struct SlideStudioPictureChoicesTests {
    typealias Choices = SlideStudioPictureChoices

    private static let words = LampPresentationBlock(id: "words", kind: .body, text: "Words", frame: "f")
    /// Tall enough for a chart, as Add Chart and the Frame menu ask
    /// (`givesAChartItsRoom`), over a picture's plate too.
    private static let frames = LampPresentationComposition(frames: [
        .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.7),
        .init(name: "picture", x: 0.55, y: 0.1, width: 0.4, height: 0.7),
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

    /// Whether a chart in frame `name` of `edited` has a layout's room, as
    /// core's two questions put it: the frame's size, then, where the
    /// chart's caption stands under it there, the room past one line of it.
    private static func chartRoomy(_ name: String?, on edited: LampPresentationSlide, ratio: LampPresentationAspectRatio) -> Bool {
        guard let name, let frame = edited.composition?.drawnFrames.first(where: { $0.trimmedName == name }) else { return true }
        guard frame.givesAChartItsRoom(overAPicture: edited.pictureBehind != nil, aspectRatio: ratio) else { return false }
        guard let plan = edited.composedPlan, let placed = plan.frames.first(where: { $0.id == name }),
              placed.picture?.kind == .chart, let caption = plan.pictureCaption,
              placed.blocks.contains(where: { $0.id == caption.id }) else { return true }
        return LampHeldChartCaption.leavesTheChartItsRoom(
            placed, caption: caption, theme: edited.drawnTheme(over: .lampDark), aspectRatio: ratio
        )
    }

    /// Whether frame `name` of `edited` is big enough for a chart by its
    /// size alone, so a room it lacks is its caption's.
    private static func frameRoomy(_ name: String, on edited: LampPresentationSlide) -> Bool {
        edited.composition?.drawnFrames.first { $0.trimmedName == name }?
            .givesAChartItsRoom(overAPicture: edited.pictureBehind != nil, aspectRatio: .widescreen) ?? true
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
            // The credits read from the one plan are what each picture's
            // own question answers (Codex, round 2 on 0094).
            var asked: [String: String] = [:]
            for block in slide.blocks where block.kind == .image || block.kind == .chart {
                if let caption = slide.credit(of: block.id) { asked[caption.id] = block.id }
            }
            let reading = Choices.Reading(slide)
            #expect(reading.credits.mapValues(\.id) == asked, "\(slide)")
            // And where each block stands, from one pass over the frames
            // (Codex, round 3 on 0094).
            if let composed = slide.composedPlan {
                #expect(slide.blocks.allSatisfy { reading.home(of: $0.id) == composed.home(of: $0.id) }, "\(slide)")
            }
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
                    // Nor moves the slide's words or a credit (Codex, round
                    // 1 on 0094).
                    #expect(current || Choices.displaced(from: slide, to: edited).isEmpty, "\(choice) on \(block.id)")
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

    /// A chart a frame holds (record 0094) is lost as a held picture is:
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
    /// it was prepared is attached in place, held and playing, since a
    /// frame holds a moving picture as it holds a still one (core record
    /// 0069, amended; until then it was dropped, Codex round 3 on 0080).
    @Test func anImportFinishingOntoABlockNowHeldIsAttachedThere() throws {
        // Chosen while the picture was behind the slide...
        var chosen = Self.held()
        chosen.blocks[1].placement = .background
        #expect(Choices.offers(for: "held", on: chosen).offers(.video))
        // ...and finished after it was put beside the words, and held.
        let now = Self.held()
        var finished = now.blocks[1]
        finished.video = "Assets/m.mp4"
        guard case .inPlace(let attached) = Choices.attaching(finished, to: now) else {
            Issue.record("The import was not attached to the held picture")
            return
        }
        #expect(attached.composedPlan?.heldPicture?.id == "held")
        let played = attached.playback(locate: { URL(fileURLWithPath: "/deck/\($0.assetPath ?? "")") }, exists: { _ in true })
        #expect(played.loop?.blockID == "held")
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
            // Refused for its frame, not for its video, which a frame holds
            // (core record 0069, amended).
            (.undrawnFrame("elsewhere"), slide({ var m = moving; m.frame = "elsewhere"; return m }())),
            // A chart is refused as a picture is (record 0094).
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

    /// A held still is offered a video and a clip of its own, where the
    /// slide each makes still draws everything and holds the picture, which
    /// then plays in its frame (core record 0069, amended); behind the
    /// slide it can go, and come back.
    @Test func aHeldStillIsOfferedAMovieAndGoesBehindAndBack() throws {
        var slide = Self.held([.init(id: "cap", kind: .caption, text: "Photo: someone")])
        let offers = Choices.offers(for: "held", on: slide)
        #expect(offers.offers(.video) && offers.offers(.clip), "\(offers)")
        for choice in [Choices.Choice.video, .clip] {
            let edited = Self.choosing(choice, on: "held", in: slide)
            #expect(edited.composedPlan?.heldPicture?.id == "held", "\(choice)")
            #expect(edited.composedPlan?.pictureCaption?.id == "cap", "\(choice)")
            let played = edited.playback(locate: { URL(fileURLWithPath: "/deck/\($0.assetPath ?? "")") }, exists: { _ in true })
            #expect((choice == .clip ? played.clip?.blockID : played.loop?.blockID) == "held", "\(choice)")
        }
        // Where the movie wouldn't play, as beside a picture behind that
        // plays one, it is still offered: the slide loses nothing it draws,
        // and the validator says the held one is shown still.
        let behind = Self.held([.init(id: "bg", kind: .image, assetPath: "Assets/b.jpg", altText: "B",
                                      placement: .background, video: "Assets/b.mp4")])
        #expect(Choices.offers(for: "held", on: behind).offers(.video))
        #expect(offers.offers(.beside) && offers.offers(.behind))
        slide.blocks[1].placement = .background
        #expect(Choices.offers(for: "held", on: slide).offers(.beside))
        slide.blocks[1].placement = nil
        #expect(slide.composedPlan?.frames.contains { $0.picture?.id == "held" } == true)
    }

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

    // MARK: - Add Chart (record 0094)

    /// Over generated slides, laid out and arranged: where Add Chart is
    /// offered, the slide it makes draws the new chart and loses nothing it
    /// drew; where it is withheld, no frame and no frame at all would, and
    /// the reason is said.
    @Test func anOfferedAddChartDrawsTheChartAndLosesNothing() {
        var state: UInt64 = 0xc4a7
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let layouts: [LampPresentationSlideLayout] = [.titleAndBody, .title, .blank, .image, .twoColumn, .scripture]
        let frameNames: [String?] = [nil, "picture", "f", "nowhere"]
        var offered = 0
        var withheld = 0
        var framed = 0
        var crowded = 0
        for _ in 0..<3_000 {
            var blocks: [LampPresentationBlock] = [
                .init(id: "t", kind: .title, text: "Heading", frame: "f"),
                .init(id: "b", kind: .body, text: "Words", frame: next(5) == 0 ? "picture" : nil),
            ]
            for index in 0..<next(3) {
                blocks.insert(.init(
                    id: "p\(index)", kind: .image, assetPath: "Assets/\(index).jpg", altText: "P",
                    placement: next(2) == 0 ? nil : .background, video: next(4) == 0 ? "Assets/\(index).mp4" : nil,
                    frame: frameNames[next(frameNames.count)]
                ), at: next(blocks.count + 1))
            }
            if next(4) == 0 { blocks.append(.init(id: "chart", kind: .chart, frame: frameNames[next(frameNames.count)])) }
            if next(2) == 0 { blocks.append(.init(id: "cap", kind: .caption, text: "Photo")) }
            let slide = LampPresentationSlide(
                layout: layouts[next(layouts.count)], blocks: blocks,
                composition: next(4) == 0 ? nil : .init(frames: [
                    .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5, rule: next(3) == 0 ? .init(weight: 16) : nil),
                    // Tall enough for a chart, or not (Codex, round 1 on
                    // step 4).
                    .init(name: "picture", x: next(3) == 0 ? 0.4 : 0.55, y: 0.1, width: [0.4, 0.395][next(2)],
                          height: next(3) == 0 ? 0.5 : 0.7, backing: next(3) == 0 ? .init(form: "plate") : nil),
                    // Under "f", clear of the tall picture frame.
                    .init(name: "spare", x: 0.05, y: 0.65, width: 0.4, height: 0.3),
                ])
            )
            let ratio: LampPresentationAspectRatio = next(2) == 0 ? .widescreen : .standard
            /// Core's own room for a chart in `frame` of `edited`.
            func room(_ frame: String?, on edited: LampPresentationSlide) -> Bool {
                Self.chartRoomy(frame, on: edited, ratio: ratio)
            }
            let chart = LampPresentationBlock(id: "new", kind: .chart)
            if let added = Choices.addingChart(chart, to: slide, aspectRatio: ratio, theme: .lampDark) {
                offered += 1
                let new = added.blocks.first { $0.id == "new" }
                #expect(new.map(added.draws) == true, "\(slide)")
                #expect(Choices.lost(from: slide, to: added).isEmpty, "\(slide)")
                #expect(Choices.displaced(from: slide, to: added).isEmpty, "\(slide)")
                #expect(added.blocks.dropLast() == slide.blocks[...], "only the chart is added")
                #expect(room(new?.frame, on: added), "a frame too small: \(slide)")
                #expect(Choices.chartWithheld(on: slide, aspectRatio: ratio, theme: .lampDark) == nil)
                if new?.frame != nil { framed += 1 }
            } else {
                withheld += 1
                for frame in [nil] + (slide.composedPlan?.frames.map(\.id) ?? []) {
                    var probe = slide
                    var added = chart
                    added.frame = frame
                    probe.blocks.append(added)
                    #expect(!probe.draws(added) || !Choices.lost(from: slide, to: probe).isEmpty
                        || !Choices.displaced(from: slide, to: probe).isEmpty || !room(frame, on: probe))
                }
                let reason = Choices.chartWithheld(on: slide, aspectRatio: ratio, theme: .lampDark)
                #expect(reason?.isEmpty == false, "\(slide)")
                if reason?.contains("smaller than the room a layout gives a chart") == true { crowded += 1 }
            }
        }
        #expect(offered > 100 && withheld > 100 && framed > 50 && crowded > 20, "\(offered) \(withheld) \(framed) \(crowded)")
    }

    /// On an arranged slide Add Chart puts the chart in the first frame
    /// that holds it, held there; laid out, beside the words where the
    /// layout has room; and it is withheld, with why, where the place is
    /// taken or the layout has none.
    @Test func addChartPlacesTheChartWhereTheSlideDrawsIt() throws {
        let chart = LampPresentationBlock(id: "new", kind: .chart)
        // The first frame holds words, so the second takes it.
        let arranged = LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words], composition: Self.frames)
        let added = try #require(Choices.addingChart(chart, to: arranged, aspectRatio: .widescreen, theme: .lampDark))
        #expect(added.blocks.last?.frame == "picture" && added.composedPlan?.heldPicture?.id == "new")
        // Laid out, unframed, beside the words.
        let laidOut = LampPresentationSlide(layout: .titleAndBody, blocks: [.init(kind: .body, text: "Words")])
        let beside = try #require(Choices.addingChart(chart, to: laidOut, aspectRatio: .widescreen, theme: .lampDark))
        #expect(beside.blocks.last?.frame == nil && beside.pictureBeside?.id == "new")
        // A picture already beside the words, laid out or held.
        var taken = laidOut
        taken.blocks.append(.init(kind: .image, assetPath: "Assets/s.jpg", altText: "S"))
        #expect(Choices.addingChart(chart, to: taken, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: taken, aspectRatio: .widescreen, theme: .lampDark)
            == "This slide already shows a picture or chart beside its words, so this chart is not shown.")
        #expect(Choices.addingChart(chart, to: Self.held(), aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: Self.held(), aspectRatio: .widescreen, theme: .lampDark)?.contains("This chart is not drawn") == true)
        // A layout with no place for one.
        var title = laidOut
        title.layout = .title
        #expect(Choices.chartWithheld(on: title, aspectRatio: .widescreen, theme: .lampDark) == "A \(LampPresentationSlideLayout.title.displayName) slide shows no chart, so this one is not shown.")
    }

    // MARK: - Add Chart reads each probe once (Codex, on 0094)

    /// Add Chart's search as it was first written, asked twice over, to
    /// hold the single search to the same answers.
    private static func probes(_ chart: LampPresentationBlock, on slide: LampPresentationSlide)
        -> [(slide: LampPresentationSlide, chart: LampPresentationBlock)] {
        ([nil] + (slide.composedPlan?.frames.map(\.id) ?? [])).map { frame in
            var added = chart
            added.frame = frame
            var edited = slide
            edited.blocks.append(added)
            return (edited, added)
        }
    }

    /// The old first step, with the room a frame gives a chart (core's two
    /// questions, `chartRoomy`), as the one search asks it.
    private static func referenceAdding(_ chart: LampPresentationBlock, to slide: LampPresentationSlide)
        -> LampPresentationSlide? {
        probes(chart, on: slide).first { probe in
            probe.slide.draws(probe.chart) && Choices.lost(from: slide, to: probe.slide).isEmpty
                && Choices.displaced(from: slide, to: probe.slide).isEmpty
                && chartRoomy(probe.chart.frame, on: probe.slide, ratio: .widescreen)
        }?.slide
    }

    /// The old second step: a fault of a frame big enough for a chart
    /// first, then a frame whose only fault is its room, then one too small
    /// by its size that would also hide or move something, then the reason
    /// for the chart added naming no frame (Codex, round 4 on step 4).
    private static func referenceWithheld(on slide: LampPresentationSlide) -> String? {
        let chart = LampPresentationBlock(kind: .chart)
        guard referenceAdding(chart, to: slide) == nil else { return nil }
        let doing = "Adding a chart here"
        var crowded: String?
        var crowdedAndFaulty: String?
        for probe in probes(chart, on: slide) where probe.slide.draws(probe.chart) {
            let short = probe.chart.frame.flatMap { name in
                chartRoomy(name, on: probe.slide, ratio: .widescreen)
                    ? nil : Choices.roomSentence(frame: name, withCaption: frameRoomy(name, on: probe.slide))
            }
            let small = probe.chart.frame.map { !frameRoomy($0, on: probe.slide) } ?? false
            if small, !Choices.lost(from: slide, to: probe.slide).isEmpty
                || !Choices.displaced(from: slide, to: probe.slide).isEmpty {
                crowdedAndFaulty = crowdedAndFaulty ?? short
                continue
            }
            if let hidden = Choices.lost(from: slide, to: probe.slide).first?.block {
                let named = (hidden.kind == .chart ? hidden.text : hidden.altText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return "\(doing) would hide this slide's \(hidden.kind == .chart ? "chart" : "picture")"
                    + "\(named.isEmpty ? "" : " (“\(named)”)"); move or remove that one first."
            }
            if let moved = Choices.displaced(from: slide, to: probe.slide).first {
                return Choices.sentence(for: moved, doing: doing)
            }
            if crowded == nil { crowded = short }
        }
        if let crowded { return crowded }
        if let crowdedAndFaulty { return crowdedAndFaulty }
        var probe = slide
        probe.blocks.append(chart)
        guard !probe.draws(chart) else { return "This slide can't show a chart." }
        if let composed = probe.composedPlan { return composed.undrawnMessage(for: chart) }
        return probe.drawsPictureBeside
            ? "This slide already shows a picture or chart beside its words, so this chart is not shown."
            : "A \(probe.layout.displayName) slide shows no chart, so this one is not shown."
    }

    /// Over generated slides, some with many frames: the one search makes
    /// the slide the two did, and says the same where it is withheld.
    @Test func addChartsOneSearchAnswersAsTheTwoDid() {
        var state: UInt64 = 0x0ce5
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let layouts: [LampPresentationSlideLayout] = [.titleAndBody, .title, .blank, .image, .twoColumn, .scripture]
        let frameNames: [String?] = [nil, "picture", "f", "s1", "nowhere"]
        var offered = 0
        var withheld = 0
        var framed = 0
        var crowded = 0
        for _ in 0..<1_600 {
            var blocks: [LampPresentationBlock] = [
                .init(id: "t", kind: .title, text: "Heading", frame: "f"),
                .init(id: "b", kind: .body, text: "Words", frame: next(5) == 0 ? "picture" : nil),
            ]
            for index in 0..<next(3) {
                blocks.insert(.init(
                    id: "p\(index)", kind: next(4) == 0 ? .chart : .image, assetPath: "Assets/\(index).jpg", altText: "P",
                    placement: next(2) == 0 ? nil : .background, video: next(4) == 0 ? "Assets/\(index).mp4" : nil,
                    frame: frameNames[next(frameNames.count)]
                ), at: next(blocks.count + 1))
            }
            if next(2) == 0 { blocks.append(.init(id: "cap", kind: .caption, text: "Photo")) }
            var frames: [LampPresentationFrame] = [
                .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5, rule: next(3) == 0 ? .init(weight: 16) : nil),
                // Tall enough for a chart, or not, so both a frame found and
                // one passed over as too small are compared.
                .init(name: "picture", x: next(2) == 0 ? 0.55 : 0.4, y: 0.1, width: 0.4, height: next(2) == 0 ? 0.5 : 0.75),
            ]
            for index in 0..<next(6) {
                frames.append(.init(name: "s\(index)", x: 0.05 + 0.15 * Double(index), y: 0.7, width: 0.12, height: 0.2))
            }
            let slide = LampPresentationSlide(
                layout: layouts[next(layouts.count)], blocks: blocks,
                composition: next(4) == 0 ? nil : .init(frames: frames)
            )
            let chart = LampPresentationBlock(id: "new", kind: .chart)
            let added = Choices.addingChart(chart, to: slide, aspectRatio: .widescreen, theme: .lampDark)
            #expect(added == Self.referenceAdding(chart, to: slide), "\(slide)")
            let reason = Choices.chartWithheld(on: slide, aspectRatio: .widescreen, theme: .lampDark)
            #expect(reason == Self.referenceWithheld(on: slide), "\(slide)")
            if added == nil { withheld += 1 } else { offered += 1 }
            if added?.blocks.last?.frame != nil { framed += 1 }
            if reason?.contains("smaller than the room a layout gives a chart") == true { crowded += 1 }
        }
        #expect(offered > 100 && withheld > 100 && framed > 20 && crowded > 20, "\(offered) \(withheld) \(framed) \(crowded)")
    }

    /// Where the layout's place beside the words is taken, no frame can
    /// hold a chart, so Add Chart reads the slide and the chart added naming
    /// no frame, and no frame's slide; where it must look frame by frame,
    /// it reads each once, and its reason from what it read.
    @Test func addChartReadsEachProbesPlanOnce() throws {
        let spares: [LampPresentationFrame] = (0..<40).map { index in
            .init(name: "s\(index)", x: 0.01 + 0.024 * Double(index), y: 0.7, width: 0.02, height: 0.2)
        }
        // A picture held beside the words.
        var taken = Self.held()
        taken.composition?.frames += spares
        #expect(taken.composedPlan?.frames.count == 42)
        let count = Choices.PlanCount()
        let reason = Choices.$plansRead.withValue(count) { Choices.chartWithheld(on: taken, aspectRatio: .widescreen, theme: .lampDark) }
        #expect(reason == Self.referenceWithheld(on: taken))
        #expect(reason?.contains("This chart is not drawn") == true, "\(reason ?? "")")
        #expect(count.count == 2, "plans read: \(count.count)")

        // The place free, and no frame holding it: words in the first,
        // and every other frame over it.
        let overlapping: [LampPresentationFrame] = (0..<40).map { index in
            .init(name: "o\(index)", x: 0.06 + 0.001 * Double(index), y: 0.12, width: 0.3, height: 0.3)
        }
        let crowded = LampPresentationSlide(
            layout: .titleAndBody, blocks: [Self.words],
            composition: .init(frames: [.init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5)] + overlapping)
        )
        let drawn = try #require(crowded.composedPlan?.frames.count)
        #expect(drawn == 41)
        let searched = Choices.PlanCount()
        let withheld = Choices.$plansRead.withValue(searched) { Choices.chartWithheld(on: crowded, aspectRatio: .widescreen, theme: .lampDark) }
        #expect(withheld != nil && withheld == Self.referenceWithheld(on: crowded))
        // The slide, the chart unframed, and the chart in each frame.
        #expect(searched.count == 1 + 1 + drawn, "plans read: \(searched.count)")
    }

    /// The inspector asks a reason of every block it shows: words are
    /// answered without reading the slide's plan, a picture from one
    /// reading (Codex, round 1 on the Studio fixes).
    @Test func aReasonForWordsReadsNoPlan() {
        let slide = Self.held([.init(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background)])
        let words = Choices.PlanCount()
        let none = Choices.$plansRead.withValue(words) { Choices.reason(for: "words", on: slide) }
        #expect(none == nil && words.count == 0, "plans read: \(words.count)")
        let picture = Choices.PlanCount()
        _ = Choices.$plansRead.withValue(picture) { Choices.reason(for: "held", on: slide) }
        #expect(picture.count == 1, "plans read: \(picture.count)")
    }

    // MARK: - Words stay where they stand (Codex, round 1 on 0094)

    /// Add Chart doesn't take the frame unframed words fell into: their
    /// first frame would hold the chart, and push them into the next; the
    /// next, empty, takes it.
    @Test func addChartLeavesFallenWordsInTheirFrame() throws {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "lead", kind: .body, text: "Opening words that name no frame"),
            .init(id: "t", kind: .title, text: "Heading", frame: "c"),
        ], composition: .init(frames: [
            .init(name: "a", x: 0.05, y: 0.02, width: 0.4, height: 0.66),
            .init(name: "b", x: 0.5, y: 0.02, width: 0.45, height: 0.66),
            .init(name: "c", x: 0.05, y: 0.7, width: 0.9, height: 0.25),
        ]))
        #expect(slide.composedPlan?.home(of: "lead") == .frame("a"))
        // Held in the first, it would push them on.
        var first = slide
        first.blocks.append(.init(kind: .chart, frame: "a"))
        #expect(first.composedPlan?.heldPicture != nil && first.composedPlan?.home(of: "lead") == .frame("b"))
        let moved = try #require(Choices.displaced(from: slide, to: first).first)
        #expect(Choices.sentence(for: moved, doing: "Adding a chart here")
            == "Adding a chart here would move this slide's words (“Opening words that name no frame”) to another frame; "
                + "name their frame first.")
        let added = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: slide, aspectRatio: .widescreen, theme: .lampDark))
        #expect(added.blocks.last?.frame == "b" && added.composedPlan?.home(of: "lead") == .frame("a"))
        // With no other frame to take it, it is withheld, saying so.
        var crowded = slide
        crowded.composition?.frames.remove(at: 1)
        #expect(Choices.addingChart(.init(kind: .chart), to: crowded, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: crowded, aspectRatio: .widescreen, theme: .lampDark)?.contains("would move this slide's words") == true)
    }

    /// Add Chart doesn't make a photo's credit the chart's caption, laid
    /// out or arranged.
    @Test func addChartKeepsThePhotosCreditWithThePhoto() throws {
        let photo = LampPresentationBlock(id: "photo", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background)
        let credit = LampPresentationBlock(id: "credit", kind: .caption, text: "Photo: someone")
        let laidOut = LampPresentationSlide(layout: .titleAndBody, blocks: [photo, .init(kind: .body, text: "Words"), credit])
        #expect(laidOut.credit(of: "photo")?.id == "credit")
        #expect(Choices.addingChart(.init(kind: .chart), to: laidOut, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: laidOut, aspectRatio: .widescreen, theme: .lampDark)
            == "Adding a chart here would put the picture's credit (“Photo: someone”) under the chart; give the chart a "
                + "slide of its own.")
        let arranged = LampPresentationSlide(
            layout: .titleAndBody, blocks: [photo, Self.words, credit], composition: Self.frames
        )
        #expect(arranged.composedPlan?.credit?.id == "credit")
        #expect(Choices.addingChart(.init(kind: .chart), to: arranged, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: arranged, aspectRatio: .widescreen, theme: .lampDark)?.contains("under the chart") == true)
        // A caption no picture draws may become the new chart's.
        let uncredited = LampPresentationSlide(layout: .titleAndBody, blocks: [.init(kind: .body, text: "Words"), credit])
        #expect(!uncredited.draws(credit))
        let charted = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: uncredited, aspectRatio: .widescreen, theme: .lampDark))
        #expect(charted.credit(of: "new")?.id == "credit")
    }

    /// A caption the author wrote before the chart, on a blank slide with
    /// no picture, credits nothing the slide draws, so Add Chart may make
    /// it the chart's (Codex, round 2 on 0094): the layout takes it as its
    /// caption, but nothing draws it without a picture or chart beside.
    @Test func addChartTakesACaptionWrittenBeforeIt() throws {
        let caption = LampPresentationBlock(id: "cap", kind: .caption, text: "Counted in the BSB")
        let blank = LampPresentationSlide(layout: .blank, blocks: [.init(kind: .body, text: "Words"), caption])
        #expect(blank.plan.caption?.id == "cap" && blank.plan.image == nil && blank.plan.background == nil)
        let added = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: blank, aspectRatio: .widescreen, theme: .lampDark))
        #expect(added.credit(of: "new")?.id == "cap")
        #expect(Choices.chartWithheld(on: blank, aspectRatio: .widescreen, theme: .lampDark) == nil)
    }

    /// An image slide with no picture draws its caption under the
    /// placeholder, so Add Chart there would make words already shown the
    /// chart's caption (Codex, round 7 on 0094): withheld, as the plan
    /// says, not as a blank slide's caption drawn nowhere is.
    @Test func addChartLeavesAnImageSlidesShownCaption() throws {
        let caption = LampPresentationBlock(id: "cap", kind: .caption, text: "Awaiting photo")
        let image = LampPresentationSlide(layout: .image, blocks: [.init(kind: .title, text: "Heading"), caption])
        #expect(image.plan.caption?.id == "cap" && image.plan.image == nil && !image.plan.captionUndrawn)
        #expect(Choices.addingChart(.init(id: "new", kind: .chart), to: image, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: image, aspectRatio: .widescreen, theme: .lampDark)
            == "Adding a chart here would make this slide's caption (“Awaiting photo”) the chart's, arriving with it "
                + "rather than as words of its own; give the chart a slide of its own.")
    }

    // MARK: - A new picture beside a held chart (Codex, round 3 on 0094)

    /// Add Content's Picture on an arranged slide whose chart a frame holds:
    /// the chart can't be taken, so the picture goes behind the slide,
    /// taking the still there; where the picture behind plays a video, it
    /// is withheld, with what is said of a picture the slide doesn't draw.
    /// A movie takes the still behind, and drawn, plays.
    @Test func aNewPictureBesideAHeldChartGoesBehindOrIsWithheld() throws {
        let still = LampPresentationBlock(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background)
        let chart = LampPresentationBlock(id: "chart", kind: .chart, frame: "picture")
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [still, Self.words, chart], composition: Self.frames)
        #expect(slide.composedPlan?.heldPicture?.id == "chart")
        let picture = LampPresentationBlock(kind: .image)
        let placement = SlideStudioView.placement(for: picture, on: slide)
        #expect(placement == .background)
        var placed = picture
        placed.placement = placement
        #expect(SlideStudioView.stillTaking(placed, on: slide) == "behind")
        #expect(SlideStudioView.pictureWithheld(on: slide) == nil)
        // A looping picture behind is no still to take: withheld.
        var looping = slide
        looping.blocks[0].video = "Assets/b.mp4"
        let withheld = try #require(SlideStudioView.pictureWithheld(on: looping))
        #expect(withheld.contains("this image is not drawn"), "\(withheld)")
        // With no picture behind, behind is free.
        var bare = slide
        bare.blocks.removeFirst()
        #expect(SlideStudioView.placement(for: picture, on: bare) == .background && SlideStudioView.pictureWithheld(on: bare) == nil)
        // A movie goes in the still's place behind, drawn and played.
        let movie = LampPresentationBlock(kind: .image, assetPath: "Assets/m.jpg", altText: "M", video: "Assets/m.mp4")
        let moved = SlideStudioView.placing(
            movie, on: slide, locate: { URL(fileURLWithPath: "/deck/\($0.assetPath ?? "")") }, exists: { _ in true }
        )
        #expect(moved.replaced == "behind" && moved.slide.composedPlan?.heldPicture?.id == "chart")
        #expect(moved.slide.blocks.first { $0.id == moved.pictureID }.map(moved.slide.draws) == true)
    }

    /// On a stepwise arranged slide, a caption drawn as words of its own,
    /// arriving on its click, isn't made the new chart's caption, which
    /// would bring it with the chart from the start (Codex, round 6 on
    /// 0094): Add Chart is withheld, saying so.
    @Test func addChartKeepsADrawnCaptionsStep() throws {
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            Self.words,
            .init(id: "cap", kind: .caption, text: "A note of its own", frame: "f"),
        ], composition: Self.frames)
        slide.reveal = .stepwise
        #expect(slide.revealPlan.units.contains { $0.contains(.block("cap")) })
        // Added, the chart would take it as its caption, in its frame still.
        var probe = slide
        probe.blocks.append(.init(id: "new", kind: .chart, frame: "picture"))
        #expect(probe.composedPlan?.pictureCaption?.id == "cap" && probe.composedPlan?.home(of: "cap") == .frame("f"))
        #expect(!probe.revealPlan.units.contains { $0.contains(.block("cap")) })
        let moved = try #require(Choices.displaced(from: slide, to: probe).first)
        #expect(moved.block.id == "cap" && moved.becomesCaption && moved.willCredit?.id == "new")
        #expect(Choices.addingChart(.init(kind: .chart), to: slide, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: slide, aspectRatio: .widescreen, theme: .lampDark)
            == "Adding a chart here would make this slide's caption (“A note of its own”) the chart's, arriving with "
                + "it rather than as words of its own; give the chart a slide of its own.")
    }

    /// A picture's choice is held to the same (0084): a second picture
    /// behind the slide isn't offered Beside where the first's credit
    /// would become its caption.
    @Test func aPictureChoiceKeepsTheOtherPicturesCredit() throws {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "photo", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
            .init(id: "second", kind: .image, assetPath: "Assets/c.jpg", altText: "C", placement: .background),
            .init(kind: .body, text: "Words"),
            .init(id: "credit", kind: .caption, text: "Photo: someone"),
        ])
        #expect(slide.credit(of: "photo")?.id == "credit")
        let edited = Self.choosing(.beside, on: "second", in: slide)
        #expect(Choices.lost(from: slide, to: edited).isEmpty && edited.credit(of: "second")?.id == "credit")
        #expect(Choices.offers(for: "second", on: slide).reason(.beside)
            == "Putting it beside the text would put the picture's credit (“Photo: someone”) under another picture; "
                + "move one of them to another slide.")
        // A caption following its own picture stands where it did.
        let own = Self.choosing(.beside, on: "photo", in: slide)
        #expect(own.credit(of: "photo")?.id == "credit" && Choices.displaced(from: slide, to: own).isEmpty)
    }

    /// Add Chart passes over an empty frame too small for a chart where a
    /// larger one holds it, as the Frame menu withholds it, and where every
    /// frame that would draw it is too small, is withheld saying so (Codex,
    /// round 1 on step 4).
    @Test func addChartPassesOverAFrameTooSmallForIt() throws {
        let small = LampPresentationFrame(name: "small", x: 0.02, y: 0.5, width: 0.25, height: 0.3)
        let large = LampPresentationFrame(name: "large", x: 0.3, y: 0.1, width: 0.65, height: 0.8)
        func slide(_ frames: [LampPresentationFrame]) -> LampPresentationSlide {
            LampPresentationSlide(layout: .titleAndBody, blocks: [
                .init(id: "t", kind: .title, text: "Heading", frame: "words"),
            ], composition: .init(frames: [.init(name: "words", x: 0.02, y: 0.02, width: 0.25, height: 0.4)] + frames))
        }
        // The small frame is listed first, and would hold the chart.
        let both = slide([small, large])
        let wide = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: both, aspectRatio: .widescreen, theme: .lampDark))
        #expect(wide.blocks.last?.frame == "large" && wide.composedPlan?.home(of: "new") == .frame("large"))
        var inSmall = both
        inSmall.blocks.append(.init(id: "new", kind: .chart, frame: "small"))
        #expect(inSmall.composedPlan?.home(of: "new") == .frame("small"), "only the room is short there")
        // With only the small one, withheld, with the Frame menu's sentence.
        let onlySmall = slide([small])
        #expect(Choices.addingChart(.init(kind: .chart), to: onlySmall, aspectRatio: .widescreen, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: onlySmall, aspectRatio: .widescreen, theme: .lampDark) == Choices.roomSentence(frame: "small"))
        #expect(Choices.roomSentence(frame: "small") == "Frame “small” is smaller than the room a layout gives a chart, "
            + "inside its padding (0.36 of the slide across and 0.64 down); make it larger to hold one.")
        // On a plate, wide enough across 1,600 units but not 1,200: the
        // deck's ratio decides.
        let plated = slide([LampPresentationFrame(name: "plated", x: 0.55, y: 0.1, width: 0.395, height: 0.8,
                                                  backing: .init(form: "plate"))])
        #expect(Choices.addingChart(.init(kind: .chart), to: plated, aspectRatio: .widescreen, theme: .lampDark)?.blocks.last?.frame == "plated")
        #expect(Choices.addingChart(.init(kind: .chart), to: plated, aspectRatio: .standard, theme: .lampDark) == nil)
        #expect(Choices.chartWithheld(on: plated, aspectRatio: .standard, theme: .lampDark) == Choices.roomSentence(frame: "plated"))
    }

    /// The probe Add Chart's reason is asked of is a new chart, whatever
    /// ids the slide's blocks have (Codex, round 1 on 0094).
    @Test func addChartsProbeSharesNoBlocksID() {
        let slide = LampPresentationSlide(layout: .title, blocks: [
            .init(id: "studio-probe-chart", kind: .title, text: "Heading"),
        ])
        #expect(Choices.chartWithheld(on: slide, aspectRatio: .widescreen, theme: .lampDark)
            == "A \(LampPresentationSlideLayout.title.displayName) slide shows no chart, so this one is not shown.")
    }

    // MARK: - The Frame menu beside the words (item 8, step 4)

    /// `slide` with `holding` made on `blockID`, as the Frame menu makes it.
    private static func holding(_ holding: Choices.Holding, on blockID: String, in slide: LampPresentationSlide)
        -> LampPresentationSlide {
        var edited = slide
        guard let index = edited.blocks.firstIndex(where: { $0.id == blockID }) else { return edited }
        edited.blocks[index] = Choices.holding(edited.blocks[index], holding)
        return edited
    }

    /// Over generated slides, laid out and arranged, at both ratios: only
    /// the picture or chart an arranged slide's layout draws beside the
    /// words has a Frame menu; every frame it offers makes a slide that
    /// draws the block, loses nothing it drew and keeps its words where they
    /// stand, and gives a chart the room a layout does; no frame is offered
    /// only where it loses nothing; and nothing is withheld that would keep
    /// all of that, each withheld choice saying why.
    @Test func everyOfferedFrameDrawsTheBlockAndLosesNothing() {
        var state: UInt64 = 0xf4a3
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let layouts: [LampPresentationSlideLayout] = [.titleAndBody, .title, .blank, .image, .twoColumn, .scripture]
        let frameNames: [String?] = [nil, "picture", "f", "spare", "nowhere"]
        var menus = 0
        var movedInto = 0
        var unframedOffered = 0
        var withheld = 0
        var chartsHeld = 0
        var chartsCrowded = 0
        var staleCleared = 0
        for _ in 0..<1_500 {
            let ratio: LampPresentationAspectRatio = next(2) == 0 ? .widescreen : .standard
            var blocks: [LampPresentationBlock] = [
                .init(id: "t", kind: .title, text: "Heading", frame: "f"),
                .init(id: "b", kind: .body, text: "Words", frame: [nil, nil, "spare", "picture"][next(4)]),
            ]
            for index in 0..<next(3) {
                blocks.insert(.init(
                    id: "p\(index)", kind: .image, assetPath: "Assets/\(index).jpg", altText: "P",
                    placement: next(3) == 0 ? .background : nil, video: next(4) == 0 ? "Assets/\(index).mp4" : nil,
                    frame: frameNames[next(frameNames.count)]
                ), at: next(blocks.count + 1))
            }
            if next(3) == 0 {
                blocks.insert(.init(id: "chart", kind: .chart, frame: frameNames[next(frameNames.count)]), at: next(blocks.count + 1))
            }
            if next(2) == 0 { blocks.append(.init(id: "cap", kind: .caption, text: "Photo", frame: next(3) == 0 ? "spare" : nil)) }
            let slide = LampPresentationSlide(
                layout: layouts[next(layouts.count)], blocks: blocks,
                composition: next(5) == 0 ? nil : .init(frames: [
                    .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.5, rule: next(3) == 0 ? .init(weight: 16) : nil),
                    // Tall enough for a chart, or not; wide enough at both
                    // ratios, at one, or only without a ruled plate.
                    .init(name: "picture", x: next(3) == 0 ? 0.4 : 0.55, y: 0.1,
                          width: [0.4, 0.395, 0.42][next(3)], height: next(2) == 0 ? 0.5 : 0.75,
                          rule: next(4) == 0 ? .init() : nil),
                    // Under "f", or overlapping it.
                    .init(name: "spare", x: 0.05, y: next(3) == 0 ? 0.55 : 0.65, width: 0.4, height: 0.3,
                          rule: next(3) == 0 ? .init() : nil),
                ])
            )
            let beside = slide.composedPlan == nil ? nil : slide.plan.image?.id
            for block in slide.blocks {
                let offers = Choices.frameOffers(for: block.id, on: slide, aspectRatio: ratio, theme: .lampDark)
                // A frame holds only the layout's picture or chart beside
                // the words, so only it has the menu.
                #expect((offers != nil) == (block.id == beside), "\(block.id) of \(slide)")
                guard let offers else { continue }
                menus += 1
                let names = slide.composedPlan?.frames.map(\.id) ?? []
                #expect(offers.choices == names.map(Choices.Holding.frame) + [.unframed])
                if let current = offers.current {
                    #expect(offers.choices.contains(current) && offers.offers(current))
                } else {
                    // A name the slide doesn't draw is still stored, so no
                    // choice shows as made.
                    #expect(block.frame.map { name in !names.contains(name) } == true, "\(block) of \(slide)")
                }
                for choice in offers.choices where choice != offers.current {
                    let edited = Self.holding(choice, on: block.id, in: slide)
                    let moved = edited.blocks.first { $0.id == block.id }!
                    let keeps = Choices.lost(from: slide, to: edited).isEmpty
                        && Choices.displaced(from: slide, to: edited).isEmpty
                    let fit: Bool
                    if case .frame(let name) = choice {
                        // Core's own room for a chart, its caption counted.
                        let room = block.kind != .chart || Self.chartRoomy(name, on: edited, ratio: ratio)
                        fit = keeps && edited.draws(moved) && room
                        if block.kind == .chart, keeps, edited.draws(moved) {
                            if room { chartsHeld += 1 } else { chartsCrowded += 1 }
                        }
                        if offers.offers(choice) {
                            #expect(edited.composedPlan?.home(of: block.id) == .frame(name), "\(choice) of \(slide)")
                            movedInto += 1
                        }
                    } else {
                        fit = keeps
                        #expect(!edited.draws(moved), "an arranged slide draws no unframed picture beside its words")
                        if offers.offers(choice) {
                            #expect(!slide.draws(block), "no frame offered for a drawn block: \(slide)")
                            unframedOffered += 1
                            if offers.current == nil { staleCleared += 1 }
                        }
                    }
                    #expect(offers.offers(choice) == fit, "\(choice) on \(block.id): \(offers.reason(choice) ?? "offered") of \(slide)")
                    if !offers.offers(choice) {
                        withheld += 1
                        #expect(offers.reason(choice)?.isEmpty == false)
                    }
                }
            }
        }
        #expect(menus > 300 && movedInto > 100 && unframedOffered > 50 && withheld > 300,
                "\(menus) \(movedInto) \(unframedOffered) \(withheld)")
        #expect(chartsHeld > 20 && chartsCrowded > 20 && staleCleared > 20, "\(chartsHeld) \(chartsCrowded) \(staleCleared)")
    }

    /// A held picture's menu: its frame chosen; a frame holding words
    /// withheld with core's reason; no frame withheld, since it would hide
    /// the picture. Chosen from no frame, the empty frame holds it.
    @Test func aHeldPicturesFrameMenuSaysWhyEachWithheldChoiceIs() throws {
        let slide = Self.held()
        let offers = try #require(Choices.frameOffers(for: "held", on: slide, aspectRatio: .widescreen, theme: .lampDark))
        #expect(offers.choices == [.frame("f"), .frame("picture"), .unframed])
        #expect(offers.current == .frame("picture"))
        #expect(offers.reason(.frame("f")) == "Putting it in “f” would leave this picture undrawn: "
            + LampPresentationComposedPlan.Refusal.wordsInFrame("f").reason + ".")
        #expect(offers.reason(.unframed) == "Taking it out of its frame would hide this picture: "
            + LampPresentationComposedPlan.Refusal.unframed.reason + ".")
        // Out of its frame, by hand: the menu offers the empty frame back,
        // and that holds it.
        let unheld = Self.holding(.unframed, on: "held", in: slide)
        let back = try #require(Choices.frameOffers(for: "held", on: unheld, aspectRatio: .widescreen, theme: .lampDark))
        #expect(back.current == .unframed && back.offers(.frame("picture")) && !back.offers(.frame("f")))
        #expect(Self.holding(.frame("picture"), on: "held", in: unheld).composedPlan?.frames.last?.picture?.id == "held")
        // A chart is said as a chart.
        var chart = slide
        chart.blocks[1] = .init(id: "held", kind: .chart, text: "Love by book", frame: "picture")
        let chartOffers = try #require(Choices.frameOffers(for: "held", on: chart, aspectRatio: .widescreen, theme: .lampDark))
        #expect(chartOffers.reason(.unframed)?.hasPrefix("Taking it out of its frame would hide this chart: ") == true)
    }

    /// A frame the slide's unframed words fell into isn't offered: holding
    /// the picture there would push them into the next frame.
    @Test func aFrameChoiceLeavesFallenWordsInTheirFrame() throws {
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "lead", kind: .body, text: "Opening words that name no frame"),
            .init(id: "pic", kind: .image, assetPath: "Assets/p.jpg", altText: "P", frame: "b"),
            .init(id: "t", kind: .title, text: "Heading", frame: "c"),
        ], composition: .init(frames: [
            .init(name: "a", x: 0.05, y: 0.1, width: 0.4, height: 0.55),
            .init(name: "b", x: 0.5, y: 0.1, width: 0.45, height: 0.55),
            .init(name: "c", x: 0.05, y: 0.7, width: 0.9, height: 0.25),
        ]))
        #expect(slide.composedPlan?.home(of: "lead") == .frame("a"))
        #expect(slide.composedPlan?.home(of: "pic") == .frame("b"))
        // Held in "a" it would be drawn, and push the words into "b".
        #expect(Self.holding(.frame("a"), on: "pic", in: slide).composedPlan?.home(of: "pic") == .frame("a"))
        let offers = try #require(Choices.frameOffers(for: "pic", on: slide, aspectRatio: .widescreen, theme: .lampDark))
        #expect(offers.reason(.frame("a"))
            == "Putting it in “a” would move this slide's words (“Opening words that name no frame”) to another frame; "
                + "name their frame first.")
    }

    /// A chart isn't offered a frame smaller than the room a layout gives
    /// one, inside its padding as drawn and on the deck's own grid, as the
    /// validator warns (Codex, round 1 on step 4: a frame a hundredth of the
    /// slide high was offered, and the chart drawn in no height). A picture
    /// scales whole into any room, so it is.
    @Test func aChartIsNotOfferedAFrameTooSmallForIt() throws {
        func slide(_ beside: LampPresentationBlock) -> LampPresentationSlide {
            LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words, beside], composition: .init(frames: [
                    .init(name: "f", x: 0.02, y: 0.05, width: 0.1, height: 0.3),
                    .init(name: "big", x: 0.14, y: 0.05, width: 0.42, height: 0.8),
                    // A hundredth of the slide high.
                    .init(name: "tiny", x: 0.14, y: 0.9, width: 0.42, height: 0.01),
                    // On a plate, whose padding the words stand in by: wide
                    // enough across 1,600 units, not across 1,200.
                    .init(name: "narrow", x: 0.6, y: 0.05, width: 0.395, height: 0.8, backing: .init(form: "plate")),
                    .init(name: "ruled", x: 0.02, y: 0.4, width: 0.1, height: 0.5, rule: .init()),
                ]))
        }
        let chart = LampPresentationBlock(id: "chart", kind: .chart, text: "Love by book", frame: "big")
        let wide = try #require(Choices.frameOffers(for: "chart", on: slide(chart), aspectRatio: .widescreen, theme: .lampDark))
        #expect(wide.current == .frame("big"))
        #expect(wide.reason(.frame("tiny")) == "Frame “tiny” is smaller than the room a layout gives a chart, inside "
            + "its padding (0.36 of the slide across and 0.64 down); make it larger to hold one.")
        #expect(wide.offers(.frame("narrow")))
        // Drawn in it, all the same: only the room is short.
        #expect(Self.holding(.frame("tiny"), on: "chart", in: slide(chart)).composedPlan?.home(of: "chart") == .frame("tiny"))
        // On a standard deck's grid the narrow frame is short too.
        let standard = try #require(Choices.frameOffers(for: "chart", on: slide(chart), aspectRatio: .standard, theme: .lampDark))
        #expect(!standard.offers(.frame("narrow")) && standard.offers(.frame("big")))
        // A picture there is offered both.
        let picture = LampPresentationBlock(id: "chart", kind: .image, assetPath: "Assets/p.jpg", altText: "P", frame: "big")
        let pictured = try #require(Choices.frameOffers(for: "chart", on: slide(picture), aspectRatio: .standard, theme: .lampDark))
        #expect(pictured.offers(.frame("tiny")) && pictured.offers(.frame("narrow")))
        // Over a picture, a ruled frame's plate grows its padding to the
        // rule's reach, and the room inside is measured there.
        var ruledBig = slide(chart)
        ruledBig.composition?.frames[1].rule = .init()
        ruledBig.composition?.frames[1].width = 0.4
        ruledBig.blocks[1].frame = "narrow"
        #expect(try #require(Choices.frameOffers(for: "chart", on: ruledBig, aspectRatio: .widescreen, theme: .lampDark)).offers(.frame("big")))
        var ruledBehind = ruledBig
        ruledBehind.blocks.append(.init(id: "photo", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background))
        #expect(try #require(Choices.frameOffers(for: "chart", on: ruledBehind, aspectRatio: .widescreen, theme: .lampDark)).reason(.frame("big"))?
            .hasPrefix("Frame “big” is smaller than the room") == true)
    }

    /// A chart whose caption follows it into a frame isn't offered one that
    /// gives a layout's room only before the caption: 576 units inside
    /// passes 574, but the caption and the room above it take 30 more, as
    /// the canvas lays them out (Codex, round 3 on step 4). Without its
    /// caption, that frame holds it; one tall enough for the chart, the gap
    /// and a line of the caption at its smallest, measured as the canvas
    /// measures words, is offered.
    @Test func aChartsCaptionCountsInItsFramesRoom() throws {
        func slide(height: Double) -> LampPresentationSlide {
            LampPresentationSlide(layout: .titleAndBody, blocks: [
                Self.words,
                .init(id: "chart", kind: .chart, text: "Love by book"),
                .init(id: "cap", kind: .caption, text: "Counted in the test translation"),
            ], composition: .init(frames: [
                .init(name: "f", x: 0.02, y: 0.05, width: 0.3, height: 0.5),
                .init(name: "big", x: 0.4, y: 0.02, width: 0.55, height: height),
            ]))
        }
        let tight = slide(height: 576.0 / 900)
        let moved = Self.holding(.frame("big"), on: "chart", in: tight)
        let plan = try #require(moved.composedPlan)
        #expect(plan.home(of: "chart") == .frame("big") && plan.home(of: "cap") == .frame("big"), "the caption follows")
        let offers = try #require(Choices.frameOffers(for: "chart", on: tight, aspectRatio: .widescreen, theme: .lampDark))
        #expect(offers.reason(.frame("big")) == Choices.roomSentence(frame: "big", withCaption: true))
        #expect(offers.reason(.frame("big")) == "Frame “big” is smaller than the room a layout gives a chart, inside its "
            + "padding (0.36 of the slide across and 0.64 down), once a line of its caption stands under it; make it "
            + "larger to hold one.")
        // With no caption to follow it, the frame's own room is enough.
        var bare = tight
        bare.blocks.removeLast()
        #expect(try #require(Choices.frameOffers(for: "chart", on: bare, aspectRatio: .widescreen, theme: .lampDark))
            .offers(.frame("big")))
        // Tall enough for the chart, the gap and one line: offered.
        let placed = try #require(plan.frames.first { $0.id == "big" })
        let caption = try #require(plan.pictureCaption)
        let least = LampHeldChartCaption.leastHeight(of: caption, in: placed, theme: moved.drawnTheme(over: .lampDark))
        #expect(least > 2 && least < 60, "\(least)")
        let roomy = slide(height: (574 + least + 1) / 900)
        #expect(try #require(Choices.frameOffers(for: "chart", on: roomy, aspectRatio: .widescreen, theme: .lampDark))
            .offers(.frame("big")))
        // A caption written over two lines asks one line too, whatever its
        // breaks (Codex, round 4 on step 4).
        var broken = roomy
        broken.blocks[2].text = "Counted in\nthe test translation"
        #expect(try #require(Choices.frameOffers(for: "chart", on: broken, aspectRatio: .widescreen, theme: .lampDark))
            .offers(.frame("big")))
    }

    /// Two frames too small for a chart, one holding words that name no
    /// frame and one empty: Add Chart says the size, naming the empty one,
    /// not that the words should name their frame, since naming it leaves
    /// Add Chart withheld and enlarging the empty frame doesn't (Codex,
    /// round 4 on step 4).
    @Test func addChartSaysTheSizeWhereOnlyTheSizeStopsIt() throws {
        func slide(pinned: Bool, emptyHeight: Double) -> LampPresentationSlide {
            LampPresentationSlide(layout: .titleAndBody, blocks: [
                .init(id: "lead", kind: .body, text: "Opening words", frame: pinned ? "a" : nil),
            ], composition: .init(frames: [
                .init(name: "a", x: 0.05, y: 0.1, width: 0.4, height: 0.3),
                .init(name: "b", x: 0.55, y: 0.1, width: 0.4, height: emptyHeight),
            ]))
        }
        let inherited = slide(pinned: false, emptyHeight: 0.3)
        #expect(inherited.composedPlan?.home(of: "lead") == .frame("a"))
        // In "a" it would push the words on, and "a" is too small anyway.
        var inA = inherited
        inA.blocks.append(.init(id: "new", kind: .chart, frame: "a"))
        #expect(!Choices.displaced(from: inherited, to: inA).isEmpty)
        let reason = Choices.chartWithheld(on: inherited, aspectRatio: .widescreen, theme: .lampDark)
        #expect(reason == Choices.roomSentence(frame: "b"), "\(reason ?? "")")
        #expect(reason == Self.referenceWithheld(on: inherited))
        // Pinning the words changes nothing; enlarging "b" lets the chart in.
        #expect(Choices.chartWithheld(on: slide(pinned: true, emptyHeight: 0.3), aspectRatio: .widescreen, theme: .lampDark)
            == Choices.roomSentence(frame: "b"))
        let added = try #require(Choices.addingChart(
            .init(id: "new", kind: .chart), to: slide(pinned: false, emptyHeight: 0.75), aspectRatio: .widescreen, theme: .lampDark
        ))
        #expect(added.blocks.last?.frame == "b")
        // A frame with room that would move the words still says so first.
        var roomy = inherited
        roomy.composition?.frames[0].height = 0.75
        #expect(Choices.chartWithheld(on: roomy, aspectRatio: .widescreen, theme: .lampDark)?
            .contains("would move this slide's words") == true)
    }

    /// Where the picture beside the words names a frame the slide doesn't
    /// draw, or a blank one, no choice shows as made, so No Frame clears the
    /// name rather than reading as chosen while the deck keeps it (Codex,
    /// round 1 on step 4).
    @Test func noFrameClearsAFrameNameTheSlideDoesntDraw() throws {
        for name in ["gone", "  "] {
            var slide = Self.held()
            slide.blocks[1].frame = name
            let offers = try #require(Choices.frameOffers(for: "held", on: slide, aspectRatio: .widescreen, theme: .lampDark))
            #expect(offers.current == nil, "\(name)")
            #expect(offers.offers(.unframed) && offers.offers(.frame("picture")), "\(name)")
            #expect(Self.holding(.unframed, on: "held", in: slide).blocks[1].frame == nil)
        }
        // A frame that isn't a name, such as a number, decodes as none but
        // is still stored and said to be unreadable: No Frame clears it
        // (Codex, round 3 on step 4).
        var unreadable = Self.held()
        unreadable.blocks[1] = try JSONDecoder().decode(LampPresentationBlock.self, from: Data(
            #"{"id":"held","kind":"image","text":"","assetPath":"Assets/held.jpg","altText":"Held","frame":42}"#.utf8
        ))
        #expect(unreadable.blocks[1].frame == nil && unreadable.blocks[1].$frame.isUnreadable)
        let unread = try #require(Choices.frameOffers(for: "held", on: unreadable, aspectRatio: .widescreen, theme: .lampDark))
        #expect(unread.current == nil && unread.offers(.unframed))
        let cleared = Self.holding(.unframed, on: "held", in: unreadable).blocks[1]
        #expect(!cleared.$frame.isUnreadable && cleared != unreadable.blocks[1], "a write that changes the block")
        // With no name stored, No Frame is the choice made.
        var unframed = Self.held()
        unframed.blocks[1].removeFrame()
        #expect(try #require(Choices.frameOffers(for: "held", on: unframed, aspectRatio: .widescreen, theme: .lampDark)).current == .unframed)
    }

    /// No other block has the menu: words have their own, and a second
    /// picture beside the words, a picture behind the slide and anything on
    /// a laid-out slide have none.
    @Test func onlyThePictureBesideTheWordsHasTheHoldingMenu() {
        let slide = Self.held([
            .init(id: "second", kind: .image, assetPath: "Assets/s.jpg", altText: "S", frame: "picture"),
            .init(id: "behind", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background),
            .init(id: "chart", kind: .chart, frame: "picture"),
        ])
        #expect(Choices.frameOffers(for: "held", on: slide, aspectRatio: .widescreen, theme: .lampDark) != nil)
        for id in ["words", "second", "behind", "chart", "missing"] {
            #expect(Choices.frameOffers(for: id, on: slide, aspectRatio: .widescreen, theme: .lampDark) == nil, "\(id)")
        }
        #expect(Choices.frameOffers(for: "held", on: slide.removingArrangement(), aspectRatio: .widescreen, theme: .lampDark) == nil)
    }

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
