import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A slide's look in Slide Studio (core record 0077): Deck's, Inverted or
/// Custom, and type by role. Every edit is written in one change, is clean in
/// both deck validators, opens on a phone that knows no slide theme or type,
/// and writes only what core draws as written.
struct SlideStudioLookTests {
    // MARK: Harness

    /// A deck edited through Studio's bindings, each write recorded as the
    /// window records an edit, far enough apart that no two join a burst.
    private final class Editing {
        var deck: LampPresentationDeck
        let history = LampDeckEditHistory()
        var writes = 0
        /// Seconds between writes, as the window's clock would see them.
        let spacing: Double

        init(_ deck: LampPresentationDeck, spacing: Double = 10) {
            self.deck = deck
            self.spacing = spacing
        }

        private func write(_ change: (inout LampPresentationDeck) -> Void) {
            let previous = deck
            change(&deck)
            history.record(previous, at: Date(timeIntervalSinceReferenceDate: Double(writes) * spacing))
            writes += 1
        }

        /// How many undo steps the history holds, taking them all back; and
        /// whether the last takes the deck back to `start`.
        func undoSteps(to start: LampPresentationDeck) -> (count: Int, reachesStart: Bool) {
            var current = deck
            var count = 0
            while let previous = history.undo(from: current) {
                current = previous
                count += 1
            }
            return (count, current == start)
        }

        func slide(_ index: Int) -> Binding<LampPresentationSlide> {
            Binding(get: { self.deck.slides[index] }, set: { value in self.write { $0.slides[index] = value } })
        }

        var deckType: Binding<LampPresentationTypeTokens?> {
            Binding(get: { self.deck.theme.type }, set: { value in self.write { $0.theme.type = value } })
        }
    }

    private static let blocks: [LampPresentationBlock] = [
        .init(kind: .title, text: "Grace"),
        .init(kind: .body, text: "By grace through faith", emphasis: [.init(text: "grace", highlight: "grace")]),
        .init(kind: .citation, text: "Ephesians 2:8"),
    ]

    private static var themes: [LampPresentationTheme] {
        LampPresentationTheme.builtIn.map { theme in
            var theme = theme
            theme.highlights = ["grace": LampPresentationTheme.highlightPalette(of: theme.id)[0]]
            return theme
        }
    }

    /// Slides as a choice finds them: nothing of their own, a ground chosen
    /// alone, inverted, and a theme of their own.
    private static func starts(over theme: LampPresentationTheme) -> [LampPresentationSlide] {
        var inverted = LampPresentationSlide(layout: .titleAndBody, blocks: blocks)
        inverted.setThemeChoice(.inverted, over: theme)
        return [
            LampPresentationSlide(layout: .titleAndBody, blocks: blocks),
            LampPresentationSlide(layout: .titleAndBody, blocks: blocks, backgroundColor: theme.foregroundColor),
            inverted,
            LampPresentationSlide(
                layout: .titleAndBody, blocks: blocks,
                theme: .init(headingTypeface: "system-serif", type: .init(citation: .init(textCase: "small-caps")))
            ),
        ]
    }

    private var scriptURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/LampBibleMacSupport/Resources/AgentSkills/build-lamp-deck/scripts/validate_deck.py"
            )
    }

    /// Everything the deck skill's validator says of `deck`, warnings and
    /// errors alike.
    private func pythonSays(_ deck: LampPresentationDeck) throws -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let deckURL = directory.appendingPathComponent("presentation.lampdeck")
        try JSONEncoder().encode(deck).write(to: deckURL)
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path, deckURL.path]
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        #expect(process.terminationStatus == 0, "validate_deck.py exited \(process.terminationStatus): \(lines)")
        return lines.filter { $0.hasPrefix("WARNING") || $0.hasPrefix("ERROR") }
    }

    /// Clean in both validators, and opened by the phone.
    private func expectClean(_ deck: LampPresentationDeck, _ what: String) throws {
        let swift = LampPresentationDeckValidator.validate(deck, assetExists: { _ in false })
        #expect(swift.isEmpty, "\(what): \(swift.map { "\($0.path): \($0.message)" })")
        let python = try pythonSays(deck)
        #expect(python.isEmpty, "\(what): \(python)")
        // The shipped phone reads it, passing over what it doesn't know;
        // today's model reads back every ground and theme as written.
        let data = try JSONEncoder().encode(deck)
        let shipped = try JSONDecoder().decode(ShippedDeck.self, from: data)
        #expect(shipped.slides.map(\.id) == deck.slides.map(\.id))
        #expect(shipped.slides.map { $0.blocks.map(\.text) } == deck.slides.map { $0.blocks.map(\.text) })
        let read = try JSONDecoder().decode(LampPresentationDeck.self, from: data)
        #expect(read.slides.map(\.backgroundColor) == deck.slides.map(\.backgroundColor))
        #expect(read.slides.map(\.theme) == deck.slides.map(\.theme))
        #expect(read.theme.type == deck.theme.type)
    }

    // MARK: The theme choice

    @Test func eachChoiceIsOneUndoStepCleanInBothValidatorsAndOpensOnThePhone() throws {
        for theme in Self.themes {
            var results: [LampPresentationSlide] = []
            for start in Self.starts(over: theme) {
                for choice in LampPresentationSlideThemeChoice.offered(over: theme) {
                    let before = LampPresentationDeck(title: "D", theme: theme, slides: [start])
                    let editing = Editing(before)
                    StudioSlideLook.choice(editing.slide(0), over: theme).wrappedValue = choice
                    let after = editing.deck
                    #expect(after.slides[0].themeChoice(over: theme) == choice)
                    // Already so, nothing is written; else one write, which
                    // one undo takes back whole.
                    let changed = after != before
                    #expect(editing.writes == (changed ? 1 : 0), "\(theme.id) \(choice): \(editing.writes) writes")
                    if changed {
                        #expect(editing.history.undo(from: after) == before)
                        #expect(!editing.history.canUndo)
                    }
                    if choice == .deck {
                        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(after)) as? [String: Any]
                        let slide = (json?["slides"] as? [[String: Any]])?.first
                        #expect(slide != nil && slide?["theme"] == nil)
                    }
                    // Each its own slide, side by side.
                    var result = after.slides[0]
                    result.id = UUID().uuidString
                    results.append(result)
                }
            }
            // Every result side by side, so the deck skill's validator runs
            // once a theme.
            try expectClean(LampPresentationDeck(title: "D", theme: theme, slides: results), theme.id)
        }
    }

    /// Custom's controls write the slide's own theme one value at a time,
    /// and clearing one leaves the slide Custom: only the choice changes it.
    @Test func customsControlsWriteTheSlidesOwnThemeInOneChangeEach() throws {
        let theme = Self.themes[1]
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: Self.blocks)
        slide.setThemeChoice(.custom, over: theme)
        let editing = Editing(LampPresentationDeck(title: "D", theme: theme, slides: [slide]))
        let binding = editing.slide(0)
        StudioSlideLook.themeValue(\.accentColor, of: binding).wrappedValue = "#1E5A8C"
        StudioSlideLook.highlight("grace", of: binding).wrappedValue = "#3F6B2A"
        StudioSlideLook.themeValue(\.headingTypeface, of: binding).wrappedValue = "system-sans"
        StudioSlideLook.type(of: binding).wrappedValue = StudioTypeEdit.setting(
            weight: .heavy, of: .heading, in: nil
        )
        #expect(editing.writes == 4)
        #expect(editing.deck.slides[0].theme == .init(
            accentColor: "#1E5A8C", headingTypeface: "system-sans", highlights: ["grace": "#3F6B2A"],
            type: .init(heading: .init(weight: "heavy"))
        ))
        try expectClean(editing.deck, "custom")
        for key in [\LampPresentationSlideTheme.accentColor, \.headingTypeface] {
            StudioSlideLook.themeValue(key, of: binding).wrappedValue = nil
        }
        StudioSlideLook.highlight("grace", of: binding).wrappedValue = nil
        StudioSlideLook.type(of: binding).wrappedValue = nil
        #expect(editing.deck.slides[0].theme == LampPresentationSlideTheme(highlights: [:]))
        #expect(editing.deck.slides[0].themeChoice(over: theme) == .custom)
        try expectClean(editing.deck, "custom, cleared")
    }

    /// An inverted slide made Custom draws exactly as it did, its accent and
    /// so a duotone's included, and taking back an accent set in Custom
    /// leaves it Custom, its controls still there.
    /// A Custom theme an agent wrote, with no highlights: taking back its
    /// accent in Studio leaves it Custom, not Inverted's shape.
    @Test func anAgentsCustomThemeStaysCustomWhenItsAccentIsTakenBack() {
        let theme = Self.themes[1]
        let slide = LampPresentationSlide(
            layout: .titleAndBody, blocks: Self.blocks, backgroundColor: theme.foregroundColor,
            theme: .init(foregroundColor: theme.backgroundColor, accentColor: "#F2B66D")
        )
        let editing = Editing(LampPresentationDeck(title: "D", theme: theme, slides: [slide]))
        #expect(editing.deck.slides[0].themeChoice(over: theme) == .custom)
        StudioSlideLook.themeValue(\.accentColor, of: editing.slide(0)).wrappedValue = nil
        #expect(editing.deck.slides[0].themeChoice(over: theme) == .custom)
        #expect(editing.deck.slides[0].drawnTheme(over: theme) == LampPresentationSlide(
            layout: .titleAndBody, backgroundColor: theme.foregroundColor, theme: .init(foregroundColor: theme.backgroundColor)
        ).drawnTheme(over: theme))
    }

    /// "Use the Deck's" is offered on a highlight only where the deck gives
    /// it, so it never takes away a highlight something on the slide names.
    @Test func onlyADeckHighlightOffersTheDecksColour() {
        let theme = Self.themes[1]
        #expect(StudioSlideLook.offersDeckColour(forHighlight: "grace", over: theme))
        #expect(!StudioSlideLook.offersDeckColour(forHighlight: "hope", over: theme))
        var plain = theme
        plain.highlights = nil
        #expect(!StudioSlideLook.offersDeckColour(forHighlight: "grace", over: plain))
    }

    @Test func anUnsetHighlightShowsWhatTheGroundDraws() {
        // Parchment's blue on its own dark words' colour doesn't read, so
        // the slide draws its words' colour there, and the well says so.
        let theme = Self.themes[1]
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: Self.blocks)
        slide.setThemeChoice(.inverted, over: theme)
        slide.setThemeChoice(.custom, over: theme)
        let shown = StudioSlideLook.shownHighlight("grace", on: slide, over: theme)
        #expect(shown != theme.highlights?["grace"])
        #expect(shown == slide.groundInk(over: theme)?.text)
    }

    @Test func invertedMadeCustomDrawsTheSameAndStaysCustom() throws {
        for theme in Self.themes {
            var inverted = LampPresentationSlide(layout: .titleAndBody, blocks: Self.blocks)
            inverted.setThemeChoice(.inverted, over: theme)
            let editing = Editing(LampPresentationDeck(title: "D", theme: theme, slides: [inverted]))
            let binding = editing.slide(0)
            StudioSlideLook.choice(binding, over: theme).wrappedValue = .custom
            #expect(editing.deck.slides[0].drawnTheme(over: theme) == inverted.drawnTheme(over: theme), "\(theme.id)")
            #expect(editing.deck.slides[0].groundInk(over: theme) == inverted.groundInk(over: theme))
            let accent = StudioSlideLook.themeValue(\.accentColor, of: binding)
            accent.wrappedValue = theme.backgroundColor
            accent.wrappedValue = nil
            #expect(StudioSlideLook.choice(binding, over: theme).wrappedValue == .custom, "\(theme.id)")
            StudioSlideLook.highlight("grace", of: binding).wrappedValue = nil
            #expect(StudioSlideLook.choice(binding, over: theme).wrappedValue == .custom)
            // An unset highlight's well shows what the slide draws on its
            // own ground: where the deck's doesn't read there, Lamp's choice.
            let slide = editing.deck.slides[0]
            let drawn = try #require(slide.groundInk(over: theme)?.highlights["grace"])
            #expect(StudioSlideLook.shownHighlight("grace", on: slide, over: theme) == drawn)
            try expectClean(editing.deck, "\(theme.id) inverted, made custom")
        }
    }

    // MARK: Undo

    /// A Custom slide edited through the window's one history, each write a
    /// fifth of a second after the last: quicker than a burst's pause.
    private static func quickEditing() -> (Editing, LampPresentationDeck, LampPresentationTheme) {
        let theme = themes[1]
        var slide = LampPresentationSlide(layout: .titleAndBody, blocks: blocks)
        slide.setThemeChoice(.custom, over: theme)
        let start = LampPresentationDeck(title: "D", theme: theme, slides: [slide])
        return (Editing(start, spacing: 0.2), start, theme)
    }

    @Test func twoQuickWellsAreTwoUndoSteps() {
        let (editing, start, _) = Self.quickEditing()
        let slide = editing.slide(0)
        StudioSlideLook.well(StudioSlideLook.themeValue(\.foregroundColor, of: slide), id: "slide/s/words", history: editing.history)
            .wrappedValue = "#111111"
        StudioSlideLook.well(StudioSlideLook.themeValue(\.accentColor, of: slide), id: "slide/s/accent", history: editing.history)
            .wrappedValue = "#1E5A8C"
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 2 && steps.reachesStart, "\(steps)")
    }

    @Test func twoQuickMenuPicksAreTwoUndoSteps() {
        let (editing, start, _) = Self.quickEditing()
        let tokens = StudioSlideLook.type(of: editing.slide(0))
        StudioTypeControls.weight(of: .heading, in: tokens, history: editing.history).wrappedValue = .heavy
        StudioTypeControls.textCase(of: .heading, in: tokens, history: editing.history).wrappedValue = .uppercase
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 2 && steps.reachesStart, "\(steps)")
    }

    /// Five presses on one stepper are one step; a press on another field,
    /// or the reset beside it, is a step of its own.
    @Test func oneStepperRunIsOneUndoStep() {
        let (editing, start, _) = Self.quickEditing()
        let tokens = StudioSlideLook.type(of: editing.slide(0))
        func stepper(_ number: StudioTypeEdit.Number, _ role: LampPresentationTypeRole?) -> Binding<Double> {
            StudioTypeControls.number(number, of: role, in: tokens, beneath: [], scope: "slide/s/type", history: editing.history)
        }
        let tracking = stepper(.tracking, .heading)
        for _ in 0..<5 { tracking.wrappedValue += StudioTypeEdit.Number.tracking.step }
        #expect(editing.deck.slides[0].theme?.type?.heading?.tracking == 0.05)
        var steps = editing.undoSteps(to: start)
        #expect(steps.count == 1 && steps.reachesStart, "\(steps)")

        let (other, otherStart, _) = Self.quickEditing()
        let otherTokens = StudioSlideLook.type(of: other.slide(0))
        let heading = StudioTypeControls.number(.tracking, of: .heading, in: otherTokens, beneath: [], scope: "slide/s/type", history: other.history)
        let citation = StudioTypeControls.number(.tracking, of: .citation, in: otherTokens, beneath: [], scope: "slide/s/type", history: other.history)
        heading.wrappedValue += 0.01
        heading.wrappedValue += 0.01
        citation.wrappedValue += 0.01
        StudioTypeControls.reset(.tracking, of: .heading, in: otherTokens, history: other.history)
        steps = other.undoSteps(to: otherStart)
        #expect(steps.count == 3 && steps.reachesStart, "\(steps)")
    }

    /// The theme choice and a well's reset are each a step, however soon.
    @Test func aChoiceAndAResetAreStepsOfTheirOwn() {
        let (editing, start, theme) = Self.quickEditing()
        let slide = editing.slide(0)
        StudioSlideLook.chosen(StudioSlideLook.themeValue(\.headingTypeface, of: slide), history: editing.history)
            .wrappedValue = "system-serif"
        StudioSlideLook.chosen(StudioSlideLook.themeValue(\.headingTypeface, of: slide), history: editing.history)
            .wrappedValue = nil
        StudioSlideLook.choice(slide, over: theme, history: editing.history).wrappedValue = .inverted
        StudioSlideLook.choice(slide, over: theme, history: editing.history).wrappedValue = .deck
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 4 && steps.reachesStart, "\(steps)")
    }

    /// Switching a comparison off, which drops its mode with it, is a step of
    /// its own however soon it follows a notes edit (Codex, round 1 on item 3).
    @Test func switchingAComparisonOffIsAStepOfItsOwn() {
        let columns: [LampPresentationBlock] = [.init(kind: .body, text: "his only Son"), .init(kind: .body, text: "his one Son")]
        let start = LampPresentationDeck(title: "D", slides: [
            .init(layout: .twoColumn, blocks: columns, variant: .comparison, compare: .majority),
        ])
        let editing = Editing(start, spacing: 0.2)
        let slide = editing.slide(0)
        // Typed, as the notes field writes: no interaction of its own.
        slide.wrappedValue.speakerNotes = "Read them through"
        StudioFormEdit.marks(slide, history: editing.history).wrappedValue = false
        #expect(editing.deck.slides[0].variant == nil && editing.deck.slides[0].compare == nil)
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 2 && steps.reachesStart, "\(steps)")
    }

    /// Choosing a layout that has no comparison drops it and its mode in the
    /// layout's own write, a step of its own however soon it follows a
    /// notes edit (Codex, round 2 on item 3).
    @Test func aLayoutPickIsAStepOfItsOwnThatDropsTheComparison() {
        let columns: [LampPresentationBlock] = [.init(kind: .body, text: "his only Son"), .init(kind: .body, text: "his one Son")]
        let start = LampPresentationDeck(title: "D", slides: [
            .init(layout: .twoColumn, blocks: columns, variant: .comparison, compare: .majority),
        ])
        let editing = Editing(start, spacing: 0.2)
        let slide = editing.slide(0)
        slide.wrappedValue.speakerNotes = "Read them through"
        StudioFormEdit.layout(slide, history: editing.history).wrappedValue = .titleAndBody
        #expect(editing.deck.slides[0].layout == .titleAndBody)
        #expect(editing.deck.slides[0].variant == nil && editing.deck.slides[0].compare == nil)
        #expect(editing.writes == 2)
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 2 && steps.reachesStart, "\(steps)")
    }

    /// A title slide's Form is a choice too.
    @Test func aFormPickIsAStepOfItsOwn() {
        let start = LampPresentationDeck(title: "D", slides: [.init(layout: .title, blocks: [.init(kind: .title, text: "Grace")])])
        let editing = Editing(start, spacing: 0.2)
        let slide = editing.slide(0)
        slide.wrappedValue.speakerNotes = "Pause"
        StudioFormEdit.form(slide, history: editing.history).wrappedValue = .statement
        #expect(editing.deck.slides[0].variant == .statement)
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 2 && steps.reachesStart, "\(steps)")
    }

    /// Picking Statement or Word on a title slide that carries a
    /// comparison's mode clears the mode in the same write, one step to undo
    /// (Codex, round 3 on item 3).
    @Test func aFormPickClearsAComparisonsModeInItsStep() {
        let start = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [.init(kind: .title, text: "Grace")], compare: .majority),
        ])
        let editing = Editing(start, spacing: 0.2)
        let slide = editing.slide(0)
        slide.wrappedValue.speakerNotes = "Pause"
        StudioFormEdit.form(slide, history: editing.history).wrappedValue = .word
        #expect(editing.deck.slides[0].variant == .word && editing.deck.slides[0].compare == nil)
        #expect(editing.writes == 2)
        let steps = editing.undoSteps(to: start)
        #expect(steps.count == 2 && steps.reachesStart, "\(steps)")
        // A comparison keeps its mode; any other form drops it.
        let compared = LampPresentationSlide(layout: .twoColumn, blocks: [], variant: .comparison, compare: .each)
        #expect(StudioFormEdit.setting(.comparison, on: compared).compare == .each)
        for form in [nil, LampPresentationSlideVariant.none, .statement, .word] {
            #expect(StudioFormEdit.setting(form, on: compared).compare == nil, "\(String(describing: form))")
        }
    }

    /// `StudioFormEdit.setting` is the one place Studio writes a slide's
    /// `variant`: a new write elsewhere could leave `compare` behind, as
    /// three review rounds found (Codex, round 3 on item 3).
    @Test func onlyTheFormEditWritesAVariant() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac")
        var writes: [String] = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.components(separatedBy: .newlines).enumerated()
            where line.range(of: #"\.variant\s*=[^=]"#, options: .regularExpression) != nil {
                writes.append("\(url.lastPathComponent):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(writes.count == 1 && writes.first?.hasSuffix("edited.variant = variant") == true, "\(writes)")
    }

    /// A value the deck gave that Lamp couldn't read stops being warned of
    /// once Studio writes that field; one it gave elsewhere still is.
    @Test func anEditClearsTheUnreadableFieldItWritesAndKeepsTheRest() throws {
        let theme = Self.themes[1]
        var deck = LampPresentationDeck(title: "D", theme: theme, slides: [
            .init(layout: .titleAndBody, blocks: Self.blocks, theme: .init(typeface: "system-serif")),
        ])
        deck.theme.type = .init(heading: .init(weight: "bold"))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(deck)) as? [String: Any])
        var deckTheme = try #require(object["theme"] as? [String: Any])
        deckTheme["type"] = ["heading": ["weight": false, "case": 3]]
        object["theme"] = deckTheme
        var slides = try #require(object["slides"] as? [[String: Any]])
        slides[0]["theme"] = ["typeface": "system-serif", "type": 5, "accentColor": 9, "highlights": ["grace": 4]]
        object["slides"] = slides
        let read = try JSONDecoder().decode(LampPresentationDeck.self, from: JSONSerialization.data(withJSONObject: object))
        func warned(_ deck: LampPresentationDeck) -> Set<String> {
            Set(LampPresentationDeckValidator.validate(deck).filter { $0.severity == .warning }.map(\.path))
        }
        let before = warned(read)
        let edited: Set = ["theme.type.heading.weight", "slides[0].theme.type", "slides[0].theme.highlights.grace"]
        let kept: Set = ["theme.type.heading.case", "slides[0].theme.accentColor"]
        #expect(before.isSuperset(of: edited.union(kept)), "\(before.sorted())")

        let editing = Editing(read)
        StudioTypeEdit.weight(of: .heading, in: editing.deckType).wrappedValue = .semibold
        StudioSlideLook.type(of: editing.slide(0)).wrappedValue = .init(body: .init(weight: "medium"))
        StudioSlideLook.highlight("grace", of: editing.slide(0)).wrappedValue = "#3F6B2A"
        let after = warned(editing.deck)
        #expect(after.isDisjoint(with: edited), "\(after.sorted())")
        #expect(after.isSuperset(of: kept), "\(after.sorted())")
    }

    // MARK: Type controls

    /// Every value a control offers, as it writes it: each weight and case
    /// a role takes, and a stepper walked from where it rests to each end of
    /// core's range and pressed once more there.
    private static func everyEdit(
        from start: LampPresentationTypeTokens?, beneath: [LampPresentationTypeTokens?]
    ) -> [(String, LampPresentationTypeTokens?, (LampPresentationTypeTokens?) -> Bool)] {
        var edits: [(String, LampPresentationTypeTokens?, (LampPresentationTypeTokens?) -> Bool)] = []
        for role in LampPresentationTypeRole.allCases {
            for weight in StudioTypeEdit.weights(for: role) {
                let written = StudioTypeEdit.setting(weight: weight, of: role, in: start)
                edits.append(("\(role) \(weight)", written, { $0?[role]?.drawnWeight(as: role) == weight }))
            }
            for textCase in StudioTypeEdit.cases(for: role) {
                let written = StudioTypeEdit.setting(textCase: textCase, of: role, in: start)
                edits.append(("\(role) \(textCase)", written, { $0?[role]?.drawnCase(as: role) == textCase }))
            }
        }
        let numbers: [(StudioTypeEdit.Number, LampPresentationTypeRole?)] =
            LampPresentationTypeRole.allCases.flatMap { role in StudioTypeEdit.numbers(for: role).map { ($0, Optional(role)) } }
            + [(.scale, nil)]
        for (number, role) in numbers {
            for direction in [1.0, -1.0] {
                var tokens = start
                // As a stepper does: one step from the value shown, held to
                // the range, until the end and once past it.
                for _ in 0..<400 {
                    let shown = StudioTypeEdit.drawn(number, of: role, in: tokens)
                        ?? StudioTypeEdit.underneath(number, of: role, in: tokens, beneath: beneath)
                    let next = min(max(shown + direction * number.step, number.range.lowerBound), number.range.upperBound)
                    tokens = StudioTypeEdit.setting(number, to: next, of: role, in: tokens)
                    let written: Double? = switch number {
                    case .tracking: role.flatMap { tokens?[$0]?.tracking }
                    case .leading: role.flatMap { tokens?[$0]?.leading }
                    case .scale: tokens?.scale
                    }
                    edits.append(("\(role.map(\.rawValue) ?? "frame") \(number) \(next)", tokens, { read in
                        // Drawn exactly as written: never clamped, never absent.
                        let type = LampPresentationResolvedType(read)
                        let drawn = switch number {
                        case .tracking: type[role ?? .heading].tracking
                        case .leading: type[role ?? .body].leading
                        case .scale: type.scale
                        }
                        return written != nil && drawn == written
                    }))
                    if shown == (direction > 0 ? number.range.upperBound : number.range.lowerBound) { break }
                }
                #expect(StudioTypeEdit.drawn(number, of: role, in: tokens) == (direction > 0 ? number.range.upperBound : number.range.lowerBound))
            }
        }
        return edits
    }

    @Test func theTypeControlsWriteOnlyWhatCoreDrawsAsWritten() throws {
        let deckType = LampPresentationTypeTokens(heading: .init(weight: "bold"), body: .init(leading: 0.2), scale: 2)
        let layers: [(LampPresentationTypeTokens?, [LampPresentationTypeTokens?])] = [
            (nil, []),
            (deckType, []),
            (nil, [deckType]),
        ]
        for (start, beneath) in layers {
            let edits = Self.everyEdit(from: start, beneath: beneath)
            func deckTheme(_ type: LampPresentationTypeTokens?) -> LampPresentationTheme {
                var theme = Self.themes[0]
                theme.type = type
                return theme
            }
            #expect(edits.count > 100)
            for (what, tokens, drawnAsWritten) in edits {
                // Through the file and back, as a phone or the next Studio reads it.
                let read = try tokens.map { try JSONDecoder().decode(LampPresentationTypeTokens.self, from: JSONEncoder().encode($0)) }
                #expect(drawnAsWritten(read), "\(what) is not drawn as written: \(String(describing: tokens))")
                #expect(read?.unreadable.isEmpty ?? true)
                for role in LampPresentationTypeRole.allCases {
                    #expect(read?[role]?.unreadable.isEmpty ?? true)
                    // Nothing a role isn't set by.
                    if !role.takesCase { #expect(read?[role]?.textCase == nil, "\(what)") }
                    if !role.takesTracking { #expect(read?[role]?.tracking == nil, "\(what)") }
                    if !role.takesLeading { #expect(read?[role]?.leading == nil, "\(what)") }
                }
            }
            // Every edit on a slide of its own: a slide's own theme's type,
            // and the deck's.
            let slides = edits.map { _, tokens, _ in
                LampPresentationSlide(layout: .titleAndBody, blocks: Self.blocks, theme: .init(type: tokens))
            }
            try expectClean(
                LampPresentationDeck(title: "D", theme: Self.themes[0], slides: slides),
                "slide type from \(String(describing: start))"
            )
            for (what, tokens, _) in edits {
                let swift = LampPresentationDeckValidator.validate(
                    LampPresentationDeck(title: "D", theme: deckTheme(tokens), slides: [.init(layout: .titleAndBody, blocks: Self.blocks)]),
                    assetExists: { _ in false }
                )
                #expect(swift.isEmpty, "deck \(what): \(swift.map(\.message))")
            }
        }
    }

    /// A label's controls show, step from and reset to what the canvas draws:
    /// where the label gives no weight or leading, the body's, from this layer
    /// as well as those beneath (core record 0104; Codex, round 1 on item 3).
    @Test func aLabelsControlsShowAndResetToWhatTheCanvasDraws() {
        let deck = LampPresentationTypeTokens(body: .init(weight: "medium", leading: 0.3))
        var tokens: LampPresentationTypeTokens? = deck
        let binding = Binding(get: { tokens }, set: { tokens = $0 })
        // On the deck's own layer the label draws its body's 0.30.
        #expect(LampPresentationResolvedType(tokens).label.leading == 0.3)
        let leading = StudioTypeEdit.number(.leading, of: .label, in: binding, beneath: [])
        #expect(leading.wrappedValue == 0.3)
        leading.wrappedValue += StudioTypeEdit.Number.leading.step
        #expect(tokens?.label?.leading == 0.31)
        // Its reset goes back to the body's, and so does its weight's.
        #expect(StudioTypeEdit.underneath(.leading, of: .label, in: tokens, beneath: []) == 0.3)
        #expect(StudioTypeEdit.weightUnderneath(of: .label, in: tokens, beneath: []) == .medium)
        #expect(StudioTypeEdit.takesTheBodys("leading", of: .label, beneath: []))
        // A slide over that deck reads the deck's body.
        #expect(StudioTypeEdit.underneath(.leading, of: .label, in: nil, beneath: [deck]) == 0.3)
        // A label the deck gives stands over the slide's body, as drawn.
        let labelled = LampPresentationTypeTokens(label: .init(leading: 0.2))
        let slide = LampPresentationTypeTokens(body: .init(leading: 0.4))
        #expect(LampPresentationResolvedType(labelled, slide).label.leading == 0.2)
        #expect(StudioTypeEdit.underneath(.leading, of: .label, in: slide, beneath: [labelled]) == 0.2)
        #expect(!StudioTypeEdit.takesTheBodys("leading", of: .label, beneath: [labelled]))
        // Another role reads only the layers beneath, as before.
        #expect(StudioTypeEdit.underneath(.leading, of: .body, in: slide, beneath: [deck]) == 0.3)
        #expect(StudioTypeEdit.underneath(.tracking, of: .heading, in: nil, beneath: [.init(heading: .init(tracking: 0.1))]) == 0.1)
    }

    /// Each control is one write, and taking every value back leaves no
    /// `type` at all.
    @Test func eachTypeControlIsOneWriteAndClearingLeavesNoType() throws {
        let editing = Editing(LampPresentationDeck(title: "D", slides: [.init(layout: .title, blocks: [Self.blocks[0]])]))
        let tokens = editing.deckType
        StudioTypeEdit.weight(of: .citation, in: tokens).wrappedValue = .semibold
        StudioTypeEdit.textCase(of: .heading, in: tokens).wrappedValue = .smallCaps
        let tracking = StudioTypeEdit.number(.tracking, of: .heading, in: tokens, beneath: [])
        tracking.wrappedValue = tracking.wrappedValue + StudioTypeEdit.Number.tracking.step
        StudioTypeEdit.number(.scale, of: nil, in: tokens, beneath: []).wrappedValue = 2.04
        #expect(editing.writes == 4)
        #expect(editing.deck.theme.type == .init(
            heading: .init(textCase: "small-caps", tracking: 0.01), citation: .init(weight: "semibold"), scale: 2.04
        ))
        // A weight a role isn't set in, or a case on body text, isn't written.
        #expect(StudioTypeEdit.setting(weight: .heavy, of: .body, in: nil) == nil)
        #expect(StudioTypeEdit.setting(textCase: .uppercase, of: .body, in: nil) == nil)
        #expect(StudioTypeEdit.setting(.leading, to: 0.3, of: .heading, in: nil) == nil)
        #expect(StudioTypeEdit.setting(.tracking, to: 9, of: .citation, in: nil)?.citation?.tracking == LampPresentationResolvedType.trackings.upperBound)
        StudioTypeEdit.weight(of: .citation, in: tokens).wrappedValue = nil
        StudioTypeEdit.textCase(of: .heading, in: tokens).wrappedValue = nil
        tokens.wrappedValue = StudioTypeEdit.setting(.tracking, to: nil, of: .heading, in: tokens.wrappedValue)
        tokens.wrappedValue = StudioTypeEdit.setting(.scale, to: nil, of: nil, in: tokens.wrappedValue)
        #expect(editing.deck.theme.type == nil)
        let json = String(decoding: try JSONEncoder().encode(editing.deck), as: UTF8.self)
        #expect(!json.contains(#""type""#))
        #expect(editing.history.undo(from: editing.deck)?.theme.type == .init(scale: 2.04))
    }

    // MARK: The shipped phone

    /// The shapes today's shipped phone reads a deck in, and nothing more;
    /// as core's frozen copy (`LampPresentationSlideThemeTests`).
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
    }
}

/// Slide Studio's form edits drop a comparison's mode with the comparison
/// (core record 0105): Studio has no control for it, so one left behind
/// would be warned of with no way to clear it.
struct SlideStudioFormEditTests {
    private static let columns: [LampPresentationBlock] = [
        .init(kind: .body, text: "his only Son"), .init(kind: .body, text: "his one Son"), .init(kind: .body, text: "his Son"),
    ]

    private static func compareWarnings(_ slide: LampPresentationSlide) -> [String] {
        LampPresentationDeckValidator.validate(LampPresentationDeck(title: "D", slides: [slide]))
            .map(\.path).filter { $0.hasSuffix(".compare") }
    }

    @Test func switchingTheComparisonOffDropsItsMode() {
        let compared = LampPresentationSlide(layout: .twoColumn, blocks: Self.columns, variant: .comparison, compare: .majority)
        let off = StudioFormEdit.marking(false, on: compared)
        #expect(off.variant == nil && off.compare == nil)
        #expect(Self.compareWarnings(off).isEmpty)
        // Switched on, it marks as the first does until an agent asks more.
        let on = StudioFormEdit.marking(true, on: off)
        #expect(on.variant == .comparison && on.drawnComparisonMode == .first)
        // Switched on where it is already on, its mode is kept.
        #expect(StudioFormEdit.marking(true, on: compared).compare == .majority)
    }

    @Test func aLayoutWithoutTheComparisonDropsItAndItsMode() throws {
        let compared = LampPresentationSlide(layout: .twoColumn, blocks: Self.columns, variant: .comparison, compare: .each)
        #expect(StudioFormEdit.choosing(.twoColumn, for: compared) == compared)
        let dropped = StudioFormEdit.choosing(.titleAndBody, for: compared)
        #expect(dropped.layout == .titleAndBody && dropped.variant == nil && dropped.compare == nil)
        #expect(Self.compareWarnings(dropped).isEmpty)
        // A form the new layout has is kept.
        let statement = LampPresentationSlide(layout: .title, blocks: [.init(kind: .title, text: "A")], variant: .statement)
        #expect(StudioFormEdit.choosing(.closing, for: statement).variant == .statement)
    }
}

/// The next slide a presenter sends a remote: a comparison goes with its
/// marks written in as emphasis, laid out and arranged alike, so a remote
/// built before `compare` marks it as the room will see it (core record
/// 0105).
struct SlidePresentationNextSlideTests {
    @Test func aComparisonGoesToTheRemoteWithItsMarksWrittenIn() throws {
        let blocks: [LampPresentationBlock] = [
            .init(id: "a", kind: .scripture, text: "his only begotten Son", frame: "a"),
            .init(id: "b", kind: .scripture, text: "his only Son", frame: "b"),
            .init(id: "c", kind: .scripture, text: "his only Son", frame: "c"),
        ]
        var slide = LampPresentationSlide(layout: .twoColumn, blocks: blocks, variant: .comparison, compare: .majority)
        let laidOut = try #require(SlidePresentationView.sentNext(slide).slide)
        #expect(laidOut.variant == nil && laidOut.compare == nil)
        #expect(laidOut.blocks.first { $0.id == "a" }?.emphasis?.map(\.text) == ["begotten"])
        #expect(SlidePresentationView.sentNext(slide).composed == nil)
        slide.composition = .init(frames: ["a", "b", "c"].enumerated().map { index, name in
            .init(name: name, x: 0.05 + 0.32 * Double(index), y: 0.1, width: 0.3, height: 0.8)
        })
        let arranged = SlidePresentationView.sentNext(slide)
        #expect(arranged.composed == slide.comparisonProjection)
        #expect(arranged.slide?.variant == nil && arranged.slide?.compare == nil)
        #expect(SlidePresentationView.sentNext(nil).slide == nil)
    }

    /// Up Next leaves out a framed design's still, as the slide is sent when
    /// it arrives (core record 0127; Codex, round 1 on item 8).
    @Test func aFramedDesignsStillIsLeftOutOfUpNext() throws {
        var slide = LampPresentationSlide(
            layout: .titleAndBody,
            blocks: [
                .init(id: "old", kind: .image, assetPath: "Assets/still.png", altText: "S", placement: .background),
                .init(id: "t", kind: .title, text: "Steps", frame: "f"),
            ],
            composition: .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.3)])
        )
        slide.design = .init(still: "Assets/still.png", drawn: .init(with: "w", frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.3)]))
        let next = SlidePresentationView.sentNext(slide)
        #expect(next.slide?.blocks.contains { $0.isBackground } == false)
        #expect(next.slide == LampPresentationRemoteState.sent(slide, at: 0).slide)
    }
}
