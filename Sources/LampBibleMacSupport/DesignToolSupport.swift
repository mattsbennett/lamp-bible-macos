import CoreGraphics
import CryptoKit
import Foundation
import LampCore

/// `render_design` and `lamp-mcp --render-design` (record 0115): a design
/// page drawn in a deck's theme, or a theme given, its still written beside
/// the page, and what to paste into the deck returned. One function for
/// both, so the tool and the command can't disagree.
///
/// It writes the still alone, named by its bytes, as `render_animation`
/// names what it draws. It never writes the deck: the deck tools stay
/// read-only (record 0102), and the agent pastes `use` in itself.
public enum LampDesignTool {
    /// Where the theme comes from.
    public enum Source: Sendable, Equatable {
        /// The deck file at this path in the workspace, and the slide whose
        /// own theme is laid over the deck's, numbered from 1; the deck's
        /// own where no slide is given. The size follows the deck's aspect.
        case deck(path: String, slide: Int?)
        /// A theme given whole, drawn widescreen.
        case theme(LampPresentationTheme)
    }

    public struct Request: Sendable, Equatable {
        /// The page, relative to the workspace, under `Assets`.
        public var page: String
        public var source: Source
        /// What `window.lampSettings` holds.
        public var settings: [String: LampDesignRenderer.Value]

        public init(page: String, source: Source, settings: [String: LampDesignRenderer.Value] = [:]) {
            self.page = page
            self.source = source
            self.settings = settings
        }
    }

    public enum ToolError: Error, LocalizedError, Equatable {
        case badSetting(String)
        case badTheme(String)
        case deckNotAtTop(String)
        case pageNotInAssets(String)
        case stillNotWritten(String)

        public var errorDescription: String? {
            switch self {
            case .badSetting(let detail): "A setting can't be given to the page: \(detail)"
            case .badTheme(let detail):
                "The theme isn't one Lamp can read: \(detail). Give backgroundColor, foregroundColor and accentColor as "
                    + "#RRGGBB, and optionally typeface, headingTypeface and highlights."
            case .stillNotWritten(let detail): "The still could not be written beside the page: \(detail)"
            case .pageNotInAssets(let path):
                "‘\(path.prefix(200))’ is in a folder inside Assets. A design page sits directly in Assets, so its "
                    + "still does too: a deck's pictures sync to other devices only from there. Nothing was drawn or "
                    + "written."
            case .deckNotAtTop(let path):
                "‘\(path.prefix(200))’ isn't at the workspace's top. render_design draws for a deck there, such as "
                    + "presentation.lampdeck, for now: Lamp's deck tools find a subfolder deck's pictures from the "
                    + "workspace's top and lamp-mcp --render-deck from the deck's own folder, so no one path to the "
                    + "still serves both. Nothing was drawn or written."
            }
        }
    }

    /// A frame as the page reported it: where its words go, the content
    /// box, and what the page drew for them to stand on, the border box.
    public struct ReportFrame: Encodable, Sendable, Equatable {
        public var name: String
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var align: String?
        public var anchor: String?
        public var size: Double?
        /// A title's size over the prose, ink by a theme colour's name, and
        /// a rule, as the page gives them (record 0120).
        public var scale: Double?
        public var ink: String?
        public var rule: LampPresentationFrameRule?
        public var surface: LampDesignRenderer.Rect
    }

    /// What to paste into the deck: the slide's design, its composition,
    /// and a background block for a Lamp that doesn't know designs, written
    /// by core's one writer (`LampPresentationSlide.write(design:altText:)`,
    /// core record 0127), which gives one only where the page drew no
    /// frames.
    public struct Use: Encodable, Sendable {
        /// The slide's design: the page and what it was given, the still,
        /// and what drew it, its frames among it.
        public var design: LampPresentationSlideDesign
        /// The slide's composition: the frames, each its content box; nil,
        /// and left out, where the page drew none, since a composition of
        /// no frames is one the validators warn of (Codex, round 3 on the
        /// Mac's item 8).
        public var composition: LampPresentationComposition?
        /// The picture behind the slide for an older Lamp: the still, only
        /// where the page drew no frames; nil, and left out, where it did.
        public var background: LampPresentationBlock?
        public var note: String

        /// `design`, `composition` and the background core writes for them.
        init(design: LampPresentationSlideDesign, composition: LampPresentationComposition) {
            var slide = LampPresentationSlide(layout: .blank, composition: composition)
            slide.write(design: design, altText: "")
            self.design = design
            self.composition = composition.frames.isEmpty ? nil : composition
            self.background = slide.blocks.first { $0.isBackground }
            self.note = background == nil ? LampDesignTool.framedNote : LampDesignTool.framelessNote
        }
    }

    public struct Report: Encodable, Sendable {
        public var still: String
        public var width: Int
        public var height: Int
        public var frames: [ReportFrame]
        /// The kinds of block each frame is meant for, as the page lists
        /// them: beside the frames, since a deck's frame has no such field.
        public var takes: [String: [String]]
        /// The page's controls, from its settings schema.
        public var settings: [LampDesignRenderer.Setting]
        /// What `window.lampSettings` held.
        public var applied: [String: LampDesignRenderer.Value]
        /// What drew it: the fingerprint of the inputs (record 0114's page,
        /// files, theme, settings and size).
        public var with: String
        public var notes: [String]
        public var use: Use
    }

    public struct Result: Sendable {
        public var report: Report
        /// `report`, as JSON.
        public var json: Data
        /// The still at a size to look at, as JPEG.
        public var sample: Data
    }

    /// Draws `request` with `session`, writes the still beside the page in
    /// `workspace`, and says what was drawn and how to use it.
    @MainActor
    public static func render(
        _ request: Request, in workspace: URL, session: LampDesignRenderer
    ) async throws -> Result {
        // Directly in Assets, before anything is read or written: its still
        // goes beside it, and only Assets' own files sync (Codex, round 5
        // on item 6).
        let inAssets = request.page.hasPrefix(LampDesignRenderer.assets + "/")
            ? String(request.page.dropFirst(LampDesignRenderer.assets.count + 1)) : request.page
        if request.page.hasPrefix(LampDesignRenderer.assets + "/"), inAssets.contains("/") {
            throw ToolError.pageNotInAssets(request.page)
        }
        let applied = try checkedSettings(request.settings)
        let (theme, size) = try theme(for: request.source, in: workspace)
        // The page's folder held open from the start, as the animation
        // renderer holds its own: the still goes into this folder, and
        // only while the page's path still names it (Codex, round 2).
        let folder = try PageFolder(page: request.page, in: workspace)
        let drawn = try await session.render(
            page: request.page, in: workspace, size: size, theme: theme, settings: applied
        )
        afterDrawing?()
        let still = try write(drawn.still, besidePage: request.page, into: folder, in: workspace, size: size)
        var notes = drawn.notes
        let offered = Set(drawn.settings.map(\.name))
        for name in applied.keys.sorted() where !offered.contains(name) {
            notes.append("The page offers no setting ‘\(name)’; it was given to the page all the same.")
        }
        let frames = drawn.frames.map { frame in
            ReportFrame(
                name: frame.name, x: frame.content.x, y: frame.content.y, width: frame.content.width,
                height: frame.content.height, align: frame.align, anchor: frame.anchor, size: frame.size,
                scale: frame.scale, ink: frame.ink, rule: frame.rule, surface: frame.surface
            )
        }
        let report = Report(
            still: still, width: size.width, height: size.height, frames: frames,
            takes: Dictionary(uniqueKeysWithValues: drawn.frames.compactMap { frame in frame.takes.map { (frame.name, $0) } }),
            settings: drawn.settings, applied: applied, with: drawn.fingerprint,
            notes: LampDesignRenderer.bounded(notes),
            use: {
                let composition = LampPresentationComposition(frames: frames.map { frame in
                    LampPresentationFrame(
                        name: frame.name, x: frame.x, y: frame.y, width: frame.width, height: frame.height,
                        align: frame.align, anchor: frame.anchor, size: frame.size, ink: frame.ink, rule: frame.rule,
                        type: frame.scale.map { LampPresentationTypeTokens(scale: $0) }
                    )
                })
                let design = LampPresentationSlideDesign(
                    page: request.page,
                    settings: applied.mapValues { value -> LampPresentationSlideDesign.Setting in
                        switch value {
                        case .bool(let on): .bool(on)
                        case .number(let number): .number(number)
                        case .text(let text): .text(text)
                        }
                    },
                    still: still,
                    drawn: .init(with: drawn.fingerprint, frames: composition.frames)
                )
                return Use(design: design, composition: composition)
            }()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let sample = try LampAnimationRenderer.jpeg(drawn.still, width: 640, height: 640 * size.height / size.width, quality: 0.8)
        return Result(report: report, json: try encoder.encode(report), sample: sample)
    }

    /// `use`'s note where the page drew frames.
    static let framedNote = """
    Set design as the slide's design and composition as its composition, and give each block of words the frame it \
    goes in (takes says what each frame is meant for). Lamp draws the still as the slide's ground, as the page drew \
    it, nothing softened, tinted or washed, and sets its own words inside each frame's rect; surface is what the page \
    drew for them to stand on. There is no background block: a Lamp that doesn't know designs would lay its \
    layout's words over the cards drawn for the frames. \(stillNote)
    """

    /// `use`'s note where the page drew no frames.
    static let framelessNote = """
    Set design as the slide's design, and put background first in the slide's blocks, with altText saying what the \
    design shows: a Lamp that doesn't know designs draws it. Lamp draws the still as the slide's ground, as the page \
    drew it, nothing softened, tinted or washed. The page drew no frames, so there is no composition: where the \
    slide's composition came from the design it had before, remove it and the frame each block was given, or its \
    words stay in frames the page no longer draws. \(stillNote)
    """

    private static let stillNote = """
    The still's name changes whenever the picture does: render again after changing the page, a setting or the \
    theme. To put the new design on a slide that had one, first remove the background block naming the old \
    `design.still`, if there is one, or, on a slide drawn by an earlier render_design with no `design` key, the \
    background block naming that drawing's still, the page's name and eight hex digits as a .jpg beside it; then \
    set the new design, and add a background block only where use gives one.
    """

    /// `settings` as the page may be given them: at most
    /// `LampDesignRenderer.mostSettings`, each named as a frame is, a number
    /// finite, and text no longer than `LampDesignRenderer.longestAttribute`.
    static func checkedSettings(
        _ settings: [String: LampDesignRenderer.Value]
    ) throws -> [String: LampDesignRenderer.Value] {
        guard settings.count <= LampDesignRenderer.mostSettings else {
            throw ToolError.badSetting("give at most \(LampDesignRenderer.mostSettings), not \(settings.count).")
        }
        var checked: [String: LampDesignRenderer.Value] = [:]
        for (name, given) in settings {
            var value = given
            // Text five times the limit can't come within it in any
            // spelling: refused before it is decoded.
            if case .text(let text) = given, text.utf16.count > 5 * LampDesignRenderer.longestAttribute {
                throw ToolError.badSetting("‘\(name.prefix(40))’ is over \(LampDesignRenderer.longestAttribute) characters.")
            }
            // A data URL in one spelling, whichever way it came: the MCP
            // SDK reads one as data, the command line keeps its text
            // (Codex, round 4 on item 6).
            if case .text(let text) = given, let canonical = canonicalDataURL(text) { value = .text(canonical) }
            checked[name] = value
            guard name.range(of: LampDesignRenderer.namePattern, options: .regularExpression) != nil else {
                throw ToolError.badSetting("‘\(name.prefix(40))’ isn't a name of 1 to 40 letters, digits, dashes or underscores.")
            }
            switch value {
            case .number(let number) where !number.isFinite:
                throw ToolError.badSetting("‘\(name)’ isn't a finite number.")
            case .text(let text) where text.count > LampDesignRenderer.longestAttribute:
                throw ToolError.badSetting("‘\(name)’ is over \(LampDesignRenderer.longestAttribute) characters.")
            default: continue
            }
        }
        return checked
    }

    /// `text` as a data URL in one spelling, `data:<type>;base64,<data>`,
    /// where it is one as the MCP SDK reads one (RFC 2397: a media type,
    /// then optionally a charset, then optionally `base64`); nil otherwise.
    static func canonicalDataURL(_ text: String) -> String? {
        guard text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") else { return nil }
        let header = text[text.index(text.startIndex, offsetBy: 5)..<comma]
        let encoded = String(text[text.index(after: comma)...])
        var parts = header.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let media = parts.isEmpty ? "" : parts.removeFirst()
        var charset: String?
        if let first = parts.first, first.hasPrefix("charset="), first.count > "charset=".count {
            charset = String(first.dropFirst("charset=".count))
            parts.removeFirst()
        }
        if parts.first == "base64" { parts.removeFirst() }
        guard parts.isEmpty, !media.contains(",") else { return nil }
        var type = media.isEmpty ? "text/plain" : media
        if let charset, type.hasPrefix("text/") { type += ";charset=\(charset)" }
        let data: Data?
        if text.contains(";base64,") {
            data = Data(base64Encoded: encoded)
        } else {
            data = encoded.removingPercentEncoding?.data(using: .utf8)
        }
        guard let data else { return nil }
        return "data:\(type);base64,\(data.base64EncodedString())"
    }

    /// The theme and size to draw in: a deck's, its slide's own theme laid
    /// over it and the slide's own ground where it has them, at the deck's
    /// aspect; or a theme given, widescreen.
    static func theme(
        for source: Source, in workspace: URL
    ) throws -> (LampPresentationTheme, LampDesignRenderer.Size) {
        switch source {
        case .theme(let theme):
            return (theme, .widescreen)
        case .deck(let path, let number):
            // A deck at the workspace's top only, for now, before anything is
            // read or written: in a subfolder, the deck tools and
            // `--render-deck` would look for the still in different places
            // (Codex, round 4 on item 6; the plan's follow-ups).
            guard !path.contains("/") else { throw ToolError.deckNotAtTop(path) }
            let deck: LampPresentationDeck
            do {
                deck = try LampPresentationDeckStore.decodeUnvalidated(try LampDeckTools.deckFile(path, in: workspace))
            } catch let refusal as LampDeckTools.DeckFileRefusal {
                throw refusal
            } catch {
                throw LampDeckTools.ToolError.undecodableDeck(error.localizedDescription)
            }
            let size: LampDesignRenderer.Size = deck.aspectRatio == .widescreen ? .widescreen : .standard
            guard let number else { return (deck.theme, size) }
            // Range-checked before any arithmetic: `Int.min - 1` traps
            // (Codex, round 2 on item 6).
            guard number >= 1, number <= deck.slides.count else {
                throw LampDeckTools.ToolError.noSuchSlide(number, deck.slides.count)
            }
            return theme(of: deck.slides[number - 1], in: deck)
        }
    }

    /// The theme and size `slide` of `deck` draws a design in: the slide's
    /// own theme over the deck's, and its own ground.
    static func theme(
        of slide: LampPresentationSlide, in deck: LampPresentationDeck
    ) -> (LampPresentationTheme, LampDesignRenderer.Size) {
        var theme = slide.drawnTheme(over: deck.theme)
        if let ground = slide.backgroundColor, LampPresentationColor(hex: ground) != nil {
            theme.backgroundColor = ground
        }
        return (theme, deck.aspectRatio == .widescreen ? .widescreen : .standard)
    }

    /// What `render_deck` says of each slide whose design is stale (core
    /// record 0130), by its number from 1: drawn again from its page in
    /// `workspace`, in the slide's theme and size with the settings it was
    /// given, writing nothing, a fingerprint other than the design's `with`
    /// says its still no longer is what the page draws; a page that isn't
    /// there, that the still can't be checked. A kit page is drawn from the
    /// kit, so is checked whatever the workspace holds (record 0135). Slides not in `numbers`, a
    /// design with no page or no `with`, and a page that can't be drawn
    /// are said nothing of here: the validators speak of the design's shape.
    /// Nothing is drawn again by itself: the still is drawn as stored.
    /// Cancelled, it stops and throws `CancellationError`, asking no more
    /// drawings (Codex, round 3 on item 8).
    @MainActor
    public static func staleNotes(
        in deck: LampPresentationDeck, numbers: [Int], workspace: URL?,
        budget: Duration = .seconds(120), session: () async throws -> LampDesignRenderer
    ) async throws -> [Int: String] {
        var notes: [Int: String] = [:]
        // All the drawing a call may spend: past it, a slide still to be
        // drawn is said not checked, and the previews already drawn are
        // returned. Pages that never ready, a slide each, could otherwise
        // outlast the tool's own time limit and lose every preview (Codex,
        // round 9 on item 8).
        let started = ContinuousClock.now
        // What each distinct drawing gave, its fingerprint or nil where the
        // page couldn't be drawn: slides sharing a page, theme, size and
        // settings are drawn once a call, so a deck of one template, or one
        // page that never readies, costs one drawing, not one a slide
        // (Codex, round 7 on item 8).
        // Keyed by the inputs' exact bytes: two settings Swift's `String`
        // holds equal, `é` composed and decomposed, are two drawings to a
        // fingerprint that hashes bytes (Codex, round 8 on item 8).
        var drawnBefore: [Data: String?] = [:]
        var kitTemplateNotes: [String: String] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for number in numbers where deck.slides.indices.contains(number - 1) {
            try Task.checkCancellation()
            let slide = deck.slides[number - 1]
            guard let design = slide.design, let page = design.page,
                  LampPresentationDeckValidator.isSafeAssetPath(page), let with = design.drawn?.with else { continue }
            // A kit page is drawn from the kit alone, whatever the
            // workspace holds, and with none (record 0135; Codex, on item
            // 10's third commit); a workspace page only in its workspace.
            let kitPage = LampDesignRenderer.isKitPage(page)
            if !kitPage {
                guard let workspace else { continue }
                guard FileManager.default.fileExists(atPath: workspace.appendingPathComponent(page).path) else {
                    notes[number] = "This slide's design was drawn by ‘\(page)’, which isn't in the workspace, so whether "
                        + "its still is current can't be checked; it is drawn as stored."
                    continue
                }
            }
            let (theme, size) = theme(of: slide, in: deck)
            let settings = (design.settings ?? [:]).mapValues { setting -> LampDesignRenderer.Value in
                switch setting {
                case .bool(let on): .bool(on)
                case .number(let number): .number(number)
                case .text(let text): .text(text)
                }
            }
            guard let applied = try? checkedSettings(settings) else { continue }
            var key = Data(page.utf8)
            for part in [(try? encoder.encode(theme)) ?? Data(), Data("\(size)".utf8), (try? encoder.encode(applied)) ?? Data()] {
                key.append(0x1F)
                key.append(part)
            }
            // What a kit template said once is said of every slide naming
            // it, before the budget is asked: missing or damaged is the
            // template's, whatever the slide (Codex round 3 on item 10's
            // third commit).
            if kitPage, let said = kitTemplateNotes[page] {
                notes[number] = said
                continue
            }
            let fingerprint: String?
            if let known = drawnBefore[key] {
                fingerprint = known
            } else if ContinuousClock.now - started >= budget {
                notes[number] = "Lamp ran out of time to check whether this slide's design is stale, so it is drawn "
                    + "as stored; render the deck again with fewer slides to check it."
                continue
            } else {
                let renderer: LampDesignRenderer
                do {
                    renderer = try await session()
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    continue
                }
                // The drawing races what is left of the budget, so one
                // begun near its end can't outlast it, waiting for the
                // renderer or for a page that never readies (Codex, on
                // round 9's fix). Cut short, the slide is said not checked.
                enum Outcome: Sendable { case drawn(String), failed, noKitPage, damagedKitPage(String), outOfTime }
                let remaining = budget - (ContinuousClock.now - started)
                let outcome = try await withThrowingTaskGroup(of: Outcome.self) { group in
                    group.addTask { @MainActor in
                        do {
                            return .drawn(try await renderer.render(
                                page: page, in: workspace ?? URL(fileURLWithPath: "/var/empty"), size: size, theme: theme,
                                settings: applied
                            ).fingerprint)
                        } catch LampDesignRenderer.RenderError.notAPage where kitPage {
                            // A template this Lamp's kit doesn't list.
                            return .noKitPage
                        } catch LampDesignRenderer.RenderError.kitPageDamaged(let why) where kitPage {
                            return .damagedKitPage(why)
                        } catch {
                            // A page that can't be drawn is said nothing of;
                            // a cancellation ends the race.
                            if error is CancellationError || Task.isCancelled { throw CancellationError() }
                            return .failed
                        }
                    }
                    group.addTask {
                        try await Task.sleep(for: remaining)
                        return .outOfTime
                    }
                    defer { group.cancelAll() }
                    return try await group.next() ?? .failed
                }
                if Task.isCancelled { throw CancellationError() }
                switch outcome {
                case .drawn(let drawn):
                    fingerprint = drawn
                case .failed:
                    fingerprint = nil
                case .noKitPage:
                    notes[number] = "This slide's design was drawn by Lamp's template ‘\(page)’, which this Lamp's kit "
                        + "doesn't have, so whether its still is current can't be checked; it is drawn as stored."
                    kitTemplateNotes[page] = notes[number]
                    continue
                case .damagedKitPage(let why):
                    notes[number] = "This slide's design was drawn by Lamp's template ‘\(page)’, which can't be read "
                        + "here (\(why)), so whether its still is current can't be checked; it is drawn as stored."
                    kitTemplateNotes[page] = notes[number]
                    continue
                case .outOfTime:
                    notes[number] = "Lamp ran out of time to check whether this slide's design is stale, so it is "
                        + "drawn as stored; render the deck again with fewer slides to check it."
                    continue
                }
                drawnBefore[key] = .some(fingerprint)
            }
            guard let fingerprint else { continue }
            if fingerprint != with {
                // render_design works only in a writing's workspace: with
                // none, it is said where to go (Codex, on item 10's third
                // commit).
                notes[number] = "This slide's design is stale: its page, a file it reads, its settings or the slide's "
                    + "theme have changed since its still was drawn. Lamp draws the still as stored; "
                    + (workspace == nil ? "from a writing's workspace, run " : "run ")
                    + "render_design on ‘\(page)’ again and paste its use."
            }
        }
        return notes
    }

    /// A theme from its JSON: a deck theme's shape, its `id` optional.
    public static func theme(fromJSON data: Data) throws -> LampPresentationTheme {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ToolError.badTheme("it isn't a JSON object")
        }
        if object["id"] == nil { object["id"] = "design" }
        do {
            return try JSONDecoder().decode(
                LampPresentationTheme.self, from: try JSONSerialization.data(withJSONObject: object)
            )
        } catch {
            throw ToolError.badTheme(error.localizedDescription)
        }
    }

    /// Run, for tests, between the drawing and the still's writing: where a
    /// folder can be swapped under the page.
    @TaskLocal static var afterDrawing: (@Sendable () -> Void)?

    /// The page's folder, reached from the workspace a folder at a time, no
    /// step a link, and held open.
    final class PageFolder {
        let path: String
        let handle: Int32

        init(page: String, in workspace: URL) throws {
            // A kit page's still goes into the workspace's Assets, where a
            // design's still is kept (record 0135; Codex, on item 10's third
            // commit).
            let kitPage = LampDesignRenderer.isKitPage(page)
            path = kitPage ? LampDesignRenderer.assets : (page as NSString).deletingLastPathComponent
            let root = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { throw ToolError.stillNotWritten("the workspace can't be opened") }
            defer { close(root) }
            // A page whose folder isn't reached is no page, as the renderer
            // would say.
            // A workspace with no Assets yet is given one for a kit page's
            // still, as a page's own folder holds the page (Codex, on item
            // 10's third commit); one that is a link is still refused below.
            if kitPage, mkdirat(root, path, 0o755) != 0, errno != EEXIST {
                throw ToolError.stillNotWritten("the workspace's Assets folder can't be made")
            }
            guard kitPage || page.hasPrefix(LampDesignRenderer.assets + "/"),
                  let handle = try? LampWorkspaceFiles.openPlainFolder(path, in: root)
            else { throw LampDesignRenderer.RenderError.notAPage(page) }
            self.handle = handle
        }

        deinit { close(handle) }

        /// Whether the page's path in `workspace` still names this folder,
        /// reached the same way.
        func isStill(in workspace: URL) -> Bool {
            let root = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { return false }
            defer { close(root) }
            guard let now = try? LampWorkspaceFiles.openPlainFolder(path, in: root) else { return false }
            defer { close(now) }
            var held = stat()
            var named = stat()
            return fstat(handle, &held) == 0 && fstat(now, &named) == 0
                && held.st_dev == named.st_dev && held.st_ino == named.st_ino
        }
    }

    /// The quality a design's still is written at.
    static let stillQuality = 0.9

    /// `image` as a design's still is written: a JPEG at the slide's size, at
    /// `stillQuality`. What the template matrix judges, so it judges the
    /// bytes a deck holds (core record 0124, amended).
    @MainActor
    static func stillJPEG(_ image: CGImage, size: LampDesignRenderer.Size) throws -> Data {
        try LampAnimationRenderer.jpeg(image, width: size.width, height: size.height, quality: stillQuality)
    }

    /// Writes `image` as a JPEG into `folder`, the page's, held open since
    /// the drawing began, named after the page and the first eight hex
    /// digits of the JPEG's SHA-256 (`writeStill`); only while the page's
    /// path still names that folder. Returns its path in the workspace.
    @MainActor
    static func write(
        _ image: CGImage, besidePage page: String, into folder: PageFolder, in workspace: URL,
        size: LampDesignRenderer.Size
    ) throws -> String {
        let name = try writeStill(image, stem: stillStem(of: page), size: size, into: folder.handle) {
            guard folder.isStill(in: workspace) else {
                throw ToolError.stillNotWritten("the page's folder was moved or replaced while it was drawn")
            }
        }
        return folder.path.isEmpty ? name : "\(folder.path)/\(name)"
    }

    /// What a still drawn from `page` is named after: the page's own name,
    /// a kit page's its template's.
    public static func stillStem(of page: String) -> String {
        ((page as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Writes `image` as a design's still into the open folder `folder`:
    /// a JPEG at `size` (`stillJPEG`), named `<stem>-<8 hex>.jpg`, the first
    /// eight hex digits of its bytes' SHA-256, so a still is named by what
    /// it is. `render_design` writes its stills so, beside the page, and
    /// Studio its own, into the library (`LampStudioStill`): one encoder
    /// and one name for both (the slide design layer plan's item 10).
    /// `checking` runs once the still is named, before it is placed, and
    /// may refuse. Returns its name.
    ///
    /// A still is never written over another: a file already there under
    /// its name with the same bytes is the still, and one with other bytes,
    /// eight hex digits being shared by two pictures, is left alone and the
    /// still named by sixteen, then by all of them. A deck's picture is the
    /// same file at its path for good, and sync trusts it to be (core record
    /// 0007; Codex, on item 10's fourth commit).
    @MainActor
    static func writeStill(
        _ image: CGImage, stem: String, size: LampDesignRenderer.Size, into folder: Int32,
        checking: () throws -> Void = {}
    ) throws -> String {
        let bytes = try stillJPEG(image, size: size)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try checking()
        for digits in [8, 16, digest.count] {
            let name = "\(stem)-\(digest.prefix(digits)).jpg"
            switch holds(name, bytes, in: folder) {
            case true?:
                return name
            case false?:
                continue
            case nil:
                // Placed only where the name is still free: a file another
                // writer put there meanwhile is never replaced, but read
                // again (Codex round 2 on item 10's fourth commit).
                beforePlacingStill?()
                if try place(bytes, as: name, in: folder) { return name }
                if holds(name, bytes, in: folder) == true { return name }
            }
        }
        throw ToolError.stillNotWritten("another file holds every name this still could take")
    }

    /// Run, for tests, once a still's name is found free and before it is
    /// placed there.
    @TaskLocal static var beforePlacingStill: (@Sendable () -> Void)?

    /// Whether the file `name` in `folder` holds `bytes`: nil where there is
    /// none; false where something else is there, a file of other bytes or
    /// not a plain file. A file of another length is told apart by its
    /// length, and none is read past `bytes`' length and one more (Codex
    /// round 2 on item 10's fourth commit).
    private static func holds(_ name: String, _ bytes: Data, in folder: Int32) -> Bool? {
        var status = stat()
        guard fstatat(folder, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        guard (status.st_mode & S_IFMT) == S_IFREG, status.st_size == off_t(bytes.count) else { return false }
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        return (try? handle.read(upToCount: bytes.count + 1)) == bytes
    }

    /// Writes `bytes` into `folder` as `name` only if no file is there:
    /// staged under a name of its own and renamed with `RENAME_EXCL`. True
    /// where placed; false where the name was taken first.
    private static func place(_ bytes: Data, as name: String, in folder: Int32) throws -> Bool {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { throw LampAnimationRenderer.RenderError.outputMoved }
        let staged = ".\(name).\(UUID().uuidString)"
        let file = openat(folder, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw ToolError.stillNotWritten(String(cString: strerror(errno))) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
        } catch {
            unlinkat(folder, staged, 0)
            throw ToolError.stillNotWritten(error.localizedDescription)
        }
        if renameatx_np(folder, staged, folder, name, UInt32(RENAME_EXCL)) == 0 { return true }
        let failure = errno
        unlinkat(folder, staged, 0)
        guard failure == EEXIST else { throw ToolError.stillNotWritten(String(cString: strerror(failure))) }
        return false
    }
}

/// One drawing of a slide's design, as Studio asked for it and as it came
/// back: the page, the settings and the look it was drawn for, the still
/// written, its fingerprint and the frames the page reported. A plain value,
/// so what happens to the deck when it lands is decided with no WebKit.
public struct LampStudioDrawing: Equatable, Sendable {
    public var slideID: String
    public var page: String
    public var settings: [String: LampPresentationSlideDesign.Setting]
    public var theme: LampPresentationTheme
    public var size: LampDesignRenderer.Size
    public var still: String
    public var with: String
    public var frames: [LampPresentationFrame]

    public init(
        slideID: String, page: String, settings: [String: LampPresentationSlideDesign.Setting],
        theme: LampPresentationTheme, size: LampDesignRenderer.Size, still: String, with: String,
        frames: [LampPresentationFrame]
    ) {
        self.slideID = slideID
        self.page = page
        self.settings = settings
        self.theme = theme
        self.size = size
        self.still = still
        self.with = with
        self.frames = frames
    }
}

/// Where Studio writes a design's still (the slide design layer plan's item
/// 10): into the library's `Presentations/Assets`, where a deck's pictures
/// are, by `render_design`'s encoder and naming (`LampDesignTool.writeStill`),
/// so the same drawing is the same file whichever wrote it.
public enum LampStudioStill {
    /// Writes `image`, drawn from `page` at `size`, into `assets`, the
    /// library's `Assets` folder, making it where it is missing. Returns
    /// the still's path as a deck names it, `Assets/<template>-<8 hex>.jpg`.
    @MainActor
    public static func write(
        _ image: CGImage, page: String, size: LampDesignRenderer.Size, assets: URL
    ) throws -> String {
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let folder = open(assets.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else {
            throw LampDesignTool.ToolError.stillNotWritten("the library's Assets folder can't be opened")
        }
        defer { close(folder) }
        let name = try LampDesignTool.writeStill(image, stem: LampDesignTool.stillStem(of: page), size: size, into: folder)
        return "\(LampPresentationDeckStore.assetsDirectoryName)/\(name)"
    }
}

/// How Studio writes a design into a deck (the slide design layer plan's
/// item 10): whole, once its drawing lands, so the deck only ever holds a
/// design whose still was drawn from its settings.
public enum LampStudioDesign {
    /// `deck` with `drawing` written on its slide, or nil, leaving the deck
    /// alone, where the slide went or it no longer asks for what was drawn:
    /// another page or other settings asked (`page`, `settings`, Studio's
    /// asked value), or a theme, ground or shape other than the one it was
    /// drawn in. Written through core's `write(design:altText:)`, so a
    /// frameless drawing gains the old phone's background block and a framed
    /// one loses it; its frames merged with the slide's (`mergedFrames`).
    public static func applying(
        _ drawing: LampStudioDrawing, to deck: LampPresentationDeck,
        asking page: String, settings: [String: LampPresentationSlideDesign.Setting], altText: String
    ) -> LampPresentationDeck? {
        guard sameBytes(drawing.page, page), sameBytes(drawing.settings, settings),
              let index = deck.slides.firstIndex(where: { $0.id == drawing.slideID })
        else { return nil }
        let slide = deck.slides[index]
        let (theme, size) = LampDesignTool.theme(of: slide, in: deck)
        guard sameBytes(theme, drawing.theme), size == drawing.size else { return nil }
        var edited = deck
        let frames = mergedFrames(
            page: drawing.frames, drawnBefore: slide.design?.drawn?.frames ?? [],
            current: slide.composition?.frames ?? []
        )
        edited.slides[index].composition = frames.isEmpty ? nil : LampPresentationComposition(frames: frames)
        edited.slides[index].write(
            design: LampPresentationSlideDesign(
                page: drawing.page, settings: drawing.settings.isEmpty ? nil : drawing.settings, still: drawing.still,
                drawn: .init(with: drawing.with, frames: drawing.frames)
            ),
            altText: altText
        )
        return edited
    }

    /// Whether two inputs are the same bytes, as the page is handed them and
    /// the fingerprint hashes them: Swift's `String` holds `é` composed and
    /// decomposed equal, and a page may draw them apart (Codex, on item 10's
    /// first commit).
    static func sameBytes<Value: Encodable>(_ a: Value, _ b: Value) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let left = try? encoder.encode(a), let right = try? encoder.encode(b) else { return false }
        return left == right
    }

    /// The slide's frames once a drawing lands: each frame the page drew,
    /// at the page's geometry, its other fields the page's unless the
    /// author changed them since the last drawing (`current` against
    /// `drawnBefore`), and then the author's; a frame the page drew before
    /// and no longer does goes; one the author added, which the page never
    /// drew, stays, after the page's.
    public static func mergedFrames(
        page: [LampPresentationFrame], drawnBefore: [LampPresentationFrame], current: [LampPresentationFrame]
    ) -> [LampPresentationFrame] {
        func byName(_ frames: [LampPresentationFrame]) -> [String: LampPresentationFrame] {
            Dictionary(frames.compactMap { frame in frame.trimmedName.map { ($0, frame) } }, uniquingKeysWith: { first, _ in first })
        }
        let before = byName(drawnBefore), now = byName(current)
        var merged: [LampPresentationFrame] = page.map { drawn in
            guard let name = drawn.trimmedName, let base = before[name], let ours = now[name] else { return drawn }
            var frame = drawn
            func keep<Value: Equatable>(_ field: WritableKeyPath<LampPresentationFrame, Value>) {
                if ours[keyPath: field] != base[keyPath: field] { frame[keyPath: field] = ours[keyPath: field] }
            }
            keep(\.align)
            keep(\.anchor)
            keep(\.size)
            keep(\.ink)
            keep(\.backing)
            keep(\.rule)
            keep(\.type)
            return frame
        }
        let drawnNames = Set(page.compactMap(\.trimmedName))
        merged += current.filter { frame in
            guard let name = frame.trimmedName else { return false }
            return !drawnNames.contains(name) && before[name] == nil
        }
        return merged
    }
}

/// Studio's redraws of its designs, latest wins, with no clock (the slide
/// design layer plan's item 10): a slide has at most one drawing in flight
/// and one waiting; a newer ask replaces the one waiting, so a drag of ten
/// steps draws at most twice, its first and its last. A drawing that lands
/// starts the slide's waiting one. Asked for every design at once, as a
/// theme edit asks, the selected slide's comes first. A plain value: what
/// is drawn when is decided here, and the drawing itself elsewhere.
public struct LampStudioRedraws<Request: Equatable & Sendable>: Sendable {
    private var inFlight: [String: Request] = [:]
    private var waiting: [String: Request] = [:]
    /// A batch held back behind the selected slide's redraw, which waits
    /// for that slide's drawing in flight, so the selected slide's is still
    /// the first to start (Codex, on item 10's second commit).
    private var held: (holder: String, requests: [(slideID: String, request: Request)])?

    public init() {}

    /// Asks for `request` on slide `slideID`: what to draw now, where none
    /// is in flight for it; else nil, the request waiting in place of any
    /// that was.
    public mutating func ask(_ request: Request, for slideID: String) -> Request? {
        guard inFlight[slideID] == nil else {
            waiting[slideID] = request
            return nil
        }
        inFlight[slideID] = request
        return request
    }

    /// Asks for each of `requests` at once, the slide `selected` first:
    /// what to draw now, in that order. Where the selected slide is
    /// already drawing, its redraw waits for that drawing and the rest wait
    /// with it, starting once it does.
    public mutating func askAll(_ requests: [(slideID: String, request: Request)], selected: String?) -> [Request] {
        let mine = requests.filter { $0.slideID == selected }, others = requests.filter { $0.slideID != selected }
        if let selected, let first = mine.last, inFlight[selected] != nil {
            waiting[selected] = first.request
            held = (selected, (held?.requests ?? []) + others)
            return []
        }
        return (mine + others).compactMap { ask($0.request, for: $0.slideID) }
    }

    /// The slide's drawing in flight has landed, applied or not: what to
    /// draw next, in order: its waiting request, if any, then any batch
    /// held behind it.
    public mutating func landed(for slideID: String) -> [Request] {
        inFlight[slideID] = nil
        var next: [Request] = []
        if let waited = waiting.removeValue(forKey: slideID) {
            inFlight[slideID] = waited
            next.append(waited)
        }
        return next + released(by: slideID)
    }

    /// The slide is gone: nothing more is drawn for it, and its drawing in
    /// flight, when it lands, starts nothing. What to draw now: any batch
    /// held behind it.
    public mutating func forget(_ slideID: String) -> [Request] {
        waiting[slideID] = nil
        return released(by: slideID)
    }

    private mutating func released(by slideID: String) -> [Request] {
        guard let batch = held, batch.holder == slideID else { return [] }
        held = nil
        return batch.requests.compactMap { ask($0.request, for: $0.slideID) }
    }

    /// Whether the slide has a drawing in flight or waiting, for Studio to
    /// show that its still is being drawn.
    public func isDrawing(_ slideID: String) -> Bool {
        inFlight[slideID] != nil || waiting[slideID] != nil
    }
}
