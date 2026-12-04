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
extension LampDesignTool {
    /// Where the theme comes from.
    public enum Source: Sendable, Equatable {
        /// The deck file at this path in the workspace, and the slide whose
        /// own theme is laid over the deck's, numbered from 1; the deck's
        /// own where no slide is given. The size follows the deck's aspect.
        /// A deck finds its pictures beside it, so the page is in the
        /// `Assets` beside the deck, and its still is written there.
        case deck(path: String, slide: Int?)
        /// A theme given whole, drawn widescreen.
        case theme(LampPresentationTheme)
    }

    public struct Request: Sendable, Equatable {
        /// The page, relative to the workspace, under the `Assets` beside the
        /// deck (the workspace's own, with a theme), or a kit page.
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
        /// Where the still was written, relative to the workspace; `use`
        /// names it as the deck does, from the deck's folder.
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
        // The deck's folder, before anything is read or written: a deck finds
        // its pictures beside it, so a page drawn for it is in the Assets
        // beside it and its still goes there. `page` is the page as the deck
        // names it, from that folder, in its Assets: nothing else of the
        // folder, a kit template's name included, is taken for it. Compared
        // by scalars, so the folder is the bytes the deck's path gave.
        // A safe asset path, before anything else reads it: the checks
        // below read its slashes by characters, which the gate makes the
        // ones a walk splits at.
        guard LampPresentationDeckValidator.isSafeAssetPath(request.page) else {
            throw LampDesignRenderer.RenderError.notAPage(request.page)
        }
        var deckFolder = ""
        if case .deck(let path, _) = request.source { deckFolder = LampWorkspaceFiles.folder(ofDeckAt: path) }
        var page = request.page
        if !deckFolder.isEmpty, !LampDesignRenderer.isKitPage(request.page) {
            let folder = (deckFolder + "/").unicodeScalars
            guard request.page.unicodeScalars.starts(with: folder + (LampDesignRenderer.assets + "/").unicodeScalars) else {
                throw ToolError.pageNotBesideDeck(page: request.page, folder: deckFolder)
            }
            page = String(String.UnicodeScalarView(request.page.unicodeScalars.dropFirst(folder.count)))
        }
        // Directly in Assets, before anything is read or written: its still
        // goes beside it, and only Assets' own files sync (Codex, round 5
        // on item 6).
        let inAssets = page.hasPrefix(LampDesignRenderer.assets + "/")
            ? String(page.dropFirst(LampDesignRenderer.assets.count + 1)) : page
        if page.hasPrefix(LampDesignRenderer.assets + "/"), inAssets.contains("/") {
            throw ToolError.pageNotInAssets(request.page)
        }
        let applied = try checkedSettings(request.settings)
        let (theme, size) = try theme(for: request.source, in: workspace)
        // The page's folder held open from the start, as the animation
        // renderer holds its own: the still goes into this folder, and
        // only while the page's path still names it (Codex, round 2).
        let folder = try PageFolder(page: page, in: workspace, deckFolder: deckFolder)
        let drawn = try await session.render(
            page: page, in: workspace, folder: deckFolder, size: size, theme: theme, settings: applied
        )
        afterDrawing?()
        // Where it was written, in the workspace, and as the deck names it,
        // from its folder.
        let still = try write(drawn.still, besidePage: page, into: folder, in: workspace, size: size)
        let stillAsNamed = LampWorkspaceFiles.path(
            String(still.unicodeScalars.split(separator: "/").last.map { String(String.UnicodeScalarView($0)) } ?? still),
            besideDeckIn: folder.besideDeck
        )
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
                let composition = LampPresentationComposition(frames: deckFrames(of: drawn.frames))
                let design = LampPresentationSlideDesign(
                    page: page,
                    settings: designSettings(of: applied),
                    still: stillAsNamed,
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
    background block naming that drawing's still, the page's name and eight or sixteen hex digits as a .jpg beside it; then \
    set the new design, and add a background block only where use gives one.
    """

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
        in deck: LampPresentationDeck, numbers: [Int], workspace: URL?, folder: String = "",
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
            // A workspace page is beside the deck, in its folder.
            let pageInWorkspace = kitPage ? page : LampWorkspaceFiles.path(page, besideDeckIn: folder)
            if !kitPage {
                guard let workspace else { continue }
                // Reached as the renderer reaches it, through no link.
                guard LampWorkspaceFiles.exists(pageInWorkspace, in: workspace) else {
                    notes[number] = "This slide's design was drawn by ‘\(pageInWorkspace)’, which isn't in the workspace, so "
                        + "whether its still is current can't be checked; it is drawn as stored."
                    continue
                }
            }
            let (theme, size) = theme(of: slide, in: deck)
            let settings = pageValues(of: design.settings ?? [:])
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
                                page: page, in: workspace ?? URL(fileURLWithPath: "/var/empty"), folder: folder,
                                size: size, theme: theme, settings: applied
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
                    + "render_design on ‘\(pageInWorkspace)’ again and paste its use."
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
        /// Its path in the workspace.
        let path: String
        /// Its path as the deck names it, from the deck's folder.
        let besideDeck: String
        let handle: Int32

        init(page: String, in workspace: URL, deckFolder: String = "") throws {
            // A kit page, drawn from the kit alone, has no folder of its own
            // here, so its still goes into the Assets beside the deck, where
            // a design's still is kept (Codex, on item 10's third commit).
            let kitPage = LampDesignRenderer.isKitPage(page)
            besideDeck = kitPage ? LampDesignRenderer.assets : (page as NSString).deletingLastPathComponent
            path = LampWorkspaceFiles.path(besideDeck, besideDeckIn: deckFolder)
            let root = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { throw ToolError.stillNotWritten("the workspace can't be opened") }
            defer { close(root) }
            // A page whose folder isn't reached is no page, as the renderer
            // would say.
            // A deck's folder with no Assets yet is given one for a kit page's
            // still, as a page's own folder holds the page (Codex, on item
            // 10's third commit); one that is a link is still refused below,
            // and the deck's folder is reached as any folder is.
            if kitPage {
                guard let beside = deckFolder.isEmpty ? dup(root) : try? LampWorkspaceFiles.openPlainFolder(deckFolder, in: root),
                      beside >= 0
                else { throw ToolError.stillNotWritten("the deck's folder can't be opened") }
                defer { close(beside) }
                if mkdirat(beside, LampDesignRenderer.assets, 0o755) != 0, errno != EEXIST {
                    throw ToolError.stillNotWritten(deckFolder.isEmpty
                        ? "the workspace's Assets folder can't be made" : "the Assets folder beside the deck can't be made")
                }
            }
            guard kitPage || (LampPresentationDeckValidator.isSafeAssetPath(page) && page.hasPrefix(LampDesignRenderer.assets + "/")),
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

    /// Writes `image` as a JPEG into `folder`, the page's, held open since
    /// the drawing began, named after the page and the first sixteen hex
    /// digits of the JPEG's SHA-256 (`writeStill`, core record 0136); only while the page's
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

}
