import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import LampCore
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
}
