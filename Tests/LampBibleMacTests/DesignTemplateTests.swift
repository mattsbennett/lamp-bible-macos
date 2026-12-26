import AppKit
import CoreGraphics
import Foundation
import LampCore
import LampPresentationUI
import Testing
import WebKit
@testable import LampBibleMacSupport

/// The kit's nine templates (the slide design layer plan's item 7, its fifth
/// commit; record 0124): each drawn from the six-line page an agent writes,
/// in every built-in theme and both shapes, with the golden deck's faces and
/// type, its frames filled with words and drawn by the wash solve's probe.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(30)))
struct DesignTemplateTests {
    private let three = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AnimationRuntime/three")

    static let templates = ["section", "statement", "number", "word-study", "quote", "cards", "table", "steps", "timeline"]

    /// The page an agent writes for a template: the kit's stylesheet and
    /// script, and the template's own.
    static func page(_ template: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <link rel="stylesheet" href="/lamp/kit/kit.css">
        <script src="/lamp/kit/kit.js"></script>
        </head><body>
        <script src="/lamp/kit/templates/\(template).js"></script>
        </body></html>
        """
    }

    /// `theme` with the golden deck's faces and type laid over it: sans
    /// words, serif headings, small-caps citations tracked 0.05.
    static func golden(_ theme: LampPresentationTheme) -> LampPresentationTheme {
        var theme = theme
        theme.typeface = "system-sans"
        theme.headingTypeface = "system-serif"
        theme.type = LampPresentationTypeTokens(
            heading: .init(weight: "semibold"),
            citation: .init(weight: "medium", textCase: "small-caps", tracking: 0.05)
        )
        return theme
    }

    /// The frames `template` should report with `settings`, worked out here
    /// rather than read from the template.
    static func frames(_ template: String, _ settings: [String: LampDesignRenderer.Value]) -> [String] {
        func count(_ name: String, _ standard: Int) -> Int {
            if case .number(let value) = settings[name] { return Int(value) }
            return standard
        }
        func on(_ name: String, _ standard: Bool) -> Bool {
            if case .bool(let value) = settings[name] { return value }
            return standard
        }
        switch template {
        case "section": return ["t", "s"]
        case "statement": return ["t"]
        case "number": return ["n", "s", "q"]
        case "word-study": return on("passage", true) ? ["w", "t", "g", "p"] : ["w", "t", "g"]
        case "quote": return ["q"]
        case "cards": return ["head"] + (0..<count("columns", 3)).flatMap { ["h\($0)", "c\($0)"] }
        case "table":
            let columns = count("columns", 3), rows = count("rows", 4)
            return ["head"] + (0..<columns).flatMap { column in ["h\(column)"] + (0..<rows).map { "r\($0)c\(column)" } }
        case "steps": return ["head"] + (0..<count("steps", 3)).flatMap { ["n\($0)", "i\($0)"] }
        case "timeline": return ["head"] + (0..<count("events", 4)).flatMap { ["y\($0)", "l\($0)"] }
        default: return []
        }
    }

    /// The words a frame of `template` is filled with: the golden deck's
    /// kinds of block, of a length its slides gave them.
    static func words(_ template: String, frame: String) -> [(kind: LampPresentationBlockKind, text: String)] {
        let prefix = frame.prefix { $0.isLetter }
        switch (template, String(prefix)) {
        case (_, "head"): return [(.title, "Nine versions in eighty-five years")]
        case ("section", "t"): return [(.title, "Language")]
        case ("section", "s"): return [(.subtitle, "The Bible has always been translated")]
        case ("statement", "t"): return [(.title, "Why not translate it once and leave it alone?")]
        case ("number", "n"): return [(.title, "About 900")]
        case ("number", "s"): return [(.subtitle, "English translations and paraphrases, complete or partial")]
        case ("number", "q"): return [(.quotation, "No two ancient Bibles were identical."), (.citation, "Yuval Noah Harari")]
        case ("word-study", "w"): return [(.title, "ἐκκλησία")]
        case ("word-study", "t"): return [(.subtitle, "ekklēsia (G1577)")]
        case ("word-study", "g"): return [
            (.body, "an assembly of citizens; in the Septuagint, the assembly of Israel"), (.citation, "Abbott-Smith"),
        ]
        case ("word-study", "p"): return [
            (.scripture, "The unfolding of your words gives light; it imparts understanding to the simple."),
            (.citation, "Psalm 119:130 (ESV)"),
        ]
        case ("quote", "q"): return [
            (.quotation, "Koine Greek was not a grandiose language of the elite, but the everyday speech of ordinary people."),
            (.citation, "Gordon Fee & Mark Strauss"),
        ]
        case ("cards", "h"): return [(.subtitle, "Septuagint")]
        case ("cards", "c"): return [
            (.scripture, "They read from the book, from the Law of God, clearly."), (.citation, "Nehemiah 8:8"),
        ]
        case ("table", "h"): return [(.subtitle, "In 1611")]
        case ("table", "r"): return [(.body, "go before")]
        case ("steps", "n"): return [(.subtitle, String(Int(frame.dropFirst())! + 1))]
        case ("steps", "i"): return [(.body, "Scholars translated the books of Moses into Greek")]
        case ("timeline", "y"): return [(.subtitle, "1526")]
        case ("timeline", "l"): return [(.body, "Tyndale’s New Testament")]
        default: return [(.body, "Words")]
        }
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-templates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        return root
    }

    private func png(_ image: CGImage) throws -> Data {
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// One drawing of a template, checked as G2 checks a design: the frames
    /// are the ones listed here; laid into a slide with words in each and
    /// drawn by the wash solve's probe, every frame is judged, its words lie
    /// within its surface to half a design unit, none overflows, and none
    /// needs a cover at no wash.
    /// What a template draws for words to stand on, or lie over, as the
    /// page marks it with `data-lamp-surface`: each element's rect as
    /// fractions of the slide, by its mark.
    typealias Surfaces = [String: LampDesignRenderer.Rect]

    /// The script that reads the marked surfaces, run in the drawing's own
    /// web view just after its snapshot, where Lamp reads its frames again.
    static let surfaceReader = """
    JSON.stringify(Array.from(document.querySelectorAll("[data-lamp-surface]"), element => {
      const box = element.getBoundingClientRect();
      return [element.dataset.lampSurface, box.left / innerWidth, box.top / innerHeight,
              box.width / innerWidth, box.height / innerHeight];
    }))
    """

    /// `template` drawn, and the surfaces its page marks, read from the DOM
    /// the still was taken of.
    func draw(
        _ template: String, settings: [String: LampDesignRenderer.Value] = [:], theme: LampPresentationTheme,
        size: LampDesignRenderer.Size, session: LampDesignRenderer, root: URL
    ) async throws -> (design: LampDesignRenderer.Drawn, surfaces: Surfaces) {
        final class Read: @unchecked Sendable { var json: String? }
        let read = Read()
        let design = try await LampDesignRenderer.$afterSnapshot.withValue({ view in
            read.json = try? await view.evaluateJavaScript(Self.surfaceReader) as? String
        }) {
            try await session.render(page: "Assets/\(template).html", in: root, size: size, theme: theme, settings: settings)
        }
        let json = try #require(read.json, "\(template): its surfaces weren't read")
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[Any]])
        var surfaces: Surfaces = [:]
        for row in rows {
            guard let name = row.first as? String, row.count == 5 else { continue }
            let numbers = row.dropFirst().compactMap { ($0 as? NSNumber)?.doubleValue }
            guard numbers.count == 4 else { continue }
            surfaces[name] = .init(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
        return (design, surfaces)
    }

    /// The surface each frame of `template` stands on, by its mark: a card
    /// under its head and body, a table cell under its own words, a step's
    /// column under its words. Section, statement, number, word study and
    /// quote draw no surface under their frames, and steps down the slide
    /// none either. A timeline's frames lie over their event's dot, checked
    /// apart.
    static func standsOn(_ template: String, frame: String, settings: [String: LampDesignRenderer.Value]) -> String? {
        let index = String(frame.drop { $0.isLetter })
        switch (template, frame.prefix { $0.isLetter }) {
        case ("cards", "h"), ("cards", "c"): return "card-\(index)"
        case ("table", "h"), ("table", "r"): return frame
        case ("steps", "i"):
            if case .bool(false) = settings["across"] { return nil }
            return "step-\(index)"
        default: return nil
        }
    }

    /// The marks `template` should draw with `settings`.
    static func surfaces(_ template: String, _ settings: [String: LampDesignRenderer.Value]) -> Set<String> {
        let frames = Self.frames(template, settings)
        if template == "timeline" { return Set(frames.filter { $0.hasPrefix("y") }.map { "dot-\($0.dropFirst())" }) }
        return Set(frames.compactMap { standsOn(template, frame: $0, settings: settings) })
    }

    private func check(
        _ template: String, settings: [String: LampDesignRenderer.Value] = [:], theme: LampPresentationTheme,
        aspect: LampPresentationAspectRatio, session: LampDesignRenderer, root: URL, index: inout Int
    ) async throws {
        let label = "\(template) \(settings) \(theme.id) \(aspect.rawValue)"
        let size: LampDesignRenderer.Size = aspect == .widescreen ? .widescreen : .standard
        let (design, surfaces) = try await draw(template, settings: settings, theme: theme, size: size, session: session, root: root)
        #expect(Set(surfaces.keys) == Self.surfaces(template, settings), "\(label): marked \(surfaces.keys.sorted())")
        let expected = Self.frames(template, settings)
        #expect(design.frames.map(\.name).sorted() == expected.sorted(), "\(label): \(design.frames.map(\.name))")
        #expect(design.notes.isEmpty, "\(label): \(design.notes)")
        // The still as `render_design` writes it, the JPEG a deck holds, by
        // the tool's own encode (core record 0124, amended; Codex, round 2
        // on item 8): judged as a lossless PNG, steps in Linen passed and
        // its JPEG didn't.
        let still = "Assets/still-\(index).jpg"
        index += 1
        try LampDesignTool.stillJPEG(design.still, size: size).write(to: root.appendingPathComponent(still))
        var blocks: [LampPresentationBlock] = []
        for frame in design.frames {
            for (number, words) in Self.words(template, frame: frame.name).enumerated() {
                blocks.append(LampPresentationBlock(id: "\(frame.name)-\(number)", kind: words.kind, text: words.text, frame: frame.name))
            }
        }
        let composition = LampPresentationComposition(frames: design.frames.map { frame in
            LampPresentationFrame(
                name: frame.name, x: frame.content.x, y: frame.content.y, width: frame.content.width,
                height: frame.content.height, align: frame.align, anchor: frame.anchor, size: frame.size,
                ink: frame.ink, rule: frame.rule, type: frame.scale.map { LampPresentationTypeTokens(scale: $0) }
            )
        })
        // The still as `use` gives it (core record 0127): the slide's
        // design, written by core's one writer, drawn and judged unsoftened
        // (core record 0128), with no background block, the page having
        // drawn frames.
        var slide = LampPresentationSlide(layout: .blank, blocks: blocks, composition: composition)
        slide.write(
            design: .init(page: "Assets/\(template).html", still: still, drawn: .init(with: design.fingerprint, frames: composition.frames)),
            altText: "Design"
        )
        #expect(!slide.blocks.contains { $0.isBackground } && slide.plan.background?.assetPath == still, "\(label)")
        let deck = LampPresentationDeck(title: "Templates", aspectRatio: aspect, theme: theme, slides: [slide])
        let probe = LampWashSolve.probe(slide: slide, wash: nil, deck: deck, measuresFits: true) { block in
            block.assetPath.map { root.appendingPathComponent($0) }
        }
        guard case .judged(let asks) = probe.judged else {
            Issue.record("\(label): the words weren't judged over the design")
            return
        }
        #expect(Set(asks.map(\.name)) == Set(expected), "\(label): judged \(asks.map(\.name))")
        // Half a design unit, and a hair for the sum's rounding.
        let slackX = 0.5 / (aspect == .widescreen ? 1_600.0 : 1_200.0) + 1e-9, slackY = 0.5 / 900 + 1e-9
        for judged in asks {
            guard let ask = judged.ask, let frame = design.frames.first(where: { $0.name == judged.name }) else {
                Issue.record("\(label): \(judged.name) was judged over nothing")
                continue
            }
            #expect(!ask.regions.isEmpty, "\(label): \(judged.name) has no words")
            // Inside the frame's own box, and inside what the template drew
            // for it to stand on, where it draws one (G2).
            var under = [("its frame", frame.surface)]
            if let mark = Self.standsOn(template, frame: judged.name, settings: settings) {
                if let drawn = surfaces[mark] { under.append((mark, drawn)) } else { Issue.record("\(label): no \(mark)") }
            }
            for (what, surface) in under {
                for region in ask.regions {
                    #expect(
                        region.minX >= surface.x - slackX && region.maxX <= surface.x + surface.width + slackX
                            && region.minY >= surface.y - slackY && region.maxY <= surface.y + surface.height + slackY,
                        "\(label): \(judged.name)'s words at \(region) leave \(what) \(surface)"
                    )
                }
            }
            // A timeline's date and words lie over their event's dot: the
            // dot's middle within the frame, and the words centred on it to
            // two design units.
            if template == "timeline", let dot = surfaces["dot-\(judged.name.dropFirst())"] {
                let middle = dot.x + dot.width / 2
                let across = aspect == .widescreen ? 1_600.0 : 1_200.0
                #expect(middle >= frame.surface.x && middle <= frame.surface.x + frame.surface.width, "\(label): \(judged.name)")
                let words = ask.regions.map(\.minX).min().flatMap { minX in ask.regions.map(\.maxX).max().map { (minX + $0) / 2 } }
                #expect(words.map { abs($0 - middle) * across <= 2 } == true, "\(label): \(judged.name)'s words at \(words ?? -1), its dot at \(middle)")
            }
        }
        #expect(Set(probe.fits.map(\.name)) == Set(expected), "\(label): fitted \(probe.fits.map(\.name))")
        for fit in probe.fits {
            #expect(!fit.overflows, "\(label): \(fit.name) overflows at \(fit.size)")
        }
        #expect(probe.passes, "\(label): \(probe.failing ?? []) need cover")
        #expect(probe.covered.isEmpty, "\(label): covered \(probe.covered.map { "\($0.frame) \($0.cover)" })")
        // Not only passing: every frame's words keep their headroom over the
        // target, so a JPEG's ringing, a screen's own scaling or a little
        // grain doesn't take a template under it.
        for frame in probe.frames {
            let headroom = frame.contrast / LampPresentationBackdrop.targetContrast - 1
            Self.headrooms.append((template, "\(label) \(frame.name)", headroom))
            #expect(headroom >= Self.leastHeadroom, "\(label): \(frame.name) reads \(frame.contrast):1, under \(Self.leastHeadroom) over 4.5:1")
        }
    }

    /// The least a template's words keep over the target contrast, as a
    /// share of it, on the still `render_design` writes.
    static let leastHeadroom = 0.05

    /// Each frame's headroom as the matrix found it: its template, where,
    /// and how much.
    static var headrooms: [(template: String, at: String, headroom: Double)] = []

    private func pages(in root: URL) throws {
        for template in Self.templates {
            try Self.page(template).write(
                to: root.appendingPathComponent("Assets/\(template).html"), atomically: true, encoding: .utf8
            )
        }
    }

    /// The matrix in three tests, so they can run in processes side by side
    /// (`Scripts/lampsuite`): every drawing waits on the main thread, and a
    /// process has one. Each template at its defaults in every built-in
    /// theme and both shapes, the themes in two pieces; and in Vespers,
    /// each count at its least and most and each toggle the other way, in
    /// both shapes.
    static let firstThemes = 0..<4
    static let lastThemes = 4..<7

    static let variants: [(String, [String: LampDesignRenderer.Value])] = [
        ("section", ["align": .text("leading")]),
        ("statement", ["rule": .bool(false)]),
        ("number", ["marks": .number(0)]), ("number", ["marks": .number(60)]),
        ("word-study", ["passage": .bool(false)]),
        ("quote", ["mark": .bool(false)]),
        ("cards", ["columns": .number(2)]), ("cards", ["columns": .number(4), "rule": .bool(false), "ground": .text("flat")]),
        ("table", ["columns": .number(2), "rows": .number(2)]), ("table", ["columns": .number(2), "rows": .number(5)]),
        ("table", ["columns": .number(4), "rows": .number(2)]),
        ("table", ["columns": .number(4), "rows": .number(5), "band": .bool(false)]),
        ("steps", ["steps": .number(2)]), ("steps", ["steps": .number(5)]),
        ("steps", ["steps": .number(2), "across": .bool(false)]), ("steps", ["steps": .number(5), "across": .bool(false)]),
        ("timeline", ["events": .number(3)]), ("timeline", ["events": .number(8)]),
        ("timeline", ["events": .number(3), "zigzag": .bool(true)]), ("timeline", ["events": .number(8), "zigzag": .bool(true)]),
    ]

    /// One drawing of the matrix: a template, its settings, a theme with the
    /// golden deck's type, and a shape.
    struct Cell {
        let template: String
        var settings: [String: LampDesignRenderer.Value] = [:]
        let theme: LampPresentationTheme
        let aspect: LampPresentationAspectRatio
    }

    /// Each template at its defaults in the built-in themes `range` picks,
    /// in both shapes. A theme gone from core leaves a piece short, which
    /// its count says, rather than out of range, which would stop the run.
    static func cells(themes range: Range<Int>) -> [Cell] {
        LampPresentationTheme.builtIn[range.clamped(to: LampPresentationTheme.builtIn.indices)].map(golden).flatMap { theme in
            templates.flatMap { template in
                LampPresentationAspectRatio.allCases.map { Cell(template: template, theme: theme, aspect: $0) }
            }
        }
    }

    static let variantCells: [Cell] = variants.flatMap { template, settings in
        LampPresentationAspectRatio.allCases.map {
            Cell(template: template, settings: settings, theme: golden(.vespers), aspect: $0)
        }
    }

    /// The pieces are the whole matrix: every built-in theme once, and
    /// every drawing it had in one test.
    @Test func thePiecesAreTheWholeMatrix() {
        #expect(LampPresentationTheme.builtIn.count == 7)
        #expect(Array(Self.firstThemes) + Array(Self.lastThemes) == Array(LampPresentationTheme.builtIn.indices))
        let drawings = Self.cells(themes: Self.firstThemes).count + Self.cells(themes: Self.lastThemes).count
            + Self.variantCells.count
        #expect(drawings == 7 * 9 * 2 + Self.variants.count * 2)
    }

    @Test func eachTemplateInTheFirstFourThemes() async throws {
        let cells = Self.cells(themes: Self.firstThemes)
        #expect(try await drawMatrix(cells) == Self.firstThemes.count * Self.templates.count * 2)
    }

    @Test func eachTemplateInTheLastThreeThemes() async throws {
        let cells = Self.cells(themes: Self.lastThemes)
        #expect(try await drawMatrix(cells) == Self.lastThemes.count * Self.templates.count * 2)
    }

    @Test func eachVariantInVespers() async throws {
        #expect(try await drawMatrix(Self.variantCells) == Self.variants.count * 2)
    }

    /// Draws and checks `cells`, saying how many it checked, and prints each
    /// template's least headroom among them, for the record.
    private func drawMatrix(_ cells: [Cell]) async throws -> Int {
        // Before any `ImageRenderer`: first use of NSFont beside one
        // deadlocked item 8.
        _ = NSFont.systemFont(ofSize: 12)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        Self.headrooms = []
        var index = 0
        for cell in cells {
            try await check(
                cell.template, settings: cell.settings, theme: cell.theme, aspect: cell.aspect,
                session: session, root: root, index: &index
            )
        }
        // What was measured, for the record.
        for template in Self.templates {
            guard let least = Self.headrooms.filter({ $0.template == template }).min(by: { $0.headroom < $1.headroom }) else { continue }
            print(String(format: "MATRIX-HEADROOM %@ least %.1f%% at %@", template, least.headroom * 100, least.at))
        }
        return index
    }

    /// The templates keep the golden deck's grids, to 0.005 of the slide:
    /// steps on the plain columns at x 0.07, 0.375 and 0.68, each 0.25 wide;
    /// cards on the comparison grid at 0.073, 0.373 and 0.673, each 0.254
    /// wide, heads at y 0.256 and bodies at 0.375.
    @Test func theTemplatesKeepTheGoldenGrid() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for size in [LampDesignRenderer.Size.widescreen, .standard] {
            let cards = try await session.render(page: "Assets/cards.html", in: root, size: size, theme: .vespers)
            let steps = try await session.render(page: "Assets/steps.html", in: root, size: size, theme: .vespers)
            func frame(_ design: LampDesignRenderer.Drawn, _ name: String) throws -> LampDesignRenderer.Rect {
                try #require(design.frames.first { $0.name == name }?.content, "\(size): no frame \(name)")
            }
            func near(_ value: Double, _ want: Double) -> Bool { abs(value - want) <= 0.005 }
            for (column, x) in [0.073, 0.373, 0.673].enumerated() {
                let head = try frame(cards, "h\(column)"), body = try frame(cards, "c\(column)")
                #expect(near(head.x, x) && near(head.width, 0.254) && near(head.y, 0.256), "\(size) h\(column): \(head)")
                #expect(near(body.x, x) && near(body.width, 0.254) && near(body.y, 0.375), "\(size) c\(column): \(body)")
            }
            for (column, x) in [0.07, 0.375, 0.68].enumerated() {
                for name in ["n\(column)", "i\(column)"] {
                    let rect = try frame(steps, name)
                    #expect(near(rect.x, x) && near(rect.width, 0.25), "\(size) \(name): \(rect)")
                }
            }
        }
    }

    /// What a template offers is what its page's schema says: its own
    /// settings, then the ground, glow and grain every template offers; and
    /// a setting out of its range is drawn at the nearest it allows.
    @Test func aTemplateOffersItsSettingsAndKeepsThemInRange() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let cards = try await session.render(page: "Assets/cards.html", in: root, theme: .vespers, settings: ["columns": .number(9)])
        #expect(cards.settings.map(\.name) == ["columns", "rule", "ground", "glow", "grain"])
        #expect(cards.settings.first?.min == 2 && cards.settings.first?.max == 4)
        #expect(cards.frames.filter { $0.name.hasPrefix("c") }.count == 4, "\(cards.frames.map(\.name))")
        let timeline = try await session.render(page: "Assets/timeline.html", in: root, theme: .vespers, settings: ["events": .number(1)])
        #expect(timeline.frames.filter { $0.name.hasPrefix("y") }.count == 3, "\(timeline.frames.map(\.name))")
        let section = try await session.render(page: "Assets/section.html", in: root, theme: .vespers, settings: ["align": .text("sideways")])
        #expect(section.frames.first { $0.name == "t" }?.align == "center")
    }

    // MARK: - Surfaces where they are drawn

    /// The surfaces a template marks are where it draws them, read by pixel
    /// edges as `cardAndBandEdgesAreWhereTheirSurfacesAreRead` reads the
    /// kit's classes: on a flat ground without grain, in Vespers, three
    /// pixels inside an edge is the surface and three outside is the
    /// ground. Cards: each card's four sides. Table: the head band's top and
    /// outer sides, and a banded row's. Steps: each column's hairline at its
    /// top. A
    /// timeline: each dot's middle in the accent.
    @Test func theMarkedSurfacesAreWhereTheyAreDrawn() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let theme = Self.golden(.vespers)
        let ground = try #require(LampPresentationColor(hex: theme.backgroundColor))
        let ink = try #require(LampPresentationColor(hex: theme.foregroundColor))
        let accent = try #require(LampPresentationColor(hex: theme.accentColor))
        let surface = ground.under(ink, opacity: 0.06)
        let band = surface.under(accent, opacity: 0.16)
        let plain: [String: LampDesignRenderer.Value] = ["ground": .text("flat"), "grain": .number(0)]
        let size = LampDesignRenderer.Size.widescreen
        let width = Double(size.width), height = Double(size.height)
        func probe(_ template: String, _ settings: [String: LampDesignRenderer.Value]) async throws
            -> (surfaces: Surfaces, at: (Double, Double) -> LampPresentationColor) {
            let (design, surfaces) = try await draw(template, settings: settings, theme: theme, size: size, session: session, root: root)
            let bytes = try await Task.detached { [still = design.still] in try DesignGateTests.pixels(of: still) }.value
            return (surfaces, { x, y in
                let index = (Int(y.rounded(.down)) * size.width + Int(x.rounded(.down))) * 4
                return .init(red: Double(bytes[index]) / 255, green: Double(bytes[index + 1]) / 255, blue: Double(bytes[index + 2]) / 255)
            })
        }
        func near(_ color: LampPresentationColor, _ want: LampPresentationColor) -> Bool {
            max(abs(color.red - want.red), abs(color.green - want.green), abs(color.blue - want.blue)) <= 3.0 / 255 + 1e-9
        }
        enum Side { case top, bottom, left, right }
        func edge(_ label: String, _ rect: LampDesignRenderer.Rect, _ side: Side, inside: LampPresentationColor,
                  at: (Double, Double) -> LampPresentationColor) {
            let by = 3.0
            let left = rect.x * width, right = (rect.x + rect.width) * width
            let top = rect.y * height, bottom = (rect.y + rect.height) * height
            let (x, y) = ((left + right) / 2, (top + bottom) / 2)
            let (into, out): ((Double, Double), (Double, Double)) = switch side {
            case .top: ((x, top + by), (x, top - 3))
            case .bottom: ((x, bottom - by), (x, bottom + 3))
            case .left: ((left + by, y), (left - 3, y))
            case .right: ((right - by, y), (right + 3, y))
            }
            #expect(near(at(into.0, into.1), inside), "\(label) \(side) inside: \(at(into.0, into.1)), not \(inside)")
            #expect(near(at(out.0, out.1), ground), "\(label) \(side) outside: \(at(out.0, out.1)), not \(ground)")
        }

        let cards = try await probe("cards", plain.merging(["rule": .bool(false)]) { $1 })
        #expect(cards.surfaces.count == 3)
        for (name, rect) in cards.surfaces {
            for side in [Side.top, .bottom, .left, .right] { edge(name, rect, side, inside: surface, at: cards.at) }
        }

        let table = try await probe("table", plain)
        let heads = (0..<3).compactMap { table.surfaces["h\($0)"] }
        let alternate = (0..<3).compactMap { table.surfaces["r1c\($0)"] }
        #expect(heads.count == 3 && alternate.count == 3, "\(table.surfaces.keys.sorted())")
        for (column, rect) in heads.enumerated() { edge("h\(column)", rect, .top, inside: band, at: table.at) }
        if let first = heads.first, let last = heads.last, let firstRow = alternate.first, let lastRow = alternate.last {
            edge("h0", first, .left, inside: band, at: table.at)
            edge("h2", last, .right, inside: band, at: table.at)
            edge("r1c0", firstRow, .left, inside: surface, at: table.at)
            edge("r1c2", lastRow, .right, inside: surface, at: table.at)
        }

        // A step's column is painted only by its hairline, 2.4 pixels at
        // its top, too thin to read its colour through the snapshot's
        // resampling: so the line is there a pixel in, clearly off the
        // ground, and the ground three pixels out and five in, past it.
        let steps = try await probe("steps", plain)
        #expect(steps.surfaces.count == 3)
        for (name, rect) in steps.surfaces {
            let x = (rect.x + rect.width / 2) * width, top = rect.y * height
            let line = steps.at(x, top + 1)
            let off = max(abs(line.red - ground.red), abs(line.green - ground.green), abs(line.blue - ground.blue))
            #expect(off >= 10.0 / 255, "\(name)'s hairline isn't at its top: \(line)")
            #expect(near(steps.at(x, top - 3), ground) && near(steps.at(x, top + 5), ground), "\(name) around its hairline")
        }

        let timeline = try await probe("timeline", plain)
        #expect(timeline.surfaces.count == 4)
        for (name, dot) in timeline.surfaces {
            let middle = timeline.at((dot.x + dot.width / 2) * width, (dot.y + dot.height / 2) * height)
            #expect(near(middle, accent), "\(name)'s middle: \(middle), not \(accent)")
        }
    }

    // MARK: - Settings and pictures

    /// A picture toned into the word study is ghosted over the lit ground,
    /// not in place of it: where the picture is clear, the ground's glow,
    /// vignette and grain are as they are with no picture, to the pixel;
    /// where it isn't, the picture is drawn, both outside the picture's fade
    /// around the words and inside it. Its name holds a space and a `#`,
    /// which the template encodes as a path.
    @Test func aPictureIsGhostedOverTheLitGround() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        // Its left half clear, its right half red, at the slide's shape.
        let context = try #require(CGContext(
            data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: 64, height: 36))
        context.setFillColor(red: 1, green: 0.1, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 32, y: 0, width: 32, height: 36))
        try png(try #require(context.makeImage())).write(to: root.appendingPathComponent("Assets/scroll #1.png"))
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let theme = Self.golden(.vespers)
        let bare = try await session.render(page: "Assets/word-study.html", in: root, theme: theme)
        let pictured = try await session.render(
            page: "Assets/word-study.html", in: root, theme: theme, settings: ["picture": .text("scroll #1.png")]
        )
        #expect(pictured.served.keys.contains("/scroll #1.png"), "\(pictured.served.keys.sorted())")
        let (without, with) = try await Task.detached { [bare = bare.still, pictured = pictured.still] in
            (try DesignGateTests.pixels(of: bare), try DesignGateTests.pixels(of: pictured))
        }.value
        let width = bare.still.width, height = bare.still.height
        // Strips a sixteenth of the slide in from each side, past the
        // picture's fade to the ground around the words.
        func strip(_ columns: Range<Int>) -> Int {
            var most = 0
            for y in 0..<height {
                for x in columns {
                    for channel in 0..<3 {
                        let at = (y * width + x) * 4 + channel
                        most = max(most, abs(Int(without[at]) - Int(with[at])))
                    }
                }
            }
            return most
        }
        #expect(strip(0..<(width / 16)) <= 1, "where the picture is clear, the lit ground moved")
        #expect(strip((width - width / 16)..<width) >= 20, "the picture wasn't drawn")
        // And inside the picture's fade around the words, where it is clear
        // too: the fade is the picture's, never laid on the ground (Codex,
        // round 2 on item 7).
        var inside = 0
        for y in (height * 3 / 10)..<(height * 7 / 10) {
            for x in (width / 5)..<(width * 42 / 100) {
                for channel in 0..<3 {
                    let at = (y * width + x) * 4 + channel
                    inside = max(inside, abs(Int(without[at]) - Int(with[at])))
                }
            }
        }
        #expect(inside <= 1, "inside the fade, where the picture is clear, the lit ground moved by \(inside)/255")
    }

    /// A count or an amount given as true or false takes its default, as
    /// any value it can't use does, rather than 1 or 0: the number template
    /// with `marks` and `glow` false draws as at its defaults, and with
    /// `marks` 0 doesn't.
    @Test func aTrueOrFalseForANumberTakesItsDefault() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let theme = Self.golden(.vespers)
        let standard = try await session.render(page: "Assets/number.html", in: root, theme: theme)
        let booleans = try await session.render(
            page: "Assets/number.html", in: root, theme: theme, settings: ["marks": .bool(false), "glow": .bool(false)]
        )
        let none = try await session.render(page: "Assets/number.html", in: root, theme: theme, settings: ["marks": .number(0)])
        let pixels = try await Task.detached { [a = standard.still, b = booleans.still, c = none.still] in
            [try DesignGateTests.pixels(of: a), try DesignGateTests.pixels(of: b), try DesignGateTests.pixels(of: c)]
        }.value
        let moved = zip(pixels[0], pixels[1]).map { abs(Int($0) - Int($1)) }.max() ?? 255
        #expect(moved <= 1, "true or false for a number changed the drawing by \(moved)/255")
        let marks = zip(pixels[0], pixels[2]).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(marks >= 20, "marks 0 drew as many marks as the default")
    }
}
