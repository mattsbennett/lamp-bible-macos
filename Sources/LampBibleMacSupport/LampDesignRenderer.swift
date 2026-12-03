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
/// A session keeps the content rules, compiled once, and what it reads of
/// Lamp's own files. Each drawing has a web view, without a window, and a
/// server of its own, torn down however the drawing ends, so nothing of one
/// page, its address, history, timers or errors, reaches the next.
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
/// so nothing the page defines can change what is read: after any CSS
/// motion the page kept is cancelled, and again after the snapshot, so a
/// page still moving is refused rather than drawn out of step with its
/// frames. A frame may be moved, but not turned, flipped or resized.
@MainActor
public final class LampDesignRenderer {
    /// The reader's version, in the fingerprint: a change to what is read
    /// or how changes every fingerprint. 5 reads a frame's scale, ink and
    /// rule (record 0120).
    nonisolated public static let readerVersion = 5
    /// Where Lamp's design kit is served from on a design's page: its
    /// stylesheet, its script and its templates (item 7 of the slide design
    /// layer plan). Design pages only; an animation's page isn't served it.
    nonisolated public static let kitPath = "/lamp/kit/"
    /// Where a design's page names a kit page: `lamp/kit/templates/<name>.html`.
    nonisolated public static let kitPagePrefix = "lamp/kit/templates/"
    nonisolated static let kitPagesFolder = "templates/"

    /// Whether `page` names one of the kit's own pages, drawn from the kit
    /// alone: `lamp/kit/templates/<name>.html`, one name, no other step.
    nonisolated public static func isKitPage(_ page: String) -> Bool {
        guard page.hasPrefix(kitPagePrefix) else { return false }
        let name = page.dropFirst(kitPagePrefix.count)
        return name.hasSuffix(".html") && !name.contains("/") && !name.hasPrefix(".") && name.count > ".html".count
    }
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
        /// A title's size over the frame's prose, from 1 to 3.5: the
        /// composition frame's `type.scale`.
        public var scale: Double?
        /// The words' colour, by a theme colour's name: `foreground`,
        /// `accent` or one of the theme's highlights, never a hex.
        public var ink: String?
        /// A bar beside the words: an edge and a weight.
        public var rule: LampPresentationFrameRule?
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

        /// As a schema writes it: `default`.
        private enum CodingKeys: String, CodingKey {
            case name, kind, label, defaultValue = "default", min, max, step, choices
        }

        /// `given` as the kit's `template` reads it, so what Studio shows is
        /// what the page drew (kit.js, `settled`): the default where it was
        /// not given or can't be used; a toggle a true or false; a count a
        /// number or numeral, within its range and rounded as JavaScript
        /// rounds, half up; an amount the same, unrounded; a choice one
        /// offered; a picture any text but none (Codex, on item 10's fifth
        /// commit).
        public func applied(_ given: Value?) -> Value? {
            func number() -> Double? {
                let value: Double? = switch given {
                case .number(let number)?: number
                case .text(let text)?: Self.javaScriptNumber(text)
                default: nil
                }
                guard let value, value.isFinite else { return nil }
                return Swift.max(min ?? -.infinity, Swift.min(max ?? .infinity, value))
            }
            switch kind {
            case .toggle:
                if case .bool? = given { return given }
            case .count:
                // Half up, as `Math.round`: by the fraction, since adding a
                // half first rounds 0.49999999999999994 up to 1.
                if let number = number() {
                    let whole = number.rounded(.down)
                    return .number(number - whole >= 0.5 ? whole + 1 : whole)
                }
            case .amount:
                if let number = number() { return .number(number) }
            case .choice:
                if case .text(let text)? = given, choices?.contains(text) == true { return given }
            case .picture:
                if case .text(let text)? = given, !text.isEmpty { return given }
            }
            return defaultValue
        }

        /// `text` as JavaScript's `Number` reads it, or nil for none: a
        /// decimal, signed or not, with or without a fraction or exponent,
        /// or `Infinity`; or an unsigned `0x`, `0o` or `0b` integer; with
        /// space around it; but nil for blank text, which `Number` makes 0,
        /// as the kit's `numeric` does (Codex, round 3 on item 10's fifth
        /// commit).
        /// What JavaScript's `trim` takes away: its white space and line
        /// ends, and nothing else Foundation's sets hold, such as U+200B or
        /// U+0085.
        private static let javaScriptSpace = CharacterSet(charactersIn: "\t\n\u{0B}\u{0C}\r \u{A0}\u{1680}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
            .union(CharacterSet(charactersIn: "\u{2000}"..."\u{200A}"))

        static func javaScriptNumber(_ text: String) -> Double? {
            let trimmed = text.trimmingCharacters(in: javaScriptSpace)
            guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
            let lowered = trimmed.lowercased()
            for (prefix, radix, digits) in [("0x", 16, "0123456789abcdef"), ("0o", 8, "01234567"), ("0b", 2, "01")]
            where lowered.hasPrefix(prefix) {
                let rest = lowered.dropFirst(2)
                guard !rest.isEmpty, rest.allSatisfy({ digits.contains($0) }) else { return nil }
                return rest.reduce(0.0) { $0 * Double(radix) + Double(digits.firstIndex(of: $1)!.utf16Offset(in: digits)) }
            }
            var body = Substring(trimmed)
            if body.first == "+" || body.first == "-" { body = body.dropFirst() }
            if body == "Infinity" { return trimmed.hasPrefix("-") ? -.infinity : .infinity }
            // Digits, a point and digits, either side may be empty but not
            // both, then an exponent: nothing else Swift's `Double` reads
            // (`nan`, `inf`, `0x1p3`) is one of JavaScript's.
            let mantissa = body.prefix { $0.isNumber || $0 == "." }
            let exponent = body.dropFirst(mantissa.count)
            guard mantissa.filter({ $0 == "." }).count <= 1, mantissa.contains(where: \.isNumber) else { return nil }
            if !exponent.isEmpty {
                var power = exponent.dropFirst()
                guard exponent.first == "e" || exponent.first == "E" else { return nil }
                if power.first == "+" || power.first == "-" { power = power.dropFirst() }
                guard !power.isEmpty, power.allSatisfy(\.isNumber) else { return nil }
            }
            return Double(trimmed)
        }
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
        /// or named other than by letters, digits, dashes and underscores,
        /// is left out.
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
                // Letters, digits, dashes and underscores: each is a CSS
                // name's own, so `--lamp-highlight-first_covenant` is one.
                guard name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$"#, options: .regularExpression) != nil,
                      let color = Self.hex(value)
                else {
                    notes.append("The highlight ‘\(name.prefix(40))’ isn't given to the page: its name or colour can't be read.")
                    continue
                }
                // By its own name: core finds a highlight by the name
                // emphasis gives, case and all.
                highlights[name] = color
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
        case offlineRulesUnavailable
        case unreadable(String)
        /// The frames read differently after the snapshot than before it.
        case moving
        /// Lamp's WebGPU capture failed; its own words, by the code read back.
        case webGPUFrameNotKept(String)
        /// The page asked for more files than one drawing answers.
        case tooManyFiles
        /// A kit page the kit lists whose bytes aren't the manifest's (record
        /// 0135); why, in the manifest's words.
        case kitPageDamaged(String)

        public var errorDescription: String? {
            switch self {
            case .notAPage(let path): "No HTML page at \(path)."
            case .badSize(let width, let height):
                "Width and height run from 128 to 3840 pixels, and even; asked for \(width) × \(height)."
            case .script(let message): "The page's script failed: \(message)"
            case .timedOut(let step): "The page took too long \(step)."
            case .offlineRulesUnavailable:
                "Lamp could not set up the rules that keep the page offline, so it was not drawn."
            case .unreadable(let what): "Lamp could not read the page's \(what)."
            case .webGPUFrameNotKept(let text): text
            case .kitPageDamaged(let why): "Lamp's template could not be read: \(why)."
            case .tooManyFiles:
                "The page asked for more than \(DesignFiles.mostPaths) files, or for files whose names come to more "
                    + "than \(DesignFiles.longestPaths / 1_024) KB, in one drawing."
            case .moving:
                "The page's frames moved while it was drawn, so its picture and its frames may not agree: something "
                    + "on it still moves, a timer or a script's animation. Draw it still once window.lamp.render(0) returns."
            }
        }
    }

    // MARK: - The session

    let three: URL
    let options: Options
    /// What a session keeps between drawings, and all it keeps: the content
    /// rules, compiled once, the manifests of three.js and of Lamp's kit,
    /// the files of each it has checked against its manifest, and the
    /// WebGPU keep script's source. Each drawing has a web view and a server of its own,
    /// torn down however it ends, so nothing of one page reaches the next:
    /// a kept view kept its address, its history, its timers and its late
    /// errors (Codex, round 2 on item 6).
    private var rules: WKContentRuleList?
    private var threeFiles: DesignManifestFiles?
    private var kitFiles: DesignManifestFiles?
    private var keepWebGPU: String?
    /// Whether a drawing holds the session, and the drawings waiting their
    /// turn, in the order they asked, each by the number it asked as.
    private var busy = false
    private var waiting: [(number: Int, turn: CheckedContinuation<Void, Error>)] = []
    private var asked = 0
    /// How many drawings wait their turn, for tests.
    var waitingCount: Int { waiting.count }
    nonisolated static let readerWorld = "lamp-design-reader"
    /// The workspace's folder a design's page and its files are in.
    nonisolated static let assets = "Assets"
    /// Every drawing's address, as an animation's is.
    nonisolated static let host = "scene"

    /// A session drawing with `three`, Lamp's copy of three.js
    /// (`LampAnimationRuntime.threeFolderURL`), for a page that imports it,
    /// and with Lamp's kit, the `kit` folder beside it, for a page that
    /// loads it.
    public init(three: URL, options: Options = Options()) {
        self.three = three
        self.options = options
    }

    /// Takes the session's turn: at once where no drawing holds it, else
    /// once those that asked before have had theirs. A drawing cancelled
    /// while it waits leaves the queue at once, throwing
    /// `CancellationError`, and never takes the turn.
    private func takeTurn() async throws {
        try Task.checkCancellation()
        guard busy else {
            busy = true
            return
        }
        asked += 1
        let number = asked
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { turn in
                waiting.append((number, turn))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(number) }
        }
    }

    /// The waiting drawing `number`, cancelled, gone from the queue.
    private func leave(_ number: Int) {
        guard let index = waiting.firstIndex(where: { $0.number == number }) else { return }
        waiting.remove(at: index).turn.resume(throwing: CancellationError())
    }

    /// The turn given to the drawing that has waited longest, or let go.
    private func passTurn() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().turn.resume() }
    }

    /// Ends the session, letting go of what it kept. No drawing holds a
    /// page once it has returned.
    /// Readies the session for its first drawing, drawing nothing: Lamp's
    /// offline rules compiled, the kit and three.js manifests read, and a
    /// web view loaded with an empty document, so WebKit's processes are
    /// running when a drawing is asked. Studio warms its session as it
    /// opens a deck holding a design, which draws no page (record 0130).
    /// Failing, it leaves the first drawing to set up as it would have.
    public func warm() async {
        guard (try? await takeTurn()) != nil else { return }
        defer { passTurn() }
        if rules == nil { try? await prepare() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 16, height: 16), configuration: configuration)
        let loaded = EmptyLoad()
        view.navigationDelegate = loaded
        _ = try? await LampAnimationRenderer.within(LampAnimationRenderer.readyTimeout, "to warm") {
            await loaded.wait(for: view)
        }
        // Settled, if the load never answered, so nothing waits on.
        loaded.finish()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    public func close() {
        rules = nil
        threeFiles = nil
        kitFiles = nil
        keepWebGPU = nil
    }

    /// Draws `page`, a path in `workspace` under its `Assets` folder, at
    /// `size` in `theme` with `settings`, and reads its frames and settings
    /// schema. The page is served the files of `Assets`, Lamp's three.js and
    /// Lamp's kit, and nothing else (records 0114 and 0119): `Assets` is opened from the
    /// workspace, following no link, when the drawing starts, and every file
    /// is read through that folder as `LampWorkspaceFiles.openSoleFile`
    /// reaches one. A kit page, `lamp/kit/templates/<name>.html` that the
    /// kit's manifest lists, is drawn from the kit alone: no workspace is
    /// opened, and the folder served as `Assets` is empty (record 0135).
    public func render(
        page: String,
        in workspace: URL,
        size: Size = .widescreen,
        theme: LampPresentationTheme,
        settings: [String: Value] = [:]
    ) async throws -> Drawn {
        guard (128...3_840).contains(size.width), (128...3_840).contains(size.height),
              size.width % 2 == 0, size.height % 2 == 0
        else { throw RenderError.badSize(size.width, size.height) }
        // A kit page, `lamp/kit/templates/<name>.html`, is drawn from the
        // kit alone: no workspace is opened and `Assets` is an empty folder,
        // so it draws the same on any Mac and bakes in nothing of this one's
        // (record 0135; the slide design layer plan's item 10).
        let kitPage = Self.isKitPage(page)
        let inAssets = kitPage ? "" : String(page.dropFirst(Self.assets.count + 1))
        // A workspace page under `lamp/` in Assets is refused: its address
        // would be the kit's or three.js's, served before Assets, so it
        // would draw Lamp's file, not its own (Codex round 3 on item 10's
        // third commit).
        guard kitPage || (page.hasPrefix(Self.assets + "/")
                          && !inAssets.lowercased().hasPrefix("lamp/")
                          && ["html", "htm"].contains((inAssets as NSString).pathExtension.lowercased())
                          && LampPresentationDeckValidator.isSafeAssetPath(page))
        else { throw RenderError.notAPage(page) }
        // One drawing at a time, each in its turn: a second waits for the
        // first rather than being refused, so `render_deck`'s stale check
        // and `render_design`, sharing the helper's session, give the same
        // answers whether or not they overlap (Codex, round 2 on item 8).
        // The turn passes straight to the next waiting, so none is
        // overtaken. The workspace is opened once the turn is taken, so a
        // drawing waiting holds nothing of it, and one cancelled while it
        // waits leaves at once (Codex, round 3 on item 8).
        try await takeTurn()
        defer { passTurn() }
        let assets: Int32
        if kitPage {
            assets = open("/var/empty", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard assets >= 0 else { throw RenderError.notAPage(page) }
        } else {
            let root = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { throw RenderError.notAPage(page) }
            defer { Darwin.close(root) }
            guard let opened = try? LampWorkspaceFiles.openPlainFolder(Self.assets, in: root) else {
                throw RenderError.notAPage(page)
            }
            do {
                let (file, _) = try LampWorkspaceFiles.openSoleFile(inAssets, in: opened)
                Darwin.close(file)
            } catch {
                Darwin.close(opened)
                throw RenderError.notAPage(page)
            }
            assets = opened
        }
        defer { Darwin.close(assets) }

        var stages: [(stage: String, seconds: Double)] = []
        var clock = ContinuousClock.now
        func stage(_ name: String) {
            let now = ContinuousClock.now
            let elapsed = clock.duration(to: now)
            stages.append((name, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18))
            clock = now
        }

        if rules == nil {
            try await prepare()
            stage("setup")
        }
        guard let rules, let threeFiles, let kitFiles, let keepWebGPU else { throw RenderError.offlineRulesUnavailable }
        // A kit page is one the kit's manifest lists.
        // One listed whose bytes differ from it is damaged, and said so as
        // any kit file is (Codex, on item 10's third commit).
        if kitPage, case .failure(let refusal) = kitFiles.file(String(page.dropFirst(Self.kitPagePrefix.count - Self.kitPagesFolder.count))) {
            guard refusal.code != .fileDoesNotExist else { throw RenderError.notAPage(page) }
            throw RenderError.kitPageDamaged(refusal.why)
        }

        var tokens = Tokens(theme: theme, height: size.height)
        var notes = tokens.notes
        tokens.notes = []
        for typeface in Set([theme.typeface, theme.headingTypeface].compactMap { Tokens.family($0) })
        where !Self.isInstalled(typeface) {
            notes.append("The typeface ‘\(typeface)’ isn't on this Mac; the page draws the system's in its place.")
        }
        let files = DesignFiles(
            three: threeFiles, kit: kitFiles, assets: assets, head: Self.head(tokens: tokens, settings: settings)
        )
        let (view, navigation) = Self.view(files: files, rules: rules, keepWebGPU: keepWebGPU, size: size)
        // However the drawing ends: the page unloaded, its handlers gone,
        // its files no longer served, and the view let go.
        defer { Self.tearDown(view, navigation: navigation, files: files) }
        stage("view")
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
            if files.overflowed { throw RenderError.tooManyFiles }
            if let error = files.pageErrors.first { throw RenderError.script(error) }
        }
        /// Whether Lamp's WebGPU capture failed, read back from the page's
        /// world, where its keep script records a code: the page can't post
        /// to Lamp's world, so the failure is pulled, never pushed, and only
        /// the code crosses (Codex, round 3 on item 6).
        func keptWebGPU() async throws {
            let code = try await step("to say whether its frame was kept", frameWait) {
                (try? await view.evaluateJavaScript(LampAnimationRenderer.webGPUFailure)) as? String
            }
            if let code { throw RenderError.webGPUFrameNotKept(LampAnimationRenderer.webGPUFailureText(code)) }
        }

        let relative = (kitPage ? page : inAssets).split(separator: "/").map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? String($0)
        }.joined(separator: "/")
        try await step("to load", readyWait) {
            try await navigation.load(URL(string: "\(LampAnimationRenderer.scheme)://\(Self.host)/\(relative)")!, in: view)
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
        // A page drawing with WebGPU shows nothing until its first draw has
        // built its shaders: drawn again once it has, as an animation's
        // first frame is (`LampAnimationRenderer`, record 0025).
        for warmed in [false, true] {
            _ = try await step("to draw", frameWait) {
                try await Self.run(view, """
                if (typeof window.lamp?.render === "function") await window.lamp.render(0);
                return true;
                """, in: .page, files: files)
            }
            try checked()
            guard !warmed, try await step("to say what it drew with", frameWait, {
                (try? await view.evaluateJavaScript(LampAnimationRenderer.drewWithWebGPU)) as? Bool
            }) == true else { break }
        }
        try await keptWebGPU()
        stage("draw")
        // CSS motion the page kept past Lamp's rule against it, an
        // `!important` animation, cancelled, as that rule would have.
        _ = try await step("to settle", frameWait) {
            try await Self.run(view, Self.settle, in: .world(name: Self.readerWorld), files: files)
        }
        stage("settle")

        let reader = WKContentWorld.world(name: Self.readerWorld)
        let read = try await step("to be read", frameWait) {
            try await Self.run(view, Self.reader, in: reader, files: files) as? String
        }
        guard let read, read.utf8.count <= Self.largestReport,
              let report = try? JSONDecoder().decode(Report.self, from: Data(read.utf8))
        else { throw RenderError.unreadable("frames") }
        let (frames, frameNotes) = Self.frames(from: report, highlights: Self.inkHighlights(of: theme))
        notes += frameNotes
        var settingsSchema: [Setting] = []
        if report.schemaCut == true || report.schema != nil {
            let parsed = Self.settings(fromSchema: report.schema ?? "", cut: report.schemaCut == true)
            settingsSchema = parsed.settings
            notes += parsed.notes
        }
        notes = Self.bounded(notes)
        stage("read")

        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let picture = try await step("to show its frame", frameWait) {
            try await view.takeSnapshot(configuration: configuration)
        }
        try checked()
        try await keptWebGPU()
        stage("snapshot")
        await Self.afterSnapshot?(view)
        // Read again: frames moved between the read and the snapshot, by a
        // timer or a script's own animation, mean the still and the frames
        // may not agree, so the drawing is refused.
        let again = try await step("to be read again", frameWait) {
            try await Self.run(view, Self.reader, in: reader, files: files) as? String
        }
        guard again == read else { throw RenderError.moving }
        stage("reread")
        guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let still = Self.sRGB(image, size: size)
        else { throw RenderError.unreadable("picture") }
        stage("still")

        let served = files.served
        let fingerprint = Self.fingerprint(
            page: page, size: size, tokens: tokens.properties, inks: Self.inkColors(of: theme), settings: settings,
            files: served
        )
        stage("fingerprint")
        return Drawn(
            still: still, size: size, frames: frames, settings: settingsSchema, fingerprint: fingerprint,
            served: served, notes: notes, stages: stages
        )
    }

    /// Run, for tests, between the snapshot and the second read of the
    /// frames: where a timer of the page's could land.
    @TaskLocal static var afterSnapshot: (@MainActor @Sendable (WKWebView) async -> Void)?

    /// What a session keeps: the rules, compiled once; the manifests of
    /// three and the kit; the WebGPU keep script.
    private func prepare() async throws {
        guard let keep = LampAnimationRenderer.keepWebGPU(three: three)?.source else {
            throw RenderError.script("Lamp's WebGPU capture is missing from this install; reinstall Lamp.")
        }
        // Without its rules the page could reach the network.
        guard let rules = try? await LampAnimationRenderer.blockEverythingElse() else {
            throw RenderError.offlineRulesUnavailable
        }
        self.rules = rules
        threeFiles = DesignManifestFiles(
            named: "three.js", folder: three, manifest: LampAnimationRuntime.manifest(in: three)?.files ?? [:]
        )
        let kit = Self.kitFolder(three: three)
        kitFiles = DesignManifestFiles(
            named: "kit", folder: kit, manifest: LampAnimationRuntime.manifest(in: kit)?.files ?? [:]
        )
        keepWebGPU = keep
    }

    /// Lamp's kit: the `kit` folder beside three's, as `AnimationRuntime`
    /// ships them both.
    nonisolated static func kitFolder(three: URL) -> URL {
        three.deletingLastPathComponent().appendingPathComponent("kit", isDirectory: true)
    }

    /// A web view of a drawing's own, serving `files`, at `size`.
    private static func view(
        files: DesignFiles, rules: WKContentRuleList, keepWebGPU: String, size: Size
    ) -> (WKWebView, DesignNavigation) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(files, forURLScheme: LampAnimationRenderer.scheme)
        // Nothing plays without a gesture, and nothing here makes one.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let content = configuration.userContentController
        // Problems are reported from Lamp's own world, which the page can't
        // reach, so it can't post to the handler itself (Codex, round 1 on
        // item 6).
        let reader = WKContentWorld.world(name: readerWorld)
        content.add(files, contentWorld: reader, name: "lampError")
        content.addUserScript(WKUserScript(source: pinned, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(
            source: reporting, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: reader
        ))
        // A WebGPU frame kept on the page's canvas, so the snapshot sees it
        // (record 0025), with the animation renderer's own script.
        content.addUserScript(WKUserScript(source: keepWebGPU, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.add(rules)
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height), configuration: configuration)
        view.appearance = NSAppearance(named: .aqua)
        let navigation = DesignNavigation()
        view.navigationDelegate = navigation
        return (view, navigation)
    }

    /// Ends a drawing: the page unloaded, which ends its script and settles
    /// any call still waiting on it, its scripts and handlers gone, and
    /// nothing more served.
    private static func tearDown(_ view: WKWebView, navigation: DesignNavigation, files: DesignFiles) {
        view.stopLoading()
        navigation.cancel()
        view.navigationDelegate = nil
        view.loadHTMLString("", baseURL: nil)
        view.configuration.userContentController.removeAllUserScripts()
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        files.end()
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
    })();
    """

    /// Run before the page's scripts, in Lamp's own world: errors the page
    /// throws or rejects, and files that fail to load, reported, each cut
    /// short before it is posted.
    static let reporting = """
    (() => {
      const report = text => webkit.messageHandlers.lampError.postMessage(
        Array.from(String(text).slice(0, 1000)).slice(0, 500).join(""));
      addEventListener("error", e => report(e.message));
      addEventListener("unhandledrejection", e => report(e.reason));
      addEventListener("error", e => {
        const target = e.target;
        const source = target && target !== window && (target.currentSrc || target.src || target.href);
        if (source) report("Could not load " + source);
      }, true);
    })();
    """

    // MARK: - What is read from the page

    /// The most frames read from a page, the most of its elements looked at
    /// for them, and the most characters taken of what the page says: the
    /// page's text is bounded before Lamp reads it (record 0114).
    nonisolated static let mostFrames = 32
    nonisolated static let mostElements = 64
    nonisolated public static let longestAttribute = 200
    nonisolated static let longestSchema = 16_384
    nonisolated static let largestReport = 256 * 1_024
    nonisolated static let mostNotes = 20
    nonisolated static let mostSettings = 32
    /// A frame's or setting's name: what a block's `frame` can name.
    nonisolated static let namePattern = #"^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$"#

    /// Lamp's reader: each `data-lamp-frame` element's content box and
    /// border box, as their edges in pixels, with what it says of its words
    /// and anything that turns, flips or resizes it; and the settings schema's text, parsed in Swift.
    /// Every string is cut short here, before it leaves the page.
    static let reader = """
    const W = innerWidth, H = innerHeight;
    const edges = (left, top, right, bottom) => ({ left, top, right, bottom });
    // Whole characters, and no half of one the page left alone, which
    // would fail the whole report (Codex, round 1 on item 6).
    const whole = value => (String.prototype.toWellFormed ? String(value).toWellFormed() : String(value));
    const cut = value => value === null ? null
      : Array.from(whole(String(value).slice(0, \(longestAttribute * 2)))).slice(0, \(longestAttribute)).join("");
    // A frame may be moved, never turned, flipped or resized, by itself or
    // an ancestor: what does so, or null (Codex, round 2 on item 6).
    const changed = element => {
      if (!(element instanceof HTMLElement) || element.closest("svg")) return "svg";
      for (let at = element; at && at.nodeType === 1; at = at.parentElement) {
        const style = getComputedStyle(at);
        if (style.transform && style.transform !== "none") {
          const matrix = new DOMMatrix(style.transform);
          if (!matrix.is2D || matrix.a !== 1 || matrix.b !== 0 || matrix.c !== 0 || matrix.d !== 1) return "transform";
        }
        if (style.rotate && style.rotate !== "none") return "rotate";
        if (style.scale && style.scale !== "none") return "scale";
        const path = style.offsetPath ?? style.getPropertyValue("offset-path");
        if (path && path !== "none") return "offset-path";
        if (style.zoom && parseFloat(style.zoom) !== 1) return "zoom";
      }
      const box = element.getBoundingClientRect();
      if (Math.abs(box.width - element.offsetWidth) >= 1 || Math.abs(box.height - element.offsetHeight) >= 1) return "size";
      // Split across more than one box, by columns, lines or pages: no one
      // box is the one drawn (Codex, round 6 on item 6).
      let boxes = 0;
      for (const piece of element.getClientRects()) if (piece.width > 0 && piece.height > 0) boxes += 1;
      if (boxes > 1) return "fragmented";
      // A clip, by a closed rule and unmeasured (Fable's ruling on Codex's
      // fifth round): a clip path, a mask or a legacy clip on the frame or
      // any ancestor, the root included; and on an ancestor, anything that
      // cuts what it holds (overflow, paint containment, content-visibility),
      // but the root's own, the body's where the root lets it reach the
      // viewport, and one square-cornered and covering the slide, whose cut
      // is off the slide, where the bounds check already refuses a frame.
      const root = document.documentElement;
      const rootStyle = getComputedStyle(root);
      const rootShows = rootStyle.overflowX === "visible" && rootStyle.overflowY === "visible";
      const corners = ["border-top-left-radius", "border-top-right-radius",
                       "border-bottom-right-radius", "border-bottom-left-radius"];
      for (let at = element; at && at.nodeType === 1; at = at.parentElement) {
        const style = getComputedStyle(at);
        const path = style.clipPath ?? style.getPropertyValue("clip-path");
        if (path && path !== "none") return "clipped";
        for (const name of ["mask-image", "-webkit-mask-image"]) {
          const mask = style.getPropertyValue(name);
          if (mask && mask !== "none") return "clipped";
        }
        const legacy = style.getPropertyValue("clip");
        if (legacy && legacy !== "auto") return "clipped";
        if (at === element || at === root) continue;
        // The body's overflow alone is exempt where the root hands it to the
        // viewport; its paint containment and content-visibility still cut
        // (Codex, round 6 on item 6).
        const overflowCuts = [style.overflowX, style.overflowY].some(value => value && value !== "visible")
          && !(at === document.body && rootShows);
        const cuts = overflowCuts
          || /\\b(paint|content|strict)\\b/.test(style.contain || "")
          || (style.contentVisibility && style.contentVisibility !== "visible");
        if (!cuts) continue;
        const square = corners.every(name => (parseFloat(style.getPropertyValue(name)) || 0) === 0);
        const edge = at.getBoundingClientRect();
        const px = name => parseFloat(style.getPropertyValue(name)) || 0;
        const covers = edge.left + px("border-left-width") <= 0 && edge.top + px("border-top-width") <= 0
          && edge.right - px("border-right-width") >= W && edge.bottom - px("border-bottom-width") >= H;
        if (square && covers) continue;
        return "clipped";
      }
      return null;
    };
    const elements = document.querySelectorAll("[data-lamp-frame]");
    const frames = [];
    for (const element of Array.prototype.slice.call(elements, 0, \(mostElements))) {
      const box = element.getBoundingClientRect();
      const style = getComputedStyle(element);
      const px = name => parseFloat(style.getPropertyValue(name)) || 0;
      const said = name => cut(element.getAttribute("data-lamp-frame" + name));
      frames.push({
        name: said(""), align: said("-align"), anchor: said("-anchor"), size: said("-size"), takes: said("-takes"),
        scale: said("-scale"), ink: said("-ink"), rule: said("-rule"),
        changed: changed(element),
        surface: edges(box.left, box.top, box.right, box.bottom),
        content: edges(
          box.left + px("border-left-width") + px("padding-left"),
          box.top + px("border-top-width") + px("padding-top"),
          box.right - px("border-right-width") - px("padding-right"),
          box.bottom - px("border-bottom-width") - px("padding-bottom"))
      });
    }
    const schema = document.querySelector('script[type="application/lamp-settings+json"]');
    const text = schema ? String(schema.textContent) : null;
    const schemaCut = text !== null && text.length > \(longestSchema);
    return JSON.stringify({
      width: W, height: H, frames, elements: elements.length,
      // Not sent at all when it is too long to read.
      schema: text === null || schemaCut ? null : whole(text),
      schemaCut
    });
    """

    /// What the reader returns.
    struct Report: Decodable {
        struct Edges: Decodable {
            var left: Double
            var top: Double
            var right: Double
            var bottom: Double
        }

        struct Read: Decodable {
            var name: String?
            var align: String?
            var anchor: String?
            var size: String?
            var scale: String?
            var ink: String?
            var rule: String?
            var takes: String?
            var changed: String?
            var content: Edges
            var surface: Edges
        }

        var width: Double
        var height: Double
        var frames: [Read]
        var elements: Int?
        var schema: String?
        var schemaCut: Bool?
    }

    /// The frames Lamp keeps of what the page reported, and why it left any
    /// out: a name not of letters, digits, dashes and underscores, or one
    /// given before; a frame turned, flipped or resized; one that core
    /// wouldn't draw, with no room for words or past the slide; and any past
    /// `mostFrames`. An alignment, anchor, size, scale, ink, rule or list of
    /// block kinds Lamp can't read is dropped from its frame, which is kept.
    /// An ink is a theme colour's name, `foreground`, `accent` or one of
    /// `highlights`, so the words follow the theme; a hex is refused.
    static func frames(from report: Report, highlights: Set<String> = []) -> (frames: [Frame], notes: [String]) {
        var frames: [Frame] = []
        var notes: [String] = []
        var seen = Set<String>()
        if (report.elements ?? 0) > mostElements {
            notes.append("The page marks \(report.elements ?? 0) elements with data-lamp-frame; Lamp reads the first \(mostElements).")
        }
        for read in report.frames {
            let name = read.name ?? ""
            let shown = String(name.prefix(40))
            guard name.range(of: namePattern, options: .regularExpression) != nil else {
                notes.append("A frame named ‘\(shown)’ is left out: a name is 1 to 40 letters, digits, dashes or underscores.")
                continue
            }
            guard seen.insert(name).inserted else {
                notes.append("A second frame named ‘\(name)’ is left out.")
                continue
            }
            if let changed = read.changed {
                let why = switch changed {
                case "svg": "it is inside an SVG"
                case "size": "it is drawn at another size than it is laid out"
                case "fragmented": "it is split across more than one box (columns, lines or pages)"
                case "clipped":
                    "a clip path, mask or clip on it or an ancestor, or an ancestor that clips what it holds "
                        + "(overflow, paint containment or content-visibility), may cut it, and Lamp vouches only for "
                        + "frames nothing can cut"
                case "transform": "a transform on it or an ancestor does more than move it"
                default: "it or an ancestor has a \(changed.prefix(20))"
                }
                notes.append("The frame ‘\(name)’ is left out: \(why). A frame may be moved, but not turned, flipped or resized.")
                continue
            }
            // As core will draw it: each edge rounded, one a unit past the
            // slide's edge snapped onto it, and kept only if core would draw
            // it (Codex, round 2 on item 6).
            guard let content = rect(read.content, width: report.width, height: report.height),
                  let surface = rect(read.surface, width: report.width, height: report.height),
                  LampPresentationFrame(
                      name: name, x: content.x, y: content.y, width: content.width, height: content.height
                  ).isDrawable
            else {
                notes.append("The frame ‘\(name)’ is left out: it has no room for words inside its padding, or runs past the slide.")
                continue
            }
            guard frames.count < mostFrames else {
                notes.append("The frame ‘\(name)’ is left out: Lamp reads at most \(mostFrames) frames.")
                continue
            }
            var align = read.align
            if let given = align, LampPresentationFrame.Align(rawValue: given) == nil {
                notes.append("The frame ‘\(name)’ aligns ‘\(given.prefix(20))’, which isn't leading, center or trailing; it takes Lamp's.")
                align = nil
            }
            var anchor = read.anchor
            if let given = anchor, LampPresentationFrame.Anchor(rawValue: given) == nil {
                notes.append("The frame ‘\(name)’ is anchored ‘\(given.prefix(20))’, which isn't top, middle or bottom; it takes Lamp's.")
                anchor = nil
            }
            var points: Double?
            if let given = read.size {
                if let value = Double(given), value.isFinite, LampPresentationFrame.sizes.contains(value) {
                    points = value
                } else {
                    notes.append("The frame ‘\(name)’ asks a size of ‘\(given.prefix(20))’; a size runs from 14 to 160 design units.")
                }
            }
            var scale: Double?
            if let given = read.scale {
                if let value = Double(given), value.isFinite, LampPresentationResolvedType.scales.contains(value) {
                    scale = value
                } else {
                    notes.append("The frame ‘\(name)’ asks a scale of ‘\(given.prefix(20))’; a title's scale over the prose runs from 1 to 3.5.")
                }
            }
            var ink: String?
            if let given = read.ink {
                if given == "foreground" || given == "accent" || highlights.contains(given) {
                    ink = given
                } else if given == "background" {
                    notes.append("The frame ‘\(name)’ asks ink ‘background’, the slide's ground, which words never take; "
                        + "Lamp chooses its ink.")
                } else if Self.isHex(given) {
                    notes.append("The frame ‘\(name)’ asks ink ‘\(given.prefix(20))’; a design's ink names a theme colour, "
                        + "never a hex, so its words follow the theme: foreground, accent or a highlight's name.")
                } else {
                    notes.append("The frame ‘\(name)’ asks ink ‘\(given.prefix(20))’, which isn't foreground, accent or one of "
                        + "the theme's highlights; Lamp chooses its ink.")
                }
            }
            var rule: LampPresentationFrameRule?
            if let given = read.rule {
                rule = Self.rule(given)
                if rule == nil {
                    notes.append("The frame ‘\(name)’ asks a rule of ‘\(given.prefix(20))’; a rule is an edge (leading, top "
                        + "or bottom) and, if given, a weight from 1 to 16 design units, such as ‘leading 8’.")
                }
            }
            var takes: [String]?
            if let given = read.takes {
                let kinds = given.split { $0 == " " || $0 == "," }.map(String.init)
                if kinds.count <= 8, kinds.allSatisfy({ $0.range(of: #"^[a-z]{1,20}$"#, options: .regularExpression) != nil }) {
                    takes = kinds
                } else {
                    notes.append("The frame ‘\(name)’ lists what it takes as Lamp can't read: up to 8 block kinds, in lowercase.")
                }
            }
            frames.append(Frame(
                name: name, align: align, anchor: anchor, size: points, scale: scale, ink: ink, rule: rule, takes: takes,
                content: content, surface: surface
            ))
        }
        return (frames, notes)
    }

    /// The highlights a design's frame may name as its ink, in `theme`: each
    /// one core's `frameColor` resolves to that highlight's own colour, and
    /// that Lamp can read. So not `background`, which core reads as the
    /// slide's ground, nor `foreground` or `accent` where a highlight takes
    /// those names, nor a name spelt as `#RRGGBB`, which core reads as that
    /// colour (`#mercy` is a name); and not by the CSS tokens' rule, which
    /// is the page's, not the deck's.
    nonisolated static func inkHighlights(of theme: LampPresentationTheme) -> Set<String> {
        Set(inkColors(of: theme).keys)
    }

    /// `inkHighlights(of:)` with each one's colour as `#RRGGBB`: what the
    /// frames read from a page follow, so what the fingerprint holds.
    nonisolated static func inkColors(of theme: LampPresentationTheme) -> [String: String] {
        var colors: [String: String] = [:]
        for (name, color) in theme.highlights ?? [:] {
            guard name != "background", !isHex(name), theme.frameColor(name) == color, let hex = Tokens.hex(color)
            else { continue }
            colors[name] = hex
        }
        return colors
    }

    /// `#` and six hex digits, as core's `frameColor` reads a colour given
    /// as itself; `#mercy` is a name.
    nonisolated static func isHex(_ value: String) -> Bool {
        value.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil
    }

    /// A rule as a page writes it, `data-lamp-frame-rule="leading 8"`: an
    /// edge, and a weight in design units if given. Nil for anything else.
    static func rule(_ text: String) -> LampPresentationFrameRule? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard (1...2).contains(parts.count), LampPresentationFrameRule.Edge(rawValue: parts[0]) != nil else { return nil }
        guard parts.count == 2 else { return LampPresentationFrameRule(edge: parts[0]) }
        guard let weight = Double(parts[1]), weight.isFinite, LampPresentationFrameRule.weights.contains(weight) else { return nil }
        return LampPresentationFrameRule(edge: parts[0], weight: weight)
    }

    /// `edges`, in pixels of a page `width` by `height`, as a rect of slide
    /// fractions to four places: each edge rounded, not its origin and
    /// size, so neighbouring frames keep their shared edge; an edge one
    /// unit past the slide (core's `tolerance`) snapped onto it. Nil for
    /// edges that aren't numbers.
    static func rect(_ edges: Report.Edges, width: Double, height: Double) -> Rect? {
        guard width > 0, height > 0 else { return nil }
        let unit = 1 / LampPresentationFrame.tolerance
        func place(_ value: Double, _ across: Double) -> Int? {
            let scaled = value / across * unit
            guard scaled.isFinite, abs(scaled) < 1e7 else { return nil }
            let rounded = Int(scaled.rounded())
            return rounded == -1 ? 0 : rounded == Int(unit) + 1 ? Int(unit) : rounded
        }
        guard let left = place(edges.left, width), let right = place(edges.right, width),
              let top = place(edges.top, height), let bottom = place(edges.bottom, height)
        else { return nil }
        return Rect(
            x: Double(left) / unit, y: Double(top) / unit,
            width: Double(right - left) / unit, height: Double(bottom - top) / unit
        )
    }

    /// Run in Lamp's own world before the frames are read: each CSS
    /// animation and transition cancelled, as Lamp's rule against them
    /// would have where the page's own outranked it. `finish()` would throw
    /// on an infinite one.
    static let settle = """
    for (const animation of document.getAnimations()) {
      const css = (typeof CSSAnimation !== "undefined" && animation instanceof CSSAnimation)
        || (typeof CSSTransition !== "undefined" && animation instanceof CSSTransition);
      if (css) animation.cancel();
    }
    return true;
    """

    /// The controls a settings schema offers: a list of them, or an object
    /// holding one as `settings`. An entry Lamp can't read is left out and
    /// noted; each is bounded, as names, labels, choices and text are.
    static func settings(fromSchema text: String, cut: Bool = false) -> (settings: [Setting], notes: [String]) {
        if cut { return ([], ["The page's settings schema is over \(longestSchema) characters; it offers no settings."]) }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else {
            return ([], ["The page's settings schema isn't JSON; it offers no settings."])
        }
        let entries = (parsed as? [Any]) ?? ((parsed as? [String: Any])?["settings"] as? [Any])
        guard let entries else { return ([], ["The page's settings schema isn't a list of settings."]) }
        var settings: [Setting] = []
        var notes: [String] = []
        var seen = Set<String>()
        for (index, entry) in entries.enumerated() {
            guard settings.count < mostSettings else {
                notes.append("The settings schema lists \(entries.count) settings; Lamp reads the first \(mostSettings).")
                break
            }
            guard let object = entry as? [String: Any],
                  let name = object["name"] as? String, name.range(of: namePattern, options: .regularExpression) != nil,
                  let kind = (object["kind"] as? String).flatMap(Setting.Kind.init(rawValue:))
            else {
                notes.append("Setting \(index + 1) is left out: it needs a name of 1 to 40 letters, digits, dashes or "
                    + "underscores, and a kind (toggle, count, amount, choice or picture).")
                continue
            }
            guard seen.insert(name).inserted else {
                notes.append("A second setting named ‘\(name)’ is left out.")
                continue
            }
            func number(_ key: String) -> Double? {
                guard let value = object[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                      value.doubleValue.isFinite
                else { return nil }
                return value.doubleValue
            }
            func short(_ value: Any?, _ longest: Int) -> String? {
                (value as? String).map { String($0.prefix(longest)) }
            }
            var defaultValue: Value?
            switch object["default"] {
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): defaultValue = .bool(value.boolValue)
            case let value as NSNumber where value.doubleValue.isFinite: defaultValue = .number(value.doubleValue)
            case let value as String: defaultValue = .text(String(value.prefix(longestAttribute)))
            default: defaultValue = nil
            }
            settings.append(Setting(
                name: name, kind: kind, label: short(object["label"], 80), defaultValue: defaultValue,
                min: number("min"), max: number("max"), step: number("step"),
                choices: (object["choices"] as? [Any]).map { Array($0.compactMap { short($0, 60) }.prefix(16)) }
            ))
        }
        return (settings, notes)
    }

    /// At most `mostNotes`, the last saying how many more there were.
    static func bounded(_ notes: [String]) -> [String] {
        guard notes.count > mostNotes else { return notes }
        return Array(notes.prefix(mostNotes - 1)) + ["… and \(notes.count - mostNotes + 1) more."]
    }

    // MARK: - Fingerprint

    /// SHA-256, in hex, of canonical JSON of what drew a design: the
    /// reader's version, the page's path, the size, the tokens, the
    /// highlights a frame may name as its ink with their colours, the
    /// settings applied, and each file served with its hash. Not Lamp's version, WebKit's, the
    /// screen's scale or the picture made, so two Macs agree on a deck
    /// neither needs to draw again.
    nonisolated public static func fingerprint(
        reader: Int = readerVersion, page: String, size: Size, tokens: [String: String], inks: [String: String] = [:],
        settings: [String: Value], files: [String: String]
    ) -> String {
        struct Canonical: Encodable {
            var reader: Int
            /// The page opened, by its path in the workspace: two pages
            /// loading each other serve the same files (Codex, round 1).
            var page: String
            var width: Int
            var height: Int
            var tokens: [String: String]
            /// The highlights a frame may name as its ink, and their
            /// colours: the frames read from the page follow them, and not
            /// every one is a token, such as `call out` (Codex, round 2 on
            /// item 7).
            var inks: [String: String]
            var settings: [String: Value]
            var files: [String: String]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(Canonical(
            reader: reader, page: page, width: size.width, height: size.height, tokens: tokens, inks: inks,
            settings: settings, files: files
        ))) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Waits for an empty document to load, for `warm`: the web view's
/// first load, which starts WebKit's processes, and nothing more.
@MainActor
private final class EmptyLoad: NSObject, WKNavigationDelegate {
    private var waiting: CheckedContinuation<Void, Never>?

    func wait(for view: WKWebView) async {
        await withCheckedContinuation { continuation in
            waiting = continuation
            view.loadHTMLString("<!doctype html>", baseURL: nil)
        }
    }

    func finish() {
        waiting?.resume()
        waiting = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish()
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

/// A set of Lamp's own files a session serves by their manifest: three.js,
/// and Lamp's kit (record 0119). Each file is read once, its bytes hashed and
/// checked against the manifest's hash, and kept, so every later drawing
/// serves those bytes, and a file changed on disk is refused rather than
/// served under the manifest's name for it (Codex, round 3 on item 6).
@MainActor
final class DesignManifestFiles {
    /// What the set is, as a refusal names it.
    let name: String
    let folder: URL
    /// The set's files by their path in it, and the hash its manifest gives.
    let manifest: [String: String]
    private var checked: [String: Result<(data: Data, hash: String), DesignFiles.Refusal>] = [:]

    init(named name: String, folder: URL, manifest: [String: String]) {
        self.name = name
        self.folder = folder
        self.manifest = manifest
    }

    /// The paths kept, for tests: only ever the manifest's.
    var kept: Set<String> { Set(checked.keys) }

    func file(_ relative: String) -> Result<(data: Data, hash: String), DesignFiles.Refusal> {
        // A path the manifest doesn't name is refused before anything is
        // kept: the session keeps only Lamp's own files, whatever a page asks
        // for (Codex, round 4 on item 6).
        guard let expected = manifest[relative] else {
            return .failure(.init(code: .fileDoesNotExist, why: "not one of the \(name) files Lamp has"))
        }
        if let known = checked[relative] { return known }
        let answer: Result<(data: Data, hash: String), DesignFiles.Refusal>
        if let data = try? Data(contentsOf: folder.appendingPathComponent(relative)) {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            answer = hash == expected
                ? .success((data, hash))
                : .failure(.init(code: .cannotDecodeContentData, why: "Lamp's copy differs from its manifest; reinstall Lamp"))
        } else {
            answer = .failure(.init(code: .fileDoesNotExist, why: "not one of the \(name) files Lamp has"))
        }
        checked[relative] = answer
        return answer
    }
}

/// Serves one drawing's page, the files in the workspace's `Assets`, Lamp's
/// three.js and Lamp's kit, until the drawing ends; and keeps the hash of each file
/// served, and what the page reports going wrong. One a drawing.
///
/// Each path is answered once a drawing, a refusal included, and every
/// later request for it gets that answer: a file rewritten while the page
/// draws is served as it first was, so what is fingerprinted is what was
/// drawn (Codex, round 3 on item 6).
@MainActor
final class DesignFiles: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
    /// Why a path was refused.
    struct Refusal: Error {
        var code: URLError.Code
        var why: String
    }

    /// The most bytes of the page's files one drawing holds: past it, a file
    /// is refused.
    nonisolated static let largestDrawing = 2 * LampAnimationRenderer.largestPageFile
    /// The most distinct paths one drawing answers, and the most bytes of
    /// their names, kept whatever the answer: past either, the drawing fails
    /// (Codex, round 5 on item 6).
    nonisolated static let mostPaths = 512
    nonisolated static let longestPaths = 64 * 1_024

    let three: DesignManifestFiles
    let kit: DesignManifestFiles
    /// `Assets`, as opened when the drawing started; -1 once it has ended.
    private var assets: Int32
    private let head: String
    private var answers: [String: Result<(data: Data, type: String), Refusal>] = [:]
    private(set) var held = 0
    private var pathBytes = 0
    /// Whether the page asked for more paths than a drawing answers.
    private(set) var overflowed = false
    private(set) var served: [String: String] = [:]
    private(set) var pageErrors: [String] = []

    /// The most bytes of the page's files this drawing holds.
    let budget: Int

    /// Serves from `assets`, a folder held open, until `end`.
    init(three: DesignManifestFiles, kit: DesignManifestFiles, assets: Int32, head: String, budget: Int = DesignFiles.largestDrawing) {
        self.three = three
        self.kit = kit
        self.assets = dup(assets)
        self.head = head
        self.budget = budget
    }

    /// Nothing more is served, or heard.
    func end() {
        if assets >= 0 { close(assets) }
        assets = -1
        answers = [:]
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard assets >= 0 else { return }
        record(LampAnimationRenderer.SceneFiles.problem(message.body))
    }

    private func record(_ problem: String) {
        guard pageErrors.count < 10 else { return }
        pageErrors.append(String(problem.prefix(500)))
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, assets >= 0, url.host == LampDesignRenderer.host else {
            // A file asked for by a drawing that has ended.
            return task.didFailWithError(URLError(.cancelled))
        }
        let path = url.path
        let answer: Result<(data: Data, type: String), Refusal>
        if let known = answers[path] {
            answer = known
        } else if overflowed || answers.count >= Self.mostPaths || pathBytes + path.utf8.count > Self.longestPaths {
            // Refused before anything is read or kept, and the drawing fails.
            overflowed = true
            return task.didFailWithError(URLError(.resourceUnavailable))
        } else {
            pathBytes += path.utf8.count
            answer = first(path)
            answers[path] = answer
            if case .failure(let refusal) = answer { record("Could not load \(path): \(refusal.why)") }
        }
        switch answer {
        case .success(let file):
            let data = file.type.hasPrefix("text/html")
                ? Data(LampAnimationRenderer.SceneFiles.withImportMap(String(decoding: file.data, as: UTF8.self), head).utf8)
                : file.data
            respond(task, url, data, file.type)
        case .failure(let refusal):
            task.didFailWithError(URLError(refusal.code))
        }
    }

    /// The answer for `path`'s first request: its bytes, hashed for the
    /// fingerprint, or why not.
    func first(_ path: String) -> Result<(data: Data, type: String), Refusal> {
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        if path == LampAnimationRenderer.threePath {
            let line = Data("export * from \"\(LampAnimationRenderer.importMap["three"]!)\";\n".utf8)
            served[path] = hash(line)
            return .success((line, "text/javascript; charset=utf-8"))
        }
        // Lamp's own files, by their manifests, before `Assets`: a folder
        // there named `lamp` is never reached at these paths.
        for (prefix, set) in [(LampAnimationRenderer.threeFolderPath, three), (LampDesignRenderer.kitPath, kit)]
        where path.hasPrefix(prefix) {
            let relative = String(path.dropFirst(prefix.count))
            switch set.file(relative) {
            case .success(let file):
                served[path] = file.hash
                return .success((file.data, LampAnimationRenderer.SceneFiles.mimeType((relative as NSString).pathExtension)))
            case .failure(let refusal):
                return .failure(refusal)
            }
        }
        // From `Assets` as held, a plain file with one name, no step a link
        // (record 0114).
        let relative = String(path.drop { $0 == "/" })
        // What is left of the drawing's budget is the most this file may
        // be, refused by its size before it is read (Codex, round 6).
        let over = "the page's files come to over \(budget / 1_048_576) MB, more than Lamp holds for one drawing"
        let remaining = budget - held
        let limit = min(remaining, LampAnimationRenderer.largestPageFile)
        switch LampAnimationRenderer.SceneFiles.read(
            relative, in: assets, limit: limit, over: limit < LampAnimationRenderer.largestPageFile ? over : "over 64 MB"
        ) {
        case .success(let data):
            held += data.count
            served[path] = hash(data)
            return .success((data, LampAnimationRenderer.SceneFiles.mimeType((relative as NSString).pathExtension)))
        case .failure(let refusal):
            return .failure(.init(code: refusal.code, why: refusal.why))
        }
    }

    private func respond(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, _ type: String) {
        task.didReceive(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: LampAnimationRenderer.SceneFiles.headers(type: type, bytes: data.count)
                .merging(["Cache-Control": "no-store"]) { $1 }
        )!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
