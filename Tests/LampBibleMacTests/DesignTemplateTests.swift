import AppKit
import CoreGraphics
import Foundation
import LampCore
import LampPresentationUI
import Testing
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
    private func check(
        _ template: String, settings: [String: LampDesignRenderer.Value] = [:], theme: LampPresentationTheme,
        aspect: LampPresentationAspectRatio, session: LampDesignRenderer, root: URL, index: inout Int
    ) async throws {
        let label = "\(template) \(settings) \(theme.id) \(aspect.rawValue)"
        let size: LampDesignRenderer.Size = aspect == .widescreen ? .widescreen : .standard
        let design = try await session.render(
            page: "Assets/\(template).html", in: root, size: size, theme: theme, settings: settings
        )
        let expected = Self.frames(template, settings)
        #expect(design.frames.map(\.name).sorted() == expected.sorted(), "\(label): \(design.frames.map(\.name))")
        #expect(design.notes.isEmpty, "\(label): \(design.notes)")
        let still = "Assets/still-\(index).png"
        index += 1
        try png(design.still).write(to: root.appendingPathComponent(still))
        var blocks = [LampPresentationBlock(id: "behind", kind: .image, assetPath: still, altText: "Design", placement: .background)]
        for frame in design.frames {
            for (number, words) in Self.words(template, frame: frame.name).enumerated() {
                blocks.append(LampPresentationBlock(id: "\(frame.name)-\(number)", kind: words.kind, text: words.text, frame: frame.name))
            }
        }
        let slide = LampPresentationSlide(
            layout: .blank, blocks: blocks,
            composition: LampPresentationComposition(frames: design.frames.map { frame in
                LampPresentationFrame(
                    name: frame.name, x: frame.content.x, y: frame.content.y, width: frame.content.width,
                    height: frame.content.height, align: frame.align, anchor: frame.anchor, size: frame.size,
                    ink: frame.ink, rule: frame.rule, type: frame.scale.map { LampPresentationTypeTokens(scale: $0) }
                )
            })
        )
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
            let surface = frame.surface
            for region in ask.regions {
                #expect(
                    region.minX >= surface.x - slackX && region.maxX <= surface.x + surface.width + slackX
                        && region.minY >= surface.y - slackY && region.maxY <= surface.y + surface.height + slackY,
                    "\(label): \(judged.name)'s words at \(region) leave its surface \(surface)"
                )
            }
        }
        #expect(Set(probe.fits.map(\.name)) == Set(expected), "\(label): fitted \(probe.fits.map(\.name))")
        for fit in probe.fits {
            #expect(!fit.overflows, "\(label): \(fit.name) overflows at \(fit.size)")
        }
        #expect(probe.passes, "\(label): \(probe.failing ?? []) need cover")
        #expect(probe.covered.isEmpty, "\(label): covered \(probe.covered.map { "\($0.frame) \($0.cover)" })")
    }

    private func pages(in root: URL) throws {
        for template in Self.templates {
            try Self.page(template).write(
                to: root.appendingPathComponent("Assets/\(template).html"), atomically: true, encoding: .utf8
            )
        }
    }

    /// Each template at its defaults in every built-in theme and both shapes;
    /// and in Vespers, each count at its least and most and each toggle the
    /// other way, in both shapes.
    @Test func eachTemplateInEachTheme() async throws {
        // Before any `ImageRenderer`: first use of NSFont beside one
        // deadlocked item 8.
        _ = NSFont.systemFont(ofSize: 12)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try pages(in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        var index = 0
        #expect(LampPresentationTheme.builtIn.count == 7)
        for theme in LampPresentationTheme.builtIn.map(Self.golden) {
            for template in Self.templates {
                for aspect in LampPresentationAspectRatio.allCases {
                    try await check(template, theme: theme, aspect: aspect, session: session, root: root, index: &index)
                }
            }
        }
        let variants: [(String, [String: LampDesignRenderer.Value])] = [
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
        for (template, settings) in variants {
            for aspect in LampPresentationAspectRatio.allCases {
                try await check(
                    template, settings: settings, theme: Self.golden(.vespers), aspect: aspect, session: session, root: root,
                    index: &index
                )
            }
        }
        #expect(index == 7 * 9 * 2 + variants.count * 2)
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
}
