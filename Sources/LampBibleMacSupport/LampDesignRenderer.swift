import AppKit
import CryptoKit
import Foundation
import LampCore
import WebKit

/// Draws a design page, an HTML page made from a Lamp kit, as a slide's
/// background, and reads where the page leaves room for Lamp's own words
/// (the slide design layer plan's item 6). The words stay native blocks:
/// the page draws only what lies behind them, and says where each frame
/// of words goes with `data-lamp-frame`.
///
/// A session keeps one web view, without a window, its rules and its
/// scripts, so a second drawing costs only the page. Each drawing is a new
/// document at an address of its own, so nothing of the last page, its
/// files included, is reused.
///
/// What the page is given is pinned, so the same inputs draw the same
/// picture: the theme as CSS tokens and `window.lampSettings`, written after
/// the doctype where they are served and so fingerprinted with the page;
/// light appearance; no CSS animation or transition; a seeded
/// `Math.random`; and a clock that stands still. The page is ready once it
/// has loaded, its fonts are ready, its images are decoded and its
/// `lamp.ready` has settled, in that order; then `lamp.render(0)` is called
/// where the page defines it, so a page made for `render_animation` draws
/// here unchanged. Nothing is polled, and nothing waits on a frame being
/// painted.
///
/// The frames are read by a script of Lamp's in a content world of its own,
/// so nothing the page defines can change what is read.
@MainActor
public final class LampDesignRenderer {
    /// The reader's version, in the fingerprint: a change to what is read
    /// or how changes every fingerprint.
    nonisolated public static let readerVersion = 1
    /// What a setting's value, or a schema's default, may be.
    public enum Value: Codable, Equatable, Sendable {
        case bool(Bool)
        case number(Double)
        case text(String)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else {
                self = .text(try container.decode(String.self))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .bool(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .text(let value): try container.encode(value)
            }
        }
    }

    /// A slide's size in pixels, which is also the page's in CSS pixels.
    public struct Size: Codable, Equatable, Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        public static let widescreen = Size(width: 1_920, height: 1_080)
        public static let standard = Size(width: 1_440, height: 1_080)
    }

    /// A rect as fractions of the slide from its top left, to four places.
    public struct Rect: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// One frame of words the page left room for.
    public struct Frame: Codable, Equatable, Sendable {
        public var name: String
        /// As the page gives them, for the composition's frame.
        public var align: String?
        public var anchor: String?
        public var size: Double?
        /// The kinds of block the page means the frame for, as it lists them.
        public var takes: [String]?
        /// Where the words go: the element's content box.
        public var content: Rect
        /// What the page drew for them to stand on: its border box.
        public var surface: Rect
    }

    /// One control the page offers, from its settings schema.
    public struct Setting: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable {
            case toggle, count, amount, choice, picture
        }

        public var name: String
        public var kind: Kind
        public var label: String?
        public var defaultValue: Value?
        public var min: Double?
        public var max: Double?
        public var step: Double?
        public var choices: [String]?
    }

    /// The theme as the page reads it: CSS custom properties on `:root`.
    public struct Tokens: Equatable, Sendable {
        public var ground: String
        public var ink: String
        public var accent: String
        public var highlights: [String: String]
        /// CSS `font-family` values.
        public var faceBody: String
        public var faceHeading: String
        /// One design unit, a 900th of the slide's height, in CSS pixels.
        public var unit: Double
        /// What could not be taken from the theme as it is.
        public var notes: [String] = []

        /// `theme`'s tokens on a slide `height` pixels high. A colour Lamp
        /// can't read takes Lamp's dark theme's; a highlight it can't read,
        /// or named other than by letters, digits and dashes, is left out.
        public init(theme: LampPresentationTheme, height: Int) {
            var notes: [String] = []
            func hex(_ value: String, _ fallback: String, _ name: String) -> String {
                if let color = Self.hex(value) { return color }
                notes.append("The theme's \(name) colour isn't #RRGGBB; the page is given \(fallback).")
                return fallback
            }
            ground = hex(theme.backgroundColor, LampPresentationTheme.lampDark.backgroundColor, "ground")
            ink = hex(theme.foregroundColor, LampPresentationTheme.lampDark.foregroundColor, "ink")
            accent = hex(theme.accentColor, LampPresentationTheme.lampDark.accentColor, "accent")
            var highlights: [String: String] = [:]
            for (name, value) in theme.highlights ?? [:] {
                guard name.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,39}$"#, options: .regularExpression) != nil,
                      let color = Self.hex(value)
                else {
                    notes.append("The highlight ‘\(name.prefix(40))’ isn't given to the page: its name or colour can't be read.")
                    continue
                }
                highlights[name.lowercased()] = color
            }
            self.highlights = highlights
            let body = Self.face(theme.typeface)
            let heading = Self.face(theme.headingTypeface?.trimmingCharacters(in: .whitespaces).isEmpty == false
                ? theme.headingTypeface : theme.typeface)
            faceBody = body
            faceHeading = heading
            unit = Double(height) / 900
            self.notes = notes
        }

        /// The properties written onto the page, by name.
        public var properties: [String: String] {
            var properties = [
                "--lamp-ground": ground,
                "--lamp-ink": ink,
                "--lamp-accent": accent,
                "--lamp-face-body": faceBody,
                "--lamp-face-heading": faceHeading,
                "--lamp-unit": String(format: "%.4fpx", unit),
            ]
            for (name, color) in highlights { properties["--lamp-highlight-\(name)"] = color }
            return properties
        }

        var css: String {
            ":root{" + properties.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value);" }.joined() + "}"
        }

        static func hex(_ value: String) -> String? {
            guard let color = LampPresentationColor(hex: value) else { return nil }
            return String(
                format: "#%02X%02X%02X",
                Int((color.red * 255).rounded()), Int((color.green * 255).rounded()), Int((color.blue * 255).rounded())
            )
        }

        /// A deck's typeface as CSS: Lamp's system styles by the system's
        /// own names, and a family by its name, quoted, falling back to the
        /// system's face as the native canvas does.
        static func face(_ typeface: String?) -> String {
            switch typeface?.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "system-sans": return "system-ui"
            case "system-serif": return "ui-serif"
            case "system-rounded", nil, "": return "ui-rounded"
            case .some(let family):
                return "\"\(quoted(family))\", system-ui"
            }
        }

        /// `family` with only what a family name is made of, so it can't
        /// close the string, the rule or the style.
        static func quoted(_ family: String) -> String {
            String(String.UnicodeScalarView(family.unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0) || " -_.'".unicodeScalars.contains($0)
            }).prefix(80))
        }

        /// The family a typeface names, where it names one rather than a
        /// system style.
        static func family(_ typeface: String?) -> String? {
            let face = face(typeface)
            guard face.hasPrefix("\"") else { return nil }
            return String(face.dropFirst().prefix { $0 != "\"" })
        }
    }

    /// One drawing of a page.
    public struct Drawn {
        /// The page as drawn, `size` in pixels, in sRGB.
        public var still: CGImage
        public var size: Size
        public var frames: [Frame]
        /// The page's controls, from its settings schema; empty for none.
        public var settings: [Setting]
        /// SHA-256 of what drew it (`fingerprint(size:tokens:settings:files:)`).
        public var fingerprint: String
        /// Each file served, by its path on the page, and its SHA-256.
        public var served: [String: String]
        /// What the page should be told: a typeface this Mac lacks, a token
        /// or schema entry left out.
        public var notes: [String]
        /// How long each stage took, in seconds, in order.
        public var stages: [(stage: String, seconds: Double)]
    }

    public struct Options: Sendable {
        /// How long the page has to load and become ready, each step.
        /// `.infinity`, for a test, waits however long the machine takes.
        public var readyTimeout: Double
        /// How long `lamp.render(0)` and the snapshot may take.
        public var frameTimeout: Double

        public init(
            readyTimeout: Double = LampAnimationRenderer.readyTimeout,
            frameTimeout: Double = LampAnimationRenderer.frameTimeout
        ) {
            self.readyTimeout = readyTimeout
            self.frameTimeout = frameTimeout
        }
    }

    public enum RenderError: LocalizedError, Equatable {
        case notAPage(String)
        case badSize(Int, Int)
        case script(String)
        case timedOut(String)
        case busy
        case offlineRulesUnavailable
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .notAPage(let path): "No HTML page at \(path)."
            case .badSize(let width, let height):
                "Width and height run from 128 to 3840 pixels, and even; asked for \(width) × \(height)."
            case .script(let message): "The page's script failed: \(message)"
            case .timedOut(let step): "The page took too long \(step)."
            case .busy: "A design is already being drawn; wait for it to finish."
            case .offlineRulesUnavailable:
                "Lamp could not set up the rules that keep the page offline, so it was not drawn."
            case .unreadable(let what): "Lamp could not read the page's \(what)."
            }
        }
    }

    // MARK: - The session

    let three: URL
    let options: Options
    private var view: WKWebView?
    private var files: DesignFiles?
    private var navigation: DesignNavigation?
    private var busy = false
    /// Each drawing's address is its own: `d1`, `d2`, ….
    private var drawings = 0
    nonisolated static let readerWorld = "lamp-design-reader"

    /// A session drawing with `three`, Lamp's copy of three.js
    /// (`LampAnimationRuntime.threeFolderURL`), for a page that imports it.
    public init(three: URL, options: Options = Options()) {
        self.three = three
        self.options = options
    }

    /// Ends the session: the page is unloaded and the web view let go.
    public func close() {
        view?.stopLoading()
        navigation?.cancel()
        view?.navigationDelegate = nil
        view?.configuration.userContentController.removeAllUserScripts()
        view?.configuration.userContentController.removeAllScriptMessageHandlers()
        view = nil
        files = nil
        navigation = nil
    }

    /// Draws `page` at `size` in `theme` with `settings`, and reads its
    /// frames and settings schema. Only the page's own folder, and Lamp's
    /// three.js, are served to it.
    public func render(
        page: URL,
        size: Size = .widescreen,
        theme: LampPresentationTheme,
        settings: [String: Value] = [:]
    ) async throws -> Drawn {
        guard ["html", "htm"].contains(page.pathExtension.lowercased()),
              FileManager.default.fileExists(atPath: page.path)
        else { throw RenderError.notAPage(page.lastPathComponent) }
        guard (128...3_840).contains(size.width), (128...3_840).contains(size.height),
              size.width % 2 == 0, size.height % 2 == 0
        else { throw RenderError.badSize(size.width, size.height) }
        guard !busy else { throw RenderError.busy }
        busy = true
        defer { busy = false }

        var stages: [(stage: String, seconds: Double)] = []
        var clock = ContinuousClock.now
        func stage(_ name: String) {
            let now = ContinuousClock.now
            let elapsed = clock.duration(to: now)
            stages.append((name, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18))
            clock = now
        }

        if view == nil {
            try await setUp()
            stage("setup")
        }
        guard let view, let files, let navigation else { throw RenderError.offlineRulesUnavailable }
        if view.frame.size != CGSize(width: size.width, height: size.height) {
            view.setFrameSize(CGSize(width: size.width, height: size.height))
        }

        var tokens = Tokens(theme: theme, height: size.height)
        var notes = tokens.notes
        tokens.notes = []
        for typeface in Set([theme.typeface, theme.headingTypeface].compactMap { Tokens.family($0) })
        where !Self.isInstalled(typeface) {
            notes.append("The typeface ‘\(typeface)’ isn't on this Mac; the page draws the system's in its place.")
        }
        drawings += 1
        let host = "d\(drawings)"
        files.begin(
            host: host, folder: page.deletingLastPathComponent(),
            head: Self.head(tokens: tokens, settings: settings)
        )
        defer { files.end() }
        let readyWait = LampAnimationRenderer.ceiling(options.readyTimeout, usual: LampAnimationRenderer.readyTimeout)
        let frameWait = LampAnimationRenderer.ceiling(options.frameTimeout, usual: LampAnimationRenderer.frameTimeout)
        func step<Answer: Sendable>(_ name: String, _ ceiling: Double?, _ work: @escaping @MainActor () async throws -> Answer) async throws -> Answer {
            do {
                return try await LampAnimationRenderer.within(ceiling, name, work)
            } catch LampAnimationRenderer.RenderError.timedOut(let step) {
                throw RenderError.timedOut(step)
            } catch LampAnimationRenderer.RenderError.script(let message) {
                throw RenderError.script(message)
            }
        }
        func checked() throws {
            if let error = files.pageErrors.first { throw RenderError.script(error) }
        }

        let relative = page.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? page.lastPathComponent
        try await step("to load", readyWait) {
            try await navigation.load(URL(string: "\(LampAnimationRenderer.scheme)://\(host)/\(relative)")!, in: view)
        }
        try checked()
        stage("load")
        // Each in its turn, in the page's own world, where `lamp` is.
        _ = try await step("for its fonts", readyWait) {
            try await Self.run(view, """
            if (document.readyState !== "complete") await new Promise(done => addEventListener("load", done, { once: true }));
            await document.fonts.ready;
            return true;
            """, in: .page, files: files)
        }
        try checked()
        stage("fonts")
        _ = try await step("to decode its images", readyWait) {
            try await Self.run(view, """
            await Promise.all(Array.from(document.images, image => image.decode().catch(() => null)));
            return true;
            """, in: .page, files: files)
        }
        try checked()
        stage("images")
        _ = try await step("for window.lamp.ready", readyWait) {
            try await Self.run(view, "await (window.lamp?.ready ?? null); return true;", in: .page, files: files)
        }
        try checked()
        stage("ready")
        _ = try await step("to draw", frameWait) {
            try await Self.run(view, """
            if (typeof window.lamp?.render === "function") await window.lamp.render(0);
            return true;
            """, in: .page, files: files)
        }
        try checked()
        stage("draw")

        let read = try await step("to be read", frameWait) {
            try await Self.run(view, Self.reader, in: .world(name: Self.readerWorld), files: files) as? String
        }
        guard let read, let report = try? JSONDecoder().decode(Report.self, from: Data(read.utf8)) else {
            throw RenderError.unreadable("frames")
        }
        let frames = report.frames.map(\.frame)
        var settingsSchema: [Setting] = []
        if let schema = report.schema {
            let parsed = Self.settings(fromSchema: schema)
            settingsSchema = parsed.settings
            notes += parsed.notes
        }
        stage("read")

        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let picture = try await step("to show its frame", frameWait) {
            try await view.takeSnapshot(configuration: configuration)
        }
        try checked()
        stage("snapshot")
        guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let still = Self.sRGB(image, size: size)
        else { throw RenderError.unreadable("picture") }
        stage("still")

        let served = files.served
        let fingerprint = Self.fingerprint(size: size, tokens: tokens.properties, settings: settings, files: served)
        stage("fingerprint")
        return Drawn(
            still: still, size: size, frames: frames, settings: settingsSchema, fingerprint: fingerprint,
            served: served, notes: notes, stages: stages
        )
    }

    /// The web view, its scripts and its rules, made once a session.
    private func setUp() async throws {
        let files = DesignFiles(three: three)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(files, forURLScheme: LampAnimationRenderer.scheme)
        // Nothing plays without a gesture, and nothing here makes one.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let content = configuration.userContentController
        content.add(files, name: "lampError")
        content.addUserScript(WKUserScript(source: Self.pinned, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // Without its rules the page could reach the network.
        guard let rules = try? await LampAnimationRenderer.blockEverythingElse() else {
            throw RenderError.offlineRulesUnavailable
        }
        content.add(rules)
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1_920, height: 1_080), configuration: configuration)
        view.appearance = NSAppearance(named: .aqua)
        let navigation = DesignNavigation()
        view.navigationDelegate = navigation
        self.view = view
        self.files = files
        self.navigation = navigation
    }

    /// `body` run in `view`, failing with the page's own error where it
    /// threw one.
    private static func run(_ view: WKWebView, _ body: String, in world: WKContentWorld, files: DesignFiles) async throws -> Any? {
        do {
            return try await view.callAsyncJavaScript(body, arguments: [:], contentWorld: world)
        } catch {
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            throw RenderError.script(String((message ?? files.pageErrors.first ?? error.localizedDescription).prefix(500)))
        }
    }

    static func isInstalled(_ family: String) -> Bool {
        NSFontManager.shared.availableFontFamilies.contains { $0.caseInsensitiveCompare(family) == .orderedSame }
            || NSFont(name: family, size: 12) != nil
    }

    /// `image` drawn at `size` into sRGB: the snapshot comes at the
    /// screen's scale, in the display's colours.
    static func sRGB(_ image: CGImage, size: Size) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }

    // MARK: - What the page is given

    /// What is written after the doctype of the page served: the tokens,
    /// the settings, no animation, and Lamp's import map.
    static func head(tokens: Tokens, settings: [String: Value]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = (try? encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        // Never `</script>` or a line break JavaScript ends a line at.
        let safe = json.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "<style id=\"lamp-tokens\">\(tokens.css)</style>"
            + "<style id=\"lamp-still\">*,*::before,*::after{animation:none!important;transition:none!important}</style>"
            + "<script id=\"lamp-settings\">window.lampSettings=Object.freeze(\(safe));</script>"
            + LampAnimationRenderer.SceneFiles.importMapTag
    }

    /// Run before the page's own scripts, in its world: one random sequence
    /// and one moment for every drawing, and no peer connections, which
    /// open sockets past the rules; errors reported rather than lost.
    static let pinned = """
    (() => {
      let seed = 0x6c616d70;
      Math.random = function () {
        seed = (seed + 0x6D2B79F5) | 0;
        let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
        t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
      };
      const moment = 1767225600000;
      const RealDate = Date;
      function LampDate(...given) {
        if (!new.target) return new RealDate(moment).toString();
        return given.length ? new RealDate(...given) : new RealDate(moment);
      }
      LampDate.prototype = RealDate.prototype;
      LampDate.now = () => moment;
      LampDate.parse = RealDate.parse;
      LampDate.UTC = RealDate.UTC;
      window.Date = LampDate;
      try { Object.defineProperty(performance, "now", { value: () => 0 }); } catch {}
      for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel",
                          "RTCSessionDescription", "RTCIceCandidate", "WebTransport"]) {
        try { Object.defineProperty(window, name, { value: undefined, writable: false, configurable: false }); } catch {}
      }
      addEventListener("error", e => webkit.messageHandlers.lampError.postMessage(String(e.message)));
      addEventListener("unhandledrejection", e => webkit.messageHandlers.lampError.postMessage(String(e.reason)));
      addEventListener("error", e => {
        const target = e.target;
        const source = target && target !== window && (target.currentSrc || target.src || target.href);
        if (source) webkit.messageHandlers.lampError.postMessage("Could not load " + source);
      }, true);
    })();
    """

    // MARK: - What is read from the page

    /// Lamp's reader: each `data-lamp-frame` element's content box and
    /// border box, as fractions of the slide to four places, with what it
    /// says of its words; and the settings schema's text, parsed in Swift.
    static let reader = """
    const W = innerWidth, H = innerHeight;
    const four = value => Math.round(value * 10000) / 10000;
    const rect = (left, top, right, bottom) =>
      ({ x: four(left / W), y: four(top / H), width: four((right - left) / W), height: four((bottom - top) / H) });
    const frames = [];
    for (const element of document.querySelectorAll("[data-lamp-frame]")) {
      const box = element.getBoundingClientRect();
      const style = getComputedStyle(element);
      const px = name => parseFloat(style.getPropertyValue(name)) || 0;
      const said = name => element.getAttribute("data-lamp-frame" + name);
      frames.push({
        name: said(""), align: said("-align"), anchor: said("-anchor"), size: said("-size"), takes: said("-takes"),
        surface: rect(box.left, box.top, box.right, box.bottom),
        content: rect(
          box.left + px("border-left-width") + px("padding-left"),
          box.top + px("border-top-width") + px("padding-top"),
          box.right - px("border-right-width") - px("padding-right"),
          box.bottom - px("border-bottom-width") - px("padding-bottom"))
      });
    }
    const schema = document.querySelector('script[type="application/lamp-settings+json"]');
    return JSON.stringify({ frames, schema: schema ? schema.textContent : null });
    """

    /// What the reader returns.
    struct Report: Decodable {
        struct Read: Decodable {
            var name: String?
            var align: String?
            var anchor: String?
            var size: String?
            var takes: String?
            var content: Rect
            var surface: Rect

            var frame: Frame {
                Frame(
                    name: name ?? "", align: align, anchor: anchor, size: size.flatMap(Double.init),
                    takes: takes.map { $0.split { $0 == " " || $0 == "," }.map(String.init) },
                    content: content, surface: surface
                )
            }
        }

        var frames: [Read]
        var schema: String?
    }

    /// The controls a settings schema offers: a list of them, or an object
    /// holding one as `settings`. An entry Lamp can't read is left out and
    /// noted.
    static func settings(fromSchema text: String) -> (settings: [Setting], notes: [String]) {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else {
            return ([], ["The page's settings schema isn't JSON; it offers no settings."])
        }
        let entries = (parsed as? [Any]) ?? ((parsed as? [String: Any])?["settings"] as? [Any])
        guard let entries else { return ([], ["The page's settings schema isn't a list of settings."]) }
        var settings: [Setting] = []
        var notes: [String] = []
        for (index, entry) in entries.enumerated() {
            guard let object = entry as? [String: Any],
                  let name = object["name"] as? String, !name.isEmpty,
                  let kind = (object["kind"] as? String).flatMap(Setting.Kind.init(rawValue:))
            else {
                notes.append("Setting \(index + 1) needs a name and a kind (toggle, count, amount, choice or picture).")
                continue
            }
            func number(_ key: String) -> Double? {
                guard let value = object[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
                return value.doubleValue
            }
            var defaultValue: Value?
            switch object["default"] {
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): defaultValue = .bool(value.boolValue)
            case let value as NSNumber: defaultValue = .number(value.doubleValue)
            case let value as String: defaultValue = .text(value)
            default: defaultValue = nil
            }
            settings.append(Setting(
                name: name, kind: kind, label: object["label"] as? String, defaultValue: defaultValue,
                min: number("min"), max: number("max"), step: number("step"),
                choices: (object["choices"] as? [Any])?.compactMap { $0 as? String }
            ))
        }
        return (settings, notes)
    }

    // MARK: - Fingerprint

    /// SHA-256, in hex, of canonical JSON of what drew a design: the
    /// reader's version, the size, the tokens, the settings applied, and
    /// each file served with its hash. Not Lamp's version, WebKit's, the
    /// screen's scale or the picture made, so two Macs agree on a deck
    /// neither needs to draw again.
    nonisolated public static func fingerprint(
        reader: Int = readerVersion, size: Size, tokens: [String: String], settings: [String: Value],
        files: [String: String]
    ) -> String {
        struct Canonical: Encodable {
            var reader: Int
            var width: Int
            var height: Int
            var tokens: [String: String]
            var settings: [String: Value]
            var files: [String: String]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(Canonical(
            reader: reader, width: size.width, height: size.height, tokens: tokens, settings: settings, files: files
        ))) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Waits for one load, and refuses to go anywhere but Lamp's own address.
@MainActor
private final class DesignNavigation: NSObject, WKNavigationDelegate {
    private var waiting: CheckedContinuation<Void, Error>?
    private var expected: WKNavigation?

    func load(_ url: URL, in view: WKWebView) async throws {
        cancel()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            waiting = continuation
            expected = view.load(URLRequest(url: url))
        }
    }

    func cancel() {
        waiting?.resume(throwing: LampDesignRenderer.RenderError.timedOut("to load"))
        waiting = nil
        expected = nil
    }

    private func finish(_ navigation: WKNavigation?, _ error: Error?) {
        guard let navigation, navigation === expected else { return }
        if let error { waiting?.resume(throwing: LampDesignRenderer.RenderError.script(error.localizedDescription)) } else {
            waiting?.resume()
        }
        waiting = nil
        expected = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.scheme == LampAnimationRenderer.scheme ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(navigation, nil) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(navigation, error)
    }
}

/// Serves one drawing's page, the files in its folder, and Lamp's three.js,
/// at that drawing's address alone; and keeps the hash of each file served,
/// and what the page reports going wrong.
@MainActor
final class DesignFiles: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
    let three: URL
    /// Lamp's three.js files by npm's path, and the hash its manifest gives.
    let threeFiles: [String: String]
    private var host: String?
    private var folder: URL?
    private var head = ""
    private(set) var served: [String: String] = [:]
    private(set) var pageErrors: [String] = []

    init(three: URL) {
        self.three = three
        threeFiles = LampAnimationRuntime.manifest(in: three)?.files ?? [:]
    }

    func begin(host: String, folder: URL, head: String) {
        self.host = host
        self.folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        self.head = head
        served = [:]
        pageErrors = []
    }

    /// Nothing more is served for the drawing that ended.
    func end() {
        host = nil
        folder = nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard host != nil else { return }
        record(String(describing: message.body))
    }

    private func record(_ problem: String) {
        guard pageErrors.count < 10 else { return }
        pageErrors.append(String(problem.prefix(500)))
    }

    private func refuse(_ task: any WKURLSchemeTask, _ path: String, _ code: URLError.Code, _ why: String) {
        record("Could not load \(path): \(why)")
        task.didFailWithError(URLError(code))
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let host, let folder, url.host == host else {
            // A file asked for by a drawing that has ended.
            return task.didFailWithError(URLError(.cancelled))
        }
        let path = url.path
        if path == LampAnimationRenderer.threePath {
            let line = "export * from \"\(LampAnimationRenderer.importMap["three"]!)\";\n"
            served[path] = SHA256.hash(data: Data(line.utf8)).map { String(format: "%02x", $0) }.joined()
            return respond(task, url, Data(line.utf8), "text/javascript; charset=utf-8")
        }
        if path.hasPrefix(LampAnimationRenderer.threeFolderPath) {
            let relative = String(path.dropFirst(LampAnimationRenderer.threeFolderPath.count))
            guard let hash = threeFiles[relative], let data = try? Data(contentsOf: three.appendingPathComponent(relative)) else {
                return refuse(task, path, .fileDoesNotExist, "not one of the three.js files Lamp has")
            }
            served[path] = hash
            return respond(task, url, data, LampAnimationRenderer.SceneFiles.mimeType(url.pathExtension))
        }
        let relative = String(path.drop { $0 == "/" })
        let file = folder.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard LampPresentationDeckValidator.isSafeAssetPath(relative), file.path.hasPrefix(folder.path + "/") else {
            return refuse(task, path, .noPermissionsToReadFile, "outside the page's folder")
        }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= LampAnimationRenderer.largestPageFile else {
            return refuse(task, path, .dataLengthExceedsMaximum, "over 64 MB")
        }
        guard var data = try? Data(contentsOf: file) else {
            return refuse(task, path, .fileDoesNotExist, "no such file in the page's folder")
        }
        served[path] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let type = LampAnimationRenderer.SceneFiles.mimeType(file.pathExtension)
        if type.hasPrefix("text/html") {
            data = Data(LampAnimationRenderer.SceneFiles.withImportMap(String(decoding: data, as: UTF8.self), head).utf8)
        }
        respond(task, url, data, type)
    }

    private func respond(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, _ type: String) {
        task.didReceive(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-store"]
        )!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
