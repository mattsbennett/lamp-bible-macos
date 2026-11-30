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
        for _ in 0..<1_500 {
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
                    .init(name: "picture", x: next(2) == 0 ? 0.55 : 0.4, y: 0.1, width: 0.4, height: 0.5),
                    .init(name: "spare", x: 0.55, y: 0.65, width: 0.4, height: 0.3),
                ])
            )
            let chart = LampPresentationBlock(id: "new", kind: .chart)
            if let added = Choices.addingChart(chart, to: slide) {
                offered += 1
                let new = added.blocks.first { $0.id == "new" }
                #expect(new.map(added.draws) == true, "\(slide)")
                #expect(Choices.lost(from: slide, to: added).isEmpty, "\(slide)")
                #expect(Choices.displaced(from: slide, to: added).isEmpty, "\(slide)")
                #expect(added.blocks.dropLast() == slide.blocks[...], "only the chart is added")
                #expect(Choices.chartWithheld(on: slide) == nil)
                if new?.frame != nil { framed += 1 }
            } else {
                withheld += 1
                for frame in [nil] + (slide.composedPlan?.frames.map(\.id) ?? []) {
                    var probe = slide
                    var added = chart
                    added.frame = frame
                    probe.blocks.append(added)
                    #expect(!probe.draws(added) || !Choices.lost(from: slide, to: probe).isEmpty
                        || !Choices.displaced(from: slide, to: probe).isEmpty)
                }
                #expect(Choices.chartWithheld(on: slide)?.isEmpty == false, "\(slide)")
            }
        }
        #expect(offered > 100 && withheld > 100 && framed > 50, "\(offered) \(withheld) \(framed)")
    }

    /// On an arranged slide Add Chart puts the chart in the first frame
    /// that holds it, held there; laid out, beside the words where the
    /// layout has room; and it is withheld, with why, where the place is
    /// taken or the layout has none.
    @Test func addChartPlacesTheChartWhereTheSlideDrawsIt() throws {
        let chart = LampPresentationBlock(id: "new", kind: .chart)
        // The first frame holds words, so the second takes it.
        let arranged = LampPresentationSlide(layout: .titleAndBody, blocks: [Self.words], composition: Self.frames)
        let added = try #require(Choices.addingChart(chart, to: arranged))
        #expect(added.blocks.last?.frame == "picture" && added.composedPlan?.heldPicture?.id == "new")
        // Laid out, unframed, beside the words.
        let laidOut = LampPresentationSlide(layout: .titleAndBody, blocks: [.init(kind: .body, text: "Words")])
        let beside = try #require(Choices.addingChart(chart, to: laidOut))
        #expect(beside.blocks.last?.frame == nil && beside.pictureBeside?.id == "new")
        // A picture already beside the words, laid out or held.
        var taken = laidOut
        taken.blocks.append(.init(kind: .image, assetPath: "Assets/s.jpg", altText: "S"))
        #expect(Choices.addingChart(chart, to: taken) == nil)
        #expect(Choices.chartWithheld(on: taken)
            == "This slide already shows a picture or chart beside its words, so this chart is not shown.")
        #expect(Choices.addingChart(chart, to: Self.held()) == nil)
        #expect(Choices.chartWithheld(on: Self.held())?.contains("This chart is not drawn") == true)
        // A layout with no place for one.
        var title = laidOut
        title.layout = .title
        #expect(Choices.chartWithheld(on: title) == "A \(LampPresentationSlideLayout.title.displayName) slide shows no chart, so this one is not shown.")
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

    private static func referenceAdding(_ chart: LampPresentationBlock, to slide: LampPresentationSlide)
        -> LampPresentationSlide? {
        probes(chart, on: slide).first { probe in
            probe.slide.draws(probe.chart) && Choices.lost(from: slide, to: probe.slide).isEmpty
                && Choices.displaced(from: slide, to: probe.slide).isEmpty
        }?.slide
    }

    private static func referenceWithheld(on slide: LampPresentationSlide) -> String? {
        let chart = LampPresentationBlock(kind: .chart)
        guard referenceAdding(chart, to: slide) == nil else { return nil }
        let doing = "Adding a chart here"
        for probe in probes(chart, on: slide) where probe.slide.draws(probe.chart) {
            if let hidden = Choices.lost(from: slide, to: probe.slide).first?.block {
                let named = (hidden.kind == .chart ? hidden.text : hidden.altText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return "\(doing) would hide this slide's \(hidden.kind == .chart ? "chart" : "picture")"
                    + "\(named.isEmpty ? "" : " (“\(named)”)"); move or remove that one first."
            }
            if let moved = Choices.displaced(from: slide, to: probe.slide).first {
                return Choices.sentence(for: moved, doing: doing)
            }
        }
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
        for _ in 0..<800 {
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
                .init(name: "picture", x: next(2) == 0 ? 0.55 : 0.4, y: 0.1, width: 0.4, height: 0.5),
            ]
            for index in 0..<next(6) {
                frames.append(.init(name: "s\(index)", x: 0.05 + 0.15 * Double(index), y: 0.7, width: 0.12, height: 0.2))
            }
            let slide = LampPresentationSlide(
                layout: layouts[next(layouts.count)], blocks: blocks,
                composition: next(4) == 0 ? nil : .init(frames: frames)
            )
            let chart = LampPresentationBlock(id: "new", kind: .chart)
            let added = Choices.addingChart(chart, to: slide)
            #expect(added == Self.referenceAdding(chart, to: slide), "\(slide)")
            let reason = Choices.chartWithheld(on: slide)
            #expect(reason == Self.referenceWithheld(on: slide), "\(slide)")
            if added == nil { withheld += 1 } else { offered += 1 }
        }
        #expect(offered > 100 && withheld > 100, "\(offered) \(withheld)")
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
        let reason = Choices.$plansRead.withValue(count) { Choices.chartWithheld(on: taken) }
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
        let withheld = Choices.$plansRead.withValue(searched) { Choices.chartWithheld(on: crowded) }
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
            .init(name: "a", x: 0.05, y: 0.1, width: 0.4, height: 0.55),
            .init(name: "b", x: 0.5, y: 0.1, width: 0.45, height: 0.55),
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
        let added = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: slide))
        #expect(added.blocks.last?.frame == "b" && added.composedPlan?.home(of: "lead") == .frame("a"))
        // With no other frame to take it, it is withheld, saying so.
        var crowded = slide
        crowded.composition?.frames.remove(at: 1)
        #expect(Choices.addingChart(.init(kind: .chart), to: crowded) == nil)
        #expect(Choices.chartWithheld(on: crowded)?.contains("would move this slide's words") == true)
    }

    /// Add Chart doesn't make a photo's credit the chart's caption, laid
    /// out or arranged.
    @Test func addChartKeepsThePhotosCreditWithThePhoto() throws {
        let photo = LampPresentationBlock(id: "photo", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background)
        let credit = LampPresentationBlock(id: "credit", kind: .caption, text: "Photo: someone")
        let laidOut = LampPresentationSlide(layout: .titleAndBody, blocks: [photo, .init(kind: .body, text: "Words"), credit])
        #expect(laidOut.credit(of: "photo")?.id == "credit")
        #expect(Choices.addingChart(.init(kind: .chart), to: laidOut) == nil)
        #expect(Choices.chartWithheld(on: laidOut)
            == "Adding a chart here would put the picture's credit (“Photo: someone”) under the chart; give the chart a "
                + "slide of its own.")
        let arranged = LampPresentationSlide(
            layout: .titleAndBody, blocks: [photo, Self.words, credit], composition: Self.frames
        )
        #expect(arranged.composedPlan?.credit?.id == "credit")
        #expect(Choices.addingChart(.init(kind: .chart), to: arranged) == nil)
        #expect(Choices.chartWithheld(on: arranged)?.contains("under the chart") == true)
        // A caption no picture draws may become the new chart's.
        let uncredited = LampPresentationSlide(layout: .titleAndBody, blocks: [.init(kind: .body, text: "Words"), credit])
        #expect(!uncredited.draws(credit))
        let charted = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: uncredited))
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
        let added = try #require(Choices.addingChart(.init(id: "new", kind: .chart), to: blank))
        #expect(added.credit(of: "new")?.id == "cap")
        #expect(Choices.chartWithheld(on: blank) == nil)
    }

    /// An image slide with no picture draws its caption under the
    /// placeholder, so Add Chart there would make words already shown the
    /// chart's caption (Codex, round 7 on 0094): withheld, as the plan
    /// says, not as a blank slide's caption drawn nowhere is.
    @Test func addChartLeavesAnImageSlidesShownCaption() throws {
        let caption = LampPresentationBlock(id: "cap", kind: .caption, text: "Awaiting photo")
        let image = LampPresentationSlide(layout: .image, blocks: [.init(kind: .title, text: "Heading"), caption])
        #expect(image.plan.caption?.id == "cap" && image.plan.image == nil && !image.plan.captionUndrawn)
        #expect(Choices.addingChart(.init(id: "new", kind: .chart), to: image) == nil)
        #expect(Choices.chartWithheld(on: image)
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
        #expect(Choices.addingChart(.init(kind: .chart), to: slide) == nil)
        #expect(Choices.chartWithheld(on: slide)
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

    /// The probe Add Chart's reason is asked of is a new chart, whatever
    /// ids the slide's blocks have (Codex, round 1 on 0094).
    @Test func addChartsProbeSharesNoBlocksID() {
        let slide = LampPresentationSlide(layout: .title, blocks: [
            .init(id: "studio-probe-chart", kind: .title, text: "Heading"),
        ])
        #expect(Choices.chartWithheld(on: slide)
            == "A \(LampPresentationSlideLayout.title.displayName) slide shows no chart, so this one is not shown.")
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
