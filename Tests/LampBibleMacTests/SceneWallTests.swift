import AppKit
import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// The wall around a page Lamp draws (record 0114), for a design
/// (`LampDesignRenderer`) and an animation (`LampAnimationRenderer`): files
/// read through the folder held from the start, no link followed and no
/// file with a second name taken; a Content-Security-Policy on every page;
/// and what a design page says bounded before Lamp keeps it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct SceneWallTests {
    private let three = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AnimationRuntime/three")

    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-wall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        return root
    }

    /// A design page whose one frame is `height` pixels high once `loads`,
    /// a script, has run.
    private func page(_ name: String, in root: URL, head: String = "", loads: String = "") throws {
        try """
        <!doctype html><html><head>\(head)</head><body style="margin: 0">
        <div id="box" data-lamp-frame="box" style="height: 100px"></div>
        <script>\(loads)</script></body></html>
        """.write(to: root.appendingPathComponent("Assets/\(name)"), atomically: true, encoding: .utf8)
    }

    private func draw(_ name: String, in root: URL) async throws -> LampDesignRenderer.Drawn {
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        return try await session.render(page: "Assets/\(name)", in: root, theme: .lampDark)
    }

    // MARK: - Files

    /// A file of the page's reached through a link, or with a second name,
    /// is not served, and the drawing fails saying so; the same file, plain,
    /// is served.
    @Test func aDesignIsServedNoLinkAndNoSecondName() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try workspace()
        defer { try? FileManager.default.removeItem(at: outside) }
        let secret = outside.appendingPathComponent("secret.css")
        try "#box { height: 300px !important; }".write(to: secret, atomically: true, encoding: .utf8)
        let assets = root.appendingPathComponent("Assets")
        try FileManager.default.createSymbolicLink(at: assets.appendingPathComponent("linked.css"), withDestinationURL: secret)
        try FileManager.default.linkItem(at: secret, to: assets.appendingPathComponent("named.css"))
        try FileManager.default.createDirectory(
            at: assets.appendingPathComponent("folder"), withIntermediateDirectories: true
        )
        try "#box { height: 300px !important; }".write(to: assets.appendingPathComponent("folder/plain.css"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: assets.appendingPathComponent("through"), withDestinationURL: outside)

        try page("plain.html", in: root, head: #"<link rel="stylesheet" href="folder/plain.css">"#)
        let plain = try await draw("plain.html", in: root)
        #expect(plain.frames.first?.surface.height == 0.2778)
        #expect(plain.served["/folder/plain.css"] != nil)
        for (name, css) in [("link.html", "linked.css"), ("hard.html", "named.css"), ("through.html", "through/secret.css")] {
            try page(name, in: root, head: #"<link rel="stylesheet" href="\#(css)">"#)
            do {
                _ = try await draw(name, in: root)
                Issue.record("\(css) was served")
            } catch LampDesignRenderer.RenderError.script(let message) {
                #expect(message.hasPrefix("Could not load /\(css)"), "\(message)")
            }
        }
        // The page itself, and Assets, by a link.
        try FileManager.default.createSymbolicLink(
            at: assets.appendingPathComponent("page-link.html"), withDestinationURL: assets.appendingPathComponent("plain.html")
        )
        await #expect(throws: LampDesignRenderer.RenderError.notAPage("Assets/page-link.html")) {
            _ = try await draw("page-link.html", in: root)
        }
        let linkedRoot = try workspace()
        defer { try? FileManager.default.removeItem(at: linkedRoot) }
        try FileManager.default.removeItem(at: linkedRoot.appendingPathComponent("Assets"))
        try FileManager.default.createSymbolicLink(at: linkedRoot.appendingPathComponent("Assets"), withDestinationURL: assets)
        await #expect(throws: LampDesignRenderer.RenderError.notAPage("Assets/plain.html")) {
            _ = try await draw("plain.html", in: linkedRoot)
        }
    }

    /// An animation's page is served its folder as a design is: a link in
    /// it, or a file with a second name, is not; and from a workspace, a
    /// folder reached through a link is refused before anything is drawn.
    @Test func anAnimationIsServedNoLinkAndNoSecondName() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try workspace()
        defer { try? FileManager.default.removeItem(at: outside) }
        let assets = root.appendingPathComponent("Assets")
        let secret = outside.appendingPathComponent("scene.js")
        try "window.lamp = { duration: 1, render() {} };".write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: assets.appendingPathComponent("linked.js"), withDestinationURL: secret)
        try FileManager.default.linkItem(at: secret, to: assets.appendingPathComponent("named.js"))
        try "window.lamp = { duration: 1, render() {} };".write(
            to: assets.appendingPathComponent("plain.js"), atomically: true, encoding: .utf8
        )
        func scene(_ name: String, _ script: String) throws -> URL {
            let page = assets.appendingPathComponent(name)
            try #"<!doctype html><html><body><script src="\#(script)"></script></body></html>"#
                .write(to: page, atomically: true, encoding: .utf8)
            return page
        }
        var options = LampAnimationRenderer.Options.waitingOut(width: 320, height: 180)
        options.workspace = (root, "Assets")
        let plain = try await LampAnimationRenderer.renderStill(
            page: try scene("plain.html", "plain.js"), three: three,
            stillURL: assets.appendingPathComponent("plain.jpg"), at: 0, options: options
        )
        #expect(FileManager.default.fileExists(atPath: plain.stillURL.path))
        for (name, script) in [("link.html", "linked.js"), ("hard.html", "named.js")] {
            do {
                _ = try await LampAnimationRenderer.renderStill(
                    page: try scene(name, script), three: three,
                    stillURL: assets.appendingPathComponent("\(name).jpg"), at: 0, options: options
                )
                Issue.record("\(script) was served")
            } catch LampAnimationRenderer.RenderError.script(let message) {
                #expect(message.contains("Could not load /\(script)"), "\(message)")
            } catch LampAnimationRenderer.RenderError.noScene(let message) {
                #expect(message.contains("Could not load /\(script)"), "\(message)")
            }
        }
        // The folder by a link: refused from the workspace.
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Linked"), withDestinationURL: assets)
        var linked = options
        linked.workspace = (root, "Linked")
        await #expect(throws: LampAnimationRenderer.RenderError.outsideFolder("plain.html")) {
            _ = try await LampAnimationRenderer.renderStill(
                page: root.appendingPathComponent("Linked/plain.html"), three: three,
                stillURL: root.appendingPathComponent("Linked/again.jpg"), at: 0, options: linked
            )
        }
    }

    // MARK: - The policy

    /// Every page is served under the policy: `eval` and a worker are
    /// refused, as is a connection anywhere but Lamp's address (a `data:`
    /// one included, which the content rules let through), while a file of
    /// its own is fetched.
    @Test func aDesignIsServedUnderThePolicy() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try #"{"height": 300}"#.write(to: root.appendingPathComponent("Assets/size.json"), atomically: true, encoding: .utf8)
        try page("fetches.html", in: root, loads: """
        window.lamp = { ready: fetch("size.json").then(r => r.json()).then(size => {
          document.getElementById("box").style.height = size.height + "px";
        }) };
        """)
        let fetched = try await draw("fetches.html", in: root)
        #expect(fetched.frames.first?.surface.height == 0.2778)
        try page("evals.html", in: root, loads: #"document.getElementById("box").style.height = eval("300") + "px";"#)
        try page("data.html", in: root, loads: """
        window.lamp = { ready: fetch("data:application/json,300").then(r => r.json()).then(height => {
          document.getElementById("box").style.height = height + "px";
        }) };
        """)
        try "postMessage(300);".write(to: root.appendingPathComponent("Assets/worker.js"), atomically: true, encoding: .utf8)
        try page("works.html", in: root, loads: """
        window.lamp = { ready: new Promise(done => {
          const worker = new Worker("worker.js");
          worker.onmessage = event => {
            document.getElementById("box").style.height = event.data + "px";
            done();
          };
          worker.onerror = done;
        }) };
        """)
        // Each either fails, or draws without what it was refused: the
        // 300 pixels it would have set.
        for name in ["evals.html", "data.html", "works.html"] {
            do {
                let drawn = try await draw(name, in: root)
                #expect(drawn.frames.first?.surface.height == 0.0926, "\(name) drew: \(drawn.frames)")
            } catch LampDesignRenderer.RenderError.script {}
        }
    }

    /// An animation's page is served under the same policy.
    @Test func anAnimationIsServedUnderThePolicy() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("Assets/evals.html")
        try """
        <!doctype html><html><body><script>
        window.lamp = { duration: eval("1"), render() {} };
        </script></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        do {
            _ = try await LampAnimationRenderer.renderStill(
                page: page, three: three, stillURL: root.appendingPathComponent("Assets/evals.jpg"), at: 0,
                options: .waitingOut(width: 320, height: 180)
            )
            Issue.record("a page that evals drew")
        } catch LampAnimationRenderer.RenderError.script {
        } catch LampAnimationRenderer.RenderError.noScene {}
    }

    /// An SVG can be loaded as a document and run script, so it is served
    /// under the policy as a page is; a picture of another kind is not
    /// (Codex, round 1 on item 6).
    @Test func anSVGIsServedUnderThePolicy() {
        let policy = LampAnimationRenderer.SceneFiles.contentSecurityPolicy
        #expect(LampAnimationRenderer.SceneFiles.headers(type: "image/svg+xml", bytes: 3)["Content-Security-Policy"] == policy)
        #expect(LampAnimationRenderer.SceneFiles.headers(type: "text/html; charset=utf-8", bytes: 3)["Content-Security-Policy"] == policy)
        #expect(LampAnimationRenderer.SceneFiles.headers(type: "image/png", bytes: 3)["Content-Security-Policy"] == nil)
    }

    // MARK: - Problems the page reports

    /// A design page's errors are reported from Lamp's own world, so one the
    /// page throws still fails its drawing, but the page can't post to the
    /// handler itself (Codex, round 1 on item 6).
    @Test func aDesignsErrorsAreReportedFromLampsWorldAlone() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try page("throws.html", in: root, loads: #"throw new Error("broken on purpose");"#)
        do {
            _ = try await draw("throws.html", in: root)
            Issue.record("a page that threw drew")
        } catch LampDesignRenderer.RenderError.script(let message) {
            #expect(message.contains("broken on purpose"), "\(message)")
        }
        try page("posts.html", in: root, loads: """
        try { webkit.messageHandlers.lampError.postMessage("x".repeat(1000000)); } catch {}
        """)
        let drawn = try await draw("posts.html", in: root)
        #expect(drawn.frames.count == 1)
    }

    /// What reaches Swift is looked at before it is formatted: text, cut
    /// to 500 characters, and nothing else.
    @Test func aReportedProblemIsBoundedBeforeItIsFormatted() {
        #expect(LampAnimationRenderer.SceneFiles.problem(String(repeating: "y", count: 10_000)).count == 500)
        #expect(LampAnimationRenderer.SceneFiles.problem(["a": 1]) == "The page reported a problem that isn't text.")
    }

    /// A drawing given up on while it waits for the page unloads the page
    /// and lets the web view go, so nothing of the page runs on, and the
    /// session draws again after; as one that fails or times out does,
    /// by the same path (Codex, round 1 on item 6). Given up on as it
    /// starts waiting on `lamp.ready`, which never settles: told so by the
    /// renderer, not by a clock.
    @Test func aDrawingGivenUpOnUnloadsItsPage() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try page("stuck.html", in: root, loads: "window.held = new Promise(() => {}); window.lamp = { ready: window.held };")
        try page("fine.html", in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        _ = try await session.render(page: "Assets/fine.html", in: root, theme: .lampDark)
        #expect(session.holdsAView)
        final class Held: @unchecked Sendable { var task: Task<LampDesignRenderer.Drawn, Error>? }
        let held = Held()
        held.task = Task { @MainActor in
            try await LampAnimationRenderer.$waiting.withValue({ step, _ in
                if step == "for window.lamp.ready" { held.task?.cancel() }
            }) {
                try await session.render(page: "Assets/stuck.html", in: root, theme: .lampDark)
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await held.task?.value }
        #expect(!session.holdsAView)
        let again = try await session.render(page: "Assets/fine.html", in: root, theme: .lampDark)
        #expect(again.frames.count == 1)
    }

    // MARK: - What the page says

    /// A frame under a scale is read where it is drawn, its padding scaled
    /// as its box is; one rotated or skewed, by itself or an ancestor, is
    /// left out, since Lamp sets words upright (Codex, round 1 on item 6).
    @Test func aScaledFrameIsReadAsDrawnAndATurnedOneLeftOut() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        <!doctype html><html><body style="margin: 0">
        <div style="transform: scale(0.5); transform-origin: 0 0">
          <div data-lamp-frame="scaled" style="width: 400px; height: 200px; padding: 40px; box-sizing: border-box"></div>
        </div>
        <div style="transform: rotate(10deg)"><div data-lamp-frame="rotated" style="height: 100px"></div></div>
        <div data-lamp-frame="turned" style="rotate: 5deg; height: 100px"></div>
        <div data-lamp-frame="skewed" style="transform: skewX(10deg); height: 100px"></div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/moved.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("moved.html", in: root)
        #expect(drawn.frames.map(\.name) == ["scaled"], "\(drawn.frames.map(\.name))")
        let scaled = try #require(drawn.frames.first)
        // 200 by 100 on screen, its padding 20 on screen.
        #expect(scaled.surface.width == 0.1042 && scaled.surface.height == 0.0926, "\(scaled.surface)")
        #expect(scaled.content.x == 0.0104 && scaled.content.y == 0.0185, "\(scaled.content)")
        #expect(scaled.content.width == 0.0833 && scaled.content.height == 0.0556, "\(scaled.content)")
        for name in ["rotated", "turned", "skewed"] {
            #expect(drawn.notes.contains { $0.contains("‘\(name)’ is left out: it is rotated or skewed") }, "\(name): \(drawn.notes)")
        }
    }

    /// What the page says is cut at whole characters, and a half of one the
    /// page left alone is made whole, so one at the cut can't fail the whole
    /// report; a schema too long to read isn't sent (Codex, round 1).
    @Test func whatADesignSaysIsCutAtWholeCharacters() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let atTheCut = String(repeating: "a", count: LampDesignRenderer.longestAttribute - 1) + "😀"
        let schema = String(repeating: " ", count: LampDesignRenderer.longestSchema - 1) + "😀" + "[]"
        try """
        <!doctype html><html><body style="margin: 0">
        <div id="box" data-lamp-frame="box" data-lamp-frame-align="\(atTheCut)" style="height: 100px"></div>
        <script type="application/lamp-settings+json">\(schema)</script>
        <script>document.getElementById("box").setAttribute("data-lamp-frame-anchor", "top\\uD800");</script>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/cut.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("cut.html", in: root)
        #expect(drawn.frames.map(\.name) == ["box"])
        #expect(drawn.frames.first?.align == nil && drawn.frames.first?.anchor == nil)
        #expect(drawn.notes.contains { $0.contains("schema is over") }, "\(drawn.notes)")
    }

    /// Frames are kept by name, once each, with room, and no more than
    /// Lamp reads; what a frame says that Lamp can't read is dropped from
    /// it; and the notes saying so are bounded too.
    @Test func whatADesignSaysIsBounded() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let many = (0..<70).map { #"<i data-lamp-frame="f\#($0)" style="display:block;height:10px"></i>"# }.joined()
        try """
        <!doctype html><html><body style="margin: 0">
        <div data-lamp-frame="good" data-lamp-frame-align="sideways" data-lamp-frame-size="999"
             data-lamp-frame-takes="Title" style="height: 50px"></div>
        <div data-lamp-frame="good" style="height: 50px"></div>
        <div data-lamp-frame="two words" style="height: 50px"></div>
        <div data-lamp-frame="\(String(repeating: "x", count: 300))" style="height: 50px"></div>
        <div data-lamp-frame="flat" style="height: 0"></div>
        \(many)
        <script type="application/lamp-settings+json">\(String(repeating: " ", count: 20_000))[]</script>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/loud.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("loud.html", in: root)
        #expect(drawn.frames.count == LampDesignRenderer.mostFrames)
        #expect(drawn.frames.first == LampDesignRenderer.Frame(
            name: "good", align: nil, anchor: nil, size: nil, takes: nil,
            content: drawn.frames[0].content, surface: drawn.frames[0].surface
        ))
        #expect(drawn.frames.allSatisfy { $0.name.range(of: LampDesignRenderer.namePattern, options: .regularExpression) != nil })
        #expect(Set(drawn.frames.map(\.name)).count == drawn.frames.count)
        #expect(!drawn.frames.contains { $0.name == "flat" })
        #expect(drawn.settings.isEmpty)
        #expect(drawn.notes.count == LampDesignRenderer.mostNotes, "\(drawn.notes)")
        #expect(drawn.notes.last?.hasPrefix("… and ") == true)
        #expect(drawn.notes.allSatisfy { $0.count < 300 }, "\(drawn.notes)")
        for said in ["aligns ‘sideways’", "a size of ‘999’", "lists what it takes", "A second frame named ‘good’",
                     "named ‘two words’", "‘flat’ is left out", "Lamp reads the first 64"] {
            #expect(drawn.notes.contains { $0.contains(said) }, "\(said): \(drawn.notes)")
        }
    }

    /// The settings schema is read by Lamp, bounded: names by pattern, each
    /// once, no more than Lamp reads, and labels, text and choices cut.
    @Test func aSettingsSchemaIsBounded() {
        let entries = (0..<40).map { #"{"name": "s\#($0)", "kind": "toggle"}"# }.joined(separator: ",")
        let schema = """
        [{"name": "tone", "kind": "choice", "label": "\(String(repeating: "L", count: 200))",
          "default": "\(String(repeating: "d", count: 500))", "min": "low",
          "choices": [\((0..<30).map { "\"\(String(repeating: "c", count: 100))\($0)\"" }.joined(separator: ","))]},
         {"name": "tone", "kind": "toggle"},
         {"name": "has space", "kind": "toggle"},
         {"name": "kindless"},
         \(entries)]
        """
        let read = LampDesignRenderer.settings(fromSchema: schema)
        #expect(read.settings.count == LampDesignRenderer.mostSettings)
        let tone = try? #require(read.settings.first)
        #expect(tone?.name == "tone" && tone?.label?.count == 80 && tone?.choices?.count == 16)
        #expect(tone?.choices?.allSatisfy { $0.count == 60 } == true)
        #expect(tone?.defaultValue == .text(String(repeating: "d", count: LampDesignRenderer.longestAttribute)))
        #expect(tone?.min == nil)
        #expect(read.notes.contains { $0.contains("A second setting named ‘tone’") })
        #expect(read.notes.filter { $0.contains("is left out: it needs a name") }.count == 2)
        #expect(read.notes.contains { $0.contains("Lamp reads the first 32") })
    }
}
