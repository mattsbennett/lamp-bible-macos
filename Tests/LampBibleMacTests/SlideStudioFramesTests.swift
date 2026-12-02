import AppKit
import CoreGraphics
import Foundation
import LampCore
import LampPresentationUI
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Slide Studio's frames: a block's Frame menu, and each frame's backing,
/// rule and ink. Every edit leaves a deck both validators pass, that a
/// shipped phone opens, and that one undo takes back.
struct SlideStudioFramesTests {
    private static let theme = LampPresentationTheme(
        id: "lamp-dark", backgroundColor: "#111827", foregroundColor: "#F9FAFB", accentColor: "#F59E0B",
        highlights: ["warm": "#F87171"]
    )

    /// Two frames apart: a heading and a passage in the first, a passage in
    /// the second, each passage's citation joining the frame before it.
    private static let slide = LampPresentationSlide(
        layout: .titleAndBody,
        blocks: [
            .init(id: "title", kind: .title, text: "Grace", frame: "top"),
            .init(id: "first", kind: .body, text: "By grace you have been saved."),
            .init(id: "firstCitation", kind: .citation, text: "Ephesians 2:5"),
            .init(id: "body", kind: .body, text: "By grace you have been saved through faith.", frame: "low"),
            .init(id: "citation", kind: .citation, text: "Ephesians 2:8"),
        ],
        composition: .init(frames: [
            .init(name: "top", x: 0.06, y: 0.06, width: 0.6, height: 0.3),
            .init(name: "low", x: 0.06, y: 0.5, width: 0.6, height: 0.42),
        ])
    )

    private static func deck(_ slides: [LampPresentationSlide]) -> LampPresentationDeck {
        .init(id: "60910124-99b3-48ca-9310-11c63ed118c0", title: "Frames", theme: theme, slides: slides)
    }

    // MARK: The Frame menu

    @Test func aFrameMenuChoicePutsTheBlockInTheFrameChosen() throws {
        for block in Self.slide.blocks {
            for name in ["top", "low"] {
                let placed = SlideStudioFrames.placing(block.id, .frame(name), on: Self.slide)
                let plan = try #require(placed.composedPlan)
                #expect(plan.home(of: block.id) == .frame(name), "\(block.id) into \(name)")
                #expect(SlideStudioFrames.choice(of: placed.blocks.first { $0.id == block.id }!, on: placed) == .frame(name))
            }
        }
    }

    @Test func withTheBlockBeforeTakesTheFrameKeyAway() throws {
        let placed = SlideStudioFrames.placing("body", .withBlockBefore, on: Self.slide)
        let body = try #require(placed.blocks.first { $0.id == "body" })
        #expect(body.frame == nil)
        #expect(SlideStudioFrames.choice(of: body, on: placed) == .withBlockBefore)
        // Written with no key at all, not a null.
        let json = try #require(String(data: JSONEncoder().encode(body), encoding: .utf8))
        #expect(!json.contains("\"frame\""))
        // So it joins the frame of the block before it, and its citation
        // with it.
        #expect(placed.composedPlan?.home(of: "body") == .frame("top"))
        #expect(placed.composedPlan?.home(of: "citation") == .frame("top"))
        // A frame the slide doesn't draw is shown as with the block before,
        // which is where it is drawn.
        var stray = Self.slide
        stray.blocks[3].frame = "gone"
        #expect(SlideStudioFrames.choice(of: stray.blocks[3], on: stray) == .withBlockBefore)
    }

    /// A block with no words yet is drawn nowhere, but its menu says where
    /// it is going.
    @Test func aBlockWithNoWordsYetShowsTheFrameItWillJoin() {
        var slide = Self.slide
        slide.blocks.append(.init(id: "new", kind: .body, text: ""))
        #expect(slide.composedPlan?.home(of: "new") == .undrawn)
        #expect(SlideStudioFrames.home(of: slide.blocks[5], on: slide) == .frame("low"))
    }

    // MARK: A withheld menu item says why where it is seen

    /// The native items AppKit is given for `content`, as a menu built from
    /// it holds them.
    @available(macOS 15, *)
    @MainActor
    private static func menuItems<Content: View>(_ content: Content) -> [NSMenuItem] {
        let menu = NSHostingMenu(rootView: content)
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem }
    }

    /// macOS shows no tooltip on a disabled menu item (Codex, round 2 on
    /// item 8's step 4), so a withheld Add Content or Add Video item, and a
    /// withheld Frame menu choice, carries its reason as the native item's
    /// subtitle, read back from the menu built from Studio's own views.
    @MainActor
    @Test func aWithheldMenuItemSaysWhyAsItsSubtitle() throws {
        guard #available(macOS 15, *) else { return }
        let added = Self.menuItems(Group {
            SlideStudioWithholdableItem("Chart", withheld: "Frame “x” is too small.") {}
            SlideStudioWithholdableItem("Picture", withheld: nil, help: "Adds one") {}
            SlideStudioWithholdableItem("Looping Video…", systemImage: "film", withheld: "It would hide a picture.") {}
        })
        #expect(added.map(\.title) == ["Chart", "Picture", "Looping Video…"])
        #expect(added.map(\.subtitle) == ["Frame “x” is too small.", nil, "It would hide a picture."])
        #expect(added.map(\.isEnabled) == [false, true, false])
        #expect(added[2].image != nil && added[1].toolTip == "Adds one")

        // The Frame menu of a picture held beside words: the frame holding
        // the words withheld, No Frame withheld, its own frame checked.
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "words", kind: .body, text: "Words", frame: "f"),
            .init(id: "held", kind: .image, assetPath: "Assets/held.jpg", altText: "Held", frame: "picture"),
        ], composition: .init(frames: [
            .init(name: "f", x: 0.05, y: 0.1, width: 0.4, height: 0.7),
            .init(name: "picture", x: 0.55, y: 0.1, width: 0.4, height: 0.7),
        ]))
        let offers = try #require(SlideStudioPictureChoices.frameOffers(for: "held", on: slide, aspectRatio: .widescreen, theme: .lampDark))
        let frames = Self.menuItems(SlideStudioHoldingMenuItems(offers: offers) { _ in })
        #expect(frames.map(\.title) == ["f", "picture", "No Frame"])
        #expect(frames.map(\.subtitle) == [offers.reason(.frame("f")), nil, offers.reason(.unframed)])
        #expect(frames.allSatisfy { $0.subtitle?.isEmpty != true })
        #expect(frames.map(\.isEnabled) == [false, true, false])
        #expect(frames.map(\.state) == [.off, .on, .off])
    }

    // MARK: The Frame menu of a held picture is probed only as it opens

    /// While closed, the Frame menu of the picture beside the words reads no
    /// frame's slide: its label is only where the picture is drawn. Built,
    /// as it opens, it probes each frame once (Codex, round 4 on item 8's
    /// step 4: on a slide of 250 frames every edit elsewhere on it probed
    /// all 250, 0.6 seconds a keystroke in Debug).
    @MainActor
    @Test func aClosedHoldingMenuProbesNoFrame() throws {
        var frames: [LampPresentationFrame] = [
            .init(name: "f", x: 0.02, y: 0.02, width: 0.4, height: 0.4),
            .init(name: "picture", x: 0.55, y: 0.02, width: 0.4, height: 0.4),
        ]
        for index in 0..<40 {
            frames.append(.init(name: "s\(index)", x: 0.005 + 0.024 * Double(index), y: 0.6, width: 0.02, height: 0.04))
        }
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(id: "words", kind: .body, text: "Words", frame: "f"),
            .init(id: "held", kind: .image, assetPath: "Assets/held.jpg", altText: "Held", frame: "picture"),
        ], composition: .init(frames: frames))
        #expect(slide.composedPlan?.frames.count == 42 && slide.composedPlan?.heldPicture?.id == "held")
        let deck = Self.deck([slide])
        let host = NSHostingView(rootView: SlideStudioFrameMenu(block: .constant(slide.blocks[1]))
            .slideStudioFramedBlock("held", on: slide, in: deck))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let closed = SlideStudioPictureChoices.PlanCount()
        SlideStudioPictureChoices.$plansRead.withValue(closed) {
            host.layoutSubtreeIfNeeded()
            host.display()
        }
        #expect(closed.count == 0, "plans read while closed: \(closed.count)")
        guard #available(macOS 15, *) else { return }
        // Built as it opens: the slide, and the slide each choice makes.
        let built = SlideStudioPictureChoices.PlanCount()
        SlideStudioPictureChoices.$plansRead.withValue(built) {
            NSHostingMenu(rootView: SlideStudioHoldingMenuContent(
                blockID: "held", slide: slide, aspectRatio: .widescreen, theme: .lampDark
            ) { _ in }).update()
        }
        #expect(built.count == 1 + 42, "plans read as it opens: \(built.count)")
    }

    // MARK: Every edit

    /// Each edit the controls make, at the ends of each range and past them.
    private static var edits: [SlideStudioFrames.Edit] {
        typealias Backing = LampPresentationFrameBacking
        typealias Rule = LampPresentationFrameRule
        var edits: [SlideStudioFrames.Edit] = [.ink(nil), .ink("#FDE68A"), .backingColor(nil), .backingColor("#1E293B")]
        edits += theme.frameColorNames.map { .ink($0) }
        edits += ["background", "accent", "warm"].map { .backingColor($0) }
        edits += Backing.Form.allCases.map { .form($0) } + Backing.Fit.allCases.map { .fit($0) }
        for range in [Backing.paddings, Backing.radii] {
            edits += [range.lowerBound, range.upperBound, range.lowerBound - 10, range.upperBound + 10, 12.4].flatMap {
                range == Backing.paddings ? [SlideStudioFrames.Edit.padding($0)] : [.radius($0)]
            }
        }
        edits += ([nil, Backing.opacities.lowerBound, 0.555, Backing.opacities.upperBound, 2] as [Double?]).map { .floor($0) }
        edits += ([nil] + Rule.Edge.allCases.map { Optional($0) }).map { SlideStudioFrames.Edit.rule($0) }
        return edits
    }

    /// The slide after each edit to each frame, the rule's weight with a
    /// rule there, and each Frame menu choice that keeps a passage with its
    /// citation and leaves words in every frame.
    private static var edited: [(String, LampPresentationSlide)] {
        var slides: [(String, LampPresentationSlide)] = []
        for name in ["top", "low"] {
            for edit in edits {
                slides.append(("\(edit) to \(name)", SlideStudioFrames.applying(edit, toFrame: name, on: slide)))
            }
            // A fit is a plate's: each, on a plate, and the plate then made
            // something else.
            let plated = SlideStudioFrames.applying(.form(.plate), toFrame: name, on: slide)
            for fit in LampPresentationFrameBacking.Fit.allCases {
                let fitted = SlideStudioFrames.applying(.fit(fit), toFrame: name, on: plated)
                slides.append(("plate fit \(fit) to \(name)", fitted))
                for form in LampPresentationFrameBacking.Form.allCases {
                    slides.append(("plate fit \(fit) then \(form) to \(name)", SlideStudioFrames.applying(.form(form), toFrame: name, on: fitted)))
                }
            }
            let ruled = SlideStudioFrames.applying(.rule(.top), toFrame: name, on: slide)
            for weight in [LampPresentationFrameRule.weights.lowerBound, LampPresentationFrameRule.weights.upperBound, 40] {
                slides.append(("weight \(weight) to \(name)", SlideStudioFrames.applying(.ruleWeight(weight), toFrame: name, on: ruled)))
            }
        }
        for (block, choice) in [
            ("title", SlideStudioFrames.Choice.withBlockBefore),
            ("first", .frame("low")), ("citation", .frame("low")), ("firstCitation", .frame("top")),
        ] {
            slides.append(("\(block) \(choice)", SlideStudioFrames.placing(block, choice, on: slide)))
        }
        return slides
    }

    @Test func everyEditIsCleanInSwiftsValidatorAndOneUndoStep() throws {
        #expect(LampPresentationDeckValidator.validate(Self.deck([Self.slide])).isEmpty)
        for (label, slide) in Self.edited {
            let before = Self.deck([Self.slide])
            let after = Self.deck([slide])
            let issues = LampPresentationDeckValidator.validate(after)
            #expect(issues.isEmpty, "\(label): \(issues.map { "\($0.path): \($0.message)" })")
            // Saved and read back, it is the same deck, with nothing to warn of.
            let read = try LampPresentationDeckStore.decode(JSONEncoder().encode(after))
            #expect(LampPresentationDeckValidator.validate(read).isEmpty, "\(label), read back")
            // One assignment of the slide, so one step: undo returns to the
            // deck before it, and nothing before that is left.
            let history = LampDeckEditHistory()
            history.record(before)
            #expect(history.undo(from: after) == before, "\(label)")
            #expect(!history.canUndo, "\(label)")
            #expect(history.redo(from: before) == after, "\(label)")
        }
    }

    /// A Frame menu choice that leaves a frame with no words is warned of,
    /// as an agent's would be: the menu offers it, and the menu undoes it.
    @Test func aFrameLeftEmptyIsWarnedOf() {
        let emptied = SlideStudioFrames.placing("body", .withBlockBefore, on: Self.slide)
        #expect(LampPresentationDeckValidator.validate(Self.deck([emptied])).map(\.path)
            == ["slides[0].composition.frames[1]"])
        // A heading moved takes the blocks after it that name no frame.
        let moved = SlideStudioFrames.placing("title", .frame("low"), on: Self.slide)
        #expect(LampPresentationDeckValidator.validate(Self.deck([moved])).map(\.path)
            == ["slides[0].composition.frames[0]"])
    }

    /// An edit Studio makes changes the slide, or there is nothing to undo.
    @Test func everyEditChangesWhatItSays() {
        let slide = Self.slide
        let top = { (s: LampPresentationSlide) in s.composition!.frames[0] }
        #expect(top(SlideStudioFrames.applying(.ink("accent"), toFrame: "top", on: slide)).ink == "accent")
        #expect(top(SlideStudioFrames.applying(.form(.plate), toFrame: "top", on: slide)).backing?.form == "plate")
        #expect(top(SlideStudioFrames.applying(.padding(99), toFrame: "top", on: slide)).backing?.padding
            == LampPresentationFrameBacking.paddings.upperBound)
        #expect(top(SlideStudioFrames.applying(.radius(-3), toFrame: "top", on: slide)).backing?.radius
            == LampPresentationFrameBacking.radii.lowerBound)
        #expect(top(SlideStudioFrames.applying(.floor(0.555), toFrame: "top", on: slide)).backing?.opacity == 0.56)
        #expect(top(SlideStudioFrames.applying(.backingColor("warm"), toFrame: "top", on: slide)).backing?.color == "warm")
        let ruled = SlideStudioFrames.applying(.rule(.bottom), toFrame: "top", on: slide)
        #expect(top(ruled).rule?.drawnEdge == .bottom)
        #expect(top(SlideStudioFrames.applying(.ruleWeight(40), toFrame: "top", on: ruled)).rule?.weight
            == LampPresentationFrameRule.weights.upperBound)
        // The defaults are written as no key, and an empty backing as none.
        let plated = SlideStudioFrames.applying(.form(.plate), toFrame: "top", on: slide)
        #expect(top(SlideStudioFrames.applying(.form(.auto), toFrame: "top", on: plated)).backing == nil)
        #expect(top(SlideStudioFrames.applying(.rule(nil), toFrame: "top", on: ruled)).rule == nil)
        // The other frame is left as it was.
        #expect(SlideStudioFrames.applying(.ink("accent"), toFrame: "top", on: slide).composition!.frames[1] == slide.composition!.frames[1])
    }

    /// A fit is offered, and kept, only for a plate: any other backing lies
    /// around its words whatever its fit, and both validators warn of one.
    @Test func aFitIsAPlatesAlone() {
        let top = { (s: LampPresentationSlide) in s.composition!.frames[0] }
        // On Lamp's own backing, or a shade, a fit is not set at all.
        #expect(SlideStudioFrames.applying(.fit(.frame), toFrame: "top", on: Self.slide) == Self.slide)
        let shaded = SlideStudioFrames.applying(.form(.shade), toFrame: "top", on: Self.slide)
        #expect(SlideStudioFrames.applying(.fit(.frame), toFrame: "top", on: shaded) == shaded)
        // Made a plate, it takes one.
        let plated = SlideStudioFrames.applying(.form(.plate), toFrame: "top", on: Self.slide)
        let filled = SlideStudioFrames.applying(.fit(.frame), toFrame: "top", on: plated)
        #expect(top(filled).backing?.fit == "frame")
        #expect(top(SlideStudioFrames.applying(.form(.plate), toFrame: "top", on: filled)).backing?.fit == "frame")
        // Made anything else, the fit goes with it, and nothing is warned of.
        let reshaded = SlideStudioFrames.applying(.form(.shade), toFrame: "top", on: filled)
        #expect(top(reshaded).backing == .init(form: "shade"))
        #expect(LampPresentationDeckValidator.validate(Self.deck([reshaded])).isEmpty)
        #expect(top(SlideStudioFrames.applying(.form(.auto), toFrame: "top", on: filled)).backing == nil)
        // An agent's fit on a shade, which Studio is shown, goes the same way.
        var agents = Self.slide
        agents.composition!.frames[0].backing = .init(form: "shade", fit: "frame")
        #expect(!LampPresentationDeckValidator.validate(Self.deck([agents])).isEmpty)
        let cleared = SlideStudioFrames.applying(.form(.auto), toFrame: "top", on: agents)
        #expect(LampPresentationDeckValidator.validate(Self.deck([cleared])).isEmpty)
    }

    // MARK: The frame worked on

    /// The keyboard in a block's words works on the frame it is drawn in, or
    /// will join: an empty block's too, and after a Frame menu choice, the
    /// frame it stands in now.
    @Test func theFrameWorkedOnIsTheBlocksEffectiveFrame() {
        #expect(SlideStudioFrames.frame(of: "firstCitation", on: Self.slide) == "top")
        #expect(SlideStudioFrames.frame(of: "citation", on: Self.slide) == "low")
        var withEmpty = Self.slide
        withEmpty.blocks.append(.init(id: "new", kind: .body, text: ""))
        #expect(SlideStudioFrames.frame(of: "new", on: withEmpty) == "low")
        let moved = SlideStudioFrames.placing("body", .withBlockBefore, on: Self.slide)
        #expect(SlideStudioFrames.frame(of: "body", on: moved) == "top")
        #expect(SlideStudioFrames.frame(of: "citation", on: moved) == "top")
        #expect(SlideStudioFrames.frame(of: "not here", on: Self.slide) == nil)
    }

    /// The preview lights, and the Arrangement section edits, one frame,
    /// found one way: the frame worked on where the slide draws it, else
    /// the first, from the moment the slide opens.
    @Test func thePreviewAndTheArrangementWorkOnOneFrame() {
        #expect(SlideStudioFrames.activeFrame(nil, on: Self.slide) == "top")
        #expect(SlideStudioFrames.activeFrame("low", on: Self.slide) == "low")
        #expect(SlideStudioFrames.activeFrame("gone", on: Self.slide) == "top")
        var one = Self.slide
        one.composition!.frames.removeFirst()
        #expect(SlideStudioFrames.activeFrame("top", on: one) == "low")
        #expect(SlideStudioFrames.activeFrame(nil, on: LampPresentationSlide(layout: .titleAndBody)) == nil)
    }

    /// An outline stands over its frame in a right-to-left layout too: the
    /// canvas places a frame from the slide's left (record 0058), so the
    /// outline mustn't be mirrored to the other side.
    @Test @MainActor func anOutlineStandsOverItsFrameRightToLeft() throws {
        let slide = LampPresentationSlide(
            layout: .titleAndBody,
            blocks: [.init(kind: .body, text: "Words", frame: "f")],
            composition: .init(frames: [.init(name: "f", x: 0.1, y: 0.3, width: 0.2, height: 0.4)])
        )
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let renderer = ImageRenderer(content: SlideStudioFrameOutlines(slide: slide)
                .frame(width: 200, height: 100)
                .environment(\.layoutDirection, direction))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            var pixels = [UInt8](repeating: 0, count: 200 * 100 * 4)
            let context = try #require(CGContext(
                data: &pixels, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 200 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 100))
            func drawn(_ x: Int, _ y: Int) -> Bool { pixels[(y * 200 + x) * 4 + 3] > 0 }
            // The frame's left edge, at x 20, and the mirrored frame's right
            // edge, at x 180, halfway down.
            #expect(drawn(21, 50), "\(direction): no outline over the frame")
            #expect(!drawn(178, 50), "\(direction): an outline on the mirrored side")
        }
    }

    // MARK: Undo

    /// One shared history, fed as Studio feeds it: the deck before each
    /// change, as the change lands. A drag that pauses is one step, two quick
    /// choices are two, typing after them is its own and gathers as typing
    /// does, and a colour well's run of changes is one.
    @Test func eachGestureIsOneUndoStep() {
        let history = LampDeckEditHistory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var deck = Self.deck([Self.slide])
        let slide = Binding<LampPresentationSlide>(
            get: { deck.slides[0] },
            set: { edited in
                let before = deck
                deck.slides[0] = edited
                history.record(before, at: now)
            }
        )
        func edit(_ change: SlideStudioFrames.Edit, as interaction: LampDeckEditHistory.Interaction, after seconds: TimeInterval) {
            now += seconds
            SlideStudioUndo.write(
                SlideStudioFrames.applying(change, toFrame: "top", on: slide.wrappedValue), to: slide,
                as: interaction, history: history
            )
        }
        let start = deck
        // A drag, paused for five seconds halfway.
        edit(.padding(30), as: .gesture("drag"), after: 0)
        edit(.padding(40), as: .gesture("drag"), after: 5)
        let dragged = deck
        // Two choices a tenth of a second apart.
        edit(.rule(.top), as: .choice, after: 0.1)
        let ruled = deck
        edit(.ink("accent"), as: .choice, after: 0.1)
        let inked = deck
        // Typing straight after, two keystrokes.
        now += 0.1
        slide.wrappedValue.blocks[0].text = "Grace!"
        now += 0.1
        slide.wrappedValue.blocks[0].text = "Grace!!"
        let typed = deck
        // A colour well's run, then the well again after a pause.
        edit(.backingColor("#223344"), as: .control("well/top/color"), after: 0.1)
        edit(.backingColor("#334455"), as: .control("well/top/color"), after: 0.3)
        let welled = deck
        edit(.backingColor("#445566"), as: .control("well/top/color"), after: 3)

        #expect(history.undo(from: deck) == welled)
        #expect(history.undo(from: welled) == typed)
        #expect(history.undo(from: typed) == inked)
        #expect(history.undo(from: inked) == ruled)
        #expect(history.undo(from: ruled) == dragged)
        #expect(history.undo(from: dragged) == start)
        #expect(!history.canUndo)
    }

    /// A colour well's run is one slide's: the same field of a frame of the
    /// same name, changed on two slides close together, is two steps.
    @Test func aColourWellsRunIsOneSlides() {
        var second = Self.slide
        second.id = "second"
        let history = LampDeckEditHistory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var deck = Self.deck([Self.slide, second])
        func binding(_ index: Int) -> Binding<LampPresentationSlide> {
            Binding(get: { deck.slides[index] }, set: { edited in
                let before = deck
                deck.slides[index] = edited
                history.record(before, at: now)
            })
        }
        let start = deck
        for (index, colour) in [(0, "#223344"), (1, "#334455")] {
            let slide = binding(index)
            now += 0.2
            SlideStudioUndo.write(
                SlideStudioFrames.applying(.backingColor(colour), toFrame: "top", on: slide.wrappedValue), to: slide,
                as: SlideStudioFrames.well("color", ofFrame: "top", on: slide.wrappedValue.id), history: history
            )
        }
        let firstOnly = history.undo(from: deck)
        #expect(firstOnly?.slides[0].composition?.frames[0].backing?.color == "#223344")
        #expect(firstOnly?.slides[1].composition?.frames[0].backing == nil)
        #expect(history.undo(from: firstOnly ?? deck) == start)
    }

    /// A write that changes nothing says nothing, so it can't hand its
    /// gesture to the typing after it.
    @Test func aWriteThatChangesNothingLeavesTheHistoryAlone() {
        let history = LampDeckEditHistory()
        var deck = Self.deck([Self.slide])
        let slide = Binding<LampPresentationSlide>(
            get: { deck.slides[0] },
            set: { edited in
                let before = deck
                deck.slides[0] = edited
                history.record(before, at: Date(timeIntervalSince1970: 1_800_000_000))
            }
        )
        SlideStudioUndo.write(slide.wrappedValue, to: slide, as: .choice, history: history)
        #expect(!history.canUndo)
    }

    // MARK: A highlight named like a colour

    /// A hex spelling is always the colour it spells: a highlight named so
    /// is left out of the colour menu, never resolves in a frame, and both
    /// validators warn of it, on the deck's theme and a slide's.
    @Test func aHighlightNamedLikeAColourIsWarnedOfAndNeverOffered() throws {
        var theme = Self.theme
        theme.highlights = ["warm": "#F87171", "#999999": "#FFFFFF"]
        #expect(theme.frameColorNames == ["foreground", "background", "accent", "warm"])
        #expect(theme.frameColor("#999999") == "#999999")
        #expect(SlideStudioFrames.colorChoice("#999999", theme: theme) == .other("#999999"))
        var slide = SlideStudioFrames.applying(.ink("#999999"), toFrame: "low", on: Self.slide)
        slide.theme = .init(highlights: ["#ABCDEF": "#FDE68A"])
        var deck = Self.deck([slide])
        deck.theme = theme
        let swift = Set(LampPresentationDeckValidator.validate(deck).map(\.path))
        #expect(swift == ["theme.highlights.#999999", "slides[0].theme.highlights.#ABCDEF"])
        let python = try Self.python(JSONEncoder().encode(deck)).text
        #expect(python.contains("WARNING theme.highlights.#999999:"), "\(python)")
        #expect(python.contains("WARNING slides[0].theme.highlights.#ABCDEF:"), "\(python)")
        #expect(python.components(separatedBy: "WARNING").count - 1 == 2, "\(python)")
    }

    /// A value Lamp couldn't read, set anew in Studio, is no longer warned
    /// of.
    @Test func settingAnUnreadableValueClearsItsWarning() throws {
        let json = try String(decoding: JSONEncoder().encode(Self.deck([Self.slide])), as: UTF8.self)
            .replacingOccurrences(of: #""name":"top""#, with: #""name":"top","backing":"plate","rule":{"edge":7},"ink":3"#)
        let deck = try LampPresentationDeckStore.decode(Data(json.utf8))
        #expect(LampPresentationDeckValidator.validate(deck).count == 3)
        var slide = deck.slides[0]
        slide = SlideStudioFrames.applying(.form(.plate), toFrame: "top", on: slide)
        slide = SlideStudioFrames.applying(.rule(.leading), toFrame: "top", on: slide)
        slide = SlideStudioFrames.applying(.ink("accent"), toFrame: "top", on: slide)
        var edited = deck
        edited.slides = [slide]
        #expect(LampPresentationDeckValidator.validate(edited).isEmpty)
    }

    /// The deck skill's own validator, which an agent runs before Lamp sees
    /// the deck, passes every edit too: one deck of every edited slide, each
    /// with ids of its own.
    @Test func everyEditIsCleanInTheDeckSkillsValidator() throws {
        let slides = Self.edited.enumerated().map { index, edited in
            var slide = edited.1
            slide.id = String(format: "3b184129-31c5-48c8-962e-%012d", index)
            for blockIndex in slide.blocks.indices {
                slide.blocks[blockIndex].id = String(format: "3921b8a7-335a-4424-%04d-%012d", blockIndex, index)
            }
            return slide
        }
        let output = try Self.python(JSONEncoder().encode(Self.deck(slides)))
        #expect(output.status == 0, "\(output.text)")
        #expect(!output.text.contains("WARNING") && !output.text.contains("ERROR"), "\(output.text)")
        #expect(output.text.contains("Valid Lamp deck: \(slides.count) slide(s), 0 warning(s)"), "\(output.text)")
    }

    /// The deck skill's validator's whole output on `json`, and its status.
    private static func python(_ json: Data) throws -> (status: Int32, text: String) {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills/build-lamp-deck/scripts/validate_deck.py")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let deckURL = directory.appendingPathComponent("presentation.lampdeck")
        try json.write(to: deckURL)
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, deckURL.path]
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: A shipped phone

    /// The shapes today's shipped phone reads a deck in, and nothing more,
    /// as core's composition and slide theme tests freeze them.
    private struct ShippedDeck: Decodable {
        var schemaVersion: Int
        var id: String
        var title: String
        var aspectRatio: LampPresentationAspectRatio
        var theme: ShippedTheme
        var slides: [ShippedSlide]
    }

    private struct ShippedTheme: Decodable {
        var id: String
        var backgroundColor: String
        var foregroundColor: String
        var accentColor: String
        var typeface: String?
        var headingTypeface: String?
        var highlights: [String: String]?
    }

    private struct ShippedSlide: Decodable {
        var id: String
        var layout: LampPresentationSlideLayout
        var blocks: [ShippedBlock]
        var speakerNotes: String
        var isHidden: Bool
        var backgroundColor: String?
        var variant: LampPresentationSlideVariant?
    }

    private struct ShippedBlock: Decodable {
        var id: String
        var kind: LampPresentationBlockKind
        var text: String
        var emphasis: [LampPresentationEmphasis]?
        var placement: LampPresentationImagePlacement?
    }

    @Test func aShippedPhoneOpensEveryEdit() throws {
        for (label, slide) in Self.edited {
            let shipped = try JSONDecoder().decode(ShippedDeck.self, from: JSONEncoder().encode(Self.deck([slide])))
            #expect(shipped.slides.first?.blocks.map(\.text) == Self.slide.blocks.map(\.text), "\(label)")
        }
    }

    // MARK: What Lamp made of the asks

    /// One slide whose frame names an ink that doesn't read: Studio's line
    /// and `render_deck`'s note are both worded from the verdicts the canvas
    /// reached, and they are the same verdicts.
    @Test @MainActor func studiosLineAndRenderDecksNoteComeFromOneVerdict() async throws {
        let id = "3b184129-31c5-48c8-962e-fe79e2862cc8"
        let json: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D", "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": id, "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                // A mid-grey, which reaches 4.5:1 on neither of the theme's grounds.
                "composition": ["frames": [["name": "f", "x": 0.1, "y": 0.1, "width": 0.5, "height": 0.3, "ink": "#7A7A7A"]]],
                "blocks": [["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "title", "text": "Grace", "frame": "f"]],
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        // Studio's route: the canvas's preference, read into the window's focus.
        let deck = try LampPresentationDeckStore.decode(data)
        let focus = SlideStudioFrameFocus()
        let renderer = ImageRenderer(content: LampPresentationSlideCanvas(slide: deck.slides[0], style: .init(deck: deck))
            .frame(width: 800, height: 450)
            .slideStudioReadsFrameTreatments()
            .environment(focus))
        _ = renderer.cgImage
        let verdicts = focus.verdicts(of: "f", on: id)
        guard case let .inkReplaced(asked, drawn)? = verdicts.first, verdicts.count == 1 else {
            Issue.record("Studio read \(verdicts)")
            return
        }
        #expect(asked == "#7A7A7A" && drawn != asked)
        #expect(SlideStudioFrames.lines(verdicts).ink == "Not readable here; Lamp is using \(drawn).")
        // render_deck's route: its note is the one those verdicts word.
        let drawnDeck = try await LampDeckTools.render(
            deckJSON: data, manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawnDeck.reportJSON) as? [String: Any])
        let notes = try #require((report["slides"] as? [[String: Any]])?.first?["notes"] as? [String])
        let worded = LampDeckPreview.notes("f", verdicts)
        #expect(worded.count == 1 && worded.allSatisfy(notes.contains), "\(notes)")
    }

    /// A copy of a slide, drawn alike, reports the same treatments: Studio
    /// still reads them as the copy's, so its lines show on the copy too.
    @Test @MainActor func aCopyOfASlideHasItsOwnLines() throws {
        let theme = LampPresentationTheme(id: "lamp-dark", backgroundColor: "#111827", foregroundColor: "#F9FAFB", accentColor: "#F59E0B")
        let original = LampPresentationSlide(
            layout: .titleAndBody,
            blocks: [.init(kind: .title, text: "Grace", frame: "f")],
            composition: .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.3, ink: "#7A7A7A")])
        )
        var copy = original
        copy.id = UUID().uuidString.lowercased()
        let deck = LampPresentationDeck(title: "D", theme: theme, slides: [original, copy])
        let focus = SlideStudioFrameFocus()
        func preview(_ slide: LampPresentationSlide) -> AnyView {
            AnyView(LampPresentationSlideCanvas(slide: slide, style: .init(deck: deck))
                .frame(width: 800, height: 450)
                .slideStudioReadsFrameTreatments()
                .environment(focus))
        }
        let renderer = ImageRenderer(content: preview(original))
        _ = renderer.cgImage
        #expect(focus.verdicts(of: "f", on: original.id).count == 1)
        renderer.content = preview(copy)
        _ = renderer.cgImage
        #expect(focus.treatments[copy.id] != nil)
        #expect(focus.verdicts(of: "f", on: copy.id).count == 1)
    }

    /// A backing turned down where Lamp drew no cover is said to be
    /// replaced by none, in render_deck's notes as in Studio's line.
    @Test @MainActor func noBackingDrawnIsSaidSo() {
        typealias V = LampPresentationFrameVerdict
        #expect(LampDeckPreview.notes("f", [V.backingReplaced(asked: "#7A7A7A", laid: .nothing)]) == [
            "Frame 'f' asked for a backing in #7A7A7A, which its words don't read on here, so Lamp drew no backing.",
        ])
        #expect(LampDeckPreview.notes("f", [
            V.inkReplaced(asked: "#7A7A7A", drawn: "#111827"), V.backingReplaced(asked: "#7A7A7A", laid: .nothing),
        ]) == ["Frame 'f' asked for ink #7A7A7A on a backing in #7A7A7A, which don't read here, so Lamp used #111827 with no backing."])
        // And an ink kept short beside it is said too.
        #expect(LampDeckPreview.notes("f", [
            V.backingReplaced(asked: "#7A7A7A", laid: .nothing),
            V.inheritedShort(inherited: "#111827", contrast: 4.13, unknownAsked: nil),
        ]).count == 2)
    }

    /// An ink replaced by one that is short too, nothing in the theme
    /// reading at the cover the frame draws, is said to be short as well
    /// as replaced, in render_deck's notes and Studio's line (core's
    /// `replacedShort`; Codex, round 4 on item 8).
    @Test @MainActor func aReplacementThatIsShortTooIsSaid() {
        typealias V = LampPresentationFrameVerdict
        let verdicts = [V.inkReplaced(asked: "#555555", drawn: "#000000"), V.replacedShort(drawn: "#000000", contrast: 3.64)]
        #expect(LampDeckPreview.notes("f", verdicts) == [
            "Frame 'f' asked for ink #555555, which doesn't read here, so Lamp used #000000.",
            "Frame 'f''s words reach only 3.6:1 in #000000 too, at the cover its backing draws; nothing in the theme "
                + "reads better. Choose a ground or backing its words read on.",
        ])
        #expect(SlideStudioFrames.lines(verdicts).ink
            == "Not readable here, and nothing in the theme reads better: Lamp’s #000000 reaches only 3.6:1.")
    }

    /// A shortfall is never written as reaching its target: #F9FAFB on
    /// #747474 is about 4.473:1, said as 4.4, not 4.5, and a rule just under
    /// 3:1 as 2.9, in Studio's lines and render_deck's notes alike.
    @Test @MainActor func aShortfallIsRoundedDown() {
        typealias V = LampPresentationFrameVerdict
        let ink = SlideStudioFrames.lines([V.short(asked: "foreground", drawn: "#F9FAFB", contrast: 4.473, kept: true)]).ink
        #expect(ink == "Reaches only 4.4:1 here, and nothing in the theme reads better.")
        #expect(SlideStudioFrames.lines([V.ruleShort(contrast: 2.97)]).rule?.contains("only 2.9:1") == true)
        #expect(LampDeckPreview.notes("f", [V.inheritedShort(inherited: "#F9FAFB", contrast: 4.473, unknownAsked: nil)])
            .first?.contains("reaches only 4.4:1") == true)
        let rule = LampPresentationFrameTreatment(
            name: "f", text: "#F9FAFB", accent: "#F59E0B", scrim: nil, cover: 0, form: .auto, contrast: 9,
            askedInk: nil, askedColor: nil, usedPreferred: false, treatment: nil, ruleContrast: 2.97
        )
        #expect(LampDeckPreview.shortRuleNotes([rule]).first?.contains("only 2.9:1") == true)
        // A ratio in tenths stays itself, and one a hair short of a tenth
        // is never rounded up to it.
        #expect(LampContrastText.shortfall(2.3) == "2.3" && LampContrastText.shortfall(4.5) == "4.5")
        #expect(LampContrastText.tenths(Double(4.5).nextDown) == 4.4)
        #expect(LampContrastText.tenths(Double(3).nextDown) == 2.9)
        #expect(LampContrastText.tenths(4.5) == 4.5 && LampContrastText.tenths(Double(4.5).nextUp) == 4.5)
    }

    /// render_deck's numbers agree with its notes: #F9FAFB on #747474 is
    /// about 4.475:1, reported as 4.4 in the frame's `contrast` and in the
    /// note beside it, not 4.5 in one and 4.4 in the other.
    @Test @MainActor func renderDecksNumbersAgreeWithItsNotes() async throws {
        let json: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D", "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc8", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "backgroundColor": "#747474",
                "composition": ["frames": [["name": "f", "x": 0.1, "y": 0.1, "width": 0.5, "height": 0.3, "ink": "foreground"]]],
                "blocks": [["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "title", "text": "Grace", "frame": "f"]],
            ]],
        ]
        let drawn = try await LampDeckTools.render(
            deckJSON: JSONSerialization.data(withJSONObject: json), manuscript: nil, libraryRoot: nil,
            slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let slide = try #require((report["slides"] as? [[String: Any]])?.first)
        let contrast = try #require((slide["frames"] as? [[String: Any]])?.first?["contrast"] as? Double)
        #expect(contrast == 4.4)
        let notes = try #require(slide["notes"] as? [String])
        #expect(notes.contains { $0.contains("reaches only 4.4:1") }, "\(notes)")
    }

    /// An ink name Lamp can't read, with a readable colour in its place, is
    /// said to be unknown in Studio's line and render_deck's note, never
    /// unreadable.
    @Test @MainActor func anUnknownInkIsSaidToBeUnknown() {
        typealias V = LampPresentationFrameVerdict
        let own = [V.inkUnknown(asked: "not-a-colour", drawn: "#F9FAFB", inherited: nil)]
        #expect(SlideStudioFrames.lines(own).ink == "‘not-a-colour’ isn’t a colour Lamp knows. Lamp is using #F9FAFB.")
        #expect(LampDeckPreview.notes("f", own) == [
            "Frame 'f' asked for ink 'not-a-colour', which isn't a colour Lamp knows, so Lamp used #F9FAFB.",
        ])
        let slides = [V.inkUnknown(asked: "not-a-colour", drawn: "#F2E6C9", inherited: "#F2E6C9")]
        #expect(SlideStudioFrames.lines(slides).ink
            == "‘not-a-colour’ isn’t a colour Lamp knows. Lamp is using the slide’s ink, #F2E6C9.")
        #expect(LampDeckPreview.notes("f", slides) == [
            "Frame 'f' asked for ink 'not-a-colour', which isn't a colour Lamp knows, so it takes the slide theme's "
                + "foregroundColor #F2E6C9.",
        ])
        #expect(!(SlideStudioFrames.lines(own).ink ?? "").contains("readable"))
    }

    /// Each verdict is said under its own control.
    @Test func eachVerdictHasItsLine() {
        typealias V = LampPresentationFrameVerdict
        #expect(SlideStudioFrames.lines([V.inkReplaced(asked: "#7A7A7A", drawn: "#F9FAFB")])
            == .init(ink: "Not readable here; Lamp is using #F9FAFB."))
        // An unknown name, the slide's ink replaced, and the replacement
        // short too: the name is still said (Codex, round 5 on item 8).
        #expect(SlideStudioFrames.lines([
            V.inheritedInkReplaced(inherited: "#7A7A7A", drawn: "#F9FAFB", unknownAsked: "silver"),
            V.replacedShort(drawn: "#F9FAFB", contrast: 3.64),
        ]).ink == "‘silver’ isn’t a colour Lamp knows. Not readable here, and nothing in the theme reads better: "
            + "Lamp’s #F9FAFB reaches only 3.6:1.")
        #expect(SlideStudioFrames.lines([V.inheritedInkReplaced(inherited: "#7A7A7A", drawn: "#F9FAFB", unknownAsked: nil)]).ink
            == "The slide’s ink, #7A7A7A, is not readable here; Lamp is using #F9FAFB.")
        #expect(SlideStudioFrames.lines([V.short(asked: "foreground", drawn: "#F9FAFB", contrast: 4.21, kept: true)]).ink
            == "Reaches only 4.2:1 here, and nothing in the theme reads better.")
        #expect(SlideStudioFrames.lines([V.short(asked: "nonsense", drawn: "#F9FAFB", contrast: 4.21, kept: false)]).ink?
            .hasPrefix("‘nonsense’ isn’t a colour Lamp knows") == true)
        #expect(SlideStudioFrames.lines([V.inheritedInkReplaced(inherited: "#7A7A7A", drawn: "#F9FAFB", unknownAsked: "silver")]).ink
            == "‘silver’ isn’t a colour Lamp knows. The slide’s ink, #7A7A7A, is not readable here; Lamp is using #F9FAFB.")
        #expect(SlideStudioFrames.lines([V.inheritedShort(inherited: "#111827", contrast: 4.13, unknownAsked: nil)]).ink
            == "The slide’s ink, #111827, reaches only 4.1:1 here, and nothing in the theme reads better.")
        #expect(SlideStudioFrames.lines([V.backingReplaced(asked: "#7A7A7A", laid: .colour("#111827"))])
            == .init(backing: "The words don’t read on this colour here; Lamp is using #111827."))
        #expect(SlideStudioFrames.lines([V.backingReplaced(asked: "#7A7A7A", laid: .nothing)])
            == .init(backing: "The words don’t read on this colour here; Lamp draws no backing."))
        #expect(SlideStudioFrames.lines([V.ruleShort(contrast: 1.74)])
            == .init(rule: "The rule reaches only 1.7:1 where it stands, in every colour Lamp has."))
        #expect(SlideStudioFrames.lines([]) == .init())
    }

    // MARK: Studio doesn't judge readability

    /// Whether a colour reads, and the cover it needs, are the canvas's to
    /// settle (core record 0071): a Studio file that measured contrast or
    /// proposed a cover would show one thing while the slide drew another.
    @Test func noStudioFileMeasuresContrastOrProposesACover() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { file in
                file.pathExtension == "swift"
                    && ["SlideStudio", "PresentationStudio"].contains { file.lastPathComponent.contains($0) }
            }
        #expect(files.contains { $0.lastPathComponent == "SlideStudioFrames.swift" })
        #expect(files.contains { $0.lastPathComponent == "SlideStudioView.swift" })
        var calls: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for call in ["contrast(", "treatment(", "plainLook("] where text.contains(call) {
                calls.append("\(file.lastPathComponent) calls \(call)")
            }
        }
        #expect(calls.isEmpty, "\(calls)")
    }
}
