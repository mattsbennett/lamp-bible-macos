import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import JavaScriptCore
import LampCore
import LampPresentationUI
import SwiftUI
import Testing
@testable import LampBibleMacSupport

/// Lamp's design kit (the slide design layer plan's item 7; record 0119):
/// shipped beside three.js under `AnimationRuntime`, served to a design's
/// page at `/lamp/kit/` by its manifest, and fingerprinted by each file's
/// bytes.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(10)))
struct DesignKitTests {
    private static let runtime = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AnimationRuntime")
    private let three = Self.runtime.appendingPathComponent("three")
    private let kit = Self.runtime.appendingPathComponent("kit")

    /// Studio shows a setting as the kit's `template` reads it, so as the
    /// page drew it: each of these values, given to each kind of setting,
    /// read by the kit's own reading, run as kit.js has it, and by
    /// `Setting.applied` alike (Codex, on item 10's fifth commit).
    @Test func studioReadsASettingAsTheKitDoes() throws {
        let source = try String(contentsOf: kit.appendingPathComponent("kit.js"), encoding: .utf8)
        let start = try #require(source.range(of: "  const numeric = ")).lowerBound
        let end = try #require(source.range(of: "  /* A template: ")).lowerBound
        let context = try #require(JSContext())
        context.evaluateScript(String(source[start..<end]) + "\nthis.settled = settled;")
        #expect(context.exception == nil)
        let schema = """
        [{"name":"on","kind":"toggle","default":true},
         {"name":"count","kind":"count","min":2,"max":4,"default":3},
         {"name":"low","kind":"count","min":-4,"max":4,"default":0},
         {"name":"amount","kind":"amount","min":0,"max":1,"default":0.5},
         {"name":"choice","kind":"choice","choices":["lit","flat"],"default":"lit"}]
        """
        let settings = try JSONDecoder().decode([LampDesignRenderer.Setting].self, from: Data(schema.utf8))
        let values: [LampDesignRenderer.Value?] = [
            nil, .bool(true), .bool(false), .number(3), .number(2.5), .number(3.5), .number(-2.5), .number(9), .number(-9),
            .number(0.25), .text("3"), .text(" 3 "), .text("3.5"), .text("-2.5"), .text("4.6"), .text(""), .text("  "),
            .text("abc"), .text("Infinity"), .text("1e0"), .text("flat"), .text("Flat"), .text("lit"),
            .text("0b10"), .text("0B11"), .text("0o3"), .text("0x3"), .text("0X1f"), .text("-0x3"), .text("0x"), .text("0x1p1"),
            .text("+3"), .text(".5"), .text("3."), .text("."), .text("1_0"), .text("1e400"), .text("-Infinity"), .text("inf"),
            .text("nan"), .text("2e-1"), .text("2E+0"), .text("3e"), .text("\u{FEFF}3\n"), .text("٣"),
            .number(0.5.nextDown), .number(-0.5), .number(1.5.nextDown), .text("3\u{200B}"), .text("\u{85}3"), .text("\u{2003}3\u{3000}"), .text("\u{0B}3\u{2029}"),
        ]
        let encoder = JSONEncoder()
        for setting in settings {
            for value in values {
                let given = try value.map { String(decoding: try encoder.encode(["v": $0]), as: UTF8.self) } ?? "{}"
                let script = "JSON.stringify(settled(\(schema), \(given.replacingOccurrences(of: "\"v\"", with: "\"\(setting.name)\""))).\(setting.name))"
                let kitRead = try #require(context.evaluateScript(script)?.toString())
                let ours = try String(decoding: encoder.encode(setting.applied(value)), as: UTF8.self)
                #expect(ours == kitRead, "\(setting.name) given \(given)")
            }
        }
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-kit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        return root
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A runtime of the test's own in `root`: the kit copied, so it can be
    /// changed; three.js linked, since only its manifest is read here; the
    /// WebGPU keep script copied. Returns the copy's three folder, which a
    /// session is made with.
    private func runtimeCopy(in root: URL) throws -> URL {
        let copy = root.appendingPathComponent("Runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: kit, to: copy.appendingPathComponent("kit"))
        try FileManager.default.createSymbolicLink(at: copy.appendingPathComponent("three"), withDestinationURL: three)
        try FileManager.default.copyItem(
            at: Self.runtime.appendingPathComponent("webgpu-keep.js"), to: copy.appendingPathComponent("webgpu-keep.js")
        )
        return copy.appendingPathComponent("three")
    }

    /// `kit.css` in `kit` with one byte changed, in its opening comment, so
    /// it draws as before.
    private func changeOneByte(in kit: URL) throws {
        let css = kit.appendingPathComponent("kit.css")
        var data = try Data(contentsOf: css)
        let at = try #require(data.firstIndex(of: UInt8(ascii: "L")))
        data[at] = UInt8(ascii: "l")
        try data.write(to: css)
    }

    /// The kit's manifest written again, as `scripts/kit_manifest.py` writes
    /// it, for `kit` as it now is.
    private func rewriteManifest(of kit: URL) throws {
        var files: [String: String] = [:]
        for path in try Self.listed(in: kit) {
            files[path] = Self.sha256(try Data(contentsOf: kit.appendingPathComponent(path)))
        }
        let manifest: [String: Any] = ["package": "lamp-kit", "version": "1", "files": files]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: kit.appendingPathComponent("MANIFEST.json"))
    }

    /// Every file under `folder` but its manifest, hidden ones included, by
    /// its path inside it.
    private static func listed(in folder: URL) throws -> Set<String> {
        let base = folder.resolvingSymlinksInPath().path + "/"
        let walker = try #require(FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ))
        var found = Set<String>()
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            #expect(values.isSymbolicLink != true, "\(url.path) is a link")
            guard values.isRegularFile == true else { continue }
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(base.count))
            if path != "MANIFEST.json" { found.insert(path) }
        }
        return found
    }

    // MARK: - The manifest

    /// The kit as shipped is its manifest: every file listed with its
    /// bytes' hash, and nothing in the folder unlisted, so nothing ships
    /// that a page can't be served or that isn't checked.
    @Test func theKitIsItsManifest() throws {
        let manifest = try #require(LampAnimationRuntime.manifest(in: kit), "the kit has no MANIFEST.json")
        #expect(manifest.version == "1")
        let found = try Self.listed(in: kit)
        #expect(Set(manifest.files.keys) == found, "listed \(manifest.files.keys.sorted()), in the folder \(found.sorted())")
        for (path, hash) in manifest.files {
            let data = try Data(contentsOf: kit.appendingPathComponent(path))
            #expect(Self.sha256(data) == hash, "\(path) differs from its manifest: run scripts/kit_manifest.py")
        }
        #expect(found.contains("kit.css"))
        #expect(LampDesignRenderer.kitFolder(three: three).standardizedFileURL == kit.standardizedFileURL)
    }

    // MARK: - Served and fingerprinted

    /// A kit file a page loads is served, under its path on the page and its
    /// bytes' hash, and so is in the fingerprint: a kit with one byte
    /// changed, its manifest written again, draws the page under another
    /// fingerprint. A page that doesn't load the kit keeps its own.
    @Test func aKitFileIsServedAndFingerprinted() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try runtimeCopy(in: root)
        let copiedKit = LampDesignRenderer.kitFolder(three: copy)
        let assets = root.appendingPathComponent("Assets")
        let kitted = assets.appendingPathComponent("kitted.html")
        try """
        <!doctype html><html><head><link rel="stylesheet" href="/lamp/kit/kit.css"></head>
        <body><div class="lamp-slide"><div data-lamp-frame="box" style="height: 200px"></div></div></body></html>
        """.write(to: kitted, atomically: true, encoding: .utf8)
        let plain = assets.appendingPathComponent("plain.html")
        try """
        <!doctype html><html><body style="margin: 0"><div data-lamp-frame="box" style="height: 200px"></div></body></html>
        """.write(to: plain, atomically: true, encoding: .utf8)

        let before = LampDesignRenderer(three: copy, options: .waitingOut)
        let kittedBefore = try await before.render(file: kitted, theme: .vespers)
        let plainBefore = try await before.render(file: plain, theme: .vespers)
        before.close()
        let shipped = try Self.sha256(Data(contentsOf: copiedKit.appendingPathComponent("kit.css")))
        #expect(Set(kittedBefore.served.keys) == ["/kitted.html", "/lamp/kit/kit.css"], "\(kittedBefore.served)")
        #expect(kittedBefore.served["/lamp/kit/kit.css"] == shipped, "\(kittedBefore.served)")
        #expect(Set(plainBefore.served.keys) == ["/plain.html"], "\(plainBefore.served)")

        try changeOneByte(in: copiedKit)
        try rewriteManifest(of: copiedKit)
        let after = LampDesignRenderer(three: copy, options: .waitingOut)
        defer { after.close() }
        let kittedAfter = try await after.render(file: kitted, theme: .vespers)
        let plainAfter = try await after.render(file: plain, theme: .vespers)
        let changed = try Self.sha256(Data(contentsOf: copiedKit.appendingPathComponent("kit.css")))
        #expect(changed != shipped)
        #expect(kittedAfter.served["/lamp/kit/kit.css"] == changed, "\(kittedAfter.served)")
        #expect(kittedAfter.fingerprint != kittedBefore.fingerprint)
        #expect(kittedAfter.frames == kittedBefore.frames, "one byte in a comment moved a frame")
        #expect(plainAfter.fingerprint == plainBefore.fingerprint)
    }

    /// The kit is served only as its manifest has it: a file changed on disk
    /// and not listed again is refused, not served under the manifest's hash,
    /// and the drawing fails naming it.
    @Test func aKitFileChangedOnDiskIsRefused() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try runtimeCopy(in: root)
        try changeOneByte(in: LampDesignRenderer.kitFolder(three: copy))
        let page = root.appendingPathComponent("Assets/kitted.html")
        try """
        <!doctype html><html><head><link rel="stylesheet" href="/lamp/kit/kit.css"></head>
        <body><div class="lamp-slide"><div data-lamp-frame="box" style="height: 200px"></div></div></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: copy, options: .waitingOut)
        defer { session.close() }
        do {
            let drawn = try await session.render(file: page, theme: .vespers)
            Issue.record("drew with a changed kit: \(drawn.served)")
        } catch LampDesignRenderer.RenderError.script(let message) {
            #expect(message.contains("/lamp/kit/kit.css") && message.contains("differs from its manifest"), "\(message)")
        }
    }

    /// The session keeps only the kit's own files: a path its manifest
    /// doesn't name is refused and nothing of it kept. And `/lamp/kit/` is
    /// answered from the kit before `Assets`, so a folder there of that name
    /// is never served in its place.
    @Test func aPathTheKitLacksLeavesTheSessionAsItWas() throws {
        let manifest = try #require(LampAnimationRuntime.manifest(in: kit)?.files)
        let session = DesignManifestFiles(named: "kit", folder: kit, manifest: manifest)
        for path in ["nope.css", "templates/\(UUID().uuidString).js", "../three/build/three.module.js", "MANIFEST.json", ""] {
            guard case .failure = session.file(path) else {
                Issue.record("‘\(path)’ was served")
                continue
            }
        }
        #expect(session.kept.isEmpty, "\(session.kept)")
        guard case .success(let file) = session.file("kit.css") else {
            Issue.record("Lamp's kit wasn't served")
            return
        }
        #expect(session.kept == ["kit.css"])
        #expect(file.hash == manifest["kit.css"])

        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        let shadow = assets.appendingPathComponent("lamp/kit", isDirectory: true)
        try FileManager.default.createDirectory(at: shadow, withIntermediateDirectories: true)
        try "body { background: red; }".write(to: shadow.appendingPathComponent("kit.css"), atomically: true, encoding: .utf8)
        try "body { background: red; }".write(to: shadow.appendingPathComponent("extra.css"), atomically: true, encoding: .utf8)
        let held = open(assets.path, O_RDONLY | O_DIRECTORY)
        try #require(held >= 0)
        defer { close(held) }
        let threeManifest = try #require(LampAnimationRuntime.manifest(in: three)?.files)
        let files = DesignFiles(
            three: DesignManifestFiles(named: "three.js", folder: three, manifest: threeManifest),
            kit: DesignManifestFiles(named: "kit", folder: kit, manifest: manifest), assets: held, head: ""
        )
        defer { files.end() }
        guard case .success(let served) = files.first("/lamp/kit/kit.css") else {
            Issue.record("the kit's stylesheet wasn't served")
            return
        }
        #expect(Self.sha256(served.data) == manifest["kit.css"], "Assets' lamp/kit/kit.css was served in the kit's place")
        guard case .failure = files.first("/lamp/kit/extra.css") else {
            Issue.record("Assets' lamp/kit/extra.css was served at the kit's path")
            return
        }
        #expect(Set(files.served.keys) == ["/lamp/kit/kit.css"], "\(files.served)")
    }

    // MARK: - Derived colours

    /// The kit's derived colours are the theme's tokens mixed as its
    /// stylesheet says, drawn to 3/255 of the same mix made in Swift, in a
    /// dark theme and a light one: a surface and quiet ink toward the ink, a
    /// hairline of the accent over the ground, and shade away from the ink,
    /// toward black under Vespers' light ink and toward white under
    /// Parchment's dark ink.
    @Test func theDerivedColoursAreTheTokensMixed() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/swatches.html")
        try """
        <!doctype html><html><head><link rel="stylesheet" href="/lamp/kit/kit.css"><style>
        .swatch { position: absolute; top: 300px; width: 200px; height: 200px; }
        </style></head><body><div class="lamp-slide">
        <div class="swatch" style="left: 100px; background: var(--lamp-surface)"></div>
        <div class="swatch" style="left: 400px; background: var(--lamp-quiet)"></div>
        <div class="swatch" style="left: 700px; background: var(--lamp-hairline)"></div>
        <div class="swatch" style="left: 1000px; background: var(--lamp-shade)"></div>
        </div></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let black = LampPresentationColor(red: 0, green: 0, blue: 0)
        let white = LampPresentationColor(red: 1, green: 1, blue: 1)
        for (theme, away) in [(LampPresentationTheme.vespers, black), (.parchment, white)] {
            let ground = try #require(LampPresentationColor(hex: theme.backgroundColor))
            let ink = try #require(LampPresentationColor(hex: theme.foregroundColor))
            let accent = try #require(LampPresentationColor(hex: theme.accentColor))
            let design = try await session.render(file: page, theme: theme)
            let pixels = try await Task.detached { [still = design.still] in try DesignGateTests.pixels(of: still) }.value
            func at(_ x: Int, _ y: Int) -> LampPresentationColor {
                let index = (y * design.still.width + x) * 4
                return .init(red: Double(pixels[index]) / 255, green: Double(pixels[index + 1]) / 255, blue: Double(pixels[index + 2]) / 255)
            }
            let wanted: [(name: String, x: Int, color: LampPresentationColor)] = [
                ("ground", 1_500, ground),
                ("surface", 200, ground.under(ink, opacity: 0.06)),
                ("quiet", 500, ground.under(ink, opacity: 0.65)),
                ("hairline", 800, ground.under(accent, opacity: 0.22)),
                ("shade", 1_100, ground.under(away, opacity: 0.70)),
            ]
            for (name, x, want) in wanted {
                let read = at(x, 400)
                let difference = max(abs(read.red - want.red), abs(read.green - want.green), abs(read.blue - want.blue))
                #expect(difference <= 3.0 / 255 + 1e-9,
                        "\(theme.id) \(name): drew \(read), the mix is \(want), \(difference * 255)/255 apart")
            }
        }
    }

    // MARK: - A frame's scale, ink and rule

    /// A report of frames as the reader returns it, each with the given
    /// attributes, side by side across the slide.
    private static func report(_ frames: [[String: String]]) throws -> LampDesignRenderer.Report {
        var read: [[String: Any]] = []
        for (index, attributes) in frames.enumerated() {
            let left = Double(index) * 60
            var frame: [String: Any] = [
                "content": ["left": left + 10, "top": 10, "right": left + 50, "bottom": 50],
                "surface": ["left": left, "top": 0, "right": left + 60, "bottom": 60],
            ]
            for (key, value) in attributes { frame[key] = value }
            read.append(frame)
        }
        let json: [String: Any] = ["width": 1_920, "height": 1_080, "frames": read, "elements": read.count]
        return try JSONDecoder().decode(LampDesignRenderer.Report.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Each frame keeps the scale, ink and rule its page gives where Lamp
    /// can read them; a value it can't is dropped from its frame, which is
    /// kept, with a note naming the frame.
    @Test func framesKeepTheirScaleInkAndRule() throws {
        let (frames, notes) = LampDesignRenderer.frames(from: try Self.report([
            ["name": "title", "scale": "2.5", "ink": "accent", "rule": "leading 8"],
            ["name": "least", "scale": "1", "ink": "foreground", "rule": "top"],
            ["name": "most", "scale": "3.5", "ink": "gold", "rule": "bottom 16"],
            ["name": "plain"],
            ["name": "big", "scale": "3.6"],
            ["name": "small", "scale": "0.9"],
            ["name": "word", "scale": "large"],
            ["name": "ground", "ink": "background"],
            ["name": "unknown", "ink": "Gold"],
            ["name": "side", "rule": "left 8"],
            ["name": "heavy", "rule": "leading 17"],
            ["name": "twice", "rule": "leading 8 9"],
            ["name": "empty", "rule": ""],
        ]), highlights: ["gold"])
        let byName = Dictionary(uniqueKeysWithValues: frames.map { ($0.name, $0) })
        #expect(frames.count == 13, "\(frames.map(\.name))")
        #expect(byName["title"]?.scale == 2.5 && byName["title"]?.ink == "accent")
        #expect(byName["title"]?.rule == LampPresentationFrameRule(edge: "leading", weight: 8))
        #expect(byName["least"]?.scale == 1 && byName["least"]?.ink == "foreground")
        #expect(byName["least"]?.rule == LampPresentationFrameRule(edge: "top"))
        #expect(byName["most"]?.scale == 3.5 && byName["most"]?.ink == "gold")
        #expect(byName["most"]?.rule == LampPresentationFrameRule(edge: "bottom", weight: 16))
        let plain = try #require(byName["plain"])
        #expect(plain.scale == nil && plain.ink == nil && plain.rule == nil)
        for name in ["big", "small", "word"] {
            #expect(byName[name]?.scale == nil, "\(name)")
        }
        for name in ["ground", "unknown"] {
            #expect(byName[name]?.ink == nil, "\(name)")
        }
        for name in ["side", "heavy", "twice", "empty"] {
            #expect(byName[name]?.rule == nil, "\(name)")
        }
        for name in ["big", "small", "word", "ground", "unknown", "side", "heavy", "twice", "empty"] {
            #expect(notes.filter { $0.contains("‘\(name)’") }.count == 1, "\(name): \(notes)")
        }
        #expect(notes.count == 9, "\(notes)")
    }

    /// A frame's ink may name any highlight core resolves as that
    /// highlight (`frameColor`), whatever the CSS tokens' rule: a name with
    /// an underscore is kept, and its token reaches the page by that name.
    /// `background` is the slide's ground in core, so it is refused with a
    /// note even where a highlight takes that name, as is a highlight spelt
    /// as a hex or of a colour Lamp can't read.
    @Test func anInkNamesAHighlightAsCoreReadsIt() async throws {
        var theme = LampPresentationTheme.vespers
        theme.highlights = [
            "first_covenant": "#AA3355", "background": "#112233", "gold": "#E3C15C", "#ABCDEF": "#ABCDEF", "faded": "grey",
            "#mercy": "#33AA55",
        ]
        // `#mercy` is a name, as core's `frameColor` reads it; `#ABCDEF` is
        // a colour (Codex, round 2 on item 7).
        #expect(LampDesignRenderer.inkHighlights(of: theme) == ["first_covenant", "gold", "#mercy"])
        // A highlight named `background` in the ground's own colour, which
        // core's `frameColor` alone would let through: refused by its name.
        var grounded = theme
        grounded.highlights = ["background": theme.backgroundColor, "gold": "#E3C15C"]
        #expect(LampDesignRenderer.inkHighlights(of: grounded) == ["gold"])
        #expect(LampDesignRenderer.Tokens(theme: theme, height: 1_080).properties["--lamp-highlight-first_covenant"] == "#AA3355")
        let (frames, notes) = LampDesignRenderer.frames(from: try Self.report([
            ["name": "covenant", "ink": "first_covenant"], ["name": "ground", "ink": "background"],
            ["name": "mercy", "ink": "#mercy"], ["name": "hex", "ink": "#AABBCC"],
        ]), highlights: LampDesignRenderer.inkHighlights(of: theme))
        #expect(frames.first { $0.name == "covenant" }?.ink == "first_covenant")
        #expect(frames.first { $0.name == "ground" }?.ink == nil)
        #expect(frames.first { $0.name == "mercy" }?.ink == "#mercy")
        #expect(frames.first { $0.name == "hex" }?.ink == nil)
        #expect(notes.contains { $0.contains("‘hex’") && $0.contains("never a hex") }, "\(notes)")
        #expect(!notes.contains { $0.contains("‘mercy’") }, "\(notes)")
        #expect(notes.contains { $0.contains("‘ground’") && $0.contains("ground, which words never take") }, "\(notes)")

        // Drawn: the page reads the highlight's token by its own name, and
        // the frame keeps its ink.
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/covenant.html")
        try Self.kitPage("""
        const canvas = lampKit.ground({ glow: 0, vignette: 0, grain: 0 });
        const pen = canvas.getContext("2d");
        pen.fillStyle = lampKit.color("highlight-first_covenant");
        pen.fillRect(0, 0, canvas.width / 2, canvas.height);
        lampKit.frame("covenant", [0.6, 0.3, 0.3, 0.3], { ink: "first_covenant" });
        """).write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let drawn = try await session.render(file: page, theme: theme)
        #expect(drawn.frames.first?.ink == "first_covenant", "\(drawn.frames) \(drawn.notes)")
        let bytes = try await pixels(drawn.still)
        let at = (540 * drawn.still.width + 400) * 4
        #expect(abs(Int(bytes[at]) - 0xAA) <= 3 && abs(Int(bytes[at + 1]) - 0x33) <= 3 && abs(Int(bytes[at + 2]) - 0x55) <= 3,
                "the highlight's token drew \(bytes[at..<(at + 3)].map { $0 })")
    }

    /// The fingerprint covers what a frame's ink is read against: a
    /// highlight whose name is no CSS token's, such as `call out`, changes
    /// the frames a page reports, so it changes `with` too (Codex, round 2
    /// on item 7).
    @Test func aHighlightAFrameNamesIsInTheFingerprint() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/call.html")
        try """
        <!doctype html><html><body style="margin: 0">
        <div data-lamp-frame="call" data-lamp-frame-ink="call out" style="height: 200px"></div>
        </body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        var called = LampPresentationTheme.vespers
        called.highlights = ["call out": "#AA3355"]
        #expect(LampDesignRenderer.Tokens(theme: called, height: 1_080).properties["--lamp-highlight-call out"] == nil)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let plain = try await session.render(file: page, theme: .vespers)
        let withCall = try await session.render(file: page, theme: called)
        #expect(plain.frames.first?.ink == nil && withCall.frames.first?.ink == "call out")
        #expect(plain.fingerprint != withCall.fingerprint, "two compositions under one fingerprint")
        var recoloured = called
        recoloured.highlights = ["call out": "#AA3356"]
        #expect(try await session.render(file: page, theme: recoloured).fingerprint != withCall.fingerprint)
    }

    /// A picture toned onto a canvas of its own, `into: true`, lies over the
    /// lit ground drawn before it and under the page's structure placed
    /// before it: the picture shows where the ground was, and a card stays
    /// on top (Codex, round 2 on item 7).
    @Test func aPictureOnACanvasOfItsOwnLiesOverTheGround() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.writeStripes(to: assets.appendingPathComponent("stripes.png"))
        let card = "lampKit.frame(\"card\", [0.1, 0.1, 0.3, 0.3], { class: \"lamp-card\" });"
        try Self.kitPage("lampKit.ground(); \(card)").write(to: assets.appendingPathComponent("bare.html"), atomically: true, encoding: .utf8)
        try Self.kitPage("lampKit.ground(); \(card) await lampKit.tone('stripes.png', { into: true });")
            .write(to: assets.appendingPathComponent("toned.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let bare = try await session.render(file: assets.appendingPathComponent("bare.html"), theme: .vespers)
        let toned = try await session.render(file: assets.appendingPathComponent("toned.html"), theme: .vespers)
        let (without, with) = (try await pixels(bare.still), try await pixels(toned.still))
        let width = bare.still.width
        func at(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(bytes[(y * width + x) * 4 + $0]) } }
        let open = zip(at(without, width * 3 / 4, 540), at(with, width * 3 / 4, 540)).map { abs($0 - $1) }.max() ?? 0
        #expect(open >= 20, "the picture is under the ground")
        let ground = try #require(LampPresentationColor(hex: LampPresentationTheme.vespers.backgroundColor))
        let ink = try #require(LampPresentationColor(hex: LampPresentationTheme.vespers.foregroundColor))
        let surface = ground.under(ink, opacity: 0.06)
        let inCard = at(with, Int(0.25 * Double(width)), Int(0.25 * 1_080))
        let want = [surface.red, surface.green, surface.blue].map { Int(($0 * 255).rounded()) }
        #expect(zip(inCard, want).allSatisfy { abs($0 - $1) <= 3 }, "the card is under the picture: \(inCard), not \(want)")
    }

    /// `tone` waits for an image element whose `src` was just set until it
    /// is decoded, rather than drawing it with no size: a page that sets
    /// `src` and tones the image in the same turn gets its picture (Codex,
    /// round 3 on item 7).
    @Test func anImageJustGivenItsSourceIsTonedOnceDecoded() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.writeStripes(to: assets.appendingPathComponent("stripes.png"))
        let ground = "const canvas = lampKit.ground({ glow: 0, vignette: 0, grain: 0 });"
        try Self.kitPage(ground).write(to: assets.appendingPathComponent("bare.html"), atomically: true, encoding: .utf8)
        try Self.kitPage("""
        \(ground)
        const image = new Image();
        image.src = "stripes.png";
        await lampKit.tone(image, { into: canvas });
        """).write(to: assets.appendingPathComponent("image.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let bare = try await pixels(session.render(file: assets.appendingPathComponent("bare.html"), theme: .vespers).still)
        let toned = try await pixels(session.render(file: assets.appendingPathComponent("image.html"), theme: .vespers).still)
        let moved = zip(bare, toned).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(moved >= 20, "the image wasn't drawn: it was toned before it had loaded")
    }

    /// A lazy image taken out of the document never starts loading, so
    /// waiting for it to decode would wait for ever: `tone` makes it eager
    /// first, and it draws. Under `.waitingOut`, so without that the drawing
    /// hangs until the suite's time limit (Codex, round 4 on item 7).
    @Test func aLazyImageOutOfTheDocumentIsToned() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.writeStripes(to: assets.appendingPathComponent("stripes.png"))
        let ground = "const canvas = lampKit.ground({ glow: 0, vignette: 0, grain: 0 });"
        try Self.kitPage(ground).write(to: assets.appendingPathComponent("bare.html"), atomically: true, encoding: .utf8)
        try Self.kitPage("""
        \(ground)
        const image = document.createElement("img");
        image.loading = "lazy";
        document.body.appendChild(image);
        image.src = "stripes.png";
        image.remove();
        await lampKit.tone(image, { into: canvas });
        """).write(to: assets.appendingPathComponent("lazy.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let bare = try await pixels(session.render(file: assets.appendingPathComponent("bare.html"), theme: .vespers).still)
        let toned = try await pixels(session.render(file: assets.appendingPathComponent("lazy.html"), theme: .vespers).still)
        let moved = zip(bare, toned).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(moved >= 20, "the lazy image wasn't drawn")
    }

    /// A layer `tone` returns, drawn into no canvas, takes its alpha too:
    /// at 0 it is clear, so the page drawing it over the ground leaves the
    /// ground as it was (Codex, round 3 on item 7).
    @Test func aLayerToneReturnsTakesItsAlpha() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.writeStripes(to: assets.appendingPathComponent("stripes.png"))
        let ground = "const canvas = lampKit.ground({ glow: 0, vignette: 0, grain: 0 });"
        try Self.kitPage(ground).write(to: assets.appendingPathComponent("bare.html"), atomically: true, encoding: .utf8)
        for (name, alpha) in [("clear", "0"), ("whole", "1")] {
            try Self.kitPage("""
            \(ground)
            const layer = await lampKit.tone("stripes.png", { alpha: \(alpha) });
            canvas.getContext("2d").drawImage(layer, 0, 0);
            """).write(to: assets.appendingPathComponent("\(name).html"), atomically: true, encoding: .utf8)
        }
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let bare = try await pixels(session.render(file: assets.appendingPathComponent("bare.html"), theme: .vespers).still)
        let clear = try await pixels(session.render(file: assets.appendingPathComponent("clear.html"), theme: .vespers).still)
        let whole = try await pixels(session.render(file: assets.appendingPathComponent("whole.html"), theme: .vespers).still)
        #expect((zip(bare, clear).map { abs(Int($0) - Int($1)) }.max() ?? 255) <= 1, "a layer at alpha 0 drew")
        #expect((zip(bare, whole).map { abs(Int($0) - Int($1)) }.max() ?? 0) >= 20, "a layer at alpha 1 didn't draw")
    }

    /// A frame's ink names a theme colour, never a hex, so a design's words
    /// follow the theme it is drawn in: a hex is refused with a note saying
    /// so, even one that is the theme's own accent, and the frame is kept.
    /// Read from a page drawn, as `render_design` reads one.
    @Test func aHexInkIsRefused() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/inked.html")
        try """
        <!doctype html><html><body style="margin: 0">
        <div data-lamp-frame="hex" data-lamp-frame-ink="\(LampPresentationTheme.vespers.accentColor)" style="height: 200px"></div>
        <div data-lamp-frame="named" data-lamp-frame-ink="accent" data-lamp-frame-scale="2" data-lamp-frame-rule="leading 8"
          style="height: 200px"></div>
        </body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let drawn = try await session.render(file: page, theme: .vespers)
        #expect(drawn.frames.map(\.name) == ["hex", "named"])
        #expect(drawn.frames.first?.ink == nil)
        #expect(drawn.notes.contains { $0.contains("‘hex’") && $0.contains("never a hex") }, "\(drawn.notes)")
        #expect(drawn.frames.last?.ink == "accent" && drawn.frames.last?.scale == 2)
        #expect(drawn.frames.last?.rule == LampPresentationFrameRule(edge: "leading", weight: 8))
    }

    // MARK: - The structure classes

    /// CSS's named colours and `transparent`: none may appear in the kit.
    static let colourNames: Set<String> = Set("""
    aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown burlywood
    cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray
    darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen
    darkslateblue darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue
    firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew
    hotpink indianred indigo ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan
    lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray
    lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon mediumaquamarine mediumblue
    mediumorchid mediumpurple mediumseagreen mediumslateblue mediumspringgreen mediumturquoise mediumvioletred
    midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive olivedrab orange orangered orchid
    palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue purple
    rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue
    slateblue slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white
    whitesmoke yellow yellowgreen transparent
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// What in `text`, a kit file's, names a colour of its own rather than
    /// a token's: a `#hex`; a colour function, unless it is a relative
    /// colour from a Lamp token (`oklch(from var(--lamp-…) …)`); and a
    /// colour's name, in a stylesheet anywhere, and in a script inside its
    /// strings, where a script's colours are (its own names, such as
    /// `lampKit.color`, aren't colours); and a six-digit `0x` number in a
    /// script's code. Comments are left out first.
    static func colours(in text: String, script: Bool) -> [String] {
        var code = text.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: " ", options: .regularExpression)
        if script {
            code = code.replacingOccurrences(of: #"(?m)(^|[^:"'`\\])//[^\n]*"#, with: "$1", options: .regularExpression)
        }
        var found: [String] = []
        func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [String] {
            let expression = try! NSRegularExpression(pattern: pattern, options: options)
            return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
                String(text[Range($0.range, in: text)!])
            }
        }
        found += matches(#"\b0x[0-9A-Fa-f]{6}\b"#, in: code)
        let places = script ? matches(#""[^"\n]*"|'[^'\n]*'|`[^`]*`"#, in: code) : [code]
        for place in places {
            found += matches(#"#[0-9A-Fa-f]{3,8}\b"#, in: place)
            found += matches(
                #"\b(rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(\s*(?!from\s+var\(--lamp-)"#, in: place, options: .caseInsensitive
            )
            for word in matches(#"[A-Za-z][A-Za-z0-9-]*"#, in: place) where colourNames.contains(word.lowercased()) {
                found.append(word)
            }
        }
        return found
    }

    /// The kit names no colour: every colour in it is a token, or mixed from
    /// tokens, so a theme change re-colours a design and a grey theme draws
    /// grey. The lint itself is checked against what it must catch.
    @Test func theKitNamesNoColour() throws {
        for (sample, script) in [
            ("a { color: #fff; }", false), ("a { color: rgb(1 2 3); }", false), ("a { color: hsl(0 0% 0%); }", false),
            ("a { color: oklch(0.5 0.1 30); }", false), ("a { border: 1px solid tan; }", false),
            ("a { background: color-mix(in srgb, red 5%, var(--lamp-ink)); }", false),
            ("a { color: transparent; }", false), ("g.fillStyle = 'gold';", true), ("const c = \"#E39B5C\";", true),
            ("const ground = 0x211117;", true), ("ctx.fillStyle = `rgba(0, 0, 0, ${a})`;", true),
            ("pen.fillStyle = 'color(srgb 1 0 0)';", true), ("probe.style.color = `oklch(0.5 0.1 ${hue})`;", true),
        ] {
            #expect(!Self.colours(in: sample, script: script).isEmpty, "the lint missed \(sample)")
        }
        for (sample, script) in [
            ("a { color: oklch(from var(--lamp-accent) l c h / 0.2); white-space: nowrap; }", false),
            ("/* red, #fff */ a { background: color-mix(in srgb, var(--lamp-ink) 6%, var(--lamp-ground)); }", false),
            ("const seed = 0x6D2B79F5; // gold, #fff\nconst tan = Math.tan(1);", true),
            ("function color(name) { return probe(`oklch(from var(--lamp-${name}) l c h)`); } color('surface');", true),
        ] {
            #expect(Self.colours(in: sample, script: script).isEmpty, "the lint flagged \(sample): \(Self.colours(in: sample, script: script))")
        }
        let files = try Self.listed(in: kit)
        #expect(files.contains("kit.css"))
        for path in files.sorted() {
            let text = try String(contentsOf: kit.appendingPathComponent(path), encoding: .utf8)
            let found = Self.colours(in: text, script: path.hasSuffix(".js"))
            #expect(found.isEmpty, "\(path) names colours of its own: \(found)")
        }
    }

    /// A page using each structure class, laid out over the slide.
    static let structures = """
    <!doctype html><html><head><link rel="stylesheet" href="/lamp/kit/kit.css"><style>
    .at { position: absolute; }
    </style></head><body><div class="lamp-slide">
    <div class="at lamp-card" data-lamp-frame="card" style="left: 100px; top: 100px; width: 400px; height: 300px"></div>
    <div class="at lamp-card lamp-ruled lamp-raised" style="left: 600px; top: 100px; width: 400px; height: 300px"></div>
    <div class="at lamp-band" data-lamp-frame="band" style="left: 1100px; top: 140px; width: 700px; height: 200px"></div>
    <div class="at lamp-grid" style="left: 100px; top: 480px; width: 500px; height: 150px; --lamp-columns: 2">
      <div class="lamp-card"></div><div class="lamp-card"></div></div>
    <div class="at lamp-table" style="left: 700px; top: 480px; width: 600px; height: 200px">
      <div class="lamp-head"></div><div class="lamp-head"></div><div class="lamp-head"></div>
      <div></div><div></div><div></div><div class="lamp-alt"></div><div class="lamp-alt"></div><div class="lamp-alt"></div></div>
    <div class="at lamp-steps" style="left: 1400px; top: 480px; width: 400px; height: 200px">
      <div></div><div></div><div></div></div>
    <div class="at lamp-timeline" style="left: 100px; top: 760px; width: 1000px; height: 100px">
      <div class="lamp-dot" style="left: 10%; top: 50%"></div><div class="lamp-dot" style="left: 60%; top: 50%"></div></div>
    <hr class="at lamp-rule" style="left: 1200px; top: 780px; width: 300px">
    <div class="at lamp-rule lamp-down" style="left: 1550px; top: 740px; height: 200px"></div>
    <div class="at lamp-quote-mark" style="left: 1650px; top: 740px"></div>
    </div></body></html>
    """

    /// The structure classes in a grey theme draw grey: no cell's red,
    /// green and blue differ by more than 3/255, so no colour comes from
    /// anywhere but the tokens.
    @Test func aGreyThemeDrawsGrey() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/structures.html")
        try Self.structures.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for (ground, ink, accent) in [("#3A3A3A", "#E6E6E6", "#A8A8A8"), ("#F2F2F2", "#1C1C1C", "#5A5A5A")] {
            let grey = LampPresentationTheme(id: "grey", backgroundColor: ground, foregroundColor: ink, accentColor: accent)
            let design = try await session.render(file: page, theme: grey)
            let cells = try await Task.detached { [still = design.still] in
                try DesignGateTests.means(of: still, columns: 96, rows: 54)
            }.value
            var worst = 0.0
            for cell in stride(from: 0, to: cells.count, by: 3) {
                let channels = cells[cell..<(cell + 3)]
                worst = max(worst, (channels.max() ?? 0) - (channels.min() ?? 0))
            }
            #expect(worst <= 3.0 / 255 + 1e-9, "\(ground): a cell's channels differ by \(worst * 255)/255")
            // And the page drew something besides its ground.
            #expect(Set(cells.map { ($0 * 255).rounded() }).count > 4, "\(ground): nothing but the ground was drawn")
        }
    }

    /// A card's and a band's edges lie where their surface is read: three
    /// pixels inside the middle of each reported edge is the surface the
    /// class draws, and three outside is the ground, in a dark theme and a
    /// light one.
    @Test func cardAndBandEdgesAreWhereTheirSurfacesAreRead() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/structures.html")
        try Self.structures.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for theme in [LampPresentationTheme.vespers, .parchment] {
            let ground = try #require(LampPresentationColor(hex: theme.backgroundColor))
            let ink = try #require(LampPresentationColor(hex: theme.foregroundColor))
            let accent = try #require(LampPresentationColor(hex: theme.accentColor))
            let surface = ground.under(ink, opacity: 0.06)
            let band = surface.under(accent, opacity: 0.16)
            let design = try await session.render(file: page, theme: theme)
            #expect(design.frames.map(\.name) == ["card", "band"], "\(theme.id): \(design.frames.map(\.name))")
            let pixels = try await Task.detached { [still = design.still] in try DesignGateTests.pixels(of: still) }.value
            let width = Double(design.still.width), height = Double(design.still.height)
            func at(_ x: Double, _ y: Double) -> LampPresentationColor {
                let index = (Int(y.rounded(.down)) * design.still.width + Int(x.rounded(.down))) * 4
                return .init(red: Double(pixels[index]) / 255, green: Double(pixels[index + 1]) / 255, blue: Double(pixels[index + 2]) / 255)
            }
            func near(_ color: LampPresentationColor, _ want: LampPresentationColor) -> Bool {
                max(abs(color.red - want.red), abs(color.green - want.green), abs(color.blue - want.blue)) <= 3.0 / 255 + 1e-9
            }
            for (frame, inside) in [("card", surface), ("band", band)] {
                let rect = try #require(design.frames.first { $0.name == frame }?.surface)
                let left = rect.x * width, right = (rect.x + rect.width) * width
                let top = rect.y * height, bottom = (rect.y + rect.height) * height
                let middleX = (left + right) / 2, middleY = (top + bottom) / 2
                let probes: [(String, (Double, Double), (Double, Double))] = [
                    ("top", (middleX, top + 3), (middleX, top - 3)),
                    ("bottom", (middleX, bottom - 3), (middleX, bottom + 3)),
                    ("left", (left + 3, middleY), (left - 3, middleY)),
                    ("right", (right - 3, middleY), (right + 3, middleY)),
                ]
                for (side, inPoint, outPoint) in probes {
                    let read = at(inPoint.0, inPoint.1), beyond = at(outPoint.0, outPoint.1)
                    #expect(near(read, inside), "\(theme.id) \(frame) inside its \(side): \(read), not \(inside)")
                    #expect(near(beyond, ground), "\(theme.id) \(frame) outside its \(side): \(beyond), not \(ground)")
                }
            }
        }
    }

    // MARK: - The lit ground and tone

    /// A picture of four coloured stripes, red, green, blue and yellow, at
    /// `url`, for toning.
    private static func writeStripes(to url: URL) throws {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for (index, color) in [(1.0, 0.1, 0.1), (0.1, 0.9, 0.2), (0.1, 0.2, 1.0), (1.0, 0.9, 0.1)].enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: index * 16, y: 0, width: 16, height: 32))
        }
        let image = try #require(context.makeImage())
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    }

    /// A page of the kit's script: `body` run as the page gets ready, with
    /// `lampKit` loaded and a `.lamp-slide` to draw in.
    private static func kitPage(_ body: String) -> String {
        """
        <!doctype html><html><head><link rel="stylesheet" href="/lamp/kit/kit.css">
        <script src="/lamp/kit/kit.js"></script></head><body><div class="lamp-slide"></div>
        <script>window.lamp = { ready: (async () => { \(body) })() };</script></body></html>
        """
    }

    private func pixels(_ image: CGImage) async throws -> [UInt8] {
        try await Task.detached { try DesignGateTests.pixels(of: image) }.value
    }

    private func cells(_ image: CGImage) async throws -> [Double] {
        try await Task.detached { try DesignGateTests.means(of: image, columns: 48, rows: 27) }.value
    }

    /// The lit ground at its defaults, with a picture ghosted into it and a
    /// frame placed by the kit, drawn five times in each shape, in fresh
    /// sessions and a kept one: the frames, the fingerprint and every cell
    /// agree, to 1/255.
    @Test func theLitGroundDrawsAlikeEachTime() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.writeStripes(to: assets.appendingPathComponent("stripes.png"))
        let page = assets.appendingPathComponent("lit.html")
        try Self.kitPage("""
        const canvas = lampKit.ground();
        await lampKit.tone("stripes.png", { into: canvas, alpha: 0.3, mask: [0.7, 0.5, 0.5] });
        lampKit.frame("t", [0.1, 0.3, 0.5, 0.3], { padding: 20 });
        """).write(to: page, atomically: true, encoding: .utf8)
        let kept = LampDesignRenderer(three: three, options: .waitingOut)
        defer { kept.close() }
        for size in [LampDesignRenderer.Size.widescreen, .standard] {
            var draws: [LampDesignRenderer.Drawn] = []
            for index in 0..<5 {
                if index.isMultiple(of: 2) {
                    draws.append(try await kept.render(file: page, size: size, theme: .vespers))
                } else {
                    let fresh = LampDesignRenderer(three: three, options: .waitingOut)
                    draws.append(try await fresh.render(file: page, size: size, theme: .vespers))
                    fresh.close()
                }
            }
            let first = try await cells(draws[0].still)
            #expect(draws[0].frames.map(\.name) == ["t"], "\(size)")
            for (index, design) in draws.enumerated().dropFirst() {
                #expect(design.frames == draws[0].frames, "\(size) draw \(index)")
                #expect(design.fingerprint == draws[0].fingerprint, "\(size) draw \(index)")
                let now = try await cells(design.still)
                let difference = zip(first, now).map { abs($0 - $1) }.max() ?? 1
                #expect(difference <= 1.0 / 255 + 1e-9, "\(size) draw \(index): cells differ by \(difference * 255)/255")
            }
        }
    }

    /// Two drawings asked of one session at once are drawn one after the
    /// other, each in its turn, and neither refused (Codex, round 2 on item
    /// 8): the second is asked while the first is past its snapshot, so the
    /// two certainly overlap. `render_deck`'s stale check and `render_design`
    /// share the helper's session so.
    @Test func aDrawingAskedWhileAnotherIsUnderWayWaitsItsTurn() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        try Self.kitPage("lampKit.ground();")
            .write(to: root.appendingPathComponent("Assets/two.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        final class Second: @unchecked Sendable { var task: Task<LampDesignRenderer.Drawn, Error>? }
        let second = Second()
        let first = try await LampDesignRenderer.$afterSnapshot.withValue({ _ in
            guard second.task == nil else { return }
            second.task = Task { @MainActor in
                try await LampDesignRenderer.$afterSnapshot.withValue(nil) {
                    try await session.render(page: "Assets/two.html", in: root, theme: .vespers)
                }
            }
            // Let it reach the session while this drawing holds it.
            await Task.yield()
        }) {
            try await session.render(page: "Assets/one.html", in: root, theme: .vespers)
        }
        let task = try #require(second.task)
        let drawn = try await task.value
        #expect(first.fingerprint != drawn.fingerprint)
    }

    /// A drawing cancelled while it waits its turn leaves the queue at once,
    /// throwing `CancellationError`, while the drawing ahead of it still
    /// holds the session, and is never drawn (Codex, round 3 on item 8):
    /// it waited on, holding the turn's place, until the first was done.
    /// The workspace is opened only once the turn is taken, so one waiting
    /// holds none of it.
    @Test func aDrawingCancelledWhileItWaitsLeavesAtOnce() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        final class Seen: @unchecked Sendable {
            var second: Task<LampDesignRenderer.Drawn, Error>?
            var queued = false
            var waitingOnceCancelled: Int?
        }
        let seen = Seen()
        _ = try await LampDesignRenderer.$afterSnapshot.withValue({ _ in
            guard seen.second == nil else { return }
            let second = Task { @MainActor in
                try await LampDesignRenderer.$afterSnapshot.withValue(nil) {
                    try await session.render(page: "Assets/one.html", in: root, theme: .vespers)
                }
            }
            seen.second = second
            // Until it waits; then cancelled, until it has gone, a bounded
            // number of turns of the main actor, no clock.
            for _ in 0..<1_000 where session.waitingCount == 0 { await Task.yield() }
            seen.queued = session.waitingCount == 1
            second.cancel()
            for _ in 0..<1_000 where session.waitingCount > 0 { await Task.yield() }
            seen.waitingOnceCancelled = session.waitingCount
        }) {
            try await session.render(page: "Assets/one.html", in: root, theme: .vespers)
        }
        #expect(seen.queued)
        #expect(seen.waitingOnceCancelled == 0, "still waiting while the first held the session")
        let result = await (try #require(seen.second)).result
        #expect(throws: CancellationError.self) { try result.get() }
    }

    /// `render_deck`'s stale check stops when cancelled, asking for no
    /// more drawings, rather than taking a cancelled drawing as a page that
    /// can't be drawn and going on to the next slide (Codex, round 3 on
    /// item 8).
    @Test func theStaleCheckStopsWhenCancelled() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let design = LampPresentationSlideDesign(page: "Assets/one.html", still: "Assets/one-0.jpg", drawn: .init(with: "w"))
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [.init(kind: .title, text: "One")], design: design),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Two")], design: design),
        ])
        final class Asked: @unchecked Sendable { var times = 0 }
        let asked = Asked()
        let task = Task { @MainActor in
            try await LampDesignTool.staleNotes(in: deck, numbers: [1, 2], workspace: root, session: {
                // Cancelled as the first slide's drawing is asked for.
                asked.times += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return session
            })
        }
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(asked.times == 1)
    }

    /// Slides sharing a page, theme, size and settings are drawn once in a
    /// stale check, and each is still said stale; one with other settings
    /// is drawn again (Codex, round 7 on item 8).
    @Test func theStaleCheckDrawsEachDistinctDesignOnce() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let design = LampPresentationSlideDesign(page: "Assets/one.html", still: "Assets/one-0.jpg", drawn: .init(with: "w"))
        var other = design
        other.settings = ["glow": .number(0.5)]
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [.init(kind: .title, text: "One")], design: design),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Two")], design: design),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Three")], design: design),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Four")], design: other),
        ])
        final class Asked: @unchecked Sendable { var times = 0 }
        let asked = Asked()
        let notes = try await LampDesignTool.staleNotes(in: deck, numbers: [1, 2, 3, 4], workspace: root, session: {
            asked.times += 1
            return session
        })
        #expect(asked.times == 2, "drawn \(asked.times) times")
        #expect(Set(notes.keys) == [1, 2, 3, 4], "\(notes)")
    }

    /// A deck in a folder of the workspace has its design's page checked
    /// beside it, in that folder's Assets: drawn there, a page gives the
    /// fingerprint it gives at the top, since it is fingerprinted as the
    /// deck names it, so a still drawn for it is current; one drawn from
    /// other bytes, its page only beside the deck, is said stale (a page
    /// that can't be drawn is said nothing of, so this is what shows the
    /// page was read there); and a page only at the top, not beside the
    /// deck, is said missing by its path in the workspace.
    @Test func aDeckInAFolderHasItsDesignCheckedBesideIt() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = Self.kitPage("lampKit.ground({ grain: 0 });")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("talks/Assets"), withIntermediateDirectories: true)
        try page.write(to: root.appendingPathComponent("talks/Assets/one.html"), atomically: true, encoding: .utf8)
        try page.write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        try page.write(to: root.appendingPathComponent("talks/Assets/three.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let slide = LampPresentationSlide(layout: .title, blocks: [.init(kind: .title, text: "One")])
        let (theme, size) = LampDesignTool.theme(of: slide, in: LampPresentationDeck(title: "D", slides: [slide]))
        let beside = try await session.render(page: "Assets/one.html", in: root, folder: "talks", size: size, theme: theme)
        let atTop = try await session.render(page: "Assets/one.html", in: root, size: size, theme: theme)
        #expect(beside.fingerprint == atTop.fingerprint)

        // The page at the top now only "two", which isn't beside the deck.
        try FileManager.default.moveItem(at: root.appendingPathComponent("Assets/one.html"), to: root.appendingPathComponent("Assets/two.html"))
        var current = slide
        current.design = LampPresentationSlideDesign(page: "Assets/one.html", still: "Assets/one-0.jpg", drawn: .init(with: beside.fingerprint))
        var elsewhere = slide
        elsewhere.design = LampPresentationSlideDesign(page: "Assets/two.html", still: "Assets/two-0.jpg", drawn: .init(with: "w"))
        var stale = slide
        stale.design = LampPresentationSlideDesign(page: "Assets/three.html", still: "Assets/three-0.jpg", drawn: .init(with: "w"))
        let deck = LampPresentationDeck(title: "D", slides: [current, elsewhere, stale])
        let notes = try await LampDesignTool.staleNotes(in: deck, numbers: [1, 2, 3], workspace: root, folder: "talks", session: { session })
        #expect(notes[1] == nil, "\(notes)")
        #expect(notes[3]?.contains("render_design on ‘talks/Assets/three.html’") == true, "\(notes)")

        // The deck's folder reached through a link is no page there: said
        // missing, reached as the renderer reaches it.
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: root.appendingPathComponent("talks"))
        let linked = try await LampDesignTool.staleNotes(in: deck, numbers: [1], workspace: root, folder: "linked", session: { session })
        #expect(linked[1]?.contains("‘linked/Assets/one.html’, which isn't in the workspace") == true, "\(linked)")
        #expect(notes[2]?.contains("‘talks/Assets/two.html’, which isn't in the workspace") == true, "\(notes)")
    }

    /// Past its budget the stale check draws nothing more and says which
    /// slides it didn't check, so render_deck still returns its previews
    /// (Codex, round 9 on item 8). With none, none is drawn.
    @Test func theStaleCheckStopsAtItsBudget() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        let design = LampPresentationSlideDesign(page: "Assets/one.html", still: "Assets/one-0.jpg", drawn: .init(with: "w"))
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [.init(kind: .title, text: "One")], design: design),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Two")], design: design),
        ])
        final class Asked: @unchecked Sendable { var times = 0 }
        let asked = Asked()
        let notes = try await LampDesignTool.staleNotes(in: deck, numbers: [1, 2], workspace: root, budget: .zero, session: {
            asked.times += 1
            return LampDesignRenderer(three: three, options: .waitingOut)
        })
        #expect(asked.times == 0)
        #expect(notes.keys.sorted() == [1, 2] && notes.values.allSatisfy { $0.contains("ran out of time") }, "\(notes)")
    }

    /// A drawing begun within the budget is cut short where the budget
    /// ends: a page that never readies is said not checked, not waited on
    /// (Codex, on round 9's fix). The page can never ready, so the outcome
    /// doesn't hang on how fast anything runs.
    @Test func aDrawingInFlightStopsAtTheBudget() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try "<!doctype html><script>window.lamp = { ready: new Promise(() => {}) };</script>"
            .write(to: root.appendingPathComponent("Assets/never.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let design = LampPresentationSlideDesign(page: "Assets/never.html", still: "Assets/never-0.jpg", drawn: .init(with: "w"))
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [.init(kind: .title, text: "One")], design: design),
        ])
        let notes = try await LampDesignTool.staleNotes(
            in: deck, numbers: [1], workspace: root, budget: .milliseconds(300), session: { session }
        )
        #expect(notes[1]?.contains("ran out of time") == true, "\(notes)")
    }

    /// Settings Swift's `String` holds equal but whose bytes differ, `é`
    /// composed and decomposed, are drawn apart: the fingerprint hashes
    /// bytes (Codex, round 8 on item 8).
    @Test func theStaleCheckKeysDrawingsByTheirBytes() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: root.appendingPathComponent("Assets/one.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        var composed = LampPresentationSlideDesign(page: "Assets/one.html", still: "Assets/one-0.jpg", drawn: .init(with: "w"))
        composed.settings = ["title": .text("caf\u{E9}")]
        var decomposed = composed
        decomposed.settings = ["title": .text("cafe\u{301}")]
        let deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [.init(kind: .title, text: "One")], design: composed),
            .init(layout: .title, blocks: [.init(kind: .title, text: "Two")], design: decomposed),
        ])
        final class Asked: @unchecked Sendable { var times = 0 }
        let asked = Asked()
        _ = try await LampDesignTool.staleNotes(in: deck, numbers: [1, 2], workspace: root, session: {
            asked.times += 1
            return session
        })
        #expect(asked.times == 2, "drawn \(asked.times) times")
    }

    /// The table template sizes its cells together, and its heads apart
    /// from them (core record 0142): read from the page into the deck's
    /// frames, one long cell sets its row at its size, said as one.
    @Test func aTablesLongCellSetsItsRowAtItsSize() async throws {
        let empty = try folder()
        defer { try? FileManager.default.removeItem(at: empty) }
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let table = try await session.render(page: "lamp/kit/templates/table.html", in: empty, theme: .vespers)
        let frames = LampDesignTool.deckFrames(of: table.frames)
        let cells = frames.filter { $0.name?.hasPrefix("r") == true }
        let heads = frames.filter { $0.name?.range(of: #"^h[0-9]$"#, options: .regularExpression) != nil }
        #expect(cells.count == 12 && cells.allSatisfy { $0.sizeWith == "cells" })
        #expect(heads.count == 3 && heads.allSatisfy { $0.sizeWith == "heads" })
        #expect(frames.first { $0.name == "head" }?.sizeWith == nil)
        let cards = try await session.render(page: "lamp/kit/templates/cards.html", in: empty, theme: .vespers)
        let bodies = LampDesignTool.deckFrames(of: cards.frames).filter { $0.name?.hasPrefix("c") == true }
        #expect(bodies.count == 3 && bodies.allSatisfy { $0.sizeWith == "bodies" })

        let slide = LampPresentationSlide(layout: .titleAndBody, blocks: [
            .init(kind: .body, text: "Grace", frame: "r0c0"),
            .init(kind: .body, text: "Peace", frame: "r0c1"),
            .init(kind: .body, text: "By grace you have been saved through faith", frame: "r0c2"),
        ], composition: .init(frames: frames))
        var fits: [LampPresentationFrameFit] = []
        let deck = LampPresentationDeck(title: "D", theme: .vespers, slides: [slide])
        let renderer = ImageRenderer(
            content: LampPresentationSlideCanvas(slide: slide, style: .init(deck: deck), reportsFrames: { fits = $0 })
                .frame(width: 1_600, height: 900)
        )
        renderer.scale = 1
        _ = try #require(renderer.cgImage)
        let row = fits.filter { $0.name.hasPrefix("r0") }
        #expect(row.count == 3)
        let size = try #require(row.first?.size)
        #expect(size < 44, "\(row)")
        #expect(row.allSatisfy { $0.size == size && $0.sizedBy == "r0c2" && !$0.overflows }, "\(row)")
    }

    /// lampKit.frame writes a sizeWith only where it is a name: a toggle's
    /// false, an empty name or a number sizes the frame alone (Codex, on
    /// core record 0142's Mac half).
    @Test func theKitWritesASizeWithOnlyWhereItIsAName() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/sized.html")
        try """
        <!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="/lamp/kit/kit.css">
        <script src="/lamp/kit/kit.js"></script></head><body><div class="lamp-slide"></div><script>
        window.lamp = { ready: (async () => {
          lampKit.frame("off", [0.05, 0.1, 0.2, 0.2], { sizeWith: false });
          lampKit.frame("blank", [0.3, 0.1, 0.2, 0.2], { sizeWith: "" });
          lampKit.frame("number", [0.55, 0.1, 0.2, 0.2], { sizeWith: 5 });
          lampKit.frame("on", [0.05, 0.5, 0.2, 0.2], { sizeWith: "cells" });
        })() };
        </script></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let drawn = try await session.render(file: page, theme: .vespers)
        #expect(drawn.frames.map(\.name) == ["off", "blank", "number", "on"])
        #expect(drawn.frames.map(\.sizeWith) == [nil, nil, nil, "cells"])
        #expect(drawn.notes.isEmpty, "\(drawn.notes)")
    }

    /// A kit page is drawn from the kit alone, in any workspace or none:
    /// its fingerprint follows the template and the kit's bytes, not the
    /// workspace; a page the kit doesn't list, or a path out of it, is
    /// refused (record 0135; the slide design layer plan's item 10, commit
    /// 3).
    @Test func aKitPageIsDrawnFromTheKitAlone() async throws {
        let empty = try folder()
        defer { try? FileManager.default.removeItem(at: empty) }
        let other = try folder()
        defer { try? FileManager.default.removeItem(at: other) }
        // A file in one workspace's Assets, named as a kit page asks for one,
        // which a kit page can't reach.
        try Data("x".utf8).write(to: other.appendingPathComponent("Assets/cards.js"))
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let here = try await session.render(page: "lamp/kit/templates/cards.html", in: empty, theme: .vespers)
        let there = try await session.render(page: "lamp/kit/templates/cards.html", in: other, theme: .vespers)
        #expect(here.fingerprint == there.fingerprint)
        #expect(!here.frames.isEmpty)
        let table = try await session.render(page: "lamp/kit/templates/table.html", in: empty, theme: .vespers)
        #expect(table.fingerprint != here.fingerprint)
        // Refused as no page before anything is loaded, not failed in
        // loading: a page the kit's manifest doesn't list among them.
        for page in ["lamp/kit/templates/none.html", "lamp/kit/templates/../kit.css", "lamp/kit/kit.css"] {
            do {
                _ = try await session.render(page: page, in: empty, theme: .vespers)
                Issue.record("\(page) was drawn")
            } catch LampDesignRenderer.RenderError.notAPage(let refused) {
                #expect(refused == page)
            } catch {
                Issue.record("\(page): \(error)")
            }
        }
        // A picture setting that climbs out of the kit to where a
        // workspace's Assets would be served reaches nothing: the word study
        // drawn so where a picture lies there is drawn as where none does.
        try Self.writeStripes(to: other.appendingPathComponent("Assets/photo.png"))
        func outcome(in workspace: URL) async -> String {
            do {
                return try await session.render(
                    page: "lamp/kit/templates/word-study.html", in: workspace, theme: .vespers,
                    settings: ["picture": .text("../../../photo.png")]
                ).fingerprint
            } catch {
                return "\(error)"
            }
        }
        // Drawn with no picture it draws; asked for the one out of the kit,
        // it fails to load it in both, as no picture is there to load.
        _ = try await session.render(page: "lamp/kit/templates/word-study.html", in: other, theme: .vespers)
        let reaching = await outcome(in: other)
        #expect(reaching.contains("photo.png"), "\(reaching)")
        #expect(reaching == (await outcome(in: empty)), "\(reaching)")
        #expect(LampDesignRenderer.isKitPage("lamp/kit/templates/cards.html"))
        #expect(!LampDesignRenderer.isKitPage("lamp/kit/templates/sub/cards.html"))
        #expect(!LampDesignRenderer.isKitPage("Assets/cards.html"))
        // A second folder hidden under a combining mark is no safe path, so
        // no kit page, wherever the question is asked.
        #expect(!LampDesignRenderer.isKitPage("lamp/kit/templates/sub/\u{301}cards.html"))
    }

    /// A kit page whose bytes differ from the kit's manifest is said to be
    /// damaged, as any kit file is, not missing (Codex, on item 10's third
    /// commit).
    @Test func aDamagedKitPageIsSaidSo() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try runtimeCopy(in: root)
        let template = LampDesignRenderer.kitFolder(three: copy).appendingPathComponent("templates/quote.html")
        try (String(contentsOf: template, encoding: .utf8) + "\n").write(to: template, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: copy, options: .waitingOut)
        defer { session.close() }
        do {
            _ = try await session.render(page: "lamp/kit/templates/quote.html", in: root, theme: .vespers)
            Issue.record("drew a damaged kit page")
        } catch LampDesignRenderer.RenderError.kitPageDamaged(let why) {
            #expect(why.contains("differs from its manifest"), "\(why)")
        }
        // render_deck's stale check says so of every slide naming it, once
        // drawn, not as a drawing that failed (Codex round 3 on item 10's
        // third commit).
        let design = LampPresentationSlideDesign(page: "lamp/kit/templates/quote.html", still: "Assets/quote-0.jpg", drawn: .init(with: "w"))
        let deck = LampPresentationDeck(title: "D", slides: (0..<3).map { _ in
            .init(layout: .title, blocks: [.init(kind: .title, text: "Q")], design: design)
        })
        final class Drawn: @unchecked Sendable { var times = 0 }
        let drawn = Drawn()
        let notes = try await LampDesignTool.staleNotes(in: deck, numbers: [1, 2, 3], workspace: root, session: {
            drawn.times += 1
            return session
        })
        #expect((1...3).allSatisfy { notes[$0]?.contains("can't be read here") == true }, "\(notes)")
        #expect(drawn.times == 1)
    }

    /// A workspace page in Assets under `lamp/` is no page: its address is
    /// the kit's, which is served first, so it would draw Lamp's template,
    /// not its own (Codex round 3 on item 10's third commit).
    @Test func aWorkspacePageUnderLampIsRefused() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Assets/lamp/kit/templates", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.kitPage("lampKit.ground();").write(to: folder.appendingPathComponent("cards.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        await #expect(throws: LampDesignRenderer.RenderError.notAPage("Assets/lamp/kit/templates/cards.html")) {
            _ = try await session.render(page: "Assets/lamp/kit/templates/cards.html", in: root, theme: .vespers)
        }
    }

    /// The stale check checks a kit design with no page in the workspace:
    /// drawn from the kit, a fingerprint other than its `with` is stale.
    @Test func theStaleCheckChecksAKitDesign() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let design = LampPresentationSlideDesign(page: "lamp/kit/templates/quote.html", still: "Assets/quote-0.jpg", drawn: .init(with: "w"))
        let deck = LampPresentationDeck(title: "D", slides: [.init(layout: .title, blocks: [.init(kind: .title, text: "Q")], design: design)])
        let notes = try await LampDesignTool.staleNotes(in: deck, numbers: [1], workspace: root, session: { session })
        #expect(notes[1]?.contains("is stale") == true, "\(notes)")
    }

    /// The lit ground is lit from the tokens: without grain, each pixel is
    /// the ground with the accent's glow from a light above the top left,
    /// then the vignette's shade toward the edges, as computed here from
    /// the theme, to 2/255. Shade is the ground moved away from the ink, so
    /// Vespers' edges darken and Parchment's lighten. With grain, no pixel
    /// lies on the ink's side of its value without grain, in any channel:
    /// darker in Vespers, lighter in Parchment, and there is grain.
    @Test func theLitGroundIsLitFromTheTokens() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/lit.html")
        try Self.kitPage("lampKit.ground({ grain: 0 });").write(to: page, atomically: true, encoding: .utf8)
        let grained = root.appendingPathComponent("Assets/grained.html")
        try Self.kitPage("lampKit.ground();").write(to: grained, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for (theme, size, away) in [
            (LampPresentationTheme.vespers, LampDesignRenderer.Size.widescreen, 0.0), (.parchment, .standard, 1.0),
        ] {
            func bytes(_ color: LampPresentationColor) -> [Double] {
                [color.red, color.green, color.blue].map { ($0 * 255).rounded() }
            }
            let groundColor = try #require(LampPresentationColor(hex: theme.backgroundColor))
            let ground = bytes(groundColor)
            let accent = bytes(try #require(LampPresentationColor(hex: theme.accentColor)))
            let shade = bytes(groundColor.under(LampPresentationColor(red: away, green: away, blue: away), opacity: 0.7))
            let width = Double(size.width), height = Double(size.height)
            func expected(_ x: Int, _ y: Int) -> [Double] {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let t = hypot(px - 0.12 * width, py + 0.15 * height) / (width * 0.95)
                let lit = t < 0.45 ? 0.2 + (0.06 - 0.2) * (t / 0.45) : t < 1 ? 0.06 * (1 - (t - 0.45) / 0.55) : 0
                let d = hypot(px - width / 2, py - height / 2)
                let edge = 0.45 * min(max((d - 0.35 * height) / (0.75 * width - 0.35 * height), 0), 1)
                return (0..<3).map { channel in
                    var value = ground[channel] + (accent[channel] - ground[channel]) * lit
                    value += (shade[channel] - value) * edge
                    return value
                }
            }
            let design = try await session.render(file: page, size: size, theme: theme)
            let read = try await pixels(design.still)
            // Grain only away from the ink: toward black under Vespers'
            // light ink, toward white under Parchment's dark ink.
            let withGrain = try await pixels(session.render(file: grained, size: size, theme: theme).still)
            var inkward = 0, moved = 0
            for at in 0..<(size.width * size.height) {
                for channel in 0..<3 {
                    let shift = Int(withGrain[at * 4 + channel]) - Int(read[at * 4 + channel])
                    if away == 0 ? shift > 0 : shift < 0 { inkward += 1 }
                    if abs(shift) >= 2 { moved += 1 }
                }
            }
            #expect(inkward == 0, "\(theme.id): \(inkward) channels grained toward the ink")
            #expect(moved > size.width * size.height, "\(theme.id): too little grain (\(moved) channels moved)")
            let points = [(10, 10), (size.width / 2, size.height / 2), (size.width - 10, size.height - 10),
                          (Int(0.12 * width), 10), (Int(0.8 * width), Int(0.2 * height)), (Int(0.3 * width), Int(0.7 * height))]
            for (x, y) in points {
                let at = (y * size.width + x) * 4
                let drawn = (0..<3).map { Double(read[at + $0]) }
                let want = expected(x, y)
                let difference = zip(drawn, want).map { abs($0 - $1) }.max() ?? 255
                #expect(difference <= 2, "\(theme.id) at \(x), \(y): drew \(drawn), lit \(want)")
            }
        }
    }

    /// The grain moves each pixel away from the ink by luminance, not by
    /// the ink's lightness alone (Codex, round 3 on the Mac's item 8): mid
    /// grey ink, `#747474`, on white, with no glow or vignette, leaves every
    /// pixel white, where the shade's rule took it toward the ink to
    /// `#F8F8F8`, 4.40:1. Over a ground darker than the ink, the grain
    /// darkens.
    @Test func grainMovesAwayFromTheInkByLuminance() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/flat.html")
        try Self.kitPage("lampKit.ground({ glow: 0, vignette: 0 });").write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for (ground, expectLighter) in [("#FFFFFF", true), ("#606060", false)] {
            let theme = LampPresentationTheme(id: "grey", backgroundColor: ground, foregroundColor: "#747474", accentColor: "#747474")
            let flat = try #require(LampPresentationColor(hex: ground))
            let level = [flat.red, flat.green, flat.blue].map { Int(($0 * 255).rounded()) }
            let read = try await pixels(session.render(file: page, size: .widescreen, theme: theme).still)
            var inkward = 0, moved = 0
            for at in 0..<(LampDesignRenderer.Size.widescreen.width * LampDesignRenderer.Size.widescreen.height) {
                for channel in 0..<3 {
                    let shift = Int(read[at * 4 + channel]) - level[channel]
                    if expectLighter ? shift < 0 : shift > 0 { inkward += 1 }
                    if shift != 0 { moved += 1 }
                }
            }
            #expect(inkward == 0, "\(ground): \(inkward) channels grained toward the ink")
            if !expectLighter { #expect(moved > 0, "\(ground): no grain") }
        }
    }

    /// The ground's grain is the kit's own sequence, never `Math.random`: a
    /// page that asks `Math.random` a thousand times before drawing it
    /// draws every pixel as one that asks none, to 1/255. The grain is
    /// there to be moved: the same ground without it differs.
    @Test func mathRandomBeforehandChangesNoPixel() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.kitPage("lampKit.ground();").write(to: assets.appendingPathComponent("ground.html"), atomically: true, encoding: .utf8)
        try Self.kitPage("for (let i = 0; i < 1000; i++) Math.random(); lampKit.ground();")
            .write(to: assets.appendingPathComponent("asked.html"), atomically: true, encoding: .utf8)
        try Self.kitPage("lampKit.ground({ grain: 0 });")
            .write(to: assets.appendingPathComponent("smooth.html"), atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for size in [LampDesignRenderer.Size.widescreen, .standard] {
            let plain = try await pixels(session.render(file: assets.appendingPathComponent("ground.html"), size: size, theme: .vespers).still)
            let asked = try await pixels(session.render(file: assets.appendingPathComponent("asked.html"), size: size, theme: .vespers).still)
            let smooth = try await pixels(session.render(file: assets.appendingPathComponent("smooth.html"), size: size, theme: .vespers).still)
            let moved = zip(plain, asked).map { abs(Int($0) - Int($1)) }.max() ?? 255
            #expect(moved <= 1, "\(size): a thousand Math.random calls moved a pixel by \(moved)/255")
            let grain = zip(plain, smooth).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(grain >= 2, "\(size): the ground has no grain to move (\(grain)/255)")
        }
    }

    /// A coloured picture toned to the theme comes out in the theme's
    /// colours: in a grey theme, grey, whether mapped onto the ink or the
    /// accent, or ghosted into the lit ground. The picture is there: its
    /// stripes make cells of more than a few greys.
    @Test func aColouredPictureTonedInAGreyThemeComesOutGrey() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        try Self.writeStripes(to: assets.appendingPathComponent("stripes.png"))
        let pages = [
            "ink": "const c = lampKit.ground(); await lampKit.tone('stripes.png', { into: c });",
            "accent": "const c = lampKit.ground(); await lampKit.tone('stripes.png', { into: c, to: 'accent' });",
            "ghost": "const c = lampKit.ground(); await lampKit.tone('stripes.png', { into: c, alpha: 0.4, mask: [0.5, 0.5, 0.4] });",
        ]
        for (name, body) in pages {
            try Self.kitPage(body).write(to: assets.appendingPathComponent("\(name).html"), atomically: true, encoding: .utf8)
        }
        let grey = LampPresentationTheme(id: "grey", backgroundColor: "#3A3A3A", foregroundColor: "#E6E6E6", accentColor: "#A8A8A8")
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for name in pages.keys.sorted() {
            let design = try await session.render(file: assets.appendingPathComponent("\(name).html"), theme: grey)
            let read = try await cells(design.still)
            var worst = 0.0
            for cell in stride(from: 0, to: read.count, by: 3) {
                let channels = read[cell..<(cell + 3)]
                worst = max(worst, (channels.max() ?? 0) - (channels.min() ?? 0))
            }
            #expect(worst <= 3.0 / 255 + 1e-9, "\(name): a cell's channels differ by \(worst * 255)/255")
            #expect(Set(read.map { ($0 * 255).rounded() }).count > 6, "\(name): the picture wasn't drawn")
        }
    }

    /// A canvas page that draws a card at a rect and places a frame there
    /// with `lampKit.frame` reads that frame's surface where the card's edge
    /// is drawn, to a pixel: two pixels inside each edge is the card's
    /// surface, from `lampKit.color`, and two outside is the ground. Its
    /// padding is in design units, and its ink is read as a frame's.
    @Test func aKitFrameLiesOnItsCanvasCard() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/card.html")
        try Self.kitPage("""
        const canvas = lampKit.ground({ glow: 0, vignette: 0, grain: 0 });
        const pen = canvas.getContext("2d");
        const rect = [0.2, 0.25, 0.4, 0.35];
        pen.fillStyle = lampKit.color("surface");
        pen.fillRect(rect[0] * canvas.width, rect[1] * canvas.height, rect[2] * canvas.width, rect[3] * canvas.height);
        lampKit.frame("card", rect, { padding: 24, ink: "accent", scale: 2 });
        """).write(to: page, atomically: true, encoding: .utf8)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        for (theme, size) in [(LampPresentationTheme.vespers, LampDesignRenderer.Size.widescreen), (.parchment, .standard)] {
            let ground = try #require(LampPresentationColor(hex: theme.backgroundColor))
            let ink = try #require(LampPresentationColor(hex: theme.foregroundColor))
            let surface = ground.under(ink, opacity: 0.06)
            let design = try await session.render(file: page, size: size, theme: theme)
            let frame = try #require(design.frames.first { $0.name == "card" }, "\(theme.id): \(design.frames)")
            #expect(frame.ink == "accent" && frame.scale == 2)
            let width = Double(size.width), height = Double(size.height)
            let unit = height / 900
            #expect(abs(frame.surface.x * width - 0.2 * width) <= 1 && abs(frame.surface.y * height - 0.25 * height) <= 1)
            #expect(abs(frame.surface.width * width - 0.4 * width) <= 1 && abs(frame.surface.height * height - 0.35 * height) <= 1)
            #expect(abs((frame.content.x - frame.surface.x) * width - 24 * unit) <= 1, "\(frame)")
            let bytes = try await pixels(design.still)
            func at(_ x: Double, _ y: Double) -> LampPresentationColor {
                let index = (Int(y.rounded(.down)) * size.width + Int(x.rounded(.down))) * 4
                return .init(red: Double(bytes[index]) / 255, green: Double(bytes[index + 1]) / 255, blue: Double(bytes[index + 2]) / 255)
            }
            func near(_ color: LampPresentationColor, _ want: LampPresentationColor) -> Bool {
                max(abs(color.red - want.red), abs(color.green - want.green), abs(color.blue - want.blue)) <= 3.0 / 255 + 1e-9
            }
            let left = frame.surface.x * width, right = (frame.surface.x + frame.surface.width) * width
            let top = frame.surface.y * height, bottom = (frame.surface.y + frame.surface.height) * height
            let middleX = (left + right) / 2, middleY = (top + bottom) / 2
            for (side, inside, outside) in [
                ("top", (middleX, top + 2), (middleX, top - 2)), ("bottom", (middleX, bottom - 2), (middleX, bottom + 2)),
                ("left", (left + 2, middleY), (left - 2, middleY)), ("right", (right - 2, middleY), (right + 2, middleY)),
            ] {
                #expect(near(at(inside.0, inside.1), surface), "\(theme.id) inside the card's \(side): \(at(inside.0, inside.1))")
                #expect(near(at(outside.0, outside.1), ground), "\(theme.id) outside the card's \(side): \(at(outside.0, outside.1))")
            }
        }
    }
}
