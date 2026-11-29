import Foundation
import LampCore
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
        #expect(top(SlideStudioFrames.applying(.fit(.frame), toFrame: "top", on: slide)).backing?.fit == "frame")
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
