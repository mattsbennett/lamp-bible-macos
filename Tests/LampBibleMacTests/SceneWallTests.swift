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
    /// refused, while a file of its own, and a `data:` address of its own,
    /// are fetched.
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
        // A `data:` address of the page's own is in memory and reaches no
        // network, so it is fetched (Codex, round 3 on item 6).
        let data = try await draw("data.html", in: root)
        #expect(data.frames.first?.surface.height == 0.2778, "\(data.frames)")
        // Each refused either fails, or draws without what it was refused:
        // the 300 pixels it would have set.
        for name in ["evals.html", "works.html"] {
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

    /// Every source the policy names is Lamp's address, the page's own
    /// in-memory ones, inline, or none: nothing that reaches a network
    /// (Codex, round 3 on item 6).
    @Test func thePolicyNamesNoSourceOnANetwork() {
        let allowed: Set<String> = ["'none'", "'unsafe-inline'", "lamp-scene:", "data:", "blob:"]
        let directives = LampAnimationRenderer.SceneFiles.contentSecurityPolicy.split(separator: ";")
        #expect(directives.count == 10)
        for directive in directives {
            let words = directive.split(separator: " ").map(String.init)
            #expect(words.count >= 2, "\(directive)")
            for source in words.dropFirst() {
                #expect(allowed.contains(source), "\(words[0]) names \(source)")
            }
        }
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

    /// A drawing given up on while it waits for the page ends, and the
    /// session draws again after (Codex, round 1 on item 6). Given up on as it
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
        let again = try await session.render(page: "Assets/fine.html", in: root, theme: .lampDark)
        #expect(again.frames.count == 1)
    }

    // MARK: - What the page says

    /// A frame may be moved, never turned, flipped or resized: one flipped
    /// by `scaleX(-1)` or `scale: -1 1`, halved by `scale(.5)`, under an
    /// ancestor's `rotate` (half a turn, which keeps its size), on an
    /// `offset-path`, zoomed by less than a pixel, or in an SVG, is
    /// left out with a note; one centred by a translation is kept, where
    /// it is (Codex, round 2 on item 6).
    @Test func aFrameMayBeMovedButNotTurnedFlippedOrResized() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        <!doctype html><html><body style="margin: 0">
        <div data-lamp-frame="mirrored" style="transform: scaleX(-1); height: 100px; padding-left: 40px"></div>
        <div data-lamp-frame="flipped" style="scale: -1 1; height: 100px"></div>
        <div data-lamp-frame="halved" style="transform: scale(.5); height: 100px"></div>
        <div style="rotate: 180deg; width: 300px"><div data-lamp-frame="turned" style="width: 300px; height: 100px"></div></div>
        <div data-lamp-frame="pathed" style="offset-path: path('M 0 0 L 100 0'); width: 300px; height: 100px"></div>
        <div data-lamp-frame="zoomed" style="zoom: 1.002; width: 300px; height: 50px"></div>
        <svg width="300" height="100"><foreignObject width="300" height="100">
          <div xmlns="http://www.w3.org/1999/xhtml" data-lamp-frame="drawn" style="height: 100px"></div>
        </foreignObject></svg>
        <div data-lamp-frame="moved" style="transform: translate(10px, 5px); width: 300px; height: 100px"></div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/moved.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("moved.html", in: root)
        #expect(drawn.frames.map(\.name) == ["moved"], "\(drawn.frames.map(\.name)) \(drawn.notes)")
        try """
        <!doctype html><html><body style="margin: 0">
        <div data-lamp-frame="centred" style="position: absolute; left: 50%; top: 50%; width: 480px; height: 270px;
             transform: translate(-50%, -50%); padding: 24px; box-sizing: border-box"></div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/centred.html"), atomically: true, encoding: .utf8)
        let centred = try #require(try await draw("centred.html", in: root).frames.first)
        // 480 by 270 about the middle of 1920 by 1080, its padding 24.
        #expect(centred.surface == .init(x: 0.375, y: 0.375, width: 0.25, height: 0.25), "\(centred.surface)")
        #expect(centred.content == .init(x: 0.3875, y: 0.3972, width: 0.225, height: 0.2056), "\(centred.content)")
        for name in ["mirrored", "flipped", "halved", "turned", "pathed", "zoomed", "drawn"] {
            #expect(drawn.notes.contains { $0.contains("‘\(name)’ is left out") && $0.contains("may be moved") },
                    "\(name): \(drawn.notes)")
        }
    }

    /// Clips by a closed rule, unmeasured (Fable's ruling on Codex's fifth
    /// round). Kept: panels under a zero-height `body { overflow: hidden }`,
    /// whose clip the root hands to the viewport; a frame in a full-slide,
    /// square-cornered `overflow: hidden`; and a frame with its own rounded
    /// `overflow: hidden`, which cuts only what it holds. Left out, each with
    /// a note: a frame in that full slide given rounded corners; one wholly
    /// inside a rounded clipping parent; and one under an ancestor's mask,
    /// legacy clip or `content-visibility`.
    @Test func clipsAreJudgedByAClosedRule() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let box = "position: absolute; width: 200px; height: 100px"
        try """
        <!doctype html><html><body style="margin: 0; overflow: hidden">
        <div data-lamp-frame="panel" style="\(box); left: 100px; top: 100px"></div>
        <div style="position: absolute; inset: 0; overflow: hidden">
          <div data-lamp-frame="inslide" style="\(box); left: 400px; top: 100px"></div>
          <div data-lamp-frame="rounded" style="\(box); left: 700px; top: 100px; overflow: hidden; border-radius: 20px"></div>
        </div>
        <div style="position: absolute; inset: 0; overflow: hidden; border-radius: 20px">
          <div data-lamp-frame="roundslide" style="\(box); left: 100px; top: 400px"></div>
        </div>
        <div style="position: absolute; left: 400px; top: 400px; width: 400px; height: 300px; overflow: hidden; border-radius: 30px">
          <div data-lamp-frame="inrounded" style="width: 100px; height: 100px; margin: 100px"></div>
        </div>
        <div style="position: absolute; left: 100px; top: 750px; mask-image: linear-gradient(black, black); -webkit-mask-image: linear-gradient(black, black)">
          <div data-lamp-frame="masked" style="width: 200px; height: 100px"></div>
        </div>
        <div style="position: absolute; left: 400px; top: 750px; width: 300px; height: 200px; clip: rect(0px, 300px, 200px, 0px)">
          <div data-lamp-frame="legacy" style="width: 200px; height: 100px"></div>
        </div>
        <div style="position: absolute; left: 800px; top: 750px; width: 300px; height: 200px; content-visibility: auto">
          <div data-lamp-frame="unseen" style="width: 200px; height: 100px"></div>
        </div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/clips.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("clips.html", in: root)
        #expect(drawn.frames.map(\.name) == ["panel", "inslide", "rounded"], "\(drawn.frames.map(\.name)) \(drawn.notes)")
        for name in ["roundslide", "inrounded", "masked", "legacy", "unseen"] {
            #expect(drawn.notes.contains { $0.contains("‘\(name)’ is left out: a clip path") }, "\(name): \(drawn.notes)")
        }
        // Where the root clips too, a body of no height cuts what it holds.
        try """
        <!doctype html><html style="overflow: hidden"><body style="margin: 0; overflow: hidden; position: relative; height: 0">
        <div data-lamp-frame="rooted" style="\(box); left: 100px; top: 100px"></div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/rooted.html"), atomically: true, encoding: .utf8)
        let rooted = try await draw("rooted.html", in: root)
        #expect(rooted.frames.isEmpty, "\(rooted.frames)")
        #expect(rooted.notes.contains { $0.contains("‘rooted’ is left out: a clip path") }, "\(rooted.notes)")
    }

    /// The body's exemption is for its overflow alone, where the root hands
    /// it to the viewport: a short body that contains its paint still cuts
    /// a frame below it (Codex, round 6 on item 6).
    @Test func aShortBodyContainingItsPaintCutsAFrameBelowIt() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        <!doctype html><html><body style="margin: 0; contain: paint">
        <div style="height: 100px"></div>
        <div data-lamp-frame="below" style="position: absolute; left: 100px; top: 500px; width: 200px; height: 100px"></div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/short.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("short.html", in: root)
        #expect(drawn.frames.isEmpty, "\(drawn.frames)")
        #expect(drawn.notes.contains { $0.contains("‘below’ is left out: a clip path") }, "\(drawn.notes)")
    }

    /// A frame split across more than one box is left out: one broken
    /// across CSS columns, and one wrapped across lines, whose box and laid
    /// out size agree at a set line height, so only its pieces show it. Its
    /// unbroken twin in columns filled in order is kept (Codex, round 6 on
    /// item 6).
    @Test func aFrameSplitAcrossBoxesIsLeftOut() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        <!doctype html><html><body style="margin: 0">
        <div style="position: absolute; left: 0; top: 0; width: 600px; height: 200px; columns: 2; column-gap: 0; column-fill: auto">
          <div data-lamp-frame="split" style="height: 300px"></div></div>
        <div style="position: absolute; left: 0; top: 300px; width: 600px; height: 200px; columns: 2; column-gap: 0; column-fill: auto">
          <div data-lamp-frame="whole" style="height: 100px"></div></div>
        <div style="position: absolute; left: 800px; top: 0; width: 120px; font: 20px/20px system-ui">
          <span data-lamp-frame="wrapped">words enough to wrap onto lines of their own</span></div>
        </body></html>
        """.write(to: root.appendingPathComponent("Assets/split.html"), atomically: true, encoding: .utf8)
        let drawn = try await draw("split.html", in: root)
        #expect(drawn.frames.map(\.name) == ["whole"], "\(drawn.frames.map(\.name)) \(drawn.notes)")
        #expect(drawn.notes.contains { $0.contains("‘split’ is left out") }, "\(drawn.notes)")
        #expect(drawn.notes.contains { $0.contains("‘wrapped’ is left out: it is split across more than one box") }, "\(drawn.notes)")
    }

    /// A drawing answers at most `DesignFiles.mostPaths` distinct paths,
    /// kept whatever their answer: a page asking for more, misses all, fails
    /// with that, not with its first miss (Codex, round 5 on item 6). It asks
    /// in `lamp.ready`, which Lamp awaits, so every request is answered
    /// before the drawing is judged: no clock decides it.
    @Test func aDrawingAnswersBoundedlyManyPaths() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try page("many.html", in: root, loads: """
        window.lamp = { get ready() {
          return Promise.allSettled(Array.from({ length: \(DesignFiles.mostPaths + 88) }, (_, i) => fetch("miss-" + i + ".txt")));
        } };
        """)
        await #expect(throws: LampDesignRenderer.RenderError.tooManyFiles) {
            _ = try await draw("many.html", in: root)
        }
        try page("few.html", in: root, loads: """
        window.lamp = { get ready() {
          return Promise.allSettled(Array.from({ length: 8 }, (_, i) => fetch("miss-" + i + ".txt")));
        } };
        """)
        do {
            _ = try await draw("few.html", in: root)
            Issue.record("a page that missed drew")
        } catch LampDesignRenderer.RenderError.script(let message) {
            #expect(message.hasPrefix("Could not load /miss-"), "\(message)")
        }
    }

    // MARK: - One drawing, one page

    /// Each drawing has a web view of its own, at one address: a page that
    /// sizes its frame from its history and its address draws the same
    /// three times in one session (Codex, round 2 on item 6).
    @Test func aDrawingSeesNoOtherDrawingsHistoryOrAddress() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try page("where.html", in: root, loads: """
        document.getElementById("box").style.height = (history.length * 100 + location.host.length * 10) + "px";
        """)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        var drawn: [[LampDesignRenderer.Frame]] = []
        for _ in 0..<3 { drawn.append(try await session.render(page: "Assets/where.html", in: root, theme: .lampDark).frames) }
        #expect(drawn[1] == drawn[0] && drawn[2] == drawn[0], "\(drawn.map { $0.first?.surface.height ?? -1 })")
    }

    /// An error a page throws after its drawing has returned is its own,
    /// and fails no later drawing (Codex, round 2 on item 6). The first page
    /// throws as it is hidden, on `pagehide`, which fires when its document
    /// is replaced: with a view kept between drawings, that is when the next
    /// drawing's page loads in it, while the next drawing listens, so it
    /// would fail every time; with a view of each drawing's own, it is when
    /// the first drawing is torn down, after every check it makes and with
    /// nothing listening. No clock decides either.
    @Test func anErrorAfterADrawingFailsNoLaterOne() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try page("leaving.html", in: root, loads: """
        addEventListener("pagehide", () => { throw new Error("thrown leaving, and not the next drawing's"); });
        """)
        try page("next.html", in: root)
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        defer { session.close() }
        let leaving = try await session.render(page: "Assets/leaving.html", in: root, theme: .lampDark)
        #expect(leaving.frames.count == 1)
        let next = try await session.render(page: "Assets/next.html", in: root, theme: .lampDark)
        #expect(next.frames.count == 1)
    }

    /// An endless CSS animation the page made `!important`, outranking
    /// Lamp's rule against motion, is cancelled before the frames are
    /// read: the page reports what its obedient twin does (Codex, round 2).
    /// Running, it holds the frame between 500 and 800 pixels at every
    /// moment, never the twin's 100, so whenever it is read uncancelled
    /// the two differ.
    @Test func anImportantEndlessAnimationIsStoppedAsAnObedientOneIs() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        func twin(_ name: String, important: Bool) throws {
            try page(name, in: root, head: """
            <style>
            @keyframes grow { from { height: 500px; } to { height: 800px; } }
            #box { animation: grow 0.5s linear infinite\(important ? " !important" : ""); }
            </style>
            """)
        }
        try twin("obedient.html", important: false)
        try twin("important.html", important: true)
        let obedient = try await draw("obedient.html", in: root)
        let important = try await draw("important.html", in: root)
        #expect(important.frames == obedient.frames, "\(important.frames) against \(obedient.frames)")
        #expect(obedient.frames.first?.surface.height == 0.0926)
    }

    /// A page whose frames move between Lamp's two reads, the first before
    /// the snapshot and the second after it, is refused: its picture and
    /// its frames may not agree (Codex, round 2 on item 6). Nothing in this
    /// WebKit is certain to run the page's script between them (not
    /// `requestAnimationFrame`, which a windowless view's snapshot doesn't
    /// run), so the test stands in for a timer of the page's landing there:
    /// it calls the page's own mover in that gap, every time. A page with
    /// a mover that is never called draws, so it is the move that is
    /// refused.
    @Test func aPageThatMovesBetweenItsReadsIsRefused() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try page("moving.html", in: root, loads: """
        let height = 100;
        window.tick = () => { document.getElementById("box").style.height = (height += 3) + "px"; };
        """)
        let still = try await draw("moving.html", in: root)
        #expect(still.frames.count == 1)
        await #expect(throws: LampDesignRenderer.RenderError.moving) {
            try await LampDesignRenderer.$afterSnapshot.withValue({ view in
                _ = try? await view.evaluateJavaScript("tick(); true")
            }) {
                _ = try await draw("moving.html", in: root)
            }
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
