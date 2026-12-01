import AppKit
import Foundation
import LampCore
import LampPresentationUI
import Testing
@testable import LampBibleMacSupport

/// Checking and deriving a deck from its text, with no folder and no `python3`.
///
/// This is what the skill could not do before: an app with no working
/// directory could not run it at all, and a Mac without the developer tools
/// has no `python3` to run the validator with — so the check was already
/// failing inside Lamp's own workspace.
struct DeckToolTests {
    /// A conforming deck, close to the skill's own example. Two slides, so a
    /// report has somewhere to disagree with itself.
    private func deckJSON(
        title: String = "Living Hope",
        notesSource: String? = nil,
        notesAnchor: String? = nil,
        chart: [String: Any]? = nil,
        bareChartBlock: Bool = false,
        alsoAnImage: Bool = false
    ) -> Data {
        var deck: [String: Any] = [
            "schemaVersion": 1,
            "id": "60910124-99b3-48ca-9310-11c63ed118c0",
            "title": title,
            "aspectRatio": "widescreen",
            // Required, and taken from the skill's own example so the fixture
            // is a deck Lamp would really accept.
            "theme": [
                "id": "lamp-dark",
                "accentColor": "#F59E0B",
                "backgroundColor": "#111827",
                "foregroundColor": "#F9FAFB",
                "typeface": "system-serif",
            ],
            "source": ["id": "60910124-99b3-48ca-9310-11c63ed118c1", "kind": "devotional"],
            "slides": [
                [
                    "id": "3b184129-31c5-48c8-962e-fe79e2862cc8",
                    "layout": "title",
                    "isHidden": false,
                    "speakerNotes": "Welcome the audience and set the question.",
                    "blocks": [
                        [
                            "id": "3921b8a7-335a-4424-945b-bcb9d949bd64",
                            "kind": "title",
                            "text": title,
                        ],
                    ],
                ] as [String: Any],
                [
                    "id": "aa184129-31c5-48c8-962e-fe79e2862cc9",
                    "layout": "title-and-body",
                    "isHidden": false,
                    "speakerNotes": "",
                    "blocks": [
                        [
                            "id": "bb21b8a7-335a-4424-945b-bcb9d949bd65",
                            "kind": "title",
                            "text": "The question",
                        ],
                        [
                            "id": "cc21b8a7-335a-4424-945b-bcb9d949bd66",
                            "kind": "body",
                            "text": "What does a living hope ask of us today?",
                        ],
                    ],
                    "notesAnchor": notesAnchor,
                ].compactMapValues { $0 } as [String: Any],
            ],
        ]
        if let notesSource { deck["speakerNotesSource"] = notesSource }
        // On the *second* slide, so a chart issue has to be filed under slide
        // two rather than wherever a zero-based path happens to land.
        if chart != nil || bareChartBlock, var slides = deck["slides"] as? [[String: Any]] {
            var blocks = slides[1]["blocks"] as? [[String: Any]] ?? []
            var block: [String: Any] = [
                "id": "dd21b8a7-335a-4424-945b-bcb9d949bd67",
                "kind": "chart",
                "text": "Where it is found",
            ]
            // Without `chart`, which is the error both validators report.
            if let chart { block["chart"] = chart }
            // A picture too, so the chart has to compete for the one slot a
            // slide gives either of them.
            if alsoAnImage {
                blocks.append([
                    "id": "ee21b8a7-335a-4424-945b-bcb9d949bd68",
                    "kind": "image",
                    "text": "",
                    "assetPath": "Assets/olive-grove.jpg",
                    "altText": "An olive grove at dusk",
                ])
            }
            blocks.append(block)
            slides[1]["blocks"] = blocks
            deck["slides"] = slides
        }
        return try! JSONSerialization.data(withJSONObject: deck, options: [.sortedKeys])
    }

    /// A chart source naming a key and a translation, with no values yet —
    /// which is what an agent writes.
    private func chartSource(
        strongs: String = "G26",
        translationID: String = "ESVs",
        by: String = "section",
        measure: String = "occurrences",
        style: String? = nil
    ) -> [String: Any] {
        var chart: [String: Any] = [
            "source": ["strongs": strongs, "translationID": translationID],
            "by": by,
            "measure": measure,
        ]
        if let style { chart["style"] = style }
        return chart
    }

    /// Stands in for a library, so the chart reporting can be tested without
    /// one holding Strong's-tagged translations. It fills every chart with one
    /// value and reports whatever issues it was given.
    private func chartWorker(
        value: Double = 71,
        issues: [LampPresentationDeckIssue] = []
    ) -> LampDeckChartWorker {
        { deck in
            var filled = deck
            var changed = false
            for slideIndex in filled.slides.indices {
                for blockIndex in filled.slides[slideIndex].blocks.indices
                where filled.slides[slideIndex].blocks[blockIndex].kind == .chart {
                    filled.slides[slideIndex].blocks[blockIndex].chart?.values = [
                        .init(label: "Paul’s Letters", value: value, standing: .more),
                    ]
                    changed = true
                }
            }
            return LampPresentationChartReport(
                deck: filled, issues: issues, changed: changed
            )
        }
    }

    // MARK: - Validate

    @Test func aconformingDeckValidates() throws {
        let report = LampDeckTools.validate(deckJSON: deckJSON())

        #expect(report.valid)
        #expect(report.errorCount == 0)
        #expect(report.deckTitle == "Living Hope")
        #expect(report.slideCount == 2)
    }

    /// "This is not a deck" is the most useful validation result there is, so
    /// it comes back as a report rather than a thrown error an agent cannot
    /// read.
    @Test func somethingThatIsNotADeckIsReportedNotThrown() {
        for rubbish in [Data("{ not json".utf8), Data("{}".utf8), Data()] {
            let report = LampDeckTools.validate(deckJSON: rubbish)
            #expect(report.valid == false)
            #expect(report.errorCount >= 1)
            #expect(report.issues.isEmpty == false, "a refusal has to say something")
        }
    }

    /// A deck being written by hand is missing a key far more often than it
    /// is malformed, and the format requires several a writer would take for
    /// optional. Saying only "this is not a deck" leaves the agent to guess
    /// which of them it is.
    @Test func amissingFieldIsNamedRatherThanCalledMalformed() throws {
        var deck = try #require(
            try JSONSerialization.jsonObject(with: deckJSON()) as? [String: Any]
        )
        var slides = try #require(deck["slides"] as? [[String: Any]])
        slides[1].removeValue(forKey: "speakerNotes")
        deck["slides"] = slides

        let report = LampDeckTools.validate(
            deckJSON: try JSONSerialization.data(withJSONObject: deck)
        )

        #expect(report.valid == false)
        let issue = try #require(report.issues.first)
        #expect(issue.path == "slides[1].speakerNotes")
        #expect(issue.message.contains("missing"))
    }

    /// Decoding stops at the first fault, so a deck short of two required
    /// fields is told about one of them and has to come back — where
    /// `validate_deck.py` walks the whole deck and lists both.
    ///
    /// Pinned rather than merely written down: if core's decoder ever fills
    /// defaults and lets the validator report these properly, this fails, and
    /// that is the moment to stop saying "one at a time".
    @Test func adeckShortOfTwoFieldsIsToldAboutOne() throws {
        var deck = try #require(
            try JSONSerialization.jsonObject(with: deckJSON()) as? [String: Any]
        )
        var slides = try #require(deck["slides"] as? [[String: Any]])
        slides[1].removeValue(forKey: "speakerNotes")
        slides[1].removeValue(forKey: "isHidden")
        deck["slides"] = slides

        let report = LampDeckTools.validate(
            deckJSON: try JSONSerialization.data(withJSONObject: deck)
        )

        #expect(report.valid == false)
        #expect(report.issues.count == 1, "decoding reports the first fault, not every one")
    }

    @Test func thereportCarriesTheSameIssuesCoresValidatorFinds() throws {
        // A title far past the ceiling, so the validator has something to say
        // and both sides can be compared.
        let long = String(repeating: "A living hope that is set before us. ", count: 40)
        let report = LampDeckTools.validate(deckJSON: deckJSON(title: long))
        let deck = try LampPresentationDeckStore.decodeUnvalidated(deckJSON(title: long))

        #expect(report.issues == LampPresentationDeckValidator.validate(deck))
        #expect(report.errorCount + report.warningCount == report.issues.count)
    }

    // MARK: - Build

    /// The deck comes back as well as the report: a caller with no folder
    /// cannot read it off disk the way the command line does.
    @Test func buildingReturnsTheFilledInDeckAndItsReport() async throws {
        let built = try await LampDeckTools.build(deckJSON: deckJSON(), manuscript: nil)

        #expect(built.resolved)
        #expect(!built.deckJSON.isEmpty)
        let deck = try LampPresentationDeckStore.decodeUnvalidated(built.deckJSON)
        #expect(deck.slides.count == 2)
        #expect(deck.title == "Living Hope")
        let report = try JSONSerialization.jsonObject(with: built.reportJSON) as? [String: Any]
        #expect(report?["resolved"] as? Bool == true)
    }

    @Test func buildingTwiceChangesNothing() async throws {
        let once = try await LampDeckTools.build(deckJSON: deckJSON(), manuscript: nil)
        let twice = try await LampDeckTools.build(deckJSON: once.deckJSON, manuscript: nil)

        #expect(once.deckJSON == twice.deckJSON)
    }

    /// An anchor the manuscript no longer holds is the one failure worth
    /// reporting as one: the slide's notes have stopped being the writing's.
    @Test func abrokenAnchorIsNotResolved() async throws {
        let deck = deckJSON(
            notesSource: "manuscript",
            notesAnchor: "A sentence that is not in the manuscript at all."
        )

        let built = try await LampDeckTools.build(
            deckJSON: deck,
            manuscript: "# Living Hope\n\nSomething else entirely was written here.\n"
        )

        #expect(built.resolved == false)
    }

    @Test func amatchingAnchorTakesItsNotesFromTheManuscript() async throws {
        let anchor = "What does a living hope ask of us today?"
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(notesSource: "manuscript", notesAnchor: anchor),
            manuscript: """
            # Living Hope

            \(anchor) It asks that we hold to it when nothing has changed yet.
            """
        )

        #expect(built.resolved)
        let deck = try LampPresentationDeckStore.decodeUnvalidated(built.deckJSON)
        let notes = deck.slides.compactMap(\.speakerNotes).joined(separator: "\n")
        #expect(
            notes.contains("nothing has changed yet"),
            "the manuscript's words should have reached the slide's notes"
        )
    }

    // MARK: - Charts

    @Test func chartValuesAreFilledFromTheLibrary() async throws {
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(chart: chartSource()),
            manuscript: nil,
            charts: chartWorker()
        )

        let deck = try LampPresentationDeckStore.decodeUnvalidated(built.deckJSON)
        let chart = try #require(
            deck.slides[1].blocks.first { $0.kind == .chart }?.chart
        )
        #expect(chart.values?.first?.value == 71)
        #expect(chart.values?.first?.standing == .more)
        let report = try JSONSerialization.jsonObject(with: built.reportJSON) as? [String: Any]
        #expect(report?["chartsUpdated"] as? Bool == true)
    }

    /// A deck whose notes are written by hand still has charts to fill. The
    /// authored-notes case returns early — before this test it returned before
    /// the charts were touched, so every hand-written deck drew empty bars.
    @Test func chartsAreWorkedOutEvenWhenTheNotesAreAuthored() async throws {
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(notesSource: "authored", chart: chartSource()),
            manuscript: nil,
            charts: chartWorker(value: 9)
        )

        let deck = try LampPresentationDeckStore.decodeUnvalidated(built.deckJSON)
        let chart = try #require(
            deck.slides[1].blocks.first { $0.kind == .chart }?.chart
        )
        #expect(
            chart.values?.first?.value == 9,
            "authored notes mean nothing to derive from a manuscript, not nothing to do"
        )
    }

    /// The chart is on slide two. Core's issue paths are zero-based and a
    /// report's slide numbers are one-based, so an off-by-one here files the
    /// problem under the slide next door — where it is invisible, because that
    /// slide has no chart on it.
    @Test func achartIssueIsFiledUnderItsOwnSlide() async throws {
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(chart: chartSource()),
            manuscript: nil,
            charts: chartWorker(issues: [
                .init(
                    severity: .warning,
                    path: "slides[1].blocks[2].chart.source",
                    message: "G26 in ESVs has nothing to chart in this range."
                ),
            ])
        )

        let report = try #require(
            try JSONSerialization.jsonObject(with: built.reportJSON) as? [String: Any]
        )
        let slides = try #require(report["slides"] as? [[String: Any]])
        #expect((slides[0]["chartProblems"] as? [String])?.isEmpty == true)
        #expect(
            (slides[1]["chartProblems"] as? [String])?.first?.contains("nothing to chart") == true
        )
        #expect(report["slidesWithProblems"] as? [Int] == [2], "one-based, and only slide two")
    }

    /// A chart that could not be worked out is a warning, not a failure: the
    /// exit status means "the notes are no longer the manuscript's", and a
    /// library without that translation installed says nothing about the notes.
    @Test func achartWarningDoesNotFailTheBuild() async throws {
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(chart: chartSource()),
            manuscript: nil,
            charts: chartWorker(issues: [
                .init(
                    severity: .warning,
                    path: "slides[1].blocks[2].chart.source",
                    message: "This library has no tagged ESVs."
                ),
            ])
        )

        #expect(built.resolved)
    }

    /// A chart issue about the deck as a whole — the access policy refusing the
    /// call, say — matches no slide. The slide entries only carry issues whose
    /// path names one, so before this it was filed under nothing at all and
    /// never reached the report.
    @Test func adeckWideChartProblemIsNotLostBetweenTheSlides() async throws {
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(chart: chartSource()),
            manuscript: nil,
            charts: chartWorker(issues: [
                .init(
                    severity: .warning,
                    path: "chart",
                    message: "Lamp did not work out this deck's charts: access is turned off.",
                ),
            ])
        )

        let report = try #require(
            try JSONSerialization.jsonObject(with: built.reportJSON) as? [String: Any]
        )
        #expect(
            (report["problems"] as? [String])?.contains {
                $0.contains("access is turned off")
            } == true,
            "a problem belonging to no slide has to appear in the deck's own problems"
        )
        let slides = try #require(report["slides"] as? [[String: Any]])
        #expect(
            slides.allSatisfy { ($0["chartProblems"] as? [String])?.isEmpty == true },
            "and must not be pinned on a slide that did not cause it"
        )
    }

    @Test func adeckWithChartsAndNoLibrarySaysWhatToPass() async throws {
        let built = try await LampDeckTools.build(
            deckJSON: deckJSON(chart: chartSource()),
            manuscript: nil
        )

        let report = try #require(
            try JSONSerialization.jsonObject(with: built.reportJSON) as? [String: Any]
        )
        let problems = try #require(report["problems"] as? [String])
        #expect(
            problems.contains { $0.contains("--library") },
            "a chart with no library to fill it from has to say so, and name the flag"
        )
        #expect(report["chartsUpdated"] as? Bool == false)
    }

    /// A deck with no charts at all must not be told to pass --library.
    @Test func adeckWithNoChartsIsToldNothingAboutLibraries() async throws {
        let built = try await LampDeckTools.build(deckJSON: deckJSON(), manuscript: nil)

        let report = try #require(
            try JSONSerialization.jsonObject(with: built.reportJSON) as? [String: Any]
        )
        #expect((report["problems"] as? [String])?.contains { $0.contains("--library") } != true)
    }

    /// The skill's `validate_deck.py` and this Swift check are two validators
    /// over one format, and they have disagreed before. These are the chart
    /// cases the Python script was given, asserted here so a change to either
    /// shows up as a disagreement rather than as an agent being told different
    /// things depending on which one it ran.
    @Test func thetwoValidatorsAgreeAboutCharts() throws {
        let missing = LampDeckTools.validate(deckJSON: deckJSON(bareChartBlock: true))
        #expect(
            missing.issues.contains {
                $0.severity == .error && $0.path.hasSuffix("chart")
            },
            "a chart block with no chart is an error in both"
        )

        let unfilled = LampDeckTools.validate(deckJSON: deckJSON(chart: chartSource()))
        #expect(
            unfilled.issues.allSatisfy { $0.severity == .warning },
            "a chart with no values yet is a warning in both, never an error"
        )
        #expect(
            unfilled.issues.contains { $0.path.contains("chart") },
            "and it is reported against the chart"
        )
    }

    /// The exact words Lamp uses when a slide will not draw a chart.
    ///
    /// Pinned because `validate_deck.py` carries a copy of this sentence, hint
    /// and all, so that an agent reading the script and a writer reading the
    /// app are told the same thing in the same words. If this assertion fails
    /// because core reworded the hint, the Python `ignored_hint` needs the same
    /// change.
    @Test func asecondPictureOnASlideIsRefusedInTheseExactWords() throws {
        let report = LampDeckTools.validate(
            deckJSON: deckJSON(chart: chartSource(), alsoAnImage: true)
        )
        let undrawn = try #require(
            report.issues.first { $0.message.contains("does not draw") }
        )
        #expect(
            undrawn.message
                == "A title-and-body slide does not draw chart content — a slide draws "
                    + "one picture or chart. Move it to another slide or change the layout."
        )
    }

    /// The chart styles, held to the same agreement as the rest. These are
    /// the two rules where a style changes what the other fields may be, and
    /// `validate_deck.py` carries the same two in the same words.
    @Test func thetwoValidatorsAgreeAboutChartStyles() throws {
        let grid = LampDeckTools.validate(
            deckJSON: deckJSON(chart: chartSource(by: "section", style: "grid"))
        )
        let refusal = try #require(grid.issues.first { $0.severity == .error })
        #expect(refusal.path.hasSuffix("chart.by"))
        #expect(
            refusal.message.contains("charts by book"),
            "a grid shades a book's chapters, so it cannot be grouped otherwise"
        )

        let share = LampDeckTools.validate(
            deckJSON: deckJSON(
                chart: chartSource(by: "section", measure: "perThousandWords", style: "share")
            )
        )
        #expect(
            share.issues.allSatisfy { $0.severity == .warning },
            "a rate on a share is a warning: the ring still counts occurrences"
        )
        #expect(share.issues.contains { $0.message.contains("do not add up to a whole") })
    }

    @Test(arguments: [
        ("slides[0].blocks[1].chart", 0),
        ("slides[11].blocks[0].chart.values", 11),
    ])
    func aslideIndexIsReadFromAnIssuePath(path: String, expected: Int) {
        #expect(LampDeckBuild.slideIndex(inPath: path) == expected)
    }

    /// A path that names no slide gives nothing, rather than slide zero —
    /// which would quietly attach a deck-wide issue to the first slide.
    @Test(arguments: [
        "theme.accentColor",
        "slides[].blocks[0]",
        "slides[two].blocks[0]",
        "",
    ])
    func apathThatNamesNoSlideGivesNothing(path: String) {
        #expect(LampDeckBuild.slideIndex(inPath: path) == nil)
    }

    /// The deck and the manuscript are the writer's prose, so the directory
    /// they pass through is removed however the call ends — including when it
    /// throws, which is when a leftover would otherwise go unnoticed.
    ///
    /// Tested on the scratch helper itself rather than by counting what is in
    /// the temporary directory: the suite runs in parallel, and every other
    /// test here creates one of these too.
    @Test func thescratchDirectoryIsRemovedHoweverTheCallEnds() throws {
        struct Boom: Error {}

        var returned: URL?
        _ = try LampDeckTools.inScratchDirectory { url -> Int in
            returned = url
            #expect(FileManager.default.fileExists(atPath: url.path), "it has to exist first")
            try Data("deck".utf8).write(to: url.appendingPathComponent("presentation.lampdeck"))
            return 0
        }
        #expect(FileManager.default.fileExists(atPath: try #require(returned).path) == false)

        var thrown: URL?
        #expect(throws: Boom.self) {
            try LampDeckTools.inScratchDirectory { url -> Int in
                thrown = url
                try Data("deck".utf8).write(to: url.appendingPathComponent("presentation.lampdeck"))
                throw Boom()
            }
        }
        #expect(FileManager.default.fileExists(atPath: try #require(thrown).path) == false)
    }

    @Test func findPlaceSaysWhichNameDrawsAndWhatAnAmbiguousOneCouldMean() throws {
        let found = LampDeckTools.findPlaces(["Ephesus", "Antioch", "Gog", "Galil", "Atlantis"])
        #expect(found[0].draws?.name == "Ephesus")
        #expect(found[0].draws?.uncertain == false)
        #expect(found[1].draws == nil)
        #expect(found[1].candidates.map(\.name).contains("Antioch 2"))
        #expect(found[2].draws?.uncertain == true)
        #expect(found[3].draws == nil)
        #expect(found[3].candidates.contains { $0.name == "Sea of Galilee" })
        #expect(found[4].draws == nil && found[4].candidates.isEmpty)
    }
    /// `render_deck`'s plain drawing takes out a slide's composition and
    /// its blocks' frames, its own theme and the deck's type, and nothing
    /// else, not even what this build doesn't read (records 0058, 0065,
    /// 0066).
    @Test func aPlainDrawingTakesOutCompositionAndNothingElse() throws {
        let json = #"""
        {"title":"D","later":{"kept":true},"theme":{"id":"t","type":{"scale":2}},"slides":[
         {"id":"s","layout":"title","composition":{"frames":[{"name":"f"}]},"futureKey":1,
          "theme":{"foregroundColor":"#FFFFFF"},"backgroundColor":"#111111",
          "blocks":[{"id":"b","kind":"title","text":"Hi","frame":"f","newer":"yes"}]},
         "not a slide"]}
        """#
        let plain = try LampDeckTools.withoutComposition(Data(json.utf8))
        let deck = try #require(try JSONSerialization.jsonObject(with: plain) as? [String: Any])
        let slides = try #require(deck["slides"] as? [Any])
        let slide = try #require(slides.first as? [String: Any])
        let block = try #require((slide["blocks"] as? [[String: Any]])?.first)
        #expect(slide["composition"] == nil)
        #expect(block["frame"] == nil)
        // Nor a slide's own theme or the deck's type (records 0065, 0066),
        // though the slide keeps its ground, which a shipped phone draws.
        #expect(slide["theme"] == nil)
        #expect(slide["backgroundColor"] as? String == "#111111")
        let theme = try #require(deck["theme"] as? [String: Any])
        #expect(theme["type"] == nil && theme["id"] as? String == "t")
        #expect(slide["futureKey"] as? Int == 1)
        #expect(block["newer"] as? String == "yes")
        #expect((deck["later"] as? [String: Any])?["kept"] as? Bool == true)
        #expect(slides.last as? String == "not a slide")
        // What isn't a deck is passed on as it is, for the renderer to refuse.
        #expect(try LampDeckTools.withoutComposition(Data("[1]".utf8)) == Data("[1]".utf8))
        // JSON it can't edit is refused, rather than drawn composed.
        #expect(throws: LampDeckTools.PlainDrawingError.unreadable) {
            try LampDeckTools.withoutComposition(Data(#"{"slides":[],"huge":1e400}"#.utf8))
        }
    }
    /// `render_deck` draws a slide in its own theme (record 0065), and its
    /// `plain` drawing in the deck's, as a phone that knows no slide theme
    /// shows it.
    @Test func renderDeckDrawsASlidesOwnThemeAndPlainLeavesItOut() async throws {
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Grace"),
                .init(kind: .body, text: "By grace you have been saved through faith."),
            ], theme: .init(foregroundColor: "#FF2020")),
        ])
        let json = try JSONEncoder().encode(deck)
        func red(plain: Bool) async throws -> Int {
            let drawn = try await LampDeckTools.render(
                deckJSON: json, manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800, plain: plain
            )
            let png = try #require(drawn.images.first?.pngData)
            let bitmap = try #require(NSBitmapImageRep(data: png))
            var count = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.8 && color.greenComponent < 0.25 && color.blueComponent < 0.25 { count += 1 }
                }
            }
            return count
        }
        #expect(try await red(plain: false) > 50)
        #expect(try await red(plain: true) == 0)
    }

    /// A composed slide's drawing is reported for what it draws: words in
    /// frames on an image layout are not "not drawn", a frame its words
    /// overrun is named, and drawn plain the layout's own account returns.
    @Test func aComposedSlidesDrawingIsReportedForWhatItDraws() async throws {
        let endless = String(repeating: "By grace you have been saved through faith. ", count: 60)
        let deck: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D",
            "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc8", "layout": "image", "speakerNotes": "", "isHidden": false,
                "composition": ["frames": [
                    ["name": "small", "x": 0.05, "y": 0.05, "width": 0.3, "height": 0.2],
                    ["name": "roomy", "x": 0.5, "y": 0.5, "width": 0.45, "height": 0.45],
                ]],
                "blocks": [
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "body", "text": endless, "frame": "small"],
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd65", "kind": "body", "text": "Fits.", "frame": "roomy"],
                ],
            ], [
                // A frame at the slide's very top, and a side picture the
                // composition leaves out: neither is cut off nor a placeholder.
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc9", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "composition": ["frames": [["name": "edge", "x": 0, "y": 0, "width": 0.6, "height": 0.2, "size": 60]]],
                "blocks": [
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd66", "kind": "title", "text": "ÅÉÎ ÓÜ"],
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd67", "kind": "image", "text": "", "assetPath": "Assets/side.jpg", "altText": "Side"],
                ],
            ], [
                // A roomy frame beside a cramped one: the cramped one's small
                // type is said, whatever its neighbour's size.
                "id": "3b184129-31c5-48c8-962e-fe79e2862cca", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "composition": ["frames": [
                    ["name": "roomy", "x": 0.05, "y": 0.05, "width": 0.6, "height": 0.6],
                    ["name": "cramped", "x": 0.7, "y": 0.05, "width": 0.25, "height": 0.3],
                ]],
                "blocks": [
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd68", "kind": "title", "text": "Grace", "frame": "roomy"],
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd69", "kind": "body",
                     "text": String(repeating: "By grace you have been saved through faith. ", count: 14), "frame": "cramped"],
                ],
            ]],
        ]
        let json = try JSONSerialization.data(withJSONObject: deck)
        func slides(plain: Bool) async throws -> [[String: Any]] {
            let drawn = try await LampDeckTools.render(
                deckJSON: json, manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800, plain: plain
            )
            let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
            return try #require(report["slides"] as? [[String: Any]])
        }
        func notes(plain: Bool) async throws -> [String] {
            try #require(try await slides(plain: plain).first?["notes"] as? [String])
        }
        let drawnSlides = try await slides(plain: false)
        let cramped = try #require(drawnSlides.last?["notes"] as? [String])
        #expect(cramped.contains { $0.contains("frame 'cramped' were set at about") }, "\(cramped)")
        #expect(!cramped.contains { $0.contains("frame 'roomy'") })
        let edge = drawnSlides[1]
        #expect(edge["clipped"] as? Bool == false)
        let edgeNotes = try #require(edge["notes"] as? [String])
        #expect(!edgeNotes.contains { $0.contains("cut off") || $0.contains("placeholder") }, "\(edgeNotes)")
        // Said with core's reason (record 0080): it names no frame.
        #expect(edgeNotes.contains {
            $0.contains("This image is not drawn: \(LampPresentationComposedPlan.Refusal.unframed.reason)")
        }, "\(edgeNotes)")
        let composed = try await notes(plain: false)
        #expect(composed.contains { $0.contains("frame 'small'") }, "\(composed)")
        #expect(!composed.contains { $0.contains("frame 'roomy'") })
        #expect(!composed.contains { $0.contains("does not draw") }, "\(composed)")
        let plain = try await notes(plain: true)
        #expect(plain.contains { $0.contains("does not draw") }, "\(plain)")
    }

    /// A picture a frame holds (record 0080) is drawn, so its missing file
    /// is a placeholder of this slide's, as a layout's is, whether it plays
    /// a video or not (core record 0069, amended); one no frame can hold is
    /// said not to be drawn, with core's reason; and drawn plain, the
    /// layout draws the same picture.
    @Test func renderDeckReportsAHeldPictureAsDrawn() async throws {
        let frames = LampPresentationComposition(frames: [
            .init(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.6),
            .init(name: "picture", x: 0.55, y: 0.1, width: 0.35, height: 0.6),
        ])
        var moving = LampPresentationBlock(kind: .image, assetPath: "Assets/moving.jpg", altText: "M", frame: "picture")
        moving.video = "Assets/moving.mp4"
        var unheld = moving
        unheld.frame = "nowhere"
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .title, text: "Grace", frame: "words"),
                .init(kind: .image, assetPath: "Assets/held.jpg", altText: "H", frame: "picture"),
                .init(kind: .caption, text: "Photo: someone"),
            ], composition: frames),
            .init(layout: .titleAndBody, blocks: [.init(kind: .title, text: "Grace", frame: "words"), unheld], composition: frames),
            .init(layout: .titleAndBody, blocks: [.init(kind: .title, text: "Grace", frame: "words"), moving], composition: frames),
        ])
        let json = try JSONEncoder().encode(deck)
        func notes(plain: Bool) async throws -> [[String]] {
            let drawn = try await LampDeckTools.render(
                deckJSON: json, manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800, plain: plain
            )
            let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
            let slides = try #require(report["slides"] as? [[String: Any]])
            return slides.map { ($0["notes"] as? [String]) ?? [] }
        }
        // The deck's issues qualify it as the note does (Codex, round 2).
        let drawn = try await LampDeckTools.render(
            deckJSON: json, manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let issues = try #require(report["issues"] as? [String])
        let held = try #require(issues.first { $0.contains("slides[0].blocks[1].assetPath") }, "\(issues)")
        #expect(held.contains("where the frame leaves it room") && !held.contains("renders a placeholder"), "\(held)")
        let composed = try await notes(plain: false)
        // Said missing, never said drawn: the caption may leave the
        // placeholder no room (Codex).
        #expect(composed[0].contains {
            $0.hasPrefix("No file at 'Assets/held.jpg', so the picture a frame holds can't be shown")
        }, "\(composed[0])")
        #expect(!composed[0].contains { $0.contains("placeholder was drawn") }, "\(composed[0])")
        #expect(!composed[0].contains { $0.contains("is not drawn") }, "\(composed[0])")
        #expect(composed[1].contains {
            $0.contains("This image is not drawn: \(LampPresentationComposedPlan.Refusal.undrawnFrame("nowhere").reason)")
        }, "\(composed[1])")
        #expect(!composed[1].contains { $0.contains("placeholder") }, "\(composed[1])")
        // Playing a video, it is held as a still one is.
        #expect(composed[2].contains {
            $0.hasPrefix("No file at 'Assets/moving.jpg', so the picture a frame holds can't be shown")
        }, "\(composed[2])")
        #expect(!composed[2].contains { $0.contains("is not drawn") }, "\(composed[2])")
        let plain = try await notes(plain: true)
        #expect(plain[0].contains("No file at 'Assets/held.jpg', so a placeholder was drawn in its place."), "\(plain[0])")
        #expect(!plain[0].contains { $0.contains("not drawn") || $0.contains("does not draw") }, "\(plain[0])")
    }

    /// A chart a frame holds (record 0094) over a picture is reported as
    /// its frame's solid plate, in the theme's background; that plate is
    /// not the cover the slide's words needed, so the slide's picture
    /// report is the words' frame's, over black, needing none, not the
    /// chart's over white, and no "covered at" note can come of it; and
    /// drawn plain, the layout draws the chart beside the words.
    @MainActor
    @Test func renderDeckReportsAHeldChartsPlate() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        // Black where the words stand, white under the chart.
        let image = NSImage(size: NSSize(width: 1_600, height: 900), flipped: false) { _ in
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: 800, height: 900).fill()
            NSColor.white.setFill()
            NSRect(x: 800, y: 0, width: 800, height: 900).fill()
            return true
        }
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(rep.representation(using: .png, properties: [:])).write(to: workspace.appendingPathComponent("Assets/half.png"))
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/half.png", altText: "Half", placement: .background),
                .init(kind: .title, text: "Love", frame: "words"),
                .init(kind: .chart, text: "Love by book", chart: .init(
                    source: .init(strongs: "G26", translationID: "BSB"), by: .book,
                    values: [.init(label: "John", value: 7), .init(label: "Romans", value: 9)]
                ), frame: "chart"),
                .init(kind: .caption, text: "Counted in the BSB"),
            ], composition: .init(frames: [
                .init(name: "words", x: 0.05, y: 0.1, width: 0.35, height: 0.4),
                .init(name: "chart", x: 0.52, y: 0.1, width: 0.43, height: 0.8),
            ])),
        ])
        #expect(deck.slides[0].composedPlan?.heldPicture?.kind == .chart)
        let json = try JSONEncoder().encode(deck)
        func slide(plain: Bool) async throws -> [String: Any] {
            let drawn = try await LampDeckTools.render(
                deckJSON: json, manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800, workspace: workspace, plain: plain
            )
            let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
            return try #require((report["slides"] as? [[String: Any]])?.first)
        }
        let composed = try await slide(plain: false)
        let frames = try #require(composed["frames"] as? [[String: Any]])
        let chart = try #require(frames.first { $0["name"] as? String == "chart" }, "\(frames)")
        #expect(chart["backing"] as? String == "plate" && chart["cover"] as? Double == 1, "\(chart)")
        #expect(chart["scrim"] as? String == deck.theme.backgroundColor, "\(chart)")
        let notes = try #require(composed["notes"] as? [String])
        #expect(!notes.contains { $0.contains("covered at") }, "\(notes)")
        #expect(!notes.contains { $0.contains("not drawn") }, "\(notes)")
        // The slide's picture report is the words' frame's, over black.
        let background = try #require(composed["background"] as? [String: Any])
        #expect(background["scrimOpacity"] as? Double == 0, "\(background)")
        // A caption that leaves the chart less than a layout's room is
        // said to (Codex, round 5 on 0094).
        var crowded = deck
        crowded.slides[0].blocks[3].text = String(repeating: "Counted in the BSB, every occurrence of the word. ", count: 16)
        let crowdedDrawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(crowded), manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800,
            workspace: workspace, plain: false
        )
        let crowdedReport = try #require(try JSONSerialization.jsonObject(with: crowdedDrawn.reportJSON) as? [String: Any])
        let crowdedNotes = try #require((crowdedReport["slides"] as? [[String: Any]])?.first?["notes"] as? [String])
        #expect(crowdedNotes.contains {
            $0 == "The caption in frame 'chart' leaves the chart it holds less room than a layout gives one, so its labels "
                + "can crowd or be cut. Shorten the caption, or make the frame larger."
        }, "\(crowdedNotes)")
        // A frame too narrow whatever its caption is told so, not to
        // shorten its caption (Codex, round 6 on 0094).
        var narrow = deck
        narrow.slides[0].blocks[3].text = "Counted"
        narrow.slides[0].composition?.frames[1].width = 0.2
        let narrowDrawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(narrow), manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800,
            workspace: workspace, plain: false
        )
        let narrowReport = try #require(try JSONSerialization.jsonObject(with: narrowDrawn.reportJSON) as? [String: Any])
        let narrowNotes = try #require((narrowReport["slides"] as? [[String: Any]])?.first?["notes"] as? [String])
        #expect(narrowNotes.contains {
            $0 == "Frame 'chart' is narrower or lower, inside its padding, than the room a layout gives a chart, so the "
                + "chart it holds can crowd or be cut. Make the frame larger."
        }, "\(narrowNotes)")
        #expect(!narrowNotes.contains { $0.contains("Shorten the caption") }, "\(narrowNotes)")
        // A frame holding a chart and no caption has its room said too
        // (Codex, round 7 on 0094).
        var wordless = narrow
        wordless.slides[0].blocks.remove(at: 3)
        let wordlessDrawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(wordless), manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800,
            workspace: workspace, plain: false
        )
        let wordlessReport = try #require(try JSONSerialization.jsonObject(with: wordlessDrawn.reportJSON) as? [String: Any])
        let wordlessNotes = try #require((wordlessReport["slides"] as? [[String: Any]])?.first?["notes"] as? [String])
        #expect(wordlessNotes.contains {
            $0 == "Frame 'chart' is narrower or lower, inside its padding, than the room a layout gives a chart, so the "
                + "chart it holds can crowd or be cut. Make the frame larger."
        }, "\(wordlessNotes)")
        // Drawn plain, the layout draws the same chart beside the words.
        let plain = try await slide(plain: true)
        #expect(plain["frames"] == nil)
        #expect(!((plain["notes"] as? [String]) ?? []).contains { $0.contains("does not draw") }, "\(plain)")
        #expect(deck.slides[0].removingArrangement().plan.image?.kind == .chart)
    }

    /// Words that need most of the picture behind them covered are pointed
    /// to `survey_backdrop`, which says where they would need none: on a
    /// slide its layout draws, and on a composed one, where the frame
    /// covered most stands for the slide.
    @MainActor
    @Test func heavyCoverPointsToTheSurvey() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        // Black and white stripes, wider than the softening under words,
        // behind a theme of two greys: the light ink reads on the white
        // only under about 0.8 of the dark grey, and the dark ink on the
        // black only under about 0.75 of the light one, blended in sRGB as
        // Lamp blends.
        let image = NSImage(size: NSSize(width: 1_600, height: 900), flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            NSColor.white.setFill()
            for x in stride(from: 0, to: 1_600, by: 160) { NSRect(x: x, y: 0, width: 80, height: 900).fill() }
            return true
        }
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(rep.representation(using: .png, properties: [:])).write(to: workspace.appendingPathComponent("Assets/stripes.png"))
        let picture = LampPresentationBlock(kind: .image, assetPath: "Assets/stripes.png", altText: "Stripes", placement: .background)
        let greys = LampPresentationTheme(
            id: "greys", backgroundColor: "#333333", foregroundColor: "#CCCCCC", accentColor: "#F59E0B"
        )
        let deck = LampPresentationDeck(title: "D", theme: greys, slides: [
            .init(layout: .title, blocks: [picture, .init(kind: .title, text: "Living Hope")]),
            .init(layout: .title, blocks: [picture, .init(kind: .title, text: "Living Hope", frame: "words")],
                  composition: .init(frames: [.init(name: "words", x: 0.1, y: 0.3, width: 0.8, height: 0.4)])),
        ])
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(deck), manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800,
            workspace: workspace
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let slides = try #require(report["slides"] as? [[String: Any]])
        #expect(slides.count == 2)
        for slide in slides {
            let cover = try #require((slide["background"] as? [String: Any])?["scrimOpacity"] as? Double, "\(slide)")
            #expect(cover >= 0.7, "\(slide)")
            let notes = try #require(slide["notes"] as? [String])
            let heavy = try #require(notes.first { $0.contains("covered at") }, "\(notes)")
            #expect(heavy.hasSuffix(LampDeckPreview.surveyPointer), "\(heavy)")
            #expect(heavy.contains("survey_backdrop shows where on this picture words in each of the theme's two inks "
                + "need no cover"), "\(heavy)")
        }
    }

    /// A cover Lamp laid of itself over another frame is said where the
    /// drawing laid one (core record 0106): not where the frames stand
    /// apart, not where the words needed none, and not for a frame whose
    /// backing always lays a cover, which the validator says.
    @MainActor
    @Test func aCoverLampLaidOverAnotherFrameIsSaidWhereItWasDrawn() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        // Stripes the greys' words need most of the picture covered over
        // (as in `heavyCoverPointsToTheSurvey`), and black, which their
        // light ink reads on with none.
        func write(_ name: String, stripes: Bool) throws {
            let image = NSImage(size: NSSize(width: 1_600, height: 900), flipped: false) { rect in
                NSColor.black.setFill()
                rect.fill()
                if stripes {
                    NSColor.white.setFill()
                    for x in stride(from: 0, to: 1_600, by: 160) { NSRect(x: x, y: 0, width: 80, height: 900).fill() }
                }
                return true
            }
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(rep.representation(using: .png, properties: [:])).write(to: workspace.appendingPathComponent("Assets/\(name).png"))
        }
        try write("stripes", stripes: true)
        try write("black", stripes: false)
        let greys = LampPresentationTheme(id: "greys", backgroundColor: "#333333", foregroundColor: "#CCCCCC", accentColor: "#F59E0B")
        func slide(_ picture: String, b x: Double, a backing: LampPresentationFrameBacking? = nil) -> LampPresentationSlide {
            .init(layout: .titleAndBody, blocks: [
                .init(kind: .image, assetPath: "Assets/\(picture).png", altText: "Picture", placement: .background),
                .init(kind: .title, text: "Living Hope", frame: "a"),
                .init(kind: .body, text: "Born again to a living hope", frame: "b"),
            ], composition: .init(frames: [
                .init(name: "a", x: 0.05, y: 0.1, width: 0.45, height: 0.4, backing: backing),
                .init(name: "b", x: x, y: 0.4, width: 0.4, height: 0.4),
            ]))
        }
        let deck = LampPresentationDeck(title: "D", theme: greys, slides: [
            slide("stripes", b: 0.4),
            slide("stripes", b: 0.55),
            slide("stripes", b: 0.4, a: .init(form: "shade")),
            slide("black", b: 0.4),
            // Over an empty frame: no words for the cover to lie under.
            {
                var empty = slide("stripes", b: 0.4)
                empty.blocks.removeAll { $0.frame == "b" }
                return empty
            }(),
        ])
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(deck), manuscript: nil, libraryRoot: nil, slideNumbers: nil, width: 800,
            workspace: workspace
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let slides = try #require(report["slides"] as? [[String: Any]])
        func said(_ index: Int) -> [String] {
            ((slides[index]["notes"] as? [String]) ?? []).filter { $0.contains("needed a cover of") }
        }
        func cover(_ index: Int, _ name: String) -> Double? {
            (slides[index]["frames"] as? [[String: Any]])?.first { $0["name"] as? String == name }?["cover"] as? Double
        }
        // Overlapping over stripes: each frame's own cover lies over the other.
        #expect((cover(0, "a") ?? 0) > 0.3 && (cover(0, "b") ?? 0) > 0.3, "\(slides[0])")
        #expect(said(0).count == 2, "\(said(0))")
        #expect(said(0).contains { $0.hasPrefix("Frame 'a' needed a cover of") && $0.contains("overlaps frame 'b'") })
        #expect(said(0).contains { $0.hasPrefix("Frame 'b' needed a cover of") && $0.contains("overlaps frame 'a'") })
        // Apart, nothing to say.
        #expect(said(1).isEmpty, "\(said(1))")
        // A shade is the validator's to warn of; the automatic cover beside
        // it is still said.
        #expect(said(2).map { $0.prefix(9) } == ["Frame 'b'"], "\(said(2))")
        #expect(LampPresentationDeckValidator.validate(deck).contains { $0.path == "slides[2].composition.frames[0].backing" })
        // Over black the words need no cover, so none was laid.
        #expect(cover(3, "a") == 0 && cover(3, "b") == 0, "\(slides[3])")
        #expect(said(3).isEmpty, "\(said(3))")
        #expect((cover(4, "a") ?? 0) > 0.3, "\(slides[4])")
        #expect(said(4).isEmpty, "\(said(4))")
        // And the validator is quiet of every automatic cover.
        #expect(!LampPresentationDeckValidator.validate(deck).contains {
            $0.path.hasSuffix(".backing") && !$0.path.hasPrefix("slides[2].composition.frames[0]")
        })
    }

    /// Each of a composed slide's frames is reported with its ink and
    /// cover, and an ink Lamp overruled is said to be, frame by frame
    /// (record 0071).
    @Test func aFramesInkIsReportedAndAnOverruledOneIsSaid() async throws {
        let deck: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D",
            "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc8", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "composition": ["frames": [
                    ["name": "faint", "x": 0.05, "y": 0.05, "width": 0.4, "height": 0.3, "ink": "#2A3040"],
                    ["name": "warm", "x": 0.5, "y": 0.5, "width": 0.4, "height": 0.3, "ink": "#F8F1E3",
                     "rule": ["edge": "top"]],
                ]],
                "blocks": [
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "title", "text": "Grace", "frame": "faint"],
                    ["id": "3921b8a7-335a-4424-945b-bcb9d949bd65", "kind": "body", "text": "Peace.", "frame": "warm"],
                ],
            ]],
        ]
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONSerialization.data(withJSONObject: deck), manuscript: nil, libraryRoot: nil,
            slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let slide = try #require((report["slides"] as? [[String: Any]])?.first)
        let frames = try #require(slide["frames"] as? [[String: Any]])
        let faint = try #require(frames.first { $0["name"] as? String == "faint" })
        let warm = try #require(frames.first { $0["name"] as? String == "warm" })
        #expect(faint["overruled"] as? Bool == true && faint["text"] as? String == "#F9FAFB")
        #expect(warm["overruled"] as? Bool == false && warm["text"] as? String == "#F8F1E3")
        let notes = try #require(slide["notes"] as? [String])
        #expect(notes.contains("Frame 'faint' asked for ink #2A3040, which doesn't read here, so Lamp used #F9FAFB."), "\(notes)")
        #expect(!notes.contains { $0.contains("Frame 'warm'") })
        #expect(report["slidesWithProblems"] as? [Int] == [1])
    }

    /// Of a frame's ink and backing colour, `render_deck` names only the one
    /// Lamp overruled, and both only where both were (record 0071).
    @MainActor @Test func anOverruledNoteNamesOnlyWhatWasOverruled() {
        func frame(ink: Bool, color: Bool) -> LampPresentationFrameTreatment {
            .init(
                name: "f", text: "#F9FAFB", accent: "#F59E0B", scrim: "#111827", cover: 1, form: .plate,
                contrast: 17, askedInk: "#F9FAFB", askedColor: "#777777", usedPreferred: false,
                inkOverruled: ink, colorOverruled: color, treatment: nil
            )
        }
        #expect(LampDeckPreview.overruledNotes([frame(ink: false, color: true)]) == [
            "Frame 'f' asked for a backing in #777777, which its words don't read on here, so Lamp used #111827.",
        ])
        #expect(LampDeckPreview.overruledNotes([frame(ink: true, color: false)]) == [
            "Frame 'f' asked for ink #F9FAFB, which doesn't read here, so Lamp used #F9FAFB.",
        ])
        #expect(LampDeckPreview.overruledNotes([frame(ink: true, color: true)]).first?.contains("on a backing in #777777") == true)
        #expect(LampDeckPreview.overruledNotes([frame(ink: false, color: false)]).isEmpty)
        // An ink taken from the slide's theme is named as the slide's, never
        // as an empty request of the frame's (Codex, round 4).
        var inherited = frame(ink: true, color: false)
        inherited.askedInk = nil
        inherited.inheritedInk = "#8B1A1A"
        #expect(LampDeckPreview.overruledNotes([inherited]) == [
            "Frame 'f' takes the slide theme's foregroundColor #8B1A1A, which doesn't read here, so Lamp used #F9FAFB.",
        ])
        inherited.colorOverruled = true
        let both = LampDeckPreview.overruledNotes([inherited]).first ?? ""
        #expect(both.contains("foregroundColor #8B1A1A") && both.contains("backing in #777777") && !both.contains("ink ,"))
    }

    /// An ink the theme can't better on a slide's own ground is kept, and
    /// said to fall short, never said to be replaced with itself.
    @Test func anInkKeptShortOfTheTargetIsNotCalledReplaced() async throws {
        let deck: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D",
            "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc8", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "backgroundColor": "#777777",
                "composition": ["frames": [["name": "f", "x": 0.1, "y": 0.1, "width": 0.5, "height": 0.3, "ink": "#F9FAFB"]]],
                "blocks": [["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "title", "text": "Grace", "frame": "f"]],
            ]],
        ]
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONSerialization.data(withJSONObject: deck), manuscript: nil, libraryRoot: nil,
            slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let slide = try #require((report["slides"] as? [[String: Any]])?.first)
        let notes = try #require(slide["notes"] as? [String])
        #expect(!notes.contains { $0.contains("so Lamp used #F9FAFB") }, "\(notes)")
        #expect(notes.contains { $0.contains("asked for ink #F9FAFB, which reaches only 4.") }, "\(notes)")
        let frame = try #require((slide["frames"] as? [[String: Any]])?.first)
        #expect(frame["overruled"] as? Bool == false && frame["text"] as? String == "#F9FAFB")
    }

    /// An ink name Lamp can't read is not said to be kept: the shortfall is
    /// Lamp's own colour's.
    @Test func anUnknownInkNameIsNotSaidToBeKept() async throws {
        let deck: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D",
            "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc8", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "backgroundColor": "#777777",
                "composition": ["frames": [["name": "f", "x": 0.1, "y": 0.1, "width": 0.5, "height": 0.3, "ink": "silver"]]],
                "blocks": [["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "title", "text": "Grace", "frame": "f"]],
            ]],
        ]
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONSerialization.data(withJSONObject: deck), manuscript: nil, libraryRoot: nil,
            slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let notes = try #require((report["slides"] as? [[String: Any]])?.first?["notes"] as? [String])
        #expect(!notes.contains { $0.contains("kept it") }, "\(notes)")
        #expect(notes.contains { $0.contains("'silver', which isn't a colour Lamp knows; Lamp's own #F9FAFB reaches only 4.") }, "\(notes)")
    }

    /// A rule short of 3:1 in every colour is named, so the slide is listed
    /// with a problem (core's record 0071).
    @MainActor @Test func aShortRuleIsNamed() {
        func frame(rule: Double?) -> LampPresentationFrameTreatment {
            .init(
                name: "f", text: "#F9FAFB", accent: "#F59E0B", scrim: "#111827", cover: 0, form: .auto,
                contrast: 9, askedInk: nil, askedColor: nil, usedPreferred: false, treatment: nil, ruleContrast: rule
            )
        }
        #expect(LampDeckPreview.shortRuleNotes([frame(rule: 1.7)]) == [
            "Frame 'f''s rule reaches only 1.7:1 where it stands, in every colour Lamp has; move the frame, "
                + "give it a backing, or take the rule away.",
        ])
        #expect(LampDeckPreview.shortRuleNotes([frame(rule: 3.2), frame(rule: nil)]).isEmpty)
    }

    /// What the settle turned down is named: the slide's inherited ink, on a
    /// plain slide with a dark plate, and behind an unknown ink name (core's
    /// record 0071).
    @Test func anInheritedInkTurnedDownIsNamed() async throws {
        let deck: [String: Any] = [
            "schemaVersion": 1, "id": "60910124-99b3-48ca-9310-11c63ed118c0", "title": "D",
            "aspectRatio": "widescreen",
            "theme": ["id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"],
            "slides": [[
                "id": "3b184129-31c5-48c8-962e-fe79e2862cc8", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "backgroundColor": "#FFFFFF", "theme": ["foregroundColor": "#111827"],
                "composition": ["frames": [[
                    "name": "f", "x": 0.1, "y": 0.1, "width": 0.5, "height": 0.3,
                    "backing": ["form": "plate", "color": "#111827"],
                ]]],
                "blocks": [["id": "3921b8a7-335a-4424-945b-bcb9d949bd64", "kind": "title", "text": "Grace", "frame": "f"]],
            ]],
        ]
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONSerialization.data(withJSONObject: deck), manuscript: nil, libraryRoot: nil,
            slideNumbers: nil, width: 800, plain: false
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let notes = try #require((report["slides"] as? [[String: Any]])?.first?["notes"] as? [String])
        #expect(notes.contains { $0.contains("takes the slide theme's foregroundColor #111827, which doesn't read here") },
                "\(notes)")
        let unknown = LampPresentationFrameTreatment(
            name: "f", text: "#111827", accent: "#F59E0B", scrim: "#F9FAFB", cover: 0.3, form: .auto, contrast: 9,
            askedInk: "silver", askedColor: nil, usedPreferred: false, inkOverruled: true, treatment: nil,
            inheritedInk: "#F2E6C9"
        )
        let note = await LampDeckPreview.overruledNotes([unknown])
        #expect(note == [
            "Frame 'f' asked for ink 'silver', which isn't a colour Lamp knows, so it takes the slide theme's "
                + "foregroundColor #F2E6C9, which doesn't read here, so Lamp used #111827.",
        ])
    }

    // MARK: - survey_backdrop

    /// A workspace holding a picture wider than a slide, black then white.
    private func surveyWorkspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 2_400, height: 900), flipped: false) { rect in
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: 1_200, height: 900).fill()
            NSColor.white.setFill()
            NSRect(x: 1_200, y: 0, width: 1_200, height: 900).fill()
            _ = rect
            return true
        }
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(rep.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("Assets/picture.png"))
        return root
    }

    private func surveyDeck(focus: LampPresentationFocus? = nil, tint: LampPresentationImageTint? = nil,
                            accent: String? = nil, drift: Bool = false, picture: Bool = true,
                            video: Bool = false, range: LampPresentationVideoRange? = nil) -> LampPresentationDeck {
        var image = LampPresentationBlock(id: "picture", kind: .image, assetPath: "Assets/picture.png", altText: "A picture", placement: .background)
        if video { image.video = "Assets/loop.mp4" }
        image.videoRange = range
        image.focus = focus
        image.tint = tint
        if drift { image.motion = .drift }
        var slide = LampPresentationSlide(layout: .title, blocks: (picture ? [image] : []) + [.init(kind: .title, text: "Grace")])
        if let accent { slide.theme = .init(accentColor: accent) }
        return LampPresentationDeck(title: "D", slides: [.init(layout: .title, blocks: [.init(kind: .title, text: "First")]), slide])
    }

    /// `survey_backdrop` reports what the canvas that draws the slide
    /// surveys, whatever its focus, tint, slide theme and drift.
    @MainActor
    @Test func surveyBackdropReportsTheCanvassOwnSurvey() throws {
        let workspace = try surveyWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let decks = [
            surveyDeck(),
            surveyDeck(focus: .init(x: 0, y: 0.5)),
            surveyDeck(tint: .duotone),
            surveyDeck(tint: .duotone, accent: "#2F80ED"),
            surveyDeck(focus: .init(x: 0.3, y: 0.5), drift: true),
        ]
        var seen: [[LampDeckTools.BackdropSurveyReport.Ink]] = []
        for deck in decks {
            let report = try LampDeckTools.surveyBackdrop(
                deckJSON: try JSONEncoder().encode(deck), slideNumber: 2, libraryRoot: nil, workspace: workspace
            )
            let canvas = try LampPresentationSlideCanvas(
                slide: deck.slides[1], style: .init(deck: deck),
                assetURL: { $0.isBackground ? workspace.appendingPathComponent("Assets/picture.png") : nil }
            ).survey()
            #expect(report.slide == 2 && report.picture == "Assets/picture.png")
            #expect(report.columns == canvas.survey.columns && report.rows == canvas.survey.rows)
            #expect(report.inks.map(\.ink) == canvas.survey.inks.map(\.ink))
            #expect(report.inks.map { $0.cover.flatMap { $0 } } == canvas.survey.inks.map(\.cover))
            #expect(report.inks.map { $0.clear.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) } }
                == canvas.survey.inks.map(\.clear))
            #expect((report.moving != nil) == canvas.drifts)
            seen.append(report.inks)
        }
        // Focus and drift change what is reported, whatever the picture's
        // tint draws (the sampler may read a picture untinted where its
        // filters are missing; the canvas reads it so too).
        #expect(seen[0] != seen[1] && seen[0] != seen[4] && seen[1] != seen[4])
        #expect(!(seen[0].first?.clear.isEmpty ?? true))
    }

    /// A tint changes the survey of a loop for certain: the greys it may
    /// show are drawn in the tint, whatever the sampler reads of the poster.
    @MainActor
    @Test func surveyBackdropReadsALoopsGreysInItsTint() throws {
        let workspace = try surveyWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try Data(repeating: 0, count: 64).write(to: workspace.appendingPathComponent("Assets/loop.mp4"))
        func report(_ deck: LampPresentationDeck) throws -> LampDeckTools.BackdropSurveyReport {
            try LampDeckTools.surveyBackdrop(deckJSON: try JSONEncoder().encode(deck), slideNumber: 2, libraryRoot: nil, workspace: workspace)
        }
        let plain = try report(surveyDeck(video: true))
        let tinted = try report(surveyDeck(tint: .duotone, video: true))
        #expect(plain.inks != tinted.inks)
        // The tint said apart from the range: every grey either way, but
        // drawn in the tint.
        #expect(plain.videoTinted == false && tinted.videoTinted == true)
        #expect(tinted.moving?.contains("every grey, drawn in the picture's tint: it carries no videoRange") == true, "\(tinted.moving ?? "")")
        #expect(plain.moving?.contains("tint") == false)
        #expect(plain.moving?.contains("every grey: it carries no videoRange") == true, "\(plain.moving ?? "")")
        // A range the file still matches: read where no cover is laid, and
        // set aside under a tint.
        let range = LampPresentationVideoRange(low: 0, high: 0.2, bytes: 64)
        let ranged = try report(surveyDeck(video: true, range: range))
        #expect(ranged.moving?.contains("greys of its videoRange, 0.0 to 0.2, where no cover is laid") == true, "\(ranged.moving ?? "")")
        let rangedTinted = try report(surveyDeck(tint: .duotone, video: true, range: range))
        #expect(rangedTinted.moving?.contains("a tint sets its videoRange aside") == true, "\(rangedTinted.moving ?? "")")
    }

    /// Only the slide's own picture behind and the file it plays are
    /// brought in; any number of slides is checked before it is used.
    @MainActor
    @Test func surveyBackdropBringsOnlyItsSlidesFilesAndChecksTheNumber() throws {
        var deck = surveyDeck(video: true)
        deck.slides[0].blocks.append(.init(kind: .image, assetPath: "Assets/other.png", altText: "Other", video: "Assets/other.mp4"))
        let files = LampDeckTools.surveyedFiles(of: deck.slides[1])
        #expect(files.pictures == ["Assets/picture.png"] && files.movies == ["Assets/loop.mp4"])
        let json = try JSONEncoder().encode(deck)
        for number in [Int.min, -1, 0, 3, Int.max] {
            #expect(throws: LampDeckTools.ToolError.noSuchSlide(number, 2)) {
                try LampDeckTools.surveyBackdrop(deckJSON: json, slideNumber: number, libraryRoot: nil, workspace: nil)
            }
        }
    }

    /// A workspace holding a dark still and the loop it is the still of,
    /// `bytes` long.
    private func darkLoopWorkspace(bytes: Int) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 1_600, height: 900), flipped: false) { rect in
            NSColor(srgbRed: 0x10 / 255, green: 0x10 / 255, blue: 0x10 / 255, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(rep.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("Assets/dark.png"))
        try Data(repeating: 7, count: bytes).write(to: root.appendingPathComponent("Assets/loop.mp4"))
        return root
    }

    private func darkLoopDeck(bytes: Int) -> LampPresentationDeck {
        var picture = LampPresentationBlock(
            id: "picture", kind: .image, assetPath: "Assets/dark.png", altText: "A dark sea", placement: .background
        )
        picture.video = "Assets/loop.mp4"
        picture.videoRange = .init(low: 0, high: 0.2, bytes: Int64(bytes))
        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            picture, .init(kind: .title, text: "Grace", frame: "f"),
        ], composition: .init(frames: [.init(name: "f", x: 0.3, y: 0.3, width: 0.4, height: 0.3, size: 44)]))
        return LampPresentationDeck(title: "D", slides: [slide])
    }

    /// `render_deck` and `survey_backdrop` trust a video's range as Studio
    /// does: the files they bring beside the deck keep each video's size,
    /// so a dark loop's white words are left uncovered (record 0072).
    @MainActor
    @Test func aDarkLoopsRangeIsTrustedWhereTheToolsDrawIt() async throws {
        let workspace = try darkLoopWorkspace(bytes: 4_096)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let deck = darkLoopDeck(bytes: 4_096)
        let drawn = try await LampDeckTools.render(
            deckJSON: try JSONEncoder().encode(deck), manuscript: nil, libraryRoot: nil,
            slideNumbers: nil, width: 800, workspace: workspace
        )
        let report = try #require(try JSONSerialization.jsonObject(with: drawn.reportJSON) as? [String: Any])
        let frame = try #require(((report["slides"] as? [[String: Any]])?.first?["frames"] as? [[String: Any]])?.first)
        #expect(frame["cover"] as? Double == 0, "\(frame)")
        let surveyed = try LampDeckTools.surveyBackdrop(
            deckJSON: try JSONEncoder().encode(deck), slideNumber: 1, libraryRoot: nil, workspace: workspace
        )
        let canvas = try LampPresentationSlideCanvas(
            slide: deck.slides[0], style: .init(deck: deck),
            assetURL: { block in block.assetPath.map { workspace.appendingPathComponent($0) } }
        ).survey()
        #expect(surveyed.inks.map { $0.cover.flatMap { $0 } } == canvas.survey.inks.map(\.cover))
    }

    @MainActor
    @Test func surveyBackdropRefusesASlideWithoutAPictureOrItsFile() throws {
        let workspace = try surveyWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let words = try JSONEncoder().encode(surveyDeck(picture: false))
        #expect(throws: LampPresentationBackdropSurveyError.noPictureBehind) {
            try LampDeckTools.surveyBackdrop(deckJSON: words, slideNumber: 2, libraryRoot: nil, workspace: workspace)
        }
        let picture = try JSONEncoder().encode(surveyDeck())
        #expect(throws: LampPresentationBackdropSurveyError.noFile("Assets/picture.png")) {
            try LampDeckTools.surveyBackdrop(deckJSON: picture, slideNumber: 2, libraryRoot: nil, workspace: nil)
        }
        #expect(throws: LampDeckTools.ToolError.noSuchSlide(3, 2)) {
            try LampDeckTools.surveyBackdrop(deckJSON: picture, slideNumber: 3, libraryRoot: nil, workspace: workspace)
        }
    }

    /// Where a frame holds the picture or chart the layout draws beside the
    /// words, `survey_backdrop` names that frame and its rect and says to
    /// keep word frames clear of it, a rule's reach included; the survey
    /// itself is core's, the same either way (composition plan, item 8,
    /// step 4).
    @MainActor
    @Test func surveyBackdropEchoesTheFrameHoldingThePictureBeside() throws {
        let workspace = try surveyWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        func survey(_ beside: LampPresentationBlock, sideX: Double = 0.55) throws -> LampDeckTools.BackdropSurveyReport {
            let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
                .init(id: "picture", kind: .image, assetPath: "Assets/picture.png", altText: "A picture", placement: .background),
                .init(kind: .title, text: "Grace", frame: "words"),
                beside,
            ], composition: .init(frames: [
                .init(name: "words", x: 0.05, y: 0.1, width: 0.4, height: 0.6),
                .init(name: "side", x: sideX, y: 0.1, width: 0.4, height: 0.7),
            ]))
            let deck = LampPresentationDeck(title: "D", slides: [slide])
            return try LampDeckTools.surveyBackdrop(
                deckJSON: try JSONEncoder().encode(deck), slideNumber: 1, libraryRoot: nil, workspace: workspace
            )
        }
        let photo = LampPresentationBlock(id: "photo", kind: .image, assetPath: "Assets/side.png", altText: "Side", frame: "side")
        let report = try survey(photo)
        let held = try #require(report.held)
        #expect(held.frame == "side" && held.kind == "image")
        #expect(held.rect == .init(x: 0.55, y: 0.1, width: 0.4, height: 0.7))
        // Any other frame, an empty one too, unholds it (Codex, round 2 on
        // step 4); the rule's reach is a frame of words'.
        #expect(held.note.contains("no other frame may overlap it, whatever clear says there, an empty one included"),
                "\(held.note)")
        #expect(held.note.contains("A frame with a rule and words keeps farther off by the rule's reach"), "\(held.note)")
        #expect(held.note.contains("its weight and 32 design units (38 by default, 48 at the heaviest)"), "\(held.note)")
        #expect(held.note.contains("0.033 of the slide across and 0.043 down by default, 0.041 and 0.054 at the heaviest"),
                "\(held.note)")
        #expect(!held.note.contains("plate"))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        #expect((json["held"] as? [String: Any])?["frame"] as? String == "side")
        // A chart there stands on its plate over the picture (record 0094).
        let chart = try #require(try survey(.init(id: "chart", kind: .chart, text: "Love by book", frame: "side")).held)
        #expect(chart.frame == "side" && chart.kind == "chart" && chart.note.contains("solid plate"))
        // Overlapping the words' frame, it isn't held, and nothing is said:
        // the slide's own warnings say why. The survey is the same.
        let refused = try survey(photo, sideX: 0.4)
        #expect(refused.held == nil)
        #expect(refused.inks == report.inks)
        let plain = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(refused)) as? [String: Any])
        #expect(plain["held"] == nil)
    }

    /// A ruled frame of words placed exactly as far off as the survey says,
    /// beside or below the held frame, at the default and the heaviest
    /// rule, keeps the picture held (Codex, round 1 on step 4: 38 of 900
    /// rows printed as 0.042 put a frame inside the reach).
    @Test func aFrameAtTheSurveysGapKeepsTheHold() throws {
        let side = (x: 0.55, y: 0.1, width: 0.4, height: 0.35)
        func slide(words: LampPresentationFrame) -> LampPresentationSlide {
            LampPresentationSlide(layout: .titleAndBody, blocks: [
                .init(id: "picture", kind: .image, assetPath: "Assets/picture.png", altText: "A picture", placement: .background),
                .init(kind: .title, text: "Grace", frame: "words"),
                .init(id: "photo", kind: .image, assetPath: "Assets/side.png", altText: "Side", frame: "side"),
            ], composition: .init(frames: [
                words, .init(name: "side", x: side.x, y: side.y, width: side.width, height: side.height),
            ]))
        }
        for weight in [nil, LampPresentationFrameRule.weights.upperBound] {
            let rule = LampPresentationFrameRule(weight: weight)
            let across = LampDeckTools.clearance(rule.reach, of: 1_200)
            let down = LampDeckTools.clearance(rule.reach, of: 900)
            let below = slide(words: .init(name: "words", x: side.x, y: side.y + side.height + down, width: side.width,
                                           height: 0.2, rule: rule))
            let beside = slide(words: .init(name: "words", x: side.x - across - 0.4, y: side.y, width: 0.4,
                                            height: side.height, rule: rule))
            for placed in [below, beside] {
                #expect(placed.composedPlan?.heldPicture?.id == "photo", "\(String(describing: weight)): \(placed)")
            }
            // What the note prints is what was placed by.
            let note = try #require(LampDeckTools.heldFrame(on: below)?.note)
            #expect(note.contains(String(format: "%.3f", across)) && note.contains(String(format: "%.3f", down)), "\(note)")
        }
        // The edge is real: placed by 38/900 rounded to the nearest
        // thousandth, 0.042, the frame reaches the picture's.
        let short = slide(words: .init(name: "words", x: side.x, y: side.y + side.height + 0.042, width: side.width,
                                       height: 0.2, rule: .init()))
        #expect(short.composedPlan?.heldPicture == nil)
    }

    /// The tool reads the picture only through the canvas, so it can't read
    /// it differently from a render.
    @Test func theDeckToolsNameNoSampler() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/LampBibleMacSupport/DeckToolSupport.swift"),
            encoding: .utf8
        )
        #expect(source.contains(".survey()"))
        for name in ["Sampler", "AssetImageCache", "survey(theme", "LampPresentationBackdrop("] {
            #expect(!source.contains(name), "\(name)")
        }
    }
}
