import AppKit
import CoreGraphics
import Foundation
import LampCore
import LampPresentationUI
import Testing
import WebKit
@testable import LampBibleMacSupport

extension LampDesignRenderer {
    /// `page`, a file in the `Assets` of a test's workspace, drawn.
    func render(
        file page: URL, size: Size = .widescreen, theme: LampPresentationTheme, settings: [String: Value] = [:]
    ) async throws -> Drawn {
        try await render(
            page: "Assets/\(page.lastPathComponent)", in: page.deletingLastPathComponent().deletingLastPathComponent(),
            size: size, theme: theme, settings: settings
        )
    }
}

extension LampDesignRenderer.Options {
    /// No ceiling of Lamp's: the suite's time limit is the only bound, so a
    /// loaded machine is waited out (record 0102's practice).
    static let waitingOut = Self(readyTimeout: .infinity, frameTimeout: .infinity)
}

/// The slide design layer plan's gates for `render_design` (item 6):
/// G1 how long a design takes to draw, on asking; G2 whether Lamp's words
/// in the frames a page reports stay on what the page drew for them; G3
/// whether the same inputs draw the same picture, and are fingerprinted
/// alike.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(10)))
struct DesignGateTests {
    private let three = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AnimationRuntime/three")

    /// The golden deck's colours, as one theme (record 0111's deck).
    static let vespers = LampPresentationTheme(
        id: "vespers", backgroundColor: "#241318", foregroundColor: "#F7EEE9", accentColor: "#E39B5C",
        typeface: "system-serif", highlights: ["gold": "#E3C15C"]
    )
    static let themes: [LampPresentationTheme] = [vespers, .parchment]

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-design-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        return root
    }

    // MARK: - G2, geometry

    /// Words long enough to wrap, and to try a frame's width.
    static let longWords = [
        "title": "Incomprehensibilities of Counterreformational Historiography",
        "body": "Notwithstanding, the Septuagintal translators' interconfessional misunderstandings were counterbalanced.",
    ]

    /// Each fixture, in two themes and both aspects, made a deck from the
    /// frames it reports, with long words in each, and drawn by the wash
    /// solve's probe: every frame's words are judged, lie on the surface
    /// the page drew for them to half a design unit, and none overflows.
    @Test func wordsInReportedFramesStayOnTheirSurfaces() async throws {
        // Before any `ImageRenderer`: first use of NSFont beside one
        // deadlocked item 8.
        _ = NSFont.systemFont(ofSize: 12)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let pages = try DesignFixtures.write(to: root.appendingPathComponent("Assets"))
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        var drawn = 0
        for (name, page) in pages {
            for theme in Self.themes {
                for aspect in LampPresentationAspectRatio.allCases {
                    let label = "\(name) \(theme.id) \(aspect.rawValue)"
                    let size: LampDesignRenderer.Size = aspect == .widescreen ? .widescreen : .standard
                    let design = try await session.render(file: page, size: size, theme: theme)
                    #expect(design.frames.count >= 2, "\(label): \(design.frames.map(\.name))")
                    if name == "table" { try await surfacesAreWhereDrawn(design, theme: theme, label: label) }
                    let still = "Assets/still-\(drawn).png"
                    drawn += 1
                    try png(design.still).write(to: root.appendingPathComponent(still))
                    var blocks = [LampPresentationBlock(
                        id: "behind", kind: .image, assetPath: still, altText: "Design", placement: .background
                    )]
                    for frame in design.frames {
                        let title = frame.takes?.contains("title") == true
                        blocks.append(LampPresentationBlock(
                            id: "words-\(frame.name)", kind: title ? .title : .body,
                            text: Self.longWords[title ? "title" : "body"]!, frame: frame.name
                        ))
                    }
                    let slide = LampPresentationSlide(
                        layout: .blank, blocks: blocks,
                        composition: LampPresentationComposition(frames: design.frames.map { frame in
                            LampPresentationFrame(
                                name: frame.name, x: frame.content.x, y: frame.content.y,
                                width: frame.content.width, height: frame.content.height,
                                align: frame.align, anchor: frame.anchor, size: frame.size
                            )
                        })
                    )
                    let deck = LampPresentationDeck(title: "G2", aspectRatio: aspect, theme: theme, slides: [slide])
                    let probe = LampWashSolve.probe(slide: slide, wash: nil, deck: deck, measuresFits: true) { block in
                        block.assetPath.map { root.appendingPathComponent($0) }
                    }
                    guard case .judged(let asks) = probe.judged else {
                        Issue.record("\(label): the words weren't judged over the design")
                        continue
                    }
                    #expect(Set(asks.map(\.name)) == Set(design.frames.map(\.name)), "\(label): \(asks.map(\.name))")
                    let across = aspect == .widescreen ? 1_600.0 : 1_200.0
                    let slackX = 0.5 / across
                    let slackY = 0.5 / 900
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
                    #expect(Set(probe.fits.map(\.name)) == Set(design.frames.map(\.name)), "\(label): \(probe.fits.map(\.name))")
                    for fit in probe.fits {
                        #expect(!fit.overflows, "\(label): \(fit.name) overflows at \(fit.size)")
                    }
                }
            }
        }
        #expect(drawn == 12)
    }

    /// The table's header cells, read as surfaces, lie where its band is
    /// drawn: three pixels inside each read edge is the band, accent 18%
    /// over the ground, and three outside is the ground.
    private func surfacesAreWhereDrawn(_ design: LampDesignRenderer.Drawn, theme: LampPresentationTheme, label: String) async throws {
        let ground = try #require(LampPresentationColor(hex: theme.backgroundColor))
        let accent = try #require(LampPresentationColor(hex: theme.accentColor))
        let band = ground.under(accent, opacity: 0.18)
        let pixels = try await rgb(of: design.still)
        let width = Double(design.still.width), height = Double(design.still.height)
        func at(_ x: Double, _ y: Double) -> LampPresentationColor {
            let index = (Int(y.rounded(.down)) * design.still.width + Int(x.rounded(.down))) * 4
            return .init(red: Double(pixels[index]) / 255, green: Double(pixels[index + 1]) / 255, blue: Double(pixels[index + 2]) / 255)
        }
        func near(_ color: LampPresentationColor, _ want: LampPresentationColor) -> Bool {
            max(abs(color.red - want.red), abs(color.green - want.green), abs(color.blue - want.blue)) <= 3.0 / 255 + 1e-9
        }
        let heads = design.frames.filter { $0.name.hasPrefix("head-") }.sorted { $0.surface.x < $1.surface.x }
        #expect(heads.count == 3, "\(label)")
        for head in heads {
            let surface = head.surface
            let middleX = (surface.x + surface.width / 2) * width
            let top = surface.y * height
            #expect(near(at(middleX, top + 3), band), "\(label): \(head.name) inside its top \(at(middleX, top + 3))")
            #expect(near(at(middleX, top - 3), ground), "\(label): \(head.name) above its top \(at(middleX, top - 3))")
        }
        if let first = heads.first, let last = heads.last {
            let middleY = (first.surface.y + first.surface.height / 2) * height
            let left = first.surface.x * width
            let right = (last.surface.x + last.surface.width) * width
            #expect(near(at(left + 3, middleY), band), "\(label): inside the band's left \(at(left + 3, middleY))")
            #expect(near(at(left - 3, middleY), ground), "\(label): left of the band \(at(left - 3, middleY))")
            #expect(near(at(right - 3, middleY), band), "\(label): inside the band's right \(at(right - 3, middleY))")
            #expect(near(at(right + 3, middleY), ground), "\(label): right of the band \(at(right + 3, middleY))")
        }
    }

    // MARK: - G3, drift

    /// The fingerprint is canonical JSON: equal inputs agree, each input
    /// changes it, and the order keys were given in does not.
    @Test func theFingerprintCoversEachInputAndNoOrder() throws {
        let size = LampDesignRenderer.Size.widescreen
        let tokens = LampDesignRenderer.Tokens(theme: Self.vespers, height: size.height).properties
        let settings: [String: LampDesignRenderer.Value] = ["columns": .number(3), "rule": .bool(true), "tone": .text("warm")]
        let files = ["/cards.html": String(repeating: "a", count: 64), "/kit.css": String(repeating: "b", count: 64)]
        func mark(
            reader: Int = LampDesignRenderer.readerVersion, page: String = "Assets/cards.html",
            size: LampDesignRenderer.Size = size,
            tokens: [String: String] = tokens, inks: [String: String] = [:],
            settings: [String: LampDesignRenderer.Value] = settings, files: [String: String] = files
        ) -> String {
            LampDesignRenderer.fingerprint(
                reader: reader, page: page, size: size, tokens: tokens, inks: inks, settings: settings, files: files
            )
        }
        let base = mark()
        #expect(base.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
        #expect(mark() == base)
        var changed: [String: String] = [
            "reader": mark(reader: LampDesignRenderer.readerVersion + 1),
            "the page opened": mark(page: "Assets/kit.html"),
            "width": mark(size: .init(width: 1_440, height: 1_080)),
            "height": mark(size: .init(width: 1_920, height: 1_200)),
            "a new token": mark(tokens: tokens.merging(["--lamp-highlight-red": "#FF0000"]) { $1 }),
            "an ink's highlight": mark(inks: ["call out": "#AA3355"]),
            "an ink's colour": mark(inks: ["call out": "#AA3356"]),
            "a new setting": mark(settings: settings.merging(["glow": .number(0.2)]) { $1 }),
            "a setting's type": mark(settings: settings.merging(["columns": .text("3")]) { $1 }),
            "a new file": mark(files: files.merging(["/three/build/three.module.js": "c"]) { $1 }),
            "no files": mark(files: [:]),
        ]
        for key in tokens.keys { changed["token \(key)"] = mark(tokens: tokens.merging([key: "x"]) { $1 }) }
        for key in settings.keys { changed["setting \(key)"] = mark(settings: settings.merging([key: .number(9)]) { $1 }) }
        for key in files.keys { changed["file \(key)"] = mark(files: files.merging([key: "d"]) { $1 }) }
        for (input, fingerprint) in changed {
            #expect(fingerprint != base, "\(input) left the fingerprint as it was")
        }
        #expect(Set(changed.values).count == changed.count, "two changes gave one fingerprint")
        // As written in another order: settings from JSON, tokens and files
        // built up the other way round.
        let decoder = JSONDecoder()
        let forward = try decoder.decode(
            [String: LampDesignRenderer.Value].self, from: Data(#"{"columns": 3, "rule": true, "tone": "warm"}"#.utf8)
        )
        let backward = try decoder.decode(
            [String: LampDesignRenderer.Value].self, from: Data(#"{"tone": "warm", "rule": true, "columns": 3}"#.utf8)
        )
        var reversedTokens: [String: String] = [:]
        for key in tokens.keys.sorted().reversed() { reversedTokens[key] = tokens[key] }
        var reversedFiles: [String: String] = [:]
        for key in files.keys.sorted().reversed() { reversedFiles[key] = files[key] }
        #expect(mark(settings: forward) == base)
        #expect(mark(tokens: reversedTokens, settings: backward, files: reversedFiles) == base)
    }

    /// What the page is served is what is fingerprinted: a file it loads
    /// changes the fingerprint, and the theme's tokens and the settings
    /// reach the page.
    @Test func whatIsServedIsFingerprinted() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        let page = assets.appendingPathComponent("served.html")
        try """
        <!doctype html><html><head><link rel="stylesheet" href="kit.css"></head>
        <body><div id="box" data-lamp-frame="box"></div>
        <script>document.getElementById("box").style.height = (window.lampSettings.tall ? 600 : 300) + "px";</script>
        </body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let css = assets.appendingPathComponent("kit.css")
        try "body { margin: 0; background: var(--lamp-ground); } #box { margin: 100px; height: 300px; }"
            .write(to: css, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let first = try await session.render(file: page, theme: Self.vespers)
        #expect(Set(first.served.keys) == ["/served.html", "/kit.css"], "\(first.served)")
        let again = try await session.render(file: page, theme: Self.vespers)
        #expect(again.fingerprint == first.fingerprint)
        let tall = try await session.render(file: page, theme: Self.vespers, settings: ["tall": .bool(true)])
        #expect(tall.fingerprint != first.fingerprint)
        #expect(tall.frames.first?.surface.height == 0.5555, "\(tall.frames)")
        #expect(first.frames.first?.surface.height == 0.2778, "\(first.frames)")
        let parchment = try await session.render(file: page, theme: .parchment)
        #expect(parchment.fingerprint != first.fingerprint)
        try "body { margin: 0; background: var(--lamp-ground); } #box { margin: 120px; height: 300px; }"
            .write(to: css, atomically: true, encoding: .utf8)
        let restyled = try await session.render(file: page, theme: Self.vespers)
        #expect(restyled.fingerprint != first.fingerprint)
        #expect(restyled.frames.first?.surface.x == 0.0625, "\(restyled.frames)")
    }

    /// The page is drawn as pinned, and in order: `lamp.ready` asked once
    /// it has loaded with its picture, `lamp.render(0)` after it, the clock
    /// standing still, light appearance and no animation. The page says
    /// what it saw by the height of its frames, which is what Lamp reads.
    @Test func thePageIsPinnedAndReadiedInOrder() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        let dot = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.makeImage())
        try png(dot).write(to: assets.appendingPathComponent("dot.png"))
        let page = assets.appendingPathComponent("pinned.html")
        try """
        <!doctype html><html><head><style>
        body { margin: 0; background: var(--lamp-ground); }
        div { width: 100px; }
        @keyframes grow { from { height: 10px; } to { height: 800px; } }
        #moving { height: 50px; animation: grow 0.001s linear forwards; }
        #scheme { height: 100px; }
        @media (prefers-color-scheme: dark) { #scheme { height: 400px; } }
        </style></head><body>
        <img id="dot" src="dot.png">
        <div id="order" data-lamp-frame="order" style="height: 10px"></div>
        <div id="moving" data-lamp-frame="moving"></div>
        <div id="scheme" data-lamp-frame="scheme"></div>
        <script>
        const seen = [];
        const dot = document.getElementById("dot");
        window.lamp = {
          get ready() {
            seen.push("ready " + document.readyState + " " + (dot.complete && dot.naturalWidth === 4));
            return Promise.resolve();
          },
          render(t) {
            seen.push("render " + t);
            const still = Date.now() === 1767225600000 && new Date().getTime() === 1767225600000 && performance.now() === 0;
            const right = seen.join("|") === "ready complete true|render 0" && still;
            document.getElementById("order").style.height = (right ? 300 : 30) + "px";
          }
        };
        </script></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let design = try await session.render(file: page, theme: Self.vespers)
        let heights = Dictionary(uniqueKeysWithValues: design.frames.map { ($0.name, $0.surface.height) })
        #expect(heights["order"] == 0.2777, "ready then drawn, clock still: \(heights)")
        #expect(heights["moving"] == 0.0463, "no animation: \(heights)")
        #expect(heights["scheme"] == 0.0926, "light appearance: \(heights)")
    }

    /// Highlights keep their names as written: core finds one by the name
    /// emphasis gives, so `Gold` and `gold` are two (Codex, round 1).
    @Test func highlightsKeepTheirCase() {
        var theme = Self.vespers
        theme.highlights = ["Gold": "#E3C15C", "gold": "#112233"]
        let properties = LampDesignRenderer.Tokens(theme: theme, height: 1_080).properties
        #expect(properties["--lamp-highlight-Gold"] == "#E3C15C")
        #expect(properties["--lamp-highlight-gold"] == "#112233")
    }

    /// The wash solve's probe lays out no hidden copies of the words at
    /// each size unless asked: the solve never reads them (Codex, round 1).
    @Test func theWashProbeMeasuresFitsOnlyWhenAsked() {
        _ = NSFont.systemFont(ofSize: 12)
        let slide = LampPresentationSlide(
            layout: .blank, blocks: [.init(id: "w", kind: .body, text: "Grace", frame: "f")],
            composition: .init(frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.3)])
        )
        let deck = LampPresentationDeck(title: "Fits", slides: [slide])
        #expect(LampWashSolve.probe(slide: slide, wash: nil, deck: deck) { _ in nil }.fits.isEmpty)
        #expect(LampWashSolve.probe(slide: slide, wash: nil, deck: deck, measuresFits: true) { _ in nil }.fits.map(\.name) == ["f"])
    }

    /// A design page drawing with three's WebGPU renderer, through a
    /// RenderPipeline, is drawn as an animation's first frame is: its frame
    /// kept on its canvas, and drawn twice, since the first only builds its
    /// shaders (record 0025; Codex, round 1).
    @Test(.enabled(if: LampAnimationCaptureTests.hasWebGPU))
    func aWebGPUDesignIsKeptAndWarmedUp() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/gpu.html")
        try """
        <!doctype html><html><head></head><body style="margin: 0">
        <script type="module">
        import * as THREE from "three/webgpu";
        import { pass } from "three/tsl";
        const renderer = new THREE.WebGPURenderer();
        renderer.setSize(innerWidth, innerHeight);
        document.body.appendChild(renderer.domElement);
        const scene = new THREE.Scene();
        scene.background = new THREE.Color(0xff0000);
        const camera = new THREE.OrthographicCamera(-1, 1, 1, -1, 0.1, 10);
        camera.position.z = 5;
        const pipeline = new THREE.RenderPipeline(renderer);
        pipeline.outputNode = pass(scene, camera);
        window.lamp = { ready: renderer.init(), render() { pipeline.render(); } };
        </script></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let design = try await session.render(file: page, size: .init(width: 256, height: 256), theme: Self.vespers)
        let corner = try await cells(of: design.still, columns: 4, rows: 4)
        #expect(corner[0] > 0.8 && corner[1] < 0.2 && corner[2] < 0.2, "the first cell: \(corner.prefix(3))")
    }

    /// Each path is answered once a drawing: a file rewritten between the
    /// page's two requests for it is served as it first was both times,
    /// and the fingerprint is that of a drawing of those bytes alone
    /// (Codex, round 3 on item 6). Rewritten as Lamp starts waiting on
    /// `lamp.ready`, which asks for the file a second time: told so by the
    /// renderer, not by a clock.
    @Test func eachPathIsAnsweredOnceADrawing() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        let css = assets.appendingPathComponent("kit.css")
        let first = "#box { height: 300px !important; }"
        try first.write(to: css, atomically: true, encoding: .utf8)
        try """
        <!doctype html><html><head><link rel="stylesheet" href="kit.css"></head><body style="margin: 0">
        <div id="box" data-lamp-frame="box" style="height: 100px"></div>
        <script>
        window.lamp = { get ready() {
          return fetch("kit.css").then(r => r.text()).then(text => {
            const style = document.createElement("style");
            style.textContent = text;
            document.head.appendChild(style);
          });
        } };
        </script></body></html>
        """.write(to: assets.appendingPathComponent("twice.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let rewritten = try await LampAnimationRenderer.$waiting.withValue({ step, _ in
            if step == "for window.lamp.ready" {
                try? "#box { height: 150px !important; }".write(to: css, atomically: true, encoding: .utf8)
            }
        }) {
            try await session.render(file: assets.appendingPathComponent("twice.html"), theme: Self.vespers)
        }
        #expect(rewritten.frames.first?.surface.height == 0.2778, "\(rewritten.frames)")
        try first.write(to: css, atomically: true, encoding: .utf8)
        let alone = try await session.render(file: assets.appendingPathComponent("twice.html"), theme: Self.vespers)
        #expect(rewritten.fingerprint == alone.fingerprint)
    }

    /// The session keeps only Lamp's own three.js files: a path the manifest
    /// doesn't name is refused and nothing of it kept, however many a page
    /// asks for (Codex, round 4 on item 6).
    @Test func aPathThreeLacksLeavesTheSessionAsItWas() throws {
        let manifest = try #require(LampAnimationRuntime.manifest(in: three)?.files)
        let session = DesignManifestFiles(named: "three.js", folder: three, manifest: manifest)
        for path in ["build/nope.js", "examples/jsm/missing/\(UUID().uuidString).js"] {
            guard case .failure = session.file(path) else {
                Issue.record("\(path) was served")
                continue
            }
        }
        #expect(session.kept.isEmpty, "\(session.kept)")
        guard case .success = session.file("build/three.module.js") else {
            Issue.record("Lamp's three wasn't served")
            return
        }
        #expect(session.kept == ["build/three.module.js"])
    }

    /// Only a known code crosses from the page's world for a WebGPU failure,
    /// or a fixed fallback: a registry holding a megabyte of text sends
    /// Swift the fallback, not the text (Codex, round 4 on item 6). Loaded
    /// and asked in a web view of the test's own, and waited for by its
    /// navigation, not a clock.
    @Test func onlyAKnownWebGPUCodeCrosses() async throws {
        final class Loaded: NSObject, WKNavigationDelegate {
            var done: CheckedContinuation<Void, Never>?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
        }
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 64, height: 64))
        let loaded = Loaded()
        view.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            view.loadHTMLString("<!doctype html><body></body>", baseURL: nil)
        }
        func code(_ failure: String) async throws -> String? {
            _ = try await view.evaluateJavaScript("window.__lampWebGPUKeep = { failure: \(failure) }; true")
            return try await view.evaluateJavaScript(LampAnimationRenderer.webGPUFailure) as? String
        }
        #expect(try await code(#""x".repeat(1 << 20)"#) == LampAnimationRenderer.unknownWebGPUFailure)
        #expect(try await code("({ toString() { return 'keep'; } })") == LampAnimationRenderer.unknownWebGPUFailure)
        #expect(try await code(#""keep""#) == "keep")
        #expect(try await code(#""storage""#) == "storage")
        #expect(try await code("null") == nil)
        // And what it drew with: only Lamp's own modes cross, whatever the
        // registry holds (Codex, round 5 on item 6).
        func modes(_ drew: String) async throws -> String? {
            _ = try await view.evaluateJavaScript("window.__lampWebGPUKeep = { drew: \(drew) }; true")
            return try await view.evaluateJavaScript(LampAnimationRenderer.drewWithModes) as? String
        }
        #expect(try await modes(#"new Set(["x".repeat(1 << 20)])"#) == "")
        #expect(try await modes(#"{ has: () => true, toString() { return "x".repeat(1 << 20); } }"#) == "webgl+webgpu")
        #expect(try await modes(#""y".repeat(1 << 20)"#) == "")
        #expect(try await modes(#"new Set(["webgpu"])"#) == "webgpu")
        #expect(try await modes(#"new Set(["webgl", "webgpu"])"#) == "webgl+webgpu")
        // With the page's own array methods replaced, which Lamp's
        // expression never calls (Codex, round 6 on item 6).
        _ = try await view.evaluateJavaScript("""
        Array.prototype.join = function () { return "x".repeat(1 << 20); };
        Array.prototype.filter = function () { return ["page's own"]; };
        true
        """)
        #expect(try await modes(#"new Set(["webgl"])"#) == "webgl")
        #expect(try await modes(#"new Set(["webgpu"])"#) == "webgpu")
    }

    /// A file larger than what is left of a drawing's budget is refused by
    /// its size, none of it read, and the budget is as it was; one within
    /// it is read and counted (Codex, round 6 on item 6).
    @Test func aFileOverTheDrawingsBudgetIsRefusedUnread() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Data(count: 1_000).write(to: assets.appendingPathComponent("big.bin"))
        try Data(count: 60).write(to: assets.appendingPathComponent("small.bin"))
        try Data(count: 50).write(to: assets.appendingPathComponent("more.bin"))
        let folder = open(assets.path, O_RDONLY | O_DIRECTORY)
        try #require(folder >= 0)
        defer { close(folder) }
        let manifest = try #require(LampAnimationRuntime.manifest(in: three)?.files)
        let files = DesignFiles(
            three: DesignManifestFiles(named: "three.js", folder: three, manifest: manifest),
            kit: DesignManifestFiles(named: "kit", folder: three, manifest: [:]), assets: folder, head: "", budget: 100
        )
        defer { files.end() }
        final class Count: @unchecked Sendable { var bytes = 0 }
        func read(_ path: String) -> (refused: Bool, bytes: Int) {
            let count = Count()
            let answer = LampAnimationRenderer.SceneFiles.$reading.withValue({ count.bytes += $0 }) { files.first(path) }
            if case .failure = answer { return (true, count.bytes) }
            return (false, count.bytes)
        }
        #expect(read("/big.bin") == (true, 0))
        #expect(files.held == 0)
        #expect(read("/small.bin") == (false, 60))
        #expect(files.held == 60)
        #expect(read("/more.bin") == (true, 0))
        #expect(files.held == 60)
    }

    /// Lamp's three.js is served only as its manifest has it: a file
    /// changed on disk is refused, not served under the manifest's hash
    /// (Codex, round 3 on item 6).
    @Test func aThreeFileChangedOnDiskIsRefused() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = root.appendingPathComponent("Runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: three, to: copy.appendingPathComponent("three"))
        try FileManager.default.copyItem(
            at: three.deletingLastPathComponent().appendingPathComponent("webgpu-keep.js"),
            to: copy.appendingPathComponent("webgpu-keep.js")
        )
        let changed = copy.appendingPathComponent("three/build/three.module.js")
        let handle = try FileHandle(forWritingTo: changed)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n// changed\n".utf8))
        try handle.close()
        let page = root.appendingPathComponent("Assets/three.html")
        try """
        <!doctype html><html><body style="margin: 0"><div data-lamp-frame="box" style="height: 100px"></div>
        <script type="module">import * as THREE from "three"; window.made = new THREE.Vector3();</script></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: copy.appendingPathComponent("three"), options: .waitingOut)
        defer { session.close() }
        do {
            let drawn = try await session.render(file: page, theme: Self.vespers)
            Issue.record("drew with a changed three.js: \(drawn.served)")
        } catch LampDesignRenderer.RenderError.script(let message) {
            #expect(message.contains("/lamp/three/build/three.module.js") && message.contains("differs from its manifest"), "\(message)")
        }
    }

    /// A WebGPU page whose frame Lamp can't keep, its `drawImage` throwing,
    /// is refused, in Lamp's own words, and no still is written: the keep
    /// script records the failure on its registry, and Lamp reads it back
    /// from the page's world (Codex, round 3 on item 6).
    @Test(.enabled(if: LampAnimationCaptureTests.hasWebGPU))
    func aWebGPUFrameLampCantKeepIsRefused() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        <!doctype html><html><head></head><body style="margin: 0">
        <div data-lamp-frame="box" style="position: absolute; top: 0; width: 200px; height: 100px"></div>
        <script type="module">
        import * as THREE from "three/webgpu";
        CanvasRenderingContext2D.prototype.drawImage = function () { throw new Error("no copies"); };
        const renderer = new THREE.WebGPURenderer();
        renderer.setSize(innerWidth, innerHeight);
        document.body.appendChild(renderer.domElement);
        const scene = new THREE.Scene();
        scene.background = new THREE.Color(0xff0000);
        const camera = new THREE.OrthographicCamera(-1, 1, 1, -1, 0.1, 10);
        camera.position.z = 5;
        window.lamp = { ready: renderer.init(), render() { renderer.render(scene, camera); } };
        </script></body></html>
        """.write(to: root.appendingPathComponent("Assets/gpu.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        await #expect(throws: LampDesignRenderer.RenderError.webGPUFrameNotKept(LampAnimationRenderer.webGPUFailureText("keep"))) {
            _ = try await LampDesignTool.render(
                .init(page: "Assets/gpu.html", source: .theme(Self.vespers)), in: root, session: session
            )
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Assets").path)
        #expect(!names.contains { $0.hasSuffix(".jpg") }, "\(names)")
    }

    /// Five draws of each fixture in one session, and five each in a fresh
    /// one, give the same frames and the same picture, cell by cell, to
    /// 1/255: the canvas's grain included, from the seeded `Math.random`.
    @Test func drawsAgreeFreshAndKept() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let pages = try DesignFixtures.write(to: root.appendingPathComponent("Assets"))
        let kept = LampDesignRenderer(three: three, options: .waitingOut)
        defer { kept.close() }
        for (name, page) in pages {
            var draws: [(how: String, design: LampDesignRenderer.Drawn)] = []
            for index in 0..<5 {
                draws.append(("kept \(index)", try await kept.render(file: page, theme: Self.vespers)))
                let fresh = LampDesignRenderer(three: three, options: .waitingOut)
                draws.append(("fresh \(index)", try await fresh.render(file: page, theme: Self.vespers)))
                fresh.close()
            }
            let first = draws[0].design
            let firstCells = try await cells(of: first.still)
            for (how, design) in draws.dropFirst() {
                #expect(design.frames == first.frames, "\(name) \(how)")
                #expect(design.fingerprint == first.fingerprint, "\(name) \(how)")
                let now = try await cells(of: design.still)
                let difference = zip(firstCells, now).map { abs($0 - $1) }.max() ?? 1
                #expect(difference <= 1.0 / 255 + 1e-9, "\(name) \(how): cells differ by \(difference * 255)/255")
            }
        }
    }

    /// A page of the ground token alone draws the theme's ground, to
    /// 2/255, or a still would seam against a wash toward it.
    @Test func aFlatGroundDrawsTheThemesGround() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/flat.html")
        try DesignFixtures.flatGround.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let grey = LampPresentationTheme(id: "grey", backgroundColor: "#808080", foregroundColor: "#FFFFFF", accentColor: "#FF8800")
        // Saturated, where the display's colours and sRGB part most.
        let blue = LampPresentationTheme(id: "blue", backgroundColor: "#1E6BE5", foregroundColor: "#FFFFFF", accentColor: "#FFC107")
        for theme in Self.themes + [grey, blue] {
            let design = try await session.render(file: page, size: .standard, theme: theme)
            let ground = try #require(LampPresentationColor(hex: theme.backgroundColor))
            let read = try await cells(of: design.still, columns: 8, rows: 6)
            for (index, value) in read.enumerated() {
                let want = [ground.red, ground.green, ground.blue][index % 3]
                #expect(abs(value - want) <= 2.0 / 255 + 1e-9, "\(theme.id): \(value * 255) for \(want * 255)")
            }
        }
    }

    // MARK: - G1, render time

    static let library = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Lamp Bible/Library", isDirectory: true)
    /// Library deck 3583373A's writing workspace, whose `Assets` hold its
    /// 51 canvas pages.
    static let goldenAssets = library
        .appendingPathComponent("AgentWorkspaces/Writing/2E56C9D2-E2D0-4229-B3A4-60CC92060E09-915b127efb06e020/Assets")

    /// On asking (`LAMP_DESIGN_GATES=1`), on the owner's Mac only: it reads
    /// the library, copied out first, and is meant to be measured on a
    /// quiet machine in Release. Each page, the golden deck's and the
    /// fixtures, at 1920 × 1080: one cold draw in a session of its own,
    /// then 20 back to back, each in a web view of its own as every drawing
    /// is, each stage timed. It prints what it measures,
    /// prefixed `G1`, and asserts no time.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["LAMP_DESIGN_GATES"] == "1"
            && !ProcessInfo.processInfo.hostName.lowercased().contains("minitail")
            && FileManager.default.fileExists(atPath: goldenAssets.path)),
        .timeLimit(.minutes(60))
    )
    func timeEveryPage() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        // Copied, never moved or written: the library is only read.
        for name in try FileManager.default.contentsOfDirectory(atPath: Self.goldenAssets.path)
        where ["html", "js", "jpg", "png"].contains((name as NSString).pathExtension.lowercased()) {
            try FileManager.default.copyItem(
                at: Self.goldenAssets.appendingPathComponent(name), to: assets.appendingPathComponent(name)
            )
        }
        let golden = try FileManager.default.contentsOfDirectory(atPath: assets.path)
            .filter { $0.hasSuffix(".html") }.sorted().map { assets.appendingPathComponent($0) }
        let fixtures = try DesignFixtures.write(to: assets).map(\.page)
        print("G1 pages: \(golden.count) golden, \(fixtures.count) fixtures")
        var byStage: [String: [Double]] = [:]
        var pageTimes: [(page: String, median: Double, p90: Double, cold: Double)] = []
        var colds: [Double] = []
        var coldStages: [String: [Double]] = [:]
        let warm = LampDesignRenderer(three: three, options: .waitingOut)
        defer { warm.close() }
        func total(_ design: LampDesignRenderer.Drawn) -> Double { design.stages.map(\.seconds).reduce(0, +) }
        for page in golden + fixtures {
            let fresh = LampDesignRenderer(three: three, options: .waitingOut)
            let cold = try await fresh.render(file: page, theme: Self.vespers)
            fresh.close()
            colds.append(total(cold))
            for (stage, seconds) in cold.stages { coldStages[stage, default: []].append(seconds) }
            var totals: [Double] = []
            for _ in 0..<20 {
                let design = try await warm.render(file: page, theme: Self.vespers)
                totals.append(total(design))
                for (stage, seconds) in design.stages { byStage[stage, default: []].append(seconds) }
            }
            let line = (page.lastPathComponent, Self.median(totals), Self.percentile(totals, 0.9), total(cold))
            pageTimes.append(line)
            print(String(format: "G1 page %@ median %.1f ms p90 %.1f ms cold %.1f ms", line.0, line.1 * 1_000, line.2 * 1_000, line.3 * 1_000))
        }
        for stage in ["view", "load", "fonts", "images", "ready", "draw", "settle", "read", "snapshot", "reread", "still", "fingerprint"] {
            let times = byStage[stage] ?? []
            print(String(format: "G1 stage %@ median %.2f ms p90 %.2f ms (n %d)", stage, Self.median(times) * 1_000,
                         Self.percentile(times, 0.9) * 1_000, times.count))
        }
        for (stage, times) in coldStages.sorted(by: { $0.key < $1.key }) {
            print(String(format: "G1 cold stage %@ median %.1f ms max %.1f ms", stage, Self.median(times) * 1_000, (times.max() ?? 0) * 1_000))
        }
        let allTotals = pageTimes.map(\.median)
        print(String(format: "G1 all pages: median of medians %.1f ms; cold median %.1f ms max %.1f ms",
                     Self.median(allTotals) * 1_000, Self.median(colds) * 1_000, (colds.max() ?? 0) * 1_000))
        for slow in pageTimes.sorted(by: { $0.p90 > $1.p90 }).prefix(5) {
            print(String(format: "G1 slowest %@ p90 %.1f ms median %.1f ms", slow.page, slow.p90 * 1_000, slow.median * 1_000))
        }
        let worst = pageTimes.map(\.p90).max() ?? 0
        let tier = worst <= 0.15 ? "within the 150 ms target"
            : worst <= 0.3 ? "over 150 ms, under 300 ms: no debounce"
            : worst <= 1 ? "past 300 ms: Studio's re-render is debounced"
            : "past 1 s: designs render at build time only"
        print(String(format: "G1 tier: slowest p90 %.1f ms, %@", worst * 1_000, tier))
        #expect(pageTimes.count == golden.count + fixtures.count)
    }

    // MARK: - Helpers

    static func median(_ values: [Double]) -> Double { percentile(values, 0.5) }

    /// The nearest-rank percentile.
    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank - 1, 0), sorted.count - 1)]
    }

    private func png(_ image: CGImage) throws -> Data {
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// `image`'s pixels in sRGB, four bytes each, from its top row: read
    /// off the main actor, which every suite drawing a page shares.
    private func rgb(of image: CGImage) async throws -> [UInt8] {
        try await Task.detached { try Self.pixels(of: image) }.value
    }

    nonisolated static func pixels(of image: CGImage) throws -> [UInt8] {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }

    /// The mean of each cell of `image`, read in sRGB, as red, green and
    /// blue from 0 to 1, row by row.
    private func cells(of image: CGImage, columns: Int = 48, rows: Int = 27) async throws -> [Double] {
        try await Task.detached { try Self.means(of: image, columns: columns, rows: rows) }.value
    }

    nonisolated static func means(of image: CGImage, columns: Int, rows: Int) throws -> [Double] {
        let width = image.width, height = image.height
        let pixels = try Self.pixels(of: image)
        var means: [Double] = []
        for row in 0..<rows {
            for column in 0..<columns {
                var sums = [0.0, 0.0, 0.0]
                var count = 0.0
                for y in (row * height / rows)..<((row + 1) * height / rows) {
                    for x in (column * width / columns)..<((column + 1) * width / columns) {
                        let at = (y * width + x) * 4
                        for channel in 0..<3 { sums[channel] += Double(pixels[at + channel]) }
                        count += 1
                    }
                }
                means += sums.map { $0 / max(count, 1) / 255 }
            }
        }
        return means
    }
}
