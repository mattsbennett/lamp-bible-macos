import CoreGraphics
import CryptoKit
import Foundation
import LampCore
import Observation

/// A slide design's drawings (the slide design layer plan's items 6 and 10):
/// what `render_design` (`DesignToolSupport.swift`) and Slide Studio share,
/// so the two write a design's still, its frames and its settings alike. In
/// the app and in `lamp-mcp` both; the tool itself is `lamp-mcp`'s.
public enum LampDesignTool {
    public enum ToolError: Error, LocalizedError, Equatable {
        case badSetting(String)
        case badTheme(String)
        case pageNotBesideDeck(page: String, folder: String)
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
            case .pageNotBesideDeck(let page, let folder):
                "‘\(page.prefix(200))’ isn't in the Assets folder beside the deck, ‘\(folder.prefix(200))/Assets’. A deck "
                    + "finds its pictures beside it, so a page drawn for it, and the still written beside the page, go "
                    + "there. Nothing was drawn or written."
            }
        }
    }

    /// A drawing's frames as a deck's: each at its content box, with what
    /// the page said of it. `use`'s composition, and Studio's.
    public static func deckFrames(of frames: [LampDesignRenderer.Frame]) -> [LampPresentationFrame] {
        frames.map { frame in
            LampPresentationFrame(
                name: frame.name, x: frame.content.x, y: frame.content.y, width: frame.content.width,
                height: frame.content.height, align: frame.align, anchor: frame.anchor, size: frame.size, ink: frame.ink,
                rule: frame.rule, type: frame.scale.map { LampPresentationTypeTokens(scale: $0) }, sizeWith: frame.sizeWith
            )
        }
    }

    /// A design's settings as the page is given them.
    public static func pageValues(of settings: [String: LampPresentationSlideDesign.Setting]) -> [String: LampDesignRenderer.Value] {
        settings.mapValues { setting in
            switch setting {
            case .bool(let on): .bool(on)
            case .number(let number): .number(number)
            case .text(let text): .text(text)
            }
        }
    }

    /// What the page was given, as a design keeps it.
    public static func designSettings(of values: [String: LampDesignRenderer.Value]) -> [String: LampPresentationSlideDesign.Setting] {
        values.mapValues { value in
            switch value {
            case .bool(let on): .bool(on)
            case .number(let number): .number(number)
            case .text(let text): .text(text)
            }
        }
    }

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

    /// The theme and size `slide` of `deck` draws a design in: the slide's
    /// own theme over the deck's, and its own ground.
    public static func theme(
        of slide: LampPresentationSlide, in deck: LampPresentationDeck
    ) -> (LampPresentationTheme, LampDesignRenderer.Size) {
        var theme = slide.drawnTheme(over: deck.theme)
        if let ground = slide.backgroundColor, LampPresentationColor(hex: ground) != nil {
            theme.backgroundColor = ground
        }
        return (theme, deck.aspectRatio == .widescreen ? .widescreen : .standard)
    }

    /// The quality a design's still is written at.
    static let stillQuality = 0.9

    /// `image` as a design's still is written: a JPEG at the slide's size, at
    /// `stillQuality`. What the template matrix judges, so it judges the
    /// bytes a deck holds (core record 0124, amended).
    nonisolated static func stillJPEG(_ image: CGImage, size: LampDesignRenderer.Size) throws -> Data {
        try LampAnimationRenderer.jpeg(image, width: size.width, height: size.height, quality: stillQuality)
    }

    /// What a still drawn from `page` is named after: the page's own name,
    /// a kit page's its template's.
    public static func stillStem(of page: String) -> String {
        ((page as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Writes `image` as a design's still into the open folder `folder`: a
    /// JPEG at `size` (`stillJPEG`), named by `stillName`. `render_design`
    /// writes its stills so, beside the page, and Studio its own, into the
    /// library (`LampStudioStill`): one encoder and one name for both (the
    /// slide design layer plan's item 10). `checking` runs once the still is
    /// named, before it is placed, and may refuse. It is always placed,
    /// through the renderer's publisher, which stages it, checks for
    /// cancellation and renames it in, replacing what was there: under a
    /// name that stands for its bytes, that is the same picture (core record
    /// 0136). Returns its name. `hold`, where given, holds the name from the
    /// asset prune from before the file exists (core record 0137). Bound to
    /// no actor: Studio runs it off the main one (`LampStudioStill`).
    nonisolated static func writeStill(
        _ image: CGImage, stem: String, size: LampDesignRenderer.Size, into folder: Int32,
        holding hold: LampPresentationAssetHolds.Hold? = nil, checking: () throws -> Void = {}
    ) throws -> String {
        try writeStill(bytes: stillJPEG(image, size: size), stem: stem, into: folder, holding: hold, checking: checking)
    }

    /// `writeStill` for a still already encoded by `stillJPEG`.
    nonisolated static func writeStill(
        bytes: Data, stem: String, into folder: Int32,
        holding hold: LampPresentationAssetHolds.Hold? = nil, checking: () throws -> Void = {}
    ) throws -> String {
        let name = stillName(stem: stem, bytes: bytes)
        hold?.hold(names: [name])
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-design-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try bytes.write(to: scratch, options: .atomic)
        // Checked last, just before the still is placed (Codex, on the
        // fourth commit's ruling).
        try checking()
        try LampAnimationRenderer.publish([(scratch, name)], in: folder)
        return name
    }

    /// A still's name, a pure function of the page's name and the still's
    /// bytes (core record 0136): `<stem>-<16 hex>.jpg`, the stem lowercased
    /// and cut at a character so the whole name stays under 255 bytes, and
    /// the first sixteen hex digits of the bytes' SHA-256, 64 bits, so the
    /// name stands for the bytes.
    public static func stillName(stem: String, bytes: Data) -> String {
        let suffix = "-" + SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined() + ".jpg"
        var lowered = stem.lowercased()
        while lowered.utf8.count + suffix.utf8.count > 254 { lowered.removeLast() }
        return lowered + suffix
    }
}

/// Where Studio draws a design's page from (the slide design layer plan's
/// item 10, its eighth commit): the kit, the deck's own writing's workspace
/// on this Mac, or nowhere here. A workspace page is drawn with the library
/// as the renderer's workspace and the steps down to the writing's workspace
/// as its folder, so the renderer opens every step from the library to
/// `Assets` following no link, as it opens a workspace's own; a link is
/// followed only to find the library itself. Studio never looks in another
/// workspace for a page, nor takes the kit's in its place.
public enum LampStudioPage: Equatable, Sendable {
    /// A kit page, drawn from the kit alone.
    case kit
    /// A page in the writing's workspace at `folder`, steps from the
    /// library (`LampWritingWorkspace.steps(writingID:)`).
    case workspace(folder: String)
    /// Not drawn on this Mac, and why: the design is drawn as stored.
    case notHere(Absence)

    public enum Absence: Equatable, Sendable {
        /// The deck is from no writing.
        case noWriting
        /// Its writing has no workspace in this library.
        case noWorkspace
        /// The workspace holds no such page.
        case noPage
        /// A link is on the way to the page, or the page has a second name.
        case link

        /// What Studio's Design section says of it.
        public var sentence: String {
            switch self {
            case .noWriting:
                "This design’s page is in a writing’s workspace, and this deck is from no writing, so it is drawn as stored."
            case .noWorkspace:
                "This design’s page is in its writing’s workspace, which isn’t on this Mac, so it is drawn as stored."
            case .noPage:
                "This design’s page isn’t in its writing’s workspace on this Mac, so it is drawn as stored."
            case .link:
                "This design’s page is reached through a link, which Lamp doesn’t follow, so it is drawn as stored."
            }
        }
    }

    /// Why a design's page can't be drawn here, in a sentence: the design is
    /// drawn as stored.
    public struct NotHere: Error, LocalizedError, Equatable {
        public var absence: Absence
        public var errorDescription: String? { absence.sentence }
    }

    /// Whether Studio can draw the page here.
    public var isDrawable: Bool {
        if case .notHere = self { false } else { true }
    }

    /// Where `page`, a design's page in a deck from the writing `writingID`,
    /// is drawn from in the library at `library`. Each step is looked at as
    /// the renderer will open it, following no link: a probe, which the
    /// drawing's own walk repeats as it opens them. Nothing is moved or
    /// made: `LampWritingWorkspace.url` would move an earlier library's
    /// folder.
    public static func find(_ page: String, writingID: String?, library: URL?) -> LampStudioPage {
        if LampDesignRenderer.isKitPage(page) { return .kit }
        guard let writingID else { return .notHere(.noWriting) }
        guard let library else { return .notHere(.noWorkspace) }
        guard LampDesignRenderer.isWorkspacePage(page) else { return .notHere(.noPage) }
        let folder = LampWritingWorkspace.steps(writingID: writingID)
        // Links followed to find the library, and from there none.
        var current = open(library.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard current >= 0 else { return .notHere(.noWorkspace) }
        defer { close(current) }
        // Split on the slash scalar, as the kernel splits a path: by
        // characters, a writing whose ID starts with a combining mark would
        // join it to the slash before, and one `openat` take two steps,
        // following a link at the first (Codex, round 1 on item 10's eighth
        // commit).
        guard let toWorkspace = try? LampWorkspaceFiles.parts(of: folder),
              let inWorkspace = try? LampWorkspaceFiles.parts(of: page)
        else { return .notHere(.noPage) }
        // A step that isn't a plain folder: a link, or not there.
        func isLink(_ name: String) -> Bool {
            var status = stat()
            return fstatat(current, name, &status, AT_SYMLINK_NOFOLLOW) == 0 && (status.st_mode & S_IFMT) == S_IFLNK
        }
        for (index, step) in (toWorkspace + inWorkspace.dropLast()).enumerated() {
            let next = openat(current, step, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                if isLink(step) { return .notHere(.link) }
                return .notHere(index < toWorkspace.count ? .noWorkspace : .noPage)
            }
            close(current)
            current = next
        }
        let name = inWorkspace[inWorkspace.count - 1]
        if isLink(name) { return .notHere(.link) }
        do {
            let (file, _) = try LampWorkspaceFiles.openSoleFile(name, in: current)
            close(file)
        } catch .hardLink {
            return .notHere(.link)
        } catch {
            return .notHere(.noPage)
        }
        return .workspace(folder: folder)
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
    /// the still's path as a deck names it, `Assets/<template>-<16 hex>.jpg`.
    /// Encoded, hashed and written off the main actor, which keeps only the
    /// drawing (the slide design layer plan's item 10; Codex, on the fourth
    /// commit's ruling); a cancellation reaches the writing. `hold` holds
    /// the still from the asset prune from before it is written (core
    /// record 0137), for its owner to let go once a deck on screen names it.
    /// A write asked for by a task already cancelled never starts: its
    /// work, detached, could otherwise run to the end before the
    /// cancellation reached it, and place the still.
    public static func write(
        _ image: CGImage, page: String, size: LampDesignRenderer.Size, assets: URL,
        holding hold: LampPresentationAssetHolds.Hold? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let told = writing
        let work = Task.detached(priority: .userInitiated) { () throws -> String in
            told?(pthread_main_np() != 0)
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            let folder = open(assets.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else {
                throw LampDesignTool.ToolError.stillNotWritten("the library's Assets folder can't be opened")
            }
            defer { close(folder) }
            let name = try LampDesignTool.writeStill(
                image, stem: LampDesignTool.stillStem(of: page), size: size, into: folder, holding: hold
            )
            return "\(LampPresentationDeckStore.assetsDirectoryName)/\(name)"
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// `image` encoded as a still is written (`LampDesignTool.stillJPEG`),
    /// off the main actor, for writing later (`write(bytes:page:assets:holding:)`).
    public static func encode(_ image: CGImage, size: LampDesignRenderer.Size) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try LampDesignTool.stillJPEG(image, size: size) }.value
    }

    /// `write`, for a still `encode` gave.
    public static func write(
        bytes: Data, page: String, assets: URL, holding hold: LampPresentationAssetHolds.Hold? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let told = writing
        let work = Task.detached(priority: .userInitiated) { () throws -> String in
            told?(pthread_main_np() != 0)
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            let folder = open(assets.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else {
                throw LampDesignTool.ToolError.stillNotWritten("the library's Assets folder can't be opened")
            }
            defer { close(folder) }
            let name = try LampDesignTool.writeStill(
                bytes: bytes, stem: LampDesignTool.stillStem(of: page), into: folder, holding: hold
            )
            return "\(LampPresentationDeckStore.assetsDirectoryName)/\(name)"
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Told, for tests, whether a still is being written on the main thread.
    @TaskLocal static var writing: (@Sendable (Bool) -> Void)?
}

/// One drawing of a Redraw Designs, with the design its slide held when the
/// batch began: it is written only over that one (core record 0138).
public struct LampStudioBatchDrawing: Equatable, Sendable {
    public var drawing: LampStudioDrawing
    public var over: LampPresentationSlideDesign?

    public init(drawing: LampStudioDrawing, over: LampPresentationSlideDesign?) {
        self.drawing = drawing
        self.over = over
    }
}

/// A look a design is drawn in: its slide's theme and ground, and its size.
public struct LampStudioLook: Equatable, Sendable {
    public var theme: LampPresentationTheme
    public var size: LampDesignRenderer.Size

    public init(theme: LampPresentationTheme, size: LampDesignRenderer.Size) {
        self.theme = theme
        self.size = size
    }

    /// The look `slide` of `deck` draws its design in now.
    public init(of slide: LampPresentationSlide, in deck: LampPresentationDeck) {
        (theme, size) = LampDesignTool.theme(of: slide, in: deck)
    }

    /// As the page is handed it, its tokens and size: two looks that draw
    /// alike are one look, though the themes differ in what no page reads,
    /// such as a type token (Codex, round 4 on item 10's sixth commit).
    public func same(as other: LampStudioLook) -> Bool {
        func tokens(_ look: LampStudioLook) -> LampDesignRenderer.Tokens {
            var tokens = LampDesignRenderer.Tokens(theme: look.theme, height: look.size.height)
            tokens.notes = []
            return tokens
        }
        // And the inks its frames may name, which the fingerprint holds too
        // (Codex, round 6 on item 10's sixth commit).
        return size == other.size && tokens(self) == tokens(other)
            && LampDesignRenderer.inkColors(of: theme) == LampDesignRenderer.inkColors(of: other.theme)
    }
}

/// A Redraw Designs, done: the deck it drew, the look each of its kit
/// designs was drawn in, and the drawings that changed (core record 0138).
public struct LampStudioBatch: Sendable {
    public var deckID: String
    public var looks: [String: LampStudioLook]
    public var drawings: [LampStudioBatchDrawing]
    /// The slides whose design came back with the fingerprint it holds, its
    /// still there: drawn in the look it was asked in, though no still
    /// changed (Codex, round 3 on item 10's sixth commit). By slide, the
    /// still and fingerprint drawn, which a reload since may have replaced.
    public var confirmed: [String: Confirmed]
    public struct Confirmed: Equatable, Sendable {
        public var still: String
        public var with: String?
    }
    /// The slides it couldn't draw, or whose still it couldn't write.
    public var failed: Set<String> = []

    public init(
        deckID: String, looks: [String: LampStudioLook], drawings: [LampStudioBatchDrawing],
        confirmed: [String: Confirmed] = [:]
    ) {
        self.deckID = deckID
        self.looks = looks
        self.drawings = drawings
        self.confirmed = confirmed
    }
}

/// The look Studio has seen each still drawn in, by the still's path, for
/// saying which designs are drawn in an old one (core record 0138). A
/// still's name stands for its bytes (0136), so one look a name. A still
/// first seen in a deck opened or read in is taken to be drawn in its
/// slide's look then; one Studio draws, in the look it was drawn in. Which
/// designs are old is then the deck's alone, whatever undo, redo or a copy
/// of a slide brings back.
public struct LampStudioLooks: Sendable {
    /// By the still's path and its drawing's fingerprint: two drawings in
    /// different looks can paint the same bytes, as a heading typeface the
    /// page never draws (Codex, round 3 on item 10's sixth commit).
    private var looks: [String: LampStudioLook] = [:]

    public init() {}

    private static func key(_ still: String, _ with: String?) -> String { still + "\u{0}" + (with ?? "") }

    /// Notes `still`, drawn with fingerprint `with`, as drawn in `look`.
    public mutating func note(_ still: String, with: String?, drawnIn look: LampStudioLook) {
        looks[Self.key(still, with)] = look
    }

    /// Notes each design's still in `deck` not seen before as drawn in its
    /// slide's look now.
    public mutating func noteUnseen(in deck: LampPresentationDeck) {
        for slide in deck.slides {
            guard let design = slide.design, let still = design.still else { continue }
            let key = Self.key(still, design.drawn?.with)
            if looks[key] == nil { looks[key] = LampStudioLook(of: slide, in: deck) }
        }
    }

    /// Whether a change from `previous` to `updated` touches what
    /// `oldLook` reads: the deck, its theme or shape, or a slide's design,
    /// theme or ground. A typed word doesn't, so Studio reads the old look
    /// again only where it does (Codex, round 7 on item 10's sixth commit).
    public static func inputsChanged(from previous: LampPresentationDeck?, to updated: LampPresentationDeck?) -> Bool {
        // The writing too: it says which workspace designs can be drawn
        // (Codex, round 1 on item 10's eighth commit).
        guard let previous, let updated, previous.id == updated.id, previous.theme == updated.theme,
              LampStudioDesign.sameBytes(previous.writingID, updated.writingID),
              previous.aspectRatio == updated.aspectRatio, previous.slides.count == updated.slides.count
        else { return true }
        return zip(previous.slides, updated.slides).contains { was, now in
            was.id != now.id || was.design != now.design || was.theme != now.theme || was.backgroundColor != now.backgroundColor
        }
    }

    /// The slides of `deck` whose design's still was drawn in a look other
    /// than its slide's now, of the designs whose page `drawable` says Studio
    /// can draw: a kit page's, unless the caller says more.
    public func oldLook(
        in deck: LampPresentationDeck, drawable: (String) -> Bool = LampDesignRenderer.isKitPage
    ) -> Set<String> {
        Set(deck.slides.compactMap { slide in
            guard let design = slide.design, let page = design.page, drawable(page),
                  let still = design.still, let drawn = looks[Self.key(still, design.drawn?.with)]
            else { return nil }
            return drawn.same(as: LampStudioLook(of: slide, in: deck)) ? nil : slide.id
        })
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
        // The look the page was handed, its tokens and size: an edit it
        // never reads, as a type token, doesn't drop the drawing (Codex,
        // round 5 on item 10's sixth commit).
        guard LampStudioLook(of: slide, in: deck).same(as: LampStudioLook(theme: drawing.theme, size: drawing.size))
        else { return nil }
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

    /// The slides of `updated` whose design an edit from `previous`, the
    /// same deck, left drawn in the old look: another theme, ground or shape
    /// (`LampDesignTool.theme(of:in:)`), of the designs whose page `drawable`
    /// says Studio can draw, a kit page's unless the caller says more.
    /// Nothing is redrawn for them, since a still that changes by itself is
    /// worse than one known to be old; Studio says how many, and offers
    /// Redraw Designs.
    public static func designsInOldLook(
        from previous: LampPresentationDeck, to updated: LampPresentationDeck,
        drawable: (String) -> Bool = LampDesignRenderer.isKitPage
    ) -> Set<String> {
        guard previous.id == updated.id else { return [] }
        let before = Dictionary(previous.slides.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(updated.slides.compactMap { slide in
            guard let page = slide.design?.page, drawable(page), let was = before[slide.id] else { return nil }
            return LampStudioLook(of: slide, in: updated).same(as: LampStudioLook(of: was, in: previous)) ? nil : slide.id
        })
    }

    /// `deck` with each of `drawings`, a Redraw Designs, written into its
    /// slide, or nil where none changes it, as one step of undo (core record
    /// 0138). Nil, too, where any slide now draws in a look other than its
    /// drawing's: a theme or shape edit cancels the whole batch, even one
    /// made as it lands (Codex, on item 10's sixth commit). A slide takes its
    /// drawing only where it still holds the design the drawing started
    /// from, and its page, settings, theme and size are still those it was
    /// drawn for (`applying`), and not where `skipping` says, as where a
    /// setting's own drawing is on its way: that edit wins for its slide.
    public static func applyingBatch(
        _ batch: LampStudioBatch, to deck: LampPresentationDeck, skipping: (String) -> Bool,
        altText: (LampPresentationSlide) -> String
    ) -> LampPresentationDeck? {
        // Another deck, even one copied from it with its slides' IDs: none
        // of it (Codex, round 2 on item 10's sixth commit).
        guard deck.id == batch.deckID else { return nil }
        // Every design it drew, a changed still or not, still in its look.
        for (slideID, look) in batch.looks {
            guard let slide = deck.slides.first(where: { $0.id == slideID }) else { continue }
            guard LampStudioLook(of: slide, in: deck).same(as: look) else { return nil }
        }
        var edited = deck
        for batched in batch.drawings where !skipping(batched.drawing.slideID) {
            let drawing = batched.drawing
            guard let slide = edited.slides.first(where: { $0.id == drawing.slideID }),
                  sameBytes(slide.design, batched.over),
                  let page = slide.design?.page,
                  let next = applying(
                    drawing, to: edited, asking: page, settings: slide.design?.settings ?? [:], altText: altText(slide)
                  )
            else { continue }
            edited = next
        }
        return edited == deck ? nil : edited
    }

    /// A count setting's value as its control says it: whole, and any
    /// finite number, since a workspace page's schema may bound a count past
    /// what an `Int` holds (Codex, round 1 on item 10's eighth commit).
    /// Half up, as the kit's `Math.round` rounds what it draws.
    public static func countText(_ value: Double) -> String {
        let down = value.rounded(.down)
        let whole = value - down >= 0.5 ? down + 1 : down
        return whole == 0 ? "0" : String(format: "%.0f", whole)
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
            // By its bytes, as core matches it (record 0142): two spellings
            // Swift holds equal are two names (Codex).
            if ours.sizeWith.map({ Array($0.utf8) }) != base.sizeWith.map({ Array($0.utf8) }) { frame.sizeWith = ours.sizeWith }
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
/// starts the slide's waiting one. A plain value: what is drawn when is
/// decided here, and the drawing itself elsewhere.
public struct LampStudioRedraws<Request: Equatable & Sendable>: Sendable {
    private var inFlight: [String: Request] = [:]
    private var waiting: [String: Request] = [:]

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

    /// The slide's drawing in flight has landed, applied or not: its
    /// waiting request, to draw next, if any.
    public mutating func landed(for slideID: String) -> Request? {
        inFlight[slideID] = nil
        guard let waited = waiting.removeValue(forKey: slideID) else { return nil }
        inFlight[slideID] = waited
        return waited
    }

    /// The slide is gone: nothing more is drawn for it, and its drawing in
    /// flight, when it lands, starts nothing.
    public mutating func forget(_ slideID: String) {
        waiting[slideID] = nil
    }

    /// The slide's drawing in flight and the one waiting, if any.
    public func pending(_ slideID: String) -> [Request] {
        [inFlight[slideID], waiting[slideID]].compactMap { $0 }
    }

    /// Whether the slide has a drawing in flight or waiting, for Studio to
    /// show that its still is being drawn.
    public func isDrawing(_ slideID: String) -> Bool {
        inFlight[slideID] != nil || waiting[slideID] != nil
    }
}

/// Studio's drawings of its designs (the slide design layer plan's item 10):
/// asked latest-wins (`LampStudioRedraws`), drawn on the main actor as WebKit
/// is, each still written into the library off it (`LampStudioStill`), and
/// handed back to be written into the deck whole (`LampStudioDesign`). A
/// drawing asked only to learn a page's controls writes nothing.
@MainActor @Observable
public final class LampStudioDesigner {
    /// One drawing asked for a slide.
    public struct Request: Equatable, Sendable {
        /// The deck the slide was in when the drawing was asked: a drawing
        /// lands only in it (Codex, on item 10's fifth commit).
        public var deckID: String
        public var slideID: String
        public var page: String
        public var settings: [String: LampPresentationSlideDesign.Setting]
        public var theme: LampPresentationTheme
        public var size: LampDesignRenderer.Size
        /// The slide's design when the drawing was asked: it lands only
        /// while the slide still holds that design, and not over one a
        /// reload or an import brought in since (Codex, on item 10's fifth
        /// commit).
        public var design: LampPresentationSlideDesign?
        /// False for a drawing asked only to learn the page's controls:
        /// nothing is written, and nothing handed back.
        public var writes: Bool
        /// What the edit comes from, for the deck's undo: a drag's drawings
        /// one step, as its gesture is.
        public var interaction: LampDeckEditHistory.Interaction?
        /// The writing the deck is from, whose workspace holds a page that
        /// isn't the kit's (`LampStudioPage`).
        public var writingID: String?
        /// What the designer had forgotten when it was asked (`forgetAll`):
        /// a drawing asked before an undo never lands after it, even where
        /// the same settings are asked again (Codex, round 4 on item 10's
        /// fifth commit).
        public internal(set) var epoch = 0

        public init(
            deckID: String, slideID: String, page: String, settings: [String: LampPresentationSlideDesign.Setting],
            theme: LampPresentationTheme, size: LampDesignRenderer.Size, design: LampPresentationSlideDesign?,
            writes: Bool = true, interaction: LampDeckEditHistory.Interaction? = nil, writingID: String? = nil
        ) {
            self.writingID = writingID
            self.deckID = deckID
            self.slideID = slideID
            self.page = page
            self.settings = settings
            self.theme = theme
            self.size = size
            self.design = design
            self.writes = writes
            self.interaction = interaction
        }
    }

    /// What Studio asks of each slide's design now, by slide: the page and
    /// settings a landed drawing must match to be written (`LampStudioDesign`),
    /// and the design the slide must still hold for it to be.
    public private(set) var asked: [String: Asked] = [:]
    public struct Asked: Sendable {
        public var page: String
        public var settings: [String: LampPresentationSlideDesign.Setting]
        /// The slide's design when asked, and once a drawing is written, the
        /// one written.
        public var over: LampPresentationSlideDesign?
    }
    /// Each page's controls, from the last drawing of it, by
    /// `schemaKey(page:writingID:)`: two writings' `Assets/cards.html` are
    /// two pages.
    public private(set) var schemas: [String: [LampDesignRenderer.Setting]] = [:]

    /// A page's key in `schemas`: a kit page's own name, and a workspace
    /// page's path from the library, through its writing's workspace.
    public static func schemaKey(page: String, writingID: String?) -> String {
        guard !LampDesignRenderer.isKitPage(page), let writingID else { return page }
        return LampWritingWorkspace.steps(writingID: writingID) + "/" + page
    }

    /// The controls of `page` in a deck from `writingID`, once a drawing of
    /// it has said them.
    public func schema(for page: String, writingID: String?) -> [LampDesignRenderer.Setting]? {
        schemas[Self.schemaKey(page: page, writingID: writingID)]
    }
    /// The fingerprint each drawing here gave, by what it drew
    /// (`readingKey`): a read of a page's controls, a setting's drawing,
    /// Draw Again or Redraw Designs. Studio learns that a page changed
    /// outside it only so, by drawing it; and by what was drawn, not by
    /// slide, so a read for one slide speaks for another drawing the same
    /// page alike (Codex, round 1 on item 10's eighth commit).
    public private(set) var readings: [Data: String] = [:]

    /// What a drawing's fingerprint follows but the page's files: the page
    /// in its writing's workspace, the settings, the tokens and inks the
    /// page is handed, and the size. As bytes, as the fingerprint hashes
    /// them: two spellings Swift's `String` holds equal, `é` composed and
    /// decomposed, are two drawings (Codex, round 2 on item 10's eighth
    /// commit).
    static func readingKey(
        page: String, writingID: String?, settings: [String: LampPresentationSlideDesign.Setting],
        theme: LampPresentationTheme, size: LampDesignRenderer.Size
    ) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var tokens = LampDesignRenderer.Tokens(theme: theme, height: size.height)
        tokens.notes = []
        let look = tokens.properties.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            + LampDesignRenderer.inkColors(of: theme).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        var key = Data()
        for part in [Data(schemaKey(page: page, writingID: writingID).utf8), (try? encoder.encode(settings)) ?? Data(),
                     Data("\(size.width)x\(size.height)".utf8)] + look.map({ Data($0.utf8) }) {
            key.append(part)
            key.append(0)
        }
        return key
    }
    /// Why a slide's last drawing failed, until one lands.
    public private(set) var failures: [String: String] = [:]
    /// How long each written drawing took, from its asking to its handing
    /// back: an edit end to end, but for the deck's own redraw.
    public private(set) var timings: [Duration] = []
    /// How many drawings have been drawn, for tests.
    public private(set) var drawn = 0
    /// The slides with a drawing in flight or waiting, observed, so Studio
    /// shows one the moment it is asked and drops it the moment it lands
    /// (Codex, on item 10's fifth commit).
    public private(set) var drawingSlides: Set<String> = []
    /// Told of each drawing that lands for a request that writes: the
    /// drawing, and the request it answers. Studio writes it into the deck,
    /// and the deck on screen must name its still before this returns, when
    /// the still's hold from the prune is let go (core record 0137).
    public var landed: ((LampStudioDrawing, Request) -> Void)?

    @ObservationIgnored private var redraws = LampStudioRedraws<Request>()
    @ObservationIgnored private var askedAt: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let session: () async throws -> LampDesignRenderer
    @ObservationIgnored private let assets: URL
    @ObservationIgnored private let library: URL?

    /// Drawing with the session `session` gives, its stills into `assets`,
    /// the library's `Assets` folder; a page in a writing's workspace from
    /// `library`, the library itself, where given, and otherwise none.
    public init(assets: URL, library: URL? = nil, session: @escaping () async throws -> LampDesignRenderer) {
        self.assets = assets
        self.library = library
        self.session = session
    }

    /// Where `page` of a deck from `writingID` is drawn from on this Mac.
    public func source(of page: String, writingID: String?) -> LampStudioPage {
        LampStudioPage.find(page, writingID: writingID, library: library)
    }

    /// `page` drawn by `renderer`, from the kit or from its writing's
    /// workspace, through the library: never another workspace, nor the kit
    /// in its place. Thrown, why it can't be drawn here.
    private func render(
        _ page: String, writingID: String?, with renderer: LampDesignRenderer, size: LampDesignRenderer.Size,
        theme: LampPresentationTheme, settings: [String: LampDesignRenderer.Value]
    ) async throws -> LampDesignRenderer.Drawn {
        let (workspace, folder): (URL, String)
        switch source(of: page, writingID: writingID) {
        // A kit page reads no workspace.
        case .kit: (workspace, folder) = (URL(fileURLWithPath: "/var/empty"), "")
        // Links followed to find the library, as the probe did, and none
        // from there: the renderer opens each step to `Assets` itself.
        case .workspace(let steps):
            guard let library else { throw LampStudioPage.NotHere(absence: .noWorkspace) }
            (workspace, folder) = (library.resolvingSymlinksInPath(), steps)
        case .notHere(let absence): throw LampStudioPage.NotHere(absence: absence)
        }
        return try await renderer.render(
            page: page, in: workspace, folder: folder, size: size, theme: theme, settings: settings
        )
    }

    /// Whether the slide has a drawing in flight or waiting.
    public func isDrawing(_ slideID: String) -> Bool { drawingSlides.contains(slideID) }

    /// Whether a drawing that writes is on its way for the slide, as a
    /// setting's is; not a read of a page's controls (Codex, on item 10's
    /// sixth commit).
    public func isWriting(_ slideID: String) -> Bool {
        redraws.pending(slideID).contains { $0.writes && $0.epoch == epoch }
    }

    /// Whether a drawing that writes is on its way for the slide that can
    /// still land in `deck`: asked in it, since the last `forgetAll`, and in
    /// the look the slide has now. One asked in an old look, which would be
    /// dropped as it lands, lets a batch's drawing in (Codex, round 8 on
    /// item 10's sixth commit).
    public func isWriting(_ slideID: String, in deck: LampPresentationDeck) -> Bool {
        guard let slide = deck.slides.first(where: { $0.id == slideID }) else { return false }
        let look = LampStudioLook(of: slide, in: deck)
        return redraws.pending(slideID).contains {
            $0.writes && $0.epoch == epoch && $0.deckID == deck.id && look.same(as: LampStudioLook(theme: $0.theme, size: $0.size))
        }
    }

    /// What has been asked since the last `forgetAll`: work begun under one
    /// number is let go once it changes, as an undo, a redo or another deck
    /// changes it (the gallery's insertion, core record 0139).
    public var generation: Int { epoch }

    /// Whether `slide` has a design whose still is gone from the library,
    /// as one another Mac's prune took (core record 0137): the slide draws
    /// its ground until it is drawn again (`drawAgain`).
    public func stillIsMissing(_ slide: LampPresentationSlide) -> Bool {
        guard let design = slide.design, design.page != nil else { return false }
        // The path below `Assets` the deck names, as the canvas reads it.
        let folder = LampPresentationDeckStore.assetsDirectoryName + "/"
        guard let still = design.drawnStill, still.hasPrefix(folder) else { return true }
        return !FileManager.default.fileExists(atPath: assets.appendingPathComponent(String(still.dropFirst(folder.count))).path)
    }

    /// Whether `slide`'s design, as `deck` holds it, was last drawn here in
    /// the slide's look to a fingerprint other than the one it holds: its
    /// still is no longer what its page draws, as when the page was changed
    /// outside Studio. The still stays as it is until the author draws it
    /// again.
    public func isStale(_ slide: LampPresentationSlide, in deck: LampPresentationDeck) -> Bool {
        guard let design = slide.design, let page = design.page, let held = design.drawn?.with else { return false }
        let (theme, size) = LampDesignTool.theme(of: slide, in: deck)
        let key = Self.readingKey(page: page, writingID: deck.writingID, settings: design.settings ?? [:], theme: theme, size: size)
        guard let read = readings[key] else { return false }
        return read != held
    }

    /// Notes what drawing `request` gave. Kept a bounded number: past it,
    /// what was noted is forgotten and learnt again by drawing.
    private func noteReading(_ request: Request, with fingerprint: String) {
        if readings.count >= 1_024 { readings = [:] }
        readings[Self.readingKey(
            page: request.page, writingID: request.writingID, settings: request.settings, theme: request.theme,
            size: request.size
        )] = fingerprint
    }

    /// Whether Studio offers Draw Again for `slide` of `deck`: its still is
    /// gone, and its page can be drawn on this Mac. A design whose page isn't
    /// here is drawn as stored, and the Design section says why instead.
    public func offersDrawAgain(_ slide: LampPresentationSlide, in deck: LampPresentationDeck) -> Bool {
        guard let page = slide.design?.page, stillIsMissing(slide) else { return false }
        return source(of: page, writingID: deck.writingID).isDrawable
    }

    /// Draws `slide`'s design again, as the deck holds it, writing its still
    /// back into the library: Studio's Draw Again. Nothing is asked where its
    /// page can't be drawn on this Mac.
    public func drawAgain(_ slide: LampPresentationSlide, in deck: LampPresentationDeck) {
        guard let design = slide.design, let page = design.page,
              source(of: page, writingID: deck.writingID).isDrawable
        else { return }
        let (theme, size) = LampDesignTool.theme(of: slide, in: deck)
        ask(Request(
            deckID: deck.id, slideID: slide.id, page: page, settings: design.settings ?? [:], theme: theme, size: size,
            design: design, interaction: .choice, writingID: deck.writingID
        ))
    }

    /// The settings Studio asks of `slide`'s design while its drawing is
    /// on the way: what its controls show and the next edit starts from.
    /// Nil where none is, or where the slide no longer holds the design they
    /// were asked over, as after a reload, so an edit starts from what the
    /// slide holds and not from settings it would then write over it
    /// (Codex, round 3 on item 10's fifth commit).
    public func pendingSettings(for slide: LampPresentationSlide) -> [String: LampPresentationSlideDesign.Setting]? {
        guard isDrawing(slide.id), let asked = asked[slide.id], asked.page == slide.design?.page,
              LampStudioDesign.sameBytes(slide.design, asked.over)
        else { return nil }
        return asked.settings
    }

    /// `deck` with `drawing`, the answer to `request`, written into it, or
    /// nil to leave the deck alone: where the deck isn't the one it was
    /// asked in, its slide holds a design other than the one it was asked
    /// over, as a reloaded deck may, or its slide no longer asks for what was
    /// drawn (`LampStudioDesign.applying`), as after `forgetAll`. Written,
    /// the design written is the one the slide's next drawing lands over.
    public func applying(
        _ drawing: LampStudioDrawing, for request: Request, to deck: LampPresentationDeck, altText: String
    ) -> LampPresentationDeck? {
        guard deck.id == request.deckID, request.epoch == epoch, let asked = asked[drawing.slideID],
              let slide = deck.slides.first(where: { $0.id == drawing.slideID }),
              LampStudioDesign.sameBytes(slide.design, asked.over),
              let edited = LampStudioDesign.applying(drawing, to: deck, asking: asked.page, settings: asked.settings, altText: altText)
        else { return nil }
        self.asked[drawing.slideID]?.over = edited.slides.first { $0.id == drawing.slideID }?.design
        return edited
    }

    /// Forgets what every slide asks: a drawing in flight or waiting then
    /// lands in no deck. For an undo, a redo or another deck, where what
    /// was asked no longer stands (Codex, on item 10's fifth commit).
    public func forgetAll() {
        cancelBatch()
        asked = [:]
        askedAt = [:]
        // Said of what was asked, as on another deck whose slides may share
        // these IDs (Codex, round 7 on item 10's fifth commit).
        failures = [:]
        epoch += 1
    }

    /// Whether the deck on screen changing from `previous` to `updated` is a
    /// move to another deck: another deck's ID, or the same deck from another
    /// writing, whose workspace its designs' pages would be drawn from
    /// (Codex, rounds 1 and 2 on item 10's eighth commit).
    public static func isAnotherDeck(from previous: LampPresentationDeck?, to updated: LampPresentationDeck?) -> Bool {
        guard let previous, let updated else { return previous?.id != updated?.id }
        return previous.id != updated.id || !LampStudioDesign.sameBytes(previous.writingID, updated.writingID)
    }

    /// The deck on screen changed from `previous` to `updated`. Another deck
    /// (`isAnotherDeck`) forgets everything asked (`forgetAll`): a drawing in
    /// flight, a setting's drawing waiting and a Redraw Designs land in
    /// neither, and no edit starts from settings asked of the other. In the
    /// same deck, a slide gone has nothing more drawn for it.
    public func deckChanged(from previous: LampPresentationDeck?, to updated: LampPresentationDeck?) {
        if Self.isAnotherDeck(from: previous, to: updated) {
            forgetAll()
            return
        }
        guard let previous, let updated else { return }
        let kept = Set(updated.slides.map(\.id))
        for slide in previous.slides where !kept.contains(slide.id) && isDrawing(slide.id) {
            forget(slide.id)
        }
    }

    /// Asks for `request`: drawn now where its slide has none in flight,
    /// else waiting in place of any that was.
    public func ask(_ request: Request) {
        // A drawing of the same page on its way for the slide reports the
        // page's controls as it lands: a read of them alone would take its
        // place (Codex, on item 10's sixth commit).
        if !request.writes, isDrawing(request.slideID), asked[request.slideID]?.page == request.page { return }
        var request = request
        request.epoch = epoch
        if request.writes {
            askedAt[request.slideID] = .now
            asked[request.slideID] = Asked(page: request.page, settings: request.settings, over: request.design)
        }
        drawingSlides.insert(request.slideID)
        if let now = redraws.ask(request, for: request.slideID) { start(now) }
    }

    /// The slide is gone: nothing more is drawn for it.
    public func forget(_ slideID: String) {
        askedAt[slideID] = nil
        asked[slideID] = nil
        redraws.forget(slideID)
        if !redraws.isDrawing(slideID) { drawingSlides.remove(slideID) }
    }

    /// Returns once no drawing is running or waiting to start: for tests,
    /// with no clock.
    public func settled() async {
        guard running > 0 else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func start(_ request: Request) {
        running += 1
        Task { @MainActor in
            await draw(request)
            if let next = redraws.landed(for: request.slideID) { start(next) }
            if !redraws.isDrawing(request.slideID) { drawingSlides.remove(request.slideID) }
            finished()
        }
    }

    private func finished() {
        running -= 1
        if running == 0 {
            let woken = waiters
            waiters = []
            woken.forEach { $0.resume() }
        }
    }

    // MARK: - The gallery (core record 0139)

    /// Kept while Studio is open, a few looks' worth (Codex, round 8 on item
    /// 10's seventh commit).
    @ObservationIgnored private let tiles: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = LampStudioGallery.templates.count * 3
        return cache
    }()

    /// `page`, a kit template, drawn small in `look` with its default
    /// settings, in memory, for the gallery: nothing is written. Kept while
    /// Studio is open, by page and look. Nil where it can't be drawn.
    public func tile(_ page: String, in look: LampStudioLook) async -> CGImage? {
        let small = LampDesignRenderer.Size(width: look.size.width / 3 / 2 * 2, height: look.size.height / 3 / 2 * 2)
        // By what the page reads: its tokens and inks, and the size.
        // Sorted, so one look is one key (Codex, round 9 on item 10's
        // seventh commit).
        let tokens = LampDesignRenderer.Tokens(theme: look.theme, height: small.height).properties
            .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let inks = LampDesignRenderer.inkColors(of: look.theme).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let key = ([page, "\(small.width)x\(small.height)"] + tokens + ["|"] + inks).joined(separator: "\u{0}") as NSString
        if let kept = tiles.object(forKey: key) { return kept }
        guard let renderer = try? await session(),
              let picture = try? await renderer.render(
                page: page, in: URL(fileURLWithPath: "/var/empty"), size: small, theme: look.theme
              )
        else { return nil }
        tiles.setObject(picture.still, forKey: key)
        return picture.still
    }

    /// `page`, a kit template, drawn with its default settings for a new
    /// slide of `deck`, in the deck's look, its still written into the
    /// library and held by `hold` from the prune until the deck on screen
    /// names it (core record 0137): what the gallery inserts (0139).
    public func drawTemplate(
        _ page: String, in deck: LampPresentationDeck, holding hold: LampPresentationAssetHolds.Hold
    ) async throws -> LampStudioTemplateDrawing {
        let slide = LampPresentationSlide(layout: .blank)
        let (theme, size) = LampDesignTool.theme(of: slide, in: deck)
        let generation = epoch
        let renderer = try await session()
        let picture = try await renderer.render(
            page: page, in: URL(fileURLWithPath: "/var/empty"), size: size, theme: theme
        )
        drawn += 1
        schemas[page] = picture.settings
        // Overtaken as it drew, by an undo, a redo, another deck or the
        // window closing: no still written for sync to carry (Codex, round
        // 9 on item 10's seventh commit).
        guard epoch == generation else { throw CancellationError() }
        let still = try await LampStudioStill.write(picture.still, page: page, size: size, assets: assets, holding: hold)
        return LampStudioTemplateDrawing(
            drawing: LampStudioDrawing(
                slideID: "", page: page, settings: [:], theme: theme, size: size, still: still, with: picture.fingerprint,
                frames: LampDesignTool.deckFrames(of: picture.frames)
            ),
            takes: Dictionary(picture.frames.map { ($0.name, $0.takes ?? []) }, uniquingKeysWith: { first, _ in first })
        )
    }

    // MARK: - Redraw Designs

    /// How far Studio's Redraw Designs is: designs drawn, of how many.
    public struct Batch: Equatable, Sendable {
        public var drawn: Int
        public var total: Int
    }

    /// The Redraw Designs under way, if one is.
    public private(set) var batch: Batch?
    /// Told once a Redraw Designs has drawn every design, each landed or
    /// failed: the drawings whose stills changed, each written into the
    /// library and held from the prune until this returns. Studio writes
    /// them into the deck as one step (`LampStudioDesign.applyingBatch`).
    /// Never told of a batch cancelled.
    public var batchLanded: ((LampStudioBatch) -> Void)?
    @ObservationIgnored private var batchTask: Task<Void, Never>?

    /// Draws every design in `deck` whose page can be drawn here again, as
    /// the deck holds it, one after another: Studio's Redraw Designs,
    /// written as one step of undo once all are drawn. A kit design, and one whose page is in the deck's
    /// writing's workspace on this Mac; one whose page isn't here is drawn as
    /// stored, and neither counted nor failed. A design whose drawing comes
    /// back with the fingerprint it holds, its still there, is left alone.
    /// Cancels one under way.
    public func redrawAll(_ deck: LampPresentationDeck) {
        cancelBatch()
        let jobs: [Request] = deck.slides.compactMap { slide in
            guard let design = slide.design, let page = design.page,
                  source(of: page, writingID: deck.writingID).isDrawable
            else { return nil }
            let (theme, size) = LampDesignTool.theme(of: slide, in: deck)
            return Request(
                deckID: deck.id, slideID: slide.id, page: page, settings: design.settings ?? [:], theme: theme,
                size: size, design: design, writingID: deck.writingID
            )
        }
        guard !jobs.isEmpty else { return }
        batch = Batch(drawn: 0, total: jobs.count)
        running += 1
        batchTask = Task { @MainActor in
            var encoded: [(job: Request, bytes: Data, with: String, frames: [LampPresentationFrame])] = []
            var confirmed: [String: LampStudioBatch.Confirmed] = [:]
            var failed: Set<String> = []
            var holds: [LampPresentationAssetHolds.Hold] = []
            defer {
                holds.forEach { $0.release() }
                finished()
            }
            for job in jobs {
                if Task.isCancelled { return }
                switch await drawForBatch(job) {
                case .changed(let bytes, let with, let frames)?: encoded.append((job, bytes, with, frames))
                case .unchanged?:
                    if let still = job.design?.still {
                        confirmed[job.slideID] = .init(still: still, with: job.design?.drawn?.with)
                    }
                case nil: failed.insert(job.slideID)
                }
                if Task.isCancelled { return }
                batch?.drawn += 1
            }
            // Written only now, all drawn: a batch cancelled leaves no still
            // in the library, where sync would offer it (Codex, round 3 on
            // item 10's sixth commit).
            var drawings: [LampStudioBatchDrawing] = []
            for item in encoded {
                if Task.isCancelled { return }
                let hold = LampPresentationAssetHolds.hold()
                holds.append(hold)
                guard let still = try? await LampStudioStill.write(
                    bytes: item.bytes, page: item.job.page, assets: assets, holding: hold
                ) else {
                    if !Task.isCancelled { failures[item.job.slideID] = "Lamp couldn't write the design's picture." }
                    failed.insert(item.job.slideID)
                    continue
                }
                drawings.append(LampStudioBatchDrawing(
                    drawing: LampStudioDrawing(
                        slideID: item.job.slideID, page: item.job.page, settings: item.job.settings, theme: item.job.theme,
                        size: item.job.size, still: still, with: item.with, frames: item.frames
                    ),
                    over: item.job.design
                ))
            }
            if Task.isCancelled { return }
            batch = nil
            batchTask = nil
            var done = LampStudioBatch(
                deckID: deck.id,
                looks: Dictionary(jobs.map { ($0.slideID, LampStudioLook(theme: $0.theme, size: $0.size)) }, uniquingKeysWith: { a, _ in a }),
                drawings: drawings, confirmed: confirmed
            )
            done.failed = failed
            batchLanded?(done)
        }
    }

    /// Stops the Redraw Designs under way, if one is: nothing it drew is
    /// written into the deck. As a theme or shape edit stops it (core
    /// record 0138).
    public func cancelBatch() {
        batchTask?.cancel()
        batchTask = nil
        batch = nil
    }

    /// What a batch's drawing of one design came to.
    private enum BatchDrawn {
        /// A new still, encoded and not yet written.
        case changed(Data, with: String, frames: [LampPresentationFrame])
        /// The fingerprint the design holds, its still there.
        case unchanged
    }

    private func drawForBatch(_ job: Request) async -> BatchDrawn? {
        do {
            let renderer = try await session()
            let values = try LampDesignTool.checkedSettings(LampDesignTool.pageValues(of: job.settings))
            let picture = try await render(
                job.page, writingID: job.writingID, with: renderer, size: job.size, theme: job.theme, settings: values
            )
            drawn += 1
            schemas[Self.schemaKey(page: job.page, writingID: job.writingID)] = picture.settings
            noteReading(job, with: picture.fingerprint)
            failures[job.slideID] = nil
            // Drawn as it was: left alone, and nothing written.
            if let design = job.design, design.drawn?.with == picture.fingerprint,
               !stillIsMissing(LampPresentationSlide(id: job.slideID, layout: .blank, blocks: [], design: design)) {
                return .unchanged
            }
            try Task.checkCancellation()
            let bytes = try await LampStudioStill.encode(picture.still, size: job.size)
            return .changed(bytes, with: picture.fingerprint, frames: LampDesignTool.deckFrames(of: picture.frames))
        } catch is CancellationError {
            return nil
        } catch {
            if !Task.isCancelled { failures[job.slideID] = error.localizedDescription }
            return nil
        }
    }

    private func draw(_ request: Request) async {
        // Forgotten before it started, as by an undo: nothing to draw for,
        // and no turn of the session taken from a drawing that is (Codex,
        // round 6 on item 10's fifth commit).
        guard !request.writes || request.epoch == epoch else { return }
        do {
            let renderer = try await session()
            let values = try LampDesignTool.checkedSettings(LampDesignTool.pageValues(of: request.settings))
            let picture = try await render(
                request.page, writingID: request.writingID, with: renderer, size: request.size, theme: request.theme,
                settings: values
            )
            drawn += 1
            schemas[Self.schemaKey(page: request.page, writingID: request.writingID)] = picture.settings
            noteReading(request, with: picture.fingerprint)
            failures[request.slideID] = nil
            // A drawing asked again while it drew, as a drag's first is,
            // writes no still: it would land nowhere, and an unused file in
            // the library's Assets is offered to sync (Codex, round 3 on
            // item 10's fifth commit).
            guard request.writes, request.epoch == epoch, let asked = asked[request.slideID],
                  asked.page == request.page, LampStudioDesign.sameBytes(asked.settings, request.settings)
            else { return }
            // Held from the prune from before it is written until Studio has
            // taken it: by then the deck on screen names it, or it was
            // dropped (core record 0137).
            let hold = LampPresentationAssetHolds.hold()
            defer { hold.release() }
            let still = try await LampStudioStill.write(
                picture.still, page: request.page, size: request.size, assets: assets, holding: hold
            )
            landed?(LampStudioDrawing(
                slideID: request.slideID, page: request.page, settings: request.settings, theme: request.theme,
                size: request.size, still: still, with: picture.fingerprint,
                frames: LampDesignTool.deckFrames(of: picture.frames)
            ), request)
            if let asked = askedAt[request.slideID] { timings.append(.now - asked) }
        } catch where request.epoch == epoch {
            failures[request.slideID] = error.localizedDescription
        } catch {
            // A drawing forgotten as it drew says nothing of the slide now.
        }
    }
}

public extension LampDeckEditHistory {
    /// `undo(from:)`, with what `designer` asks forgotten first, before the
    /// deck changes: a drawing in flight then lands in neither deck, though
    /// the deck undone to holds the design it was asked over (Codex, on
    /// item 10's fifth commit).
    @MainActor func undo(from current: LampPresentationDeck, forgetting designer: LampStudioDesigner?) -> LampPresentationDeck? {
        guard canUndo else { return nil }
        designer?.forgetAll()
        return undo(from: current)
    }

    /// `redo(from:)`, with what `designer` asks forgotten first.
    @MainActor func redo(from current: LampPresentationDeck, forgetting designer: LampStudioDesigner?) -> LampPresentationDeck? {
        guard canRedo else { return nil }
        designer?.forgetAll()
        return redo(from: current)
    }
}

/// A kit template drawn for a new slide, and the kinds of block each of its
/// frames takes, by frame (core record 0139).
public struct LampStudioTemplateDrawing: Sendable {
    public var drawing: LampStudioDrawing
    public var takes: [String: [String]]

    public init(drawing: LampStudioDrawing, takes: [String: [String]]) {
        self.drawing = drawing
        self.takes = takes
    }
}

/// Studio's gallery of the kit's templates (core record 0139): a row for
/// each, its name in the gallery and the plain layout an older Lamp lays
/// its blocks out in, and the slide a drawn template makes.
public enum LampStudioGallery {
    public struct Template: Equatable, Sendable {
        /// The template's page's name in the kit, `templates/<name>.html`.
        public var name: String
        /// As the gallery says it.
        public var title: String
        /// What an older Lamp, which draws no composition, lays it out as.
        public var layout: LampPresentationSlideLayout

        /// The page a design names (core record 0135).
        public var page: String { LampDesignRenderer.kitPagePrefix + name + ".html" }
    }

    /// The kit's nine templates, in the order the gallery shows them.
    public static let templates: [Template] = [
        Template(name: "statement", title: "Statement", layout: .title),
        Template(name: "section", title: "Section", layout: .title),
        Template(name: "quote", title: "Quote", layout: .quotation),
        Template(name: "number", title: "Number", layout: .titleAndBody),
        Template(name: "cards", title: "Cards", layout: .titleAndBody),
        Template(name: "steps", title: "Steps", layout: .titleAndBody),
        Template(name: "timeline", title: "Timeline", layout: .titleAndBody),
        Template(name: "table", title: "Table", layout: .titleAndBody),
        Template(name: "word-study", title: "Word Study", layout: .titleAndBody),
    ]

    /// The kinds a frame's block is chosen from, first first.
    static let kinds: [LampPresentationBlockKind] = [.title, .subtitle, .body, .quotation, .scripture, .citation]

    /// The words a new block of `kind` holds until the author writes over
    /// them.
    public static func placeholder(for kind: LampPresentationBlockKind) -> String {
        switch kind {
        case .title: "Title"
        case .subtitle: "Subtitle"
        case .quotation: "A quotation"
        case .scripture: "A passage"
        case .citation: "Source"
        default: "Words"
        }
    }

    /// `deck` with a slide made from `drawn`, a drawing of `template`,
    /// after the slide `after` or last, and the new slide's ID; nil where it
    /// can't be written (`LampStudioDesign.applying`). One block a frame,
    /// of the first kind the frame takes of `kinds`, holding its
    /// placeholder words and naming the frame; the template's layout; the
    /// design written whole.
    public static func inserting(
        _ template: Template, drawn: LampStudioTemplateDrawing, into deck: LampPresentationDeck, after: String?
    ) -> (deck: LampPresentationDeck, slideID: String)? {
        let blocks: [LampPresentationBlock] = drawn.drawing.frames.compactMap { frame in
            guard let name = frame.trimmedName else { return nil }
            let takes = Set(drawn.takes[name] ?? [])
            let kind = kinds.first { takes.contains($0.rawValue) } ?? .body
            var block = LampPresentationBlock(kind: kind, text: placeholder(for: kind))
            block.frame = name
            return block
        }
        let slide = LampPresentationSlide(layout: template.layout, blocks: blocks)
        var drawing = drawn.drawing
        drawing.slideID = slide.id
        var edited = deck
        let index = after.flatMap { id in deck.slides.firstIndex { $0.id == id } }.map { $0 + 1 } ?? deck.slides.count
        edited.slides.insert(slide, at: index)
        let alt = blocks.first { $0.kind == .title }?.text ?? template.title
        guard let written = LampStudioDesign.applying(drawing, to: edited, asking: template.page, settings: [:], altText: alt)
        else { return nil }
        return (written, slide.id)
    }
}
