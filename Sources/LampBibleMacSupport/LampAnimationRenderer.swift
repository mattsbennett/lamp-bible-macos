import AppKit
import AVFoundation
import VideoToolbox
import CryptoKit
import Foundation
import LampCore
import WebKit

/// Turns an agent's animation, an HTML page drawing a scene with three.js,
/// into a looping video and its still, for a picture's `video` on a slide.
///
/// The page is drawn offline, a frame at a time, by a clock Lamp holds: it
/// sets `window.lamp = { duration, render(t) }`, and Lamp calls `render` for
/// each frame's time and keeps what it drew. So a frame is never dropped or
/// late, and the same page makes the same video on any Mac. Nothing of the
/// agent's runs while a deck is presented: the room sees a video.
///
/// The page can read only the files in its own folder and Lamp's copy of
/// three.js, which it imports as `three`. Every other address, on the
/// network or on disk, is refused, so a page never depends on a CDN or a
/// file elsewhere and draws the same each time. Since pages now sync with
/// a deck, from a Mac or an agent that may not be this one's, that is also a
/// wall against the page (record 0114): content rules refuse every other
/// address, a Content-Security-Policy on every page served refuses what the
/// rules can't see, and each file is read through its folder held open,
/// following no link and taking no file with a second name.
@MainActor
public enum LampAnimationRenderer {
    public struct Options: Sendable {
        public var width: Int
        public var height: Int
        public var framesPerSecond: Int
        /// The loop's length when the page does not give one.
        public var duration: Double?
        /// Names the video and still after what was drawn, `name-1a2b3c4d5e6f7a8b`,
        /// so a changed animation arrives under new names: Lamp brings a
        /// deck's files in when the deck changes, and a deck naming the same
        /// files as before would keep the old video.
        public var fingerprintsNames: Bool
        /// How long the page has to draw a frame before it is given up on.
        /// `frameTimeout` unless a test needs one it needn't wait out, or
        /// `.infinity` for a test that waits however long a loaded machine
        /// takes: no ceiling of Lamp's then, for the frame or for anything
        /// the page is asked about its frames, the test's own time limit
        /// the only bound.
        public var frameTimeout: Double
        /// How long the page has to load, set up its scene and settle
        /// `window.lamp.ready`. `readyTimeout` unless a test chooses another,
        /// `.infinity` among them, as `frameTimeout` is chosen.
        public var readyTimeout: Double
        /// The workspace the page is in, and its folder's path there: the
        /// folder is then opened from the workspace a folder at a time,
        /// following no link (record 0114). Nil opens it by its path.
        public var workspace: (root: URL, folder: String)?

        public init(
            width: Int = 1_920,
            height: Int = 1_080,
            framesPerSecond: Int = 30,
            duration: Double? = nil,
            fingerprintsNames: Bool = false,
            frameTimeout: Double = LampAnimationRenderer.frameTimeout,
            readyTimeout: Double = LampAnimationRenderer.readyTimeout
        ) {
            self.fingerprintsNames = fingerprintsNames
            self.frameTimeout = frameTimeout
            self.readyTimeout = readyTimeout
            self.width = width
            self.height = height
            self.framesPerSecond = framesPerSecond
            self.duration = duration
        }
    }

    public struct Result: Sendable {
        public var videoURL: URL
        public var stillURL: URL
        public var duration: Double
        public var frameCount: Int
        public var videoBytes: Int64
        /// A few frames across the loop, as JPEG, for whoever made the page
        /// to look at: the first, and three more evenly through.
        public var samples: [(seconds: Double, jpeg: Data)]
        /// What drew it: `webgpu`, `webgl`, both, or nil for a page that
        /// drew with neither, as a page's canvases asked for them.
        public var drewWith: String? = nil
        /// The greys the video shows, every frame of it read as Lamp reads
        /// a picture behind words, for its block's `videoRange` (record
        /// 0072). Nil for a still alone.
        public var videoRange: LampPresentationVideoRange? = nil
    }

    /// A page drawn once, at one time, as a still alone: no video.
    public struct StillResult: Sendable {
        public var stillURL: URL
        public var at: Double
        /// The page's loop length, which `at` lies within.
        public var duration: Double
        /// The still at a size to look at, as JPEG.
        public var sample: Data
        public var drewWith: String?
    }

    public enum RenderError: LocalizedError, Equatable {
        case notAPage(String)
        case outsideFolder(String)
        case noScene(String)
        case badDuration(Double)
        case badSize(Int, Int)
        case script(String)
        case frameTimedOut(Double)
        case tooLarge(Int64)
        case writer(String)
        case busy(String)
        case timedOut(String)
        case offlineRulesUnavailable
        case outputMoved
        case badStillTime(Double, Double)

        public var errorDescription: String? {
            switch self {
            case .notAPage(let path): "No HTML page at \(path)."
            case .outsideFolder(let path): "\(path) is outside the folder Lamp may write in."
            case .noScene(let detail):
                "The page never set window.lamp = { duration, render(t) }\(detail.isEmpty ? "" : ": \(detail)")."
            case .badDuration(let seconds):
                "A loop runs from 1 to \(Int(longestDuration)) seconds; this one asks for \(seconds)."
            case .badSize(let width, let height):
                "Width and height run from 128 to 3840 pixels, and even; asked for \(width) × \(height)."
            case .script(let message): "The page's script failed: \(message)"
            case .frameTimedOut(let seconds):
                "render(\(seconds)) took longer than \(Int(frameTimeout)) seconds; keep each frame quick to draw."
            case .tooLarge(let bytes):
                "The video came to \(ByteCountFormatter().string(fromByteCount: bytes)), over Lamp's "
                    + "\(ByteCountFormatter().string(fromByteCount: LampPresentationVideo.largestFileBytes)) "
                    + "for a deck's video. Make the loop shorter or smaller."
            case .writer(let message): "The video could not be written: \(message)"
            case .busy(let name): "\(name) is already being rendered; wait for that to finish."
            case .timedOut(let step): "The page took too long \(step)."
            case .offlineRulesUnavailable:
                "Lamp could not set up the rules that keep the page offline, so it was not drawn."
            case .outputMoved: "The folder the page was in moved while it was drawn, so nothing was written."
            case .badStillTime(let at, let duration):
                "A still is drawn at a time from 0 to the page's \(duration) seconds; this one asks for \(at)."
            }
        }
    }

    /// Told, for tests, whether the encoder is still held as the video's
    /// frames are read back for its range.
    @TaskLocal static var measuring: (@Sendable (_ encoderGivenBack: Bool) -> Void)?

    /// Told, for tests, each wait on the page as it starts: its step, and
    /// its ceiling in seconds, nil for none.
    @TaskLocal static var waiting: (@Sendable (_ step: String, _ ceiling: Double?) -> Void)?

    /// For tests, the clock a wait's ceiling runs on: returns when the wait
    /// is to give up, told the step and, drawing a frame, the frame's time.
    /// Nil, as Lamp runs, it is the ceiling's seconds of the system's clock.
    /// A test whose verdict hangs on which wait gives up sets it, so that is
    /// decided by the test and not by how loaded the machine is.
    @TaskLocal static var ceilingClock: (@Sendable (_ step: String, _ frame: Double?) async -> Void)?

    /// Told, for tests, the path of each address the page asks Lamp's
    /// server for: a page can say where it has got to, as a test's
    /// `ceilingClock` may wait on.
    @TaskLocal static var served: (@Sendable (_ path: String) -> Void)?

    nonisolated public static let longestDuration = 20.0
    nonisolated public static let frameTimeout = 10.0
    nonisolated public static let readyTimeout = 15.0

    /// The ceiling a wait takes from an option: none for `.infinity`, which
    /// a test chooses to wait out a loaded machine under its own time limit;
    /// the option where a `Duration` holds it; the usual one otherwise.
    nonisolated static func ceiling(_ asked: Double, usual: Double) -> Double? {
        if asked == .infinity { return nil }
        return asked.isFinite && asked > 0 && asked <= 3_600 ? asked : usual
    }
    /// The largest file a page may read from its folder: a model or texture,
    /// not anything that would fill the helper's memory.
    nonisolated static let largestPageFile = 64 * 1_024 * 1_024
    /// Pages being drawn, by the video they write, so two calls for one page
    /// cannot write over each other.
    private static var rendering: Set<String> = []
    /// The address the page and its files are served from.
    nonisolated static let scheme = "lamp-scene"
    /// Where a page written before three.js's addons came finds three: one
    /// line re-exporting the module build, so it is the same three.
    nonisolated static let threePath = "/lamp/three.module.min.js"
    /// Where Lamp's three.js and its addons are served from, at npm's own
    /// paths (`decisions/0027`).
    nonisolated static let threeFolderPath = "/lamp/three/"

    /// What `import` finds on a page: three.js's module build, and its
    /// addons by both of the names three's docs use.
    nonisolated static let importMap: [String: String] = [
        "three": "\(threeFolderPath)build/three.module.js",
        // WebGPU, where the Mac's web views have it (macOS 26 on), and its
        // shading language; `WebGPURenderer` falls back to WebGL elsewhere.
        "three/webgpu": "\(threeFolderPath)build/three.webgpu.js",
        "three/tsl": "\(threeFolderPath)build/three.tsl.js",
        "three/addons/": "\(threeFolderPath)examples/jsm/",
        "three/examples/jsm/": "\(threeFolderPath)examples/jsm/",
    ]

    /// Renders `page` to `videoURL` and its first frame to `stillURL`.
    ///
    /// `three` is Lamp's copy of three.js and its addons, the folder holding
    /// its `MANIFEST.json` (`LampAnimationRuntime.threeFolderURL`).
    public static func render(
        page: URL,
        three: URL,
        videoURL: URL,
        stillURL: URL,
        options: Options = Options()
    ) async throws -> Result {
        try await draw(page: page, three: three, videoURL: videoURL, stillURL: stillURL, options: options, stillAt: nil)
    }

    /// Draws `page` once, at `at` seconds into its loop, to `stillURL`, and
    /// writes no video: a still for a slide made the way an animation is
    /// (record 0072). Named after what was drawn where `fingerprintsNames`.
    public static func renderStill(
        page: URL,
        three: URL,
        stillURL: URL,
        at: Double,
        options: Options = Options()
    ) async throws -> StillResult {
        let drawn = try await draw(
            page: page, three: three, videoURL: stillURL.deletingPathExtension().appendingPathExtension("mp4"),
            stillURL: stillURL, options: options, stillAt: at
        )
        return StillResult(
            stillURL: drawn.stillURL, at: at, duration: drawn.duration,
            sample: drawn.samples.first?.jpeg ?? Data(), drewWith: drawn.drewWith
        )
    }

    private static func draw(
        page: URL,
        three: URL,
        videoURL: URL,
        stillURL: URL,
        options: Options,
        stillAt: Double?
    ) async throws -> Result {
        guard page.pathExtension.lowercased() == "html" || page.pathExtension.lowercased() == "htm",
              FileManager.default.fileExists(atPath: page.path)
        else { throw RenderError.notAPage(page.lastPathComponent) }
        guard (128...3_840).contains(options.width), (128...3_840).contains(options.height),
              options.width % 2 == 0, options.height % 2 == 0
        else { throw RenderError.badSize(options.width, options.height) }
        let framesPerSecond = min(max(options.framesPerSecond, 12), 60)
        // The frame option sets the wait for the page to draw a frame;
        // saying its length, showing a frame and saying what it drew keep
        // the usual time unless it is `.infinity`, which lifts every ceiling
        // on the frames for a test. The ready option sets the waits for the
        // page to load and set up. A wait a Duration can't hold, or none at
        // all, is the usual one. Lamp itself passes neither, and keeps its
        // own times (`frameTimeout`, `readyTimeout`).
        let drawTimeout = ceiling(options.frameTimeout, usual: frameTimeout)
        let pageTimeout: Double? = options.frameTimeout == .infinity ? nil : frameTimeout
        let readyWait = ceiling(options.readyTimeout, usual: readyTimeout)

        let key = videoURL.standardizedFileURL.path
        guard rendering.insert(key).inserted else { throw RenderError.busy(page.lastPathComponent) }
        defer { rendering.remove(key) }
        // Written somewhere of Lamp's own and moved beside the page only when
        // whole, so a failed or abandoned render leaves nothing there, and
        // nothing is written through a folder swapped for a link meanwhile.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-animation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let finalVideo = videoURL
        let finalStill = stillURL
        let videoURL = scratch.appendingPathComponent("video.mp4")
        let stillURL = scratch.appendingPathComponent("still.jpg")

        let folder = page.deletingLastPathComponent()
        // The page's folder, held open from the start: the page's files are
        // read through this handle, and the video and still put there
        // through it, so a folder renamed or swapped for a link meanwhile
        // cannot send them anywhere else. From a workspace, it is reached
        // from the workspace a folder at a time, no step a link.
        let folderAtStart = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let folderHandle: Int32
        if let workspace = options.workspace {
            let root = open(workspace.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { throw RenderError.outsideFolder(page.lastPathComponent) }
            defer { close(root) }
            folderHandle = workspace.folder.isEmpty
                ? dup(root)
                : (try? LampWorkspaceFiles.openPlainFolder(workspace.folder, in: root)) ?? -1
            guard folderHandle >= 0 else { throw RenderError.outsideFolder(page.lastPathComponent) }
        } else {
            folderHandle = open(folderAtStart, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }
        guard folderHandle >= 0 else { throw RenderError.outputMoved }
        defer { close(folderHandle) }
        let server = SceneFiles(folder: folderHandle, three: three, told: served)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(server, forURLScheme: scheme)
        configuration.userContentController.add(server, name: "lampError")
        // Peer connections open their own sockets, past the rules below, so
        // the page and every frame in it go without them.
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel",
                                "RTCSessionDescription", "RTCIceCandidate", "WebTransport"]) {
              try { Object.defineProperty(window, name, { value: undefined, writable: false, configurable: false }); } catch {}
            }
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        // Errors the page throws or rejects, reported rather than lost.
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            addEventListener("error", e => webkit.messageHandlers.lampError.postMessage(String(e.message).slice(0, 500)));
            addEventListener("unhandledrejection", e => webkit.messageHandlers.lampError.postMessage(String(e.reason).slice(0, 500)));
            // A script, picture or stylesheet that fails to load fires its
            // error on the element, without bubbling: caught on the way down.
            addEventListener("error", e => {
              const target = e.target;
              const source = target && target !== window
                && (target.currentSrc || target.src || target.srcset || target.href);
              if (source) webkit.messageHandlers.lampError.postMessage(("Could not load " + source).slice(0, 500));
            }, true);
            // An address off the page's own folder is blocked below, and a
            // blocked load never reaches Lamp to be counted: one asked for by
            // a picture never put on the page, as three loads a texture,
            // reports nothing. So asking for one is reported here. This is
            // for a page that means well; the rules below do the blocking.
            // A stylesheet's url() is not seen here, and draws nothing; the
            // deck skill tells the agent so, and to look at the frames.
            (() => {
              const offline = url => {
                try {
                  const scheme = new URL(String(url), document.baseURI).protocol;
                  return scheme === "lamp-scene:" || scheme === "data:" || scheme === "blob:";
                } catch { return true; }
              };
              const report = url => webkit.messageHandlers.lampError.postMessage(
                ("Could not load " + String(url).slice(0, 300)
                  + ": Lamp loads nothing from the network or outside the page's folder").slice(0, 500));
              // A link loads only for these; one naming a licence or an
              // author loads nothing.
              const fetches = element => element.tagName !== "LINK"
                || /\\b(stylesheet|preload|modulepreload|prefetch|icon|manifest)\\b/i.test(element.rel || "");
              const check = (element, name, value) => {
                if (!fetches(element)) return;
                // A srcset lists several, each an address and a size.
                const urls = /^srcset$/i.test(name)
                  ? String(value).split(",").map(part => part.trim().split(/\\s+/)[0]).filter(Boolean)
                  : [value];
                for (const url of urls) if (!offline(url)) report(url);
              };
              const watch = (type, property) => {
                const field = Object.getOwnPropertyDescriptor(type.prototype, property);
                if (!field || !field.set) return;
                Object.defineProperty(type.prototype, property, { ...field, set(value) {
                  check(this, property, value);
                  return field.set.call(this, value);
                } });
              };
              watch(HTMLImageElement, "src");
              watch(HTMLImageElement, "srcset");
              watch(HTMLSourceElement, "srcset");
              watch(HTMLScriptElement, "src");
              watch(HTMLLinkElement, "href");
              watch(HTMLSourceElement, "src");
              // Only on elements that load what they name: a link to a
              // picture's source, in a credit, loads nothing.
              const loads = /^(IMG|SCRIPT|LINK|SOURCE|IFRAME|VIDEO|AUDIO|EMBED|TRACK)$/;
              const setAttribute = Element.prototype.setAttribute;
              Element.prototype.setAttribute = function (name, value) {
                if (loads.test(this.tagName) && /^(src|href|srcset)$/i.test(name)) check(this, name, value);
                return setAttribute.call(this, name, value);
              };
              const fetchFrom = window.fetch;
              window.fetch = function (input, init) {
                const url = typeof input === "string" || input instanceof URL ? input : input?.url;
                if (!offline(url)) report(url);
                return fetchFrom.apply(this, arguments);
              };
              const open = XMLHttpRequest.prototype.open;
              XMLHttpRequest.prototype.open = function (method, url) {
                if (!offline(url)) report(url);
                return open.apply(this, arguments);
              };
            })();
            """,
            injectionTime: .atDocumentStart,
            // Every frame: a part of the scene drawn in a frame of its own
            // that fails is a failed scene.
            forMainFrameOnly: false
        ))
        // A WebGPU frame kept on the page's own canvas when work reaches it,
        // so the snapshot sees it (`decisions/0025`). Beside three.js in
        // Lamp's resources; without it a WebGPU page's every frame would be
        // the one before, so a render stops rather than go on.
        guard let keepWebGPU = Self.keepWebGPU(three: three) else {
            throw RenderError.script("Lamp's WebGPU capture is missing from this install; reinstall Lamp.")
        }
        configuration.userContentController.addUserScript(keepWebGPU)
        // Without its rules the page could reach the network, so a failure to
        // set them up stops the render rather than going on without them.
        guard let rules = try? await blockEverythingElse() else { throw RenderError.offlineRulesUnavailable }
        configuration.userContentController.add(rules)

        // Laid out at the video's size in points; the snapshot comes back at
        // the screen's scale and is drawn down to the video's pixels.
        let view = WKWebView(
            frame: NSRect(x: 0, y: 0, width: options.width, height: options.height),
            configuration: configuration
        )
        let navigation = Navigation()
        view.navigationDelegate = navigation
        let relative = page.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? page.lastPathComponent
        // A page that never answers is given up on, and unloaded, which ends
        // its script and settles any call still waiting on it.
        defer {
            view.stopLoading()
            navigation.cancel()
            view.navigationDelegate = nil
            view.loadHTMLString("", baseURL: nil)
            configuration.userContentController.removeAllUserScripts()
            configuration.userContentController.removeScriptMessageHandler(forName: "lampError")
        }
        try await within(readyWait, "to load") {
            try await navigation.load(URL(string: "\(scheme)://scene/\(relative)")!, in: view)
        }

        // The page's modules load after the document does.
        let deadline = readyWait.map { Date().addingTimeInterval($0) }
        while try await within(readyWait, "to set up its scene", {
            (try? await view.evaluateJavaScript("typeof window.lamp?.render === 'function'")) as? Bool
        }) != true {
            if let error = server.pageErrors.first { throw RenderError.script(error) }
            guard deadline.map({ Date() < $0 }) ?? true else { throw RenderError.noScene(server.pageErrors.first ?? "") }
            try await Task.sleep(for: .milliseconds(50))
        }
        // Textures and models load before the first frame.
        _ = try await within(readyWait, "for window.lamp.ready") {
            try await script(view, "await (window.lamp.ready ?? null); return true;", server: server)
        }
        // An error the page threw anywhere, even after setting up its scene,
        // means the scene is not what it meant: no video is made of it.
        if let error = server.pageErrors.first { throw RenderError.script(error) }

        // The page's own length wins: its motion is timed to it, and a loop
        // cut to another length would jump where it closes.
        let pageDuration = try await within(pageTimeout, "to say its duration") {
            (try? await view.evaluateJavaScript(
                "typeof window.lamp.duration === 'number' ? window.lamp.duration : null"
            )) as? Double
        }
        let duration = pageDuration ?? options.duration ?? 10
        guard duration.isFinite, duration >= 1, duration <= longestDuration else {
            throw RenderError.badDuration(duration)
        }
        let frameCount = Int((duration * Double(framesPerSecond)).rounded())

        if let stillAt {
            // One frame, at the time asked, and no video at all.
            guard stillAt.isFinite, stillAt >= 0, stillAt < duration else {
                throw RenderError.badStillTime(stillAt, duration)
            }
            // A WebGPU page shows nothing until its first draw has built its
            // shaders, as below: drawn once first and not kept.
            let warmsUp = (try? await within(pageTimeout, "to set up its scene") {
                (try? await view.evaluateJavaScript(
                    Self.drewWithWebGPU
                )) as? Bool
            }) ?? false
            for time in (warmsUp == true ? [stillAt, stillAt] : [stillAt]) {
                do {
                    _ = try await within(drawTimeout, "to draw a frame", frame: time) {
                        try await script(view, "await window.lamp.render(t); return true;", arguments: ["t": time], server: server)
                    }
                } catch RenderError.timedOut {
                    throw RenderError.frameTimedOut(time)
                }
                if let error = server.pageErrors.first { throw RenderError.script(error) }
            }
            let snapshot = WKSnapshotConfiguration()
            snapshot.afterScreenUpdates = true
            let picture = try await within(pageTimeout, "to show a frame") {
                try await view.takeSnapshot(configuration: snapshot)
            }
            guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw RenderError.writer("a frame could not be read")
            }
            try jpeg(image, width: options.width, height: options.height, quality: 0.9).write(to: stillURL, options: .atomic)
            let sample = try jpeg(image, width: 640, height: 640 * options.height / options.width, quality: 0.8)
            let kinds = try? await within(pageTimeout, "to say what it drew with") {
                (try? await view.evaluateJavaScript(
                    Self.drewWithModes
                )) as? String
            }
            try Task.checkCancellation()
            // A problem the page reported after the frame was drawn, as the
            // video's path checks before it publishes.
            if let error = server.pageErrors.first { throw RenderError.script(error) }
            var publishedStill = finalStill
            if options.fingerprintsNames {
                let stem = finalStill.deletingPathExtension()
                publishedStill = stem.deletingLastPathComponent().appendingPathComponent(
                    fingerprintedName(stem: stem.lastPathComponent, mark: try fingerprint(of: stillURL), kind: "jpg")
                )
            }
            var held = stat()
            var atPath = stat()
            guard publishedStill.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == folderAtStart,
                  fstat(folderHandle, &held) == 0, lstat(folderAtStart, &atPath) == 0,
                  held.st_dev == atPath.st_dev, held.st_ino == atPath.st_ino
            else { throw RenderError.outputMoved }
            try publish([(stillURL, publishedStill.lastPathComponent)], in: folderHandle)
            return Result(
                videoURL: publishedStill, stillURL: publishedStill, duration: duration, frameCount: 1, videoBytes: 0,
                samples: [(seconds: stillAt, jpeg: sample)], drewWith: kinds.flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
            )
        }

        // One encode at a time on this Mac (`LampVideoEncodeGate`).
        let ticket = await LampVideoEncodeGate.acquire()
        defer { ticket.release() }
        try? FileManager.default.removeItem(at: videoURL)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4) } catch {
            throw RenderError.writer(error.localizedDescription)
        }
        // HEVC in ten bits: about half H.264's size for the same picture,
        // decoded in hardware on every Mac, iPhone and iPad Lamp runs on,
        // and with the depth a soft gradient of sky or glow needs not to
        // band.
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: options.width,
            AVVideoHeightKey: options.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                // By quality, as every video Lamp saves: no one can tell it
                // from the page as drawn (LampVisuallyLosslessVideo).
                AVVideoQualityKey: LampVisuallyLosslessVideo.quality,
                AVVideoMaxKeyFrameIntervalKey: framesPerSecond,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: options.width,
            kCVPixelBufferHeightKey as String: options.height,
        ])
        writer.add(input)
        guard writer.startWriting() else {
            throw RenderError.writer(writer.error?.localizedDescription ?? "unknown")
        }
        writer.startSession(atSourceTime: .zero)

        let sampleFrames = Set([0, frameCount / 4, frameCount / 2, frameCount * 3 / 4])
        var drewWith: String?
        // On a WebGPU page, the first frame drawn once and not kept: three's
        // RenderPipeline shows nothing until its first draw has built its
        // shaders, and the first frame is the still (tried: frame 0 of one
        // was black, frame 1 right). Only there: a 2D or WebGL page is drawn
        // once a frame, as it always was, since one painting over its last
        // frame would show the first one twice.
        let drawsWithWebGPU = (try? await within(pageTimeout, "to set up its scene") {
            (try? await view.evaluateJavaScript(
                Self.drewWithWebGPU
            )) as? Bool
        }) ?? false
        if drawsWithWebGPU == true {
            do {
                _ = try await within(drawTimeout, "to draw a frame", frame: 0) {
                    try await script(view, "await window.lamp.render(0); return true;", server: server)
                }
            } catch RenderError.timedOut {
                throw RenderError.frameTimedOut(0)
            }
            if let error = server.pageErrors.first { throw RenderError.script(error) }
        }
        var samples: [(Double, Data)] = []
        do {
            for index in 0..<frameCount {
                try Task.checkCancellation()
                // Never `duration` itself: that is frame 0 again, and the
                // loop would hold it twice.
                let seconds = Double(index) / Double(framesPerSecond)
                do {
                    _ = try await within(drawTimeout, "to draw a frame", frame: seconds) {
                        try await script(view, "await window.lamp.render(t); return true;", arguments: ["t": seconds], server: server)
                    }
                } catch RenderError.timedOut {
                    throw RenderError.frameTimedOut(seconds)
                } catch RenderError.script(let message) where message.contains("no longer reachable") {
                    // WebKit's word for a promise that can never settle,
                    // seen as soon as nothing holds it: a frame never drawn.
                    throw RenderError.frameTimedOut(seconds)
                }
                if let error = server.pageErrors.first { throw RenderError.script(error) }
                let snapshot = WKSnapshotConfiguration()
                snapshot.afterScreenUpdates = true
                let picture = try await within(pageTimeout, "to show a frame") {
                    try await view.takeSnapshot(configuration: snapshot)
                }
                guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    throw RenderError.writer("a frame could not be read")
                }
                // Waits for the encoder, unless it has failed, which it says
                // only through its status.
                let waitedSince = Date()
                while !input.isReadyForMoreMediaData {
                    if writer.status == .failed || pageTimeout.map({ Date().timeIntervalSince(waitedSince) > $0 }) == true {
                        throw RenderError.writer(writer.error?.localizedDescription ?? "the encoder stopped taking frames")
                    }
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard let pool = adaptor.pixelBufferPool,
                      let buffer = pixelBuffer(from: image, pool: pool, width: options.width, height: options.height),
                      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(framesPerSecond)))
                else { throw RenderError.writer(writer.error?.localizedDescription ?? "a frame could not be added") }
                if index == 0 {
                    let still = try jpeg(image, width: options.width, height: options.height, quality: 0.9)
                    try still.write(to: stillURL, options: .atomic)
                }
                if sampleFrames.contains(index) {
                    samples.append((seconds, try jpeg(image, width: 640, height: 640 * options.height / options.width, quality: 0.8)))
                }
            }
            // What the page's canvases drew with, as the keep script saw them.
            // Bounded, as every call into the page is: it is only what is said
            // about the video, and must not hold the encoder.
            let kinds = try? await within(pageTimeout, "to say what it drew with") {
                (try? await view.evaluateJavaScript(
                    Self.drewWithModes
                )) as? String
            }
            drewWith = kinds.flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw RenderError.writer(writer.error?.localizedDescription ?? "unknown")
            }
            // The encoder is done with: the next encode need not wait while
            // this one's frames are read back.
            ticket.release()
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }

        let bytes = ((try? videoURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize).map(Int64.init) ?? 0
        guard bytes <= LampPresentationVideo.largestFileBytes else { throw RenderError.tooLarge(bytes) }
        // Every frame's greys, read back from the video made (record 0072).
        Self.measuring?(ticket.isReleased)
        let videoRange = try await LampVideoPreparation.videoRange(of: videoURL, bytes: bytes, everyFrame: true)

        // A render given up on by whoever asked writes nothing.
        try Task.checkCancellation()
        if let error = server.pageErrors.first { throw RenderError.script(error) }
        var publishedVideo = finalVideo
        var publishedStill = finalStill
        if options.fingerprintsNames {
            let mark = try fingerprint(of: videoURL)
            let videoStem = finalVideo.deletingPathExtension()
            publishedVideo = videoStem.deletingLastPathComponent()
                .appendingPathComponent(fingerprintedName(stem: videoStem.lastPathComponent, mark: mark, kind: "mp4"))
            let stillStem = finalStill.deletingPathExtension()
            publishedStill = stillStem.deletingLastPathComponent()
                .appendingPathComponent(fingerprintedName(stem: stillStem.lastPathComponent, mark: mark, kind: "jpg"))
        }
        // Beside the page, through the folder held open since the start, and
        // only while that folder is still the one at the page's path, so
        // what is reported is where the files are.
        var held = stat()
        var atPath = stat()
        guard publishedVideo.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == folderAtStart,
              publishedStill.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == folderAtStart,
              fstat(folderHandle, &held) == 0, lstat(folderAtStart, &atPath) == 0,
              held.st_dev == atPath.st_dev, held.st_ino == atPath.st_ino
        else { throw RenderError.outputMoved }
        try publish(
            [(videoURL, publishedVideo.lastPathComponent), (stillURL, publishedStill.lastPathComponent)],
            in: folderHandle
        )
        return Result(
            videoURL: publishedVideo, stillURL: publishedStill, duration: duration, frameCount: frameCount,
            videoBytes: bytes, samples: samples.map { (seconds: $0.0, jpeg: $0.1) }, drewWith: drewWith,
            videoRange: videoRange
        )
    }

    /// Lamp's script that keeps a WebGPU frame on the page's own canvas when
    /// work reaches it, so a snapshot sees it (`decisions/0025`): beside
    /// three.js in Lamp's resources, nil where it is missing. The design
    /// renderer draws with it too.
    static func keepWebGPU(three: URL) -> WKUserScript? {
        guard let source = try? String(
            contentsOf: three.deletingLastPathComponent().appendingPathComponent("webgpu-keep.js"), encoding: .utf8
        ) else { return nil }
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// Whether the page has drawn with WebGPU, as the keep script saw: a
    /// page that has shows nothing until its first draw has built its
    /// shaders, so its first frame is drawn twice.
    /// What the page's canvases drew with, as the keep script saw: only the
    /// modes Lamp knows, `webgl`, `webgpu` or both, joined; nothing for
    /// anything else, so none of the page's own text crosses, whatever it
    /// puts on the registry (Codex, round 5 on item 6).
    nonisolated static let drewWithModes = """
    (() => {
      try {
        const drew = window.__lampWebGPUKeep?.drew;
        if (!drew || typeof drew.has !== "function") return "";
        // Each mode asked on its own, and one of four literals returned:
        // no array method, which the page could replace (Codex, round 6).
        let webgl = false, webgpu = false;
        try { webgl = drew.has("webgl") === true; } catch {}
        try { webgpu = drew.has("webgpu") === true; } catch {}
        return webgl && webgpu ? "webgl+webgpu" : webgl ? "webgl" : webgpu ? "webgpu" : "";
      } catch {
        return "";
      }
    })()
    """

    /// The codes the keep script records.
    nonisolated static let webGPUFailureCodes = ["keep", "offscreen", "storage"]
    /// What crosses when the registry holds anything else.
    nonisolated static let unknownWebGPUFailure = "unknown"

    /// The failure the keep script recorded, read from the page's own world,
    /// where the script keeps it: null for none, one of Lamp's codes, or a
    /// fixed fallback, so nothing of the page's but a known code crosses,
    /// whatever it puts on the registry (Codex, round 4 on item 6).
    nonisolated static let webGPUFailure = """
    (() => {
      try {
        const code = window.__lampWebGPUKeep?.failure;
        if (code === undefined || code === null || code === false || code === "") return null;
        return \(webGPUFailureCodes.map { "code === \"\($0)\"" }.joined(separator: " || ")) ? code : "\(unknownWebGPUFailure)";
      } catch {
        return "\(unknownWebGPUFailure)";
      }
    })()
    """

    /// Lamp's own words for a failure the keep script records, by its code:
    /// only the code comes from the page.
    nonisolated static func webGPUFailureText(_ code: String) -> String {
        switch code {
        case "offscreen":
            "Lamp keeps no WebGPU frame drawn on an OffscreenCanvas: draw on a canvas in the page."
        case "storage":
            "Lamp keeps no WebGPU frame a compute shader writes into the canvas: write to a texture of your own and "
                + "draw it onto the canvas with a render pass."
        default:
            "Lamp could not keep the page's WebGPU frame, so its picture would be blank or stale."
        }
    }

    nonisolated static let drewWithWebGPU =
        "(() => { try { return window.__lampWebGPUKeep?.drew?.has('webgpu') === true; } catch { return false; } })()"

    /// The first sixteen hex digits of `file`'s SHA-256, read a piece at a
    /// time: 64 bits, so two different outputs never meet under one name in
    /// a shared folder, where publishing one would replace the other. A
    /// design's still's name carries sixteen too.
    static func fingerprint(of file: URL) throws -> String {
        let reading = try FileHandle(forReadingFrom: file)
        defer { try? reading.close() }
        var hash = SHA256()
        while let chunk = try reading.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// `<stem>-<mark>.<kind>`, the stem cut at a character so the whole name
    /// stays under 255 bytes, as a still's is: a page's name that fits the
    /// folder may not leave room for the mark.
    nonisolated static func fingerprintedName(stem: String, mark: String, kind: String) -> String {
        let suffix = "-\(mark).\(kind)"
        var stem = stem
        while stem.utf8.count + suffix.utf8.count > 254 { stem.removeLast() }
        return stem + suffix
    }

    /// Runs `body` in the page, failing with the page's own error where it
    /// threw one.
    private static func script(
        _ view: WKWebView,
        _ body: String,
        arguments: [String: Any] = [:],
        server: SceneFiles
    ) async throws -> Any? {
        do {
            return try await view.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
        } catch {
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            throw RenderError.script(String((message ?? server.pageErrors.first ?? error.localizedDescription).prefix(500)))
        }
    }

    /// Puts each file into the folder open as `folder` under its name, all
    /// or none: each is copied in under a temporary name first, what it
    /// replaces is set aside, and if any rename fails the earlier ones are
    /// put back. Every step goes by the folder's handle, so no link on the way
    /// is followed, and only a plain file is ever replaced.
    nonisolated static func publish(_ files: [(file: URL, name: String)], in folder: Int32) throws {
        for (_, name) in files {
            guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { throw RenderError.outputMoved }
            var existing = stat()
            if fstatat(folder, name, &existing, AT_SYMLINK_NOFOLLOW) == 0, (existing.st_mode & S_IFMT) != S_IFREG {
                throw RenderError.writer("\(name) is in the way and is not a file")
            }
        }
        let stamp = UUID().uuidString
        var staged: [String] = []
        var setAside: [(name: String, backup: String)] = []
        var placed: [String] = []
        func undo() {
            for name in placed { unlinkat(folder, name, 0) }
            for (name, backup) in setAside { renameat(folder, backup, folder, name) }
            for temporary in staged { unlinkat(folder, temporary, 0) }
        }
        do {
            // Staged and set aside under short names of their own, so a
            // name that fits the folder is never made too long to stage
            // (Codex, round 4 on item 10's fourth commit).
            for (index, (file, _)) in files.enumerated() {
                let temporary = ".lamp-\(stamp)-\(index)"
                let output = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
                guard output >= 0 else { throw RenderError.writer(String(cString: strerror(errno))) }
                staged.append(temporary)
                let writing = FileHandle(fileDescriptor: output, closeOnDealloc: true)
                defer { try? writing.close() }
                let reading = try FileHandle(forReadingFrom: file)
                defer { try? reading.close() }
                while let chunk = try reading.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
                    try writing.write(contentsOf: chunk)
                }
            }
            // The copies take a while; a render given up on meanwhile replaces
            // nothing.
            try Task.checkCancellation()
            for (index, (_, name)) in files.enumerated() {
                let backup = ".lamp-\(stamp)-\(index).old"
                if renameat(folder, name, folder, backup) == 0 {
                    setAside.append((name, backup))
                } else if errno != ENOENT {
                    throw RenderError.writer(String(cString: strerror(errno)))
                }
                guard renameat(folder, staged[index], folder, name) == 0 else {
                    throw RenderError.writer(String(cString: strerror(errno)))
                }
                placed.append(name)
            }
        } catch {
            undo()
            throw error
        }
        for (_, backup) in setAside { unlinkat(folder, backup, 0) }
    }

    /// `work`'s answer, or `RenderError.timedOut` after `seconds` without
    /// waiting on it further: a promise the page never settles leaves its
    /// call pending for good, and a task group would wait for it. `frame` is
    /// the time of the frame being drawn, for a test's `ceilingClock`.
    static func within<Value: Sendable>(
        _ seconds: Double?,
        _ step: String,
        frame: Double? = nil,
        _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        waiting?(step, seconds)
        let clock = ceilingClock
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        let box = ResumeOnceBox<Value>()
        // A caller that gives up is answered at once, as a timeout is.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let once = ResumeOnce(continuation)
                box.set(once)
                // Already given up on: answered, and the work never started.
                if Task.isCancelled {
                    once.finish(.failure(CancellationError()))
                    return
                }
                tasks.append(Task { @MainActor in
                    do { once.finish(.success(try await work())) } catch { once.finish(.failure(error)) }
                })
                // No ceiling, for a test: the work is waited for until it
                // answers or the caller gives up.
                guard let seconds else { return }
                tasks.append(Task {
                    if let clock { await clock(step, frame) } else { try? await Task.sleep(for: .seconds(seconds)) }
                    once.finish(.failure(RenderError.timedOut(step)))
                })
            }
        } onCancel: {
            box.finish(.failure(CancellationError()))
        }
    }

    /// Refuses every load but the page's own address, and the data and blob
    /// addresses a page makes for itself.
    static func blockEverythingElse() async throws -> WKContentRuleList? {
        // One rule a scheme: a content rule's pattern has no alternation.
        let allowed = [scheme, "data", "blob", "about"].map {
            #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"ignore-previous-rules"}}"#
        }
        let rules = "[" + ([#"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#] + allowed)
            .joined(separator: ",") + "]"
        return try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "lamp-animation-offline", encodedContentRuleList: rules
        )
    }

    private static func pixelBuffer(from image: CGImage, pool: CVPixelBufferPool, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    nonisolated static func jpeg(_ image: CGImage, width: Int, height: Int, quality: Double) throws -> Data {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw RenderError.writer("a still could not be drawn") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: quality])
        else { throw RenderError.writer("a still could not be written") }
        return data
    }

    /// Waits for a load to finish, and refuses to go anywhere else.
    private final class Navigation: NSObject, WKNavigationDelegate {
        private var waiting: CheckedContinuation<Void, Error>?

        @MainActor func load(_ url: URL, in view: WKWebView) async throws {
            try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                view.load(URLRequest(url: url))
            }
        }

        /// Ends a load still being waited for, as given up on.
        func cancel() {
            waiting?.resume(throwing: RenderError.timedOut("to load"))
            waiting = nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            navigationAction.request.url?.scheme == LampAnimationRenderer.scheme ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            waiting?.resume()
            waiting = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            waiting?.resume(throwing: RenderError.script(error.localizedDescription))
            waiting = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            waiting?.resume(throwing: RenderError.script(error.localizedDescription))
            waiting = nil
        }
    }

    /// Serves the page's folder and Lamp's three.js, and nothing else; and
    /// keeps what the page reports going wrong.
    final class SceneFiles: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
        /// The page's folder, held open: its own copy of the handle, so a
        /// request after the render ends reads nothing.
        let folder: Int32
        let three: URL
        /// The files of three.js Lamp ships, by npm's path: the only ones
        /// served from it.
        let threeFiles: Set<String>
        private(set) var pageErrors: [String] = []
        /// Told each path asked for (`LampAnimationRenderer.served`).
        let told: (@Sendable (String) -> Void)?

        init(folder: Int32, three: URL, told: (@Sendable (String) -> Void)? = nil) {
            self.folder = dup(folder)
            self.three = three
            self.told = told
            threeFiles = LampAnimationRuntime.manifest(in: three).map { Set($0.files.keys) } ?? []
        }

        deinit { if folder >= 0 { close(folder) } }

        /// What every page is served under (record 0114): scripts, styles,
        /// pictures, fonts and media only from Lamp's own address (and
        /// inline, since every page and Lamp's import map are), pictures,
        /// fonts and media from `data:` and `blob:` too, connections only to
        /// Lamp's address and the page's own `data:` and `blob:` ones, which
        /// reach no network, and no worker, base address or form; no `eval`
        /// and no WebAssembly, since nothing asks for them. An egress wall,
        /// not an isolation of the page's own script.
        static let contentSecurityPolicy = [
            "default-src 'none'",
            "script-src \(LampAnimationRenderer.scheme): 'unsafe-inline'",
            "style-src \(LampAnimationRenderer.scheme): 'unsafe-inline'",
            "img-src \(LampAnimationRenderer.scheme): data: blob:",
            "font-src \(LampAnimationRenderer.scheme): data: blob:",
            "media-src \(LampAnimationRenderer.scheme): data: blob:",
            // A page's own `data:` and `blob:` addresses are in memory and
            // reach no network; three's GLTFLoader reads embedded buffers
            // and pictures through them (Codex, round 3 on item 6).
            "connect-src \(LampAnimationRenderer.scheme): data: blob:",
            // Else a worker falls back to the scripts' sources, and its
            // own script is served with no policy.
            "worker-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
        ].joined(separator: "; ")

        /// A response's headers: its type and length, and on anything that
        /// can be loaded as a document and run script, a page or an SVG, the
        /// policy (Codex, round 1 on item 6).
        static func headers(type: String, bytes: Int) -> [String: String] {
            var headers = ["Content-Type": type, "Content-Length": "\(bytes)"]
            if type.hasPrefix("text/html") || type.hasPrefix("image/svg+xml") {
                headers["Content-Security-Policy"] = contentSecurityPolicy
            }
            return headers
        }

        /// Why a file was not served.
        struct Refusal: Error {
            var code: URLError.Code
            var why: String
        }

        /// Told, for tests, the bytes of each piece read.
        @TaskLocal static var reading: (@Sendable (Int) -> Void)?

        /// The file at `relative` in the open folder `folder`, a plain file
        /// with one name reached with no step a link
        /// (`LampWorkspaceFiles.openSoleFile`), read through that one
        /// descriptor, and no larger than `largestPageFile`, or `limit`
        /// where that is less: refused by its size before any of it is
        /// read, and while it is read if it grows (Codex, round 6 on item 6).
        nonisolated static func read(
            _ relative: String, in folder: Int32, limit: Int = LampAnimationRenderer.largestPageFile,
            over: String = "over 64 MB"
        ) -> Swift.Result<Data, Refusal> {
            let limit = min(limit, LampAnimationRenderer.largestPageFile)
            guard LampPresentationDeckValidator.isSafeAssetPath(relative) else {
                return .failure(.init(code: .noPermissionsToReadFile, why: "outside the page's folder"))
            }
            let file: Int32
            let status: stat
            do {
                (file, status) = try LampWorkspaceFiles.openSoleFile(relative, in: folder)
            } catch {
                let refusal: Refusal = switch error {
                case .hardLink: .init(code: .noPermissionsToReadFile, why: "a file with a second name, which may be outside the page's folder")
                case .notReachable: .init(code: .fileDoesNotExist, why: "no plain file there in the page's folder; Lamp follows no link")
                case .unreadable, .changed: .init(code: .cannotOpenFile, why: "it could not be read as it was")
                }
                return .failure(refusal)
            }
            defer { close(file) }
            guard status.st_size <= limit else {
                return .failure(.init(code: .dataLengthExceedsMaximum, why: over))
            }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 256 * 1_024)
            while true {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
                if count == 0 { break }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return .failure(.init(code: .cannotOpenFile, why: "it could not be read")) }
                reading?(count)
                data.append(contentsOf: buffer[0..<count])
                guard data.count <= limit else {
                    return .failure(.init(code: .dataLengthExceedsMaximum, why: over))
                }
            }
            return .success(data)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            record(Self.problem(message.body))
        }

        /// What a page reported, as text no longer than a problem is kept:
        /// the page can post to the handler itself, anything at all, so it
        /// is looked at before it is formatted (Codex, round 1 on item 6).
        static func problem(_ body: Any) -> String {
            guard let text = body as? String else { return "The page reported a problem that isn't text." }
            return String(text.prefix(500))
        }

        /// The first few problems, shortened: enough to say what went wrong,
        /// and never a store a page could fill.
        private func record(_ problem: String) {
            guard pageErrors.count < 10 else { return }
            pageErrors.append(String(problem.prefix(500)))
        }

        /// Refuses `task`, and counts it against the page: a file the scene
        /// asked for and did not get, by whatever route (a texture loaded
        /// off the page included), leaves the scene not as meant.
        private func refuse(_ task: any WKURLSchemeTask, _ path: String, _ code: URLError.Code, _ why: String) {
            record("Could not load \(path): \(why)")
            task.didFailWithError(URLError(code))
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
            let path = url.path
            told?(path)
            let file: URL
            if path == LampAnimationRenderer.threePath {
                // A page written before the addons came: the same three, by
                // the module build's own address.
                let line = "export * from \"\(LampAnimationRenderer.importMap["three"]!)\";\n"
                return respond(task, url, Data(line.utf8), "text/javascript; charset=utf-8")
            } else if path.hasPrefix(LampAnimationRenderer.threeFolderPath) {
                let relative = String(path.dropFirst(LampAnimationRenderer.threeFolderPath.count))
                // Only what Lamp ships, by its exact path: an addon left out
                // fails by name.
                guard threeFiles.contains(relative) else {
                    return refuse(task, path, .fileDoesNotExist, "not one of the three.js files Lamp has (see the deck format's list of addons)")
                }
                file = three.appendingPathComponent(relative)
            } else {
                // Only within the page's folder as held, however the path is
                // spelled, and through no link (record 0114).
                let relative = String(path.drop { $0 == "/" })
                switch Self.read(relative, in: folder) {
                case .success(var data):
                    let type = Self.mimeType((relative as NSString).pathExtension)
                    if type.hasPrefix("text/html") {
                        // `import * as THREE from "three"` finds Lamp's copy,
                        // and `three/addons/...` its addons.
                        data = Data(Self.withImportMap(String(decoding: data, as: UTF8.self), Self.importMapTag).utf8)
                    }
                    return respond(task, url, data, type)
                case .failure(let refusal):
                    return refuse(task, path, refusal.code, refusal.why)
                }
            }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= LampAnimationRenderer.largestPageFile else {
                return refuse(task, path, .dataLengthExceedsMaximum, "over 64 MB")
            }
            guard let data = try? Data(contentsOf: file) else {
                return refuse(task, path, .fileDoesNotExist, "missing from Lamp's three.js; reinstall Lamp")
            }
            respond(task, url, data, Self.mimeType(file.pathExtension))
        }

        private func respond(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, _ type: String) {
            task.didReceive(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: Self.headers(type: type, bytes: data.count)
            )!)
            task.didReceive(data)
            task.didFinish()
        }

        static let importMapTag: String = {
            let json = (try? JSONSerialization.data(
                withJSONObject: ["imports": LampAnimationRenderer.importMap], options: [.sortedKeys, .withoutEscapingSlashes]
            )).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "<script type=\"importmap\">\(json)</script>"
        }()

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

        /// `html` with `map` first in it: straight after its doctype where it
        /// opens with one, which keeps the page out of quirks mode, else at
        /// the very start. Never searched for a tag, which could be inside a
        /// comment or a string; the parser puts it in the head either way.
        static func withImportMap(_ html: String, _ map: String) -> String {
            // Past a byte-order mark, whitespace and comments, which may come
            // before a doctype without costing the page standards mode.
            var rest = html[...]
            while true {
                rest = rest.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
                guard rest.hasPrefix("<!--"), let end = rest.range(of: "-->") else { break }
                rest = rest[end.upperBound...]
            }
            guard rest.lowercased().hasPrefix("<!doctype"), let close = rest.firstIndex(of: ">") else {
                return map + html
            }
            let after = html.index(after: close)
            return String(html[..<after]) + map + String(html[after...])
        }

        static func mimeType(_ fileExtension: String) -> String {
            switch fileExtension.lowercased() {
            case "html", "htm": "text/html; charset=utf-8"
            case "js", "mjs": "text/javascript"
            case "json": "application/json"
            case "css": "text/css"
            case "png": "image/png"
            case "jpg", "jpeg": "image/jpeg"
            case "webp": "image/webp"
            case "svg": "image/svg+xml"
            case "glb": "model/gltf-binary"
            case "woff2": "font/woff2"
            case "woff": "font/woff"
            case "ttf": "font/ttf"
            case "otf": "font/otf"
            case "gif": "image/gif"
            case "gltf": "model/gltf+json"
            default: "application/octet-stream"
            }
        }
    }
}

/// A continuation resumed by whichever of two tasks finishes first.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<Value, Error>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
}

/// Holds the `ResumeOnce` a cancellation handler must reach, which exists
/// only once the continuation does.
private final class ResumeOnceBox<Value: Sendable>: @unchecked Sendable {
    private var once: ResumeOnce<Value>?
    private var early: Result<Value, Error>?
    private let lock = NSLock()

    func set(_ once: ResumeOnce<Value>) {
        lock.lock()
        self.once = once
        let pending = early
        lock.unlock()
        if let pending { once.finish(pending) }
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        let target = once
        if target == nil { early = result }
        lock.unlock()
        target?.finish(result)
    }
}

/// Lamp's copy of three.js and the addons it ships, for the animation
/// renderer (`decisions/0027`): at npm's paths under `AnimationRuntime/three`
/// in the app's resources, beside the helper, or in the package's bundle,
/// with a manifest of every file and its SHA-256.
public enum LampAnimationRuntime {
    public struct Manifest: Decodable, Sendable {
        public var version: String
        public var files: [String: String]
    }

    public static var threeFolderURL: URL? {
        #if SWIFT_PACKAGE
        let resources = Bundle.module.resourceURL
        #else
        let resources = Bundle.main.resourceURL
        #endif
        return threeFolderURL(resourceURL: resources, executableURL: Bundle.main.executableURL)
    }

    /// As the skill catalog is found: the app's resources, an embedded
    /// helper's app, or a helper standing alone with it beside. Never the
    /// working folder.
    static func threeFolderURL(resourceURL: URL?, executableURL: URL?) -> URL? {
        var candidates = resourceURL.map { [$0.appendingPathComponent("AnimationRuntime/three")] } ?? []
        if let executableDirectory = executableURL?.deletingLastPathComponent() {
            candidates += [
                executableDirectory.deletingLastPathComponent().appendingPathComponent("Resources/AnimationRuntime/three"),
                executableDirectory.appendingPathComponent("AnimationRuntime/three"),
            ]
        }
        return candidates.first { manifest(in: $0) != nil }
    }

    public static func manifest(in folder: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("MANIFEST.json")) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }
}
