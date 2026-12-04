import CoreGraphics
import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// A writing's workspace in a library, for Studio's drawing of a page in it.
enum StudioWorkspaceFixture {
    static let writingID = "writing-1"
    static let page = "Assets/word.html"
    /// A six-line page of the kit's word study, which reads its `picture`
    /// setting as a file in `Assets`.
    static let wordStudy = """
    <!doctype html><html><head><meta charset="utf-8">
    <link rel="stylesheet" href="/lamp/kit/kit.css">
    <script src="/lamp/kit/kit.js"></script>
    </head><body>
    <script src="/lamp/kit/templates/word-study.js"></script>
    </body></html>
    """

    /// A library holding the writing's workspace, its `Assets` holding the
    /// word study's page and a picture, `scroll.jpg`, and a draft beside
    /// `Assets`.
    struct Library {
        let root: URL
        let writingID: String
        var workspace: URL {
            root.appendingPathComponent(LampWritingWorkspace.steps(writingID: writingID))
        }
        var assets: URL { workspace.appendingPathComponent("Assets") }
        /// The library's `Presentations/Assets`, where Studio writes stills.
        var stills: URL { LampPresentationDeckStore(rootURL: root).assetsDirectoryURL }

        init(writingID: String = StudioWorkspaceFixture.writingID) throws {
            self.writingID = writingID
            root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-workspace-page-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            try Data(StudioWorkspaceFixture.wordStudy.utf8).write(to: assets.appendingPathComponent("word.html"))
            try StudioWorkspaceFixture.picture().write(to: assets.appendingPathComponent("scroll.jpg"))
            try Data("# A draft".utf8).write(to: workspace.appendingPathComponent(LampWritingWorkspace.draftFilename))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func find(_ page: String = StudioWorkspaceFixture.page, writingID: String? = StudioWorkspaceFixture.writingID) -> LampStudioPage {
            LampStudioPage.find(page, writingID: writingID, library: root)
        }

        /// Every file under the workspace, by its path in it, and its bytes.
        func workspaceFiles() throws -> [String: Data] {
            var files: [String: Data] = [:]
            let walk = try #require(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in walk where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                files[String(url.path.dropFirst(workspace.path.count))] = try Data(contentsOf: url)
            }
            return files
        }
    }

    /// A small JPEG, warm at the top and dark below.
    static func picture() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.1, blue: 0.05, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.setFillColor(red: 0.9, green: 0.7, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
        return try LampAnimationRenderer.jpeg(try #require(context.makeImage()), width: 64, height: 64, quality: 0.9)
    }
}

/// Studio drawing a design whose page is in its writing's workspace (the
/// slide design layer plan's item 10, its eighth commit): the page found
/// from the library by plain steps alone, and drawn there as `render_design`
/// draws it in the workspace.
@MainActor @Suite(.serialized, .timeLimit(.minutes(10)))
struct StudioWorkspacePageTests {
    typealias Library = StudioWorkspaceFixture.Library
    static let writingID = StudioWorkspaceFixture.writingID
    static let page = StudioWorkspaceFixture.page
    static let wordStudy = StudioWorkspaceFixture.wordStudy
    static let three = StudioDesignerTests.three

    // MARK: - Where a page is drawn from

    @Test func aWorkspacePageIsFoundInItsWritingsWorkspace() throws {
        let library = try Library()
        defer { library.remove() }
        #expect(library.find() == .workspace(folder: LampWritingWorkspace.steps(writingID: Self.writingID)))
        #expect(library.find("lamp/kit/templates/cards.html", writingID: nil) == .kit)
        #expect(library.find(writingID: nil) == .notHere(.noWriting))
        #expect(library.find(writingID: "another") == .notHere(.noWorkspace))
        #expect(library.find("Assets/gone.html") == .notHere(.noPage))
        #expect(library.find("Assets/scroll.jpg") == .notHere(.noPage))
        #expect(LampStudioPage.find(Self.page, writingID: Self.writingID, library: nil) == .notHere(.noWorkspace))
        // Nothing moved or made.
        #expect(!FileManager.default.fileExists(atPath: library.root.appendingPathComponent("AgentWorkspaces/Writing/another").path))
    }

    /// A link at any step from the library to the page, the page with a
    /// second name, or a writing whose ID reads as steps up: none reaches a
    /// page, though each leads to one.
    @Test func aPageReachedThroughALinkIsNotHere() throws {
        let workspaceSteps = LampWritingWorkspace.steps(writingID: Self.writingID).split(separator: "/").map(String.init)
        // Each step, as a path from the library: the workspace's three, then
        // its Assets, then the page.
        let steps = (1...workspaceSteps.count).map { workspaceSteps.prefix($0).joined(separator: "/") }
            + [workspaceSteps.joined(separator: "/") + "/Assets", workspaceSteps.joined(separator: "/") + "/" + Self.page]
        for step in steps {
            let library = try Library()
            defer { library.remove() }
            let real = library.root.appendingPathComponent(step)
            let moved = library.root.appendingPathComponent("moved-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: real, to: moved)
            try FileManager.default.createSymbolicLink(at: real, withDestinationURL: moved)
            #expect(library.find() == .notHere(.link), "a link at \(step)")
        }
        let library = try Library()
        defer { library.remove() }
        let page = library.assets.appendingPathComponent("word.html")
        try FileManager.default.linkItem(at: page, to: library.root.appendingPathComponent("second-name.html"))
        #expect(library.find() == .notHere(.link), "a second name")

        // Where `../../x` would lead if it were taken as steps.
        let upward = library.root.appendingPathComponent("x/Assets")
        try FileManager.default.createDirectory(at: upward, withIntermediateDirectories: true)
        try Data(Self.wordStudy.utf8).write(to: upward.appendingPathComponent("word.html"))
        #expect(!library.find(writingID: "../../x").isDrawable)
    }

    /// The gate: the renderer drawing the page through its folder, from the
    /// library, gives the fingerprint it gives drawing it in the workspace,
    /// its picture read in both.
    @Test func theLibraryDrawsAWorkspacePageAsTheWorkspaceDoes() async throws {
        let library = try Library()
        defer { library.remove() }
        let session = LampDesignRenderer(three: Self.three, options: .waitingOut)
        defer { session.close() }
        let settings: [String: LampDesignRenderer.Value] = ["picture": .text("scroll.jpg")]
        let fromWorkspace = try await session.render(page: Self.page, in: library.workspace, theme: .vespers, settings: settings)
        let fromLibrary = try await session.render(
            page: Self.page, in: library.root, folder: LampWritingWorkspace.steps(writingID: Self.writingID), theme: .vespers,
            settings: settings
        )
        #expect(fromLibrary.fingerprint == fromWorkspace.fingerprint)
        #expect(fromLibrary.served == fromWorkspace.served)
        #expect(fromLibrary.served.keys.contains { $0.hasSuffix("scroll.jpg") })
    }

    // MARK: - The designer draws a workspace page

    static func designer(_ library: Library, _ landed: StudioDesignerTests.Landed) -> (LampStudioDesigner, LampDesignRenderer) {
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        let designer = LampStudioDesigner(assets: library.stills, library: library.root, session: { session })
        designer.landed = { landed.drawings.append(($0, $1)) }
        return (designer, session)
    }

    static func request(
        _ settings: [String: LampPresentationSlideDesign.Setting], writingID: String? = writingID
    ) -> LampStudioDesigner.Request {
        .init(
            deckID: "d", slideID: "s", page: page, settings: settings, theme: .vespers, size: .widescreen, design: nil,
            writingID: writingID
        )
    }

    /// The names in the library's `Presentations/Assets`, none where it
    /// isn't there.
    static func stills(_ library: Library) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: library.stills.path)) ?? [])
    }

    /// Drawn from its writing's workspace, a design's still lands in the
    /// library alone: the workspace is as it was, name for name and byte for
    /// byte; and its controls are the workspace's page's.
    @Test func aWorkspaceDesignsStillLandsInTheLibraryAlone() async throws {
        let library = try Library()
        defer { library.remove() }
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        let before = try library.workspaceFiles()
        designer.ask(Self.request(["picture": .text("scroll.jpg")]))
        await designer.settled()
        #expect(designer.failures.isEmpty, "\(designer.failures)")
        let (drawing, _) = try #require(landed.drawings.first)
        #expect(drawing.still.hasPrefix("Assets/word-"))
        #expect(Self.stills(library) == [String(drawing.still.dropFirst("Assets/".count))])
        #expect(try library.workspaceFiles() == before)
        #expect(designer.schema(for: Self.page, writingID: Self.writingID)?.map(\.name) == ["picture", "passage", "ground", "glow", "grain"])
        #expect(designer.schema(for: Self.page, writingID: "another") == nil && designer.schemas[Self.page] == nil)
    }

    /// `render_design` drawing in the workspace and Studio drawing from the
    /// library give one fingerprint and one still.
    @Test func renderDesignAndStudioDrawOneStill() async throws {
        let library = try Library()
        defer { library.remove() }
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        let settings: [String: LampDesignRenderer.Value] = ["picture": .text("scroll.jpg"), "passage": .bool(false)]
        let tool = try await LampDesignTool.render(
            .init(page: Self.page, source: .theme(.vespers), settings: settings), in: library.workspace, session: session
        )
        designer.ask(Self.request(LampDesignTool.designSettings(of: settings)))
        await designer.settled()
        let (drawing, _) = try #require(landed.drawings.first)
        #expect(drawing.with == tool.report.with)
        #expect(drawing.still == tool.report.use.design.still)
    }

    /// A setting naming a file beside `Assets` reaches nothing: the page's
    /// request for it finds no file, though one is there, so nothing is
    /// drawn and no still is written.
    @Test func aSettingNamingAFileBesideAssetsReachesNothing() async throws {
        let library = try Library()
        defer { library.remove() }
        try StudioWorkspaceFixture.picture().write(to: library.workspace.appendingPathComponent("outside.jpg"))
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        let before = try library.workspaceFiles()
        for name in ["../draft.md", "../outside.jpg"] {
            designer.ask(Self.request(["picture": .text(name)]))
            await designer.settled()
            #expect(designer.failures["s"]?.contains("Could not load /\(name.dropFirst(3)): no plain file there") == true, "\(name): \(designer.failures)")
        }
        #expect(landed.drawings.isEmpty && Self.stills(library).isEmpty)
        #expect(try library.workspaceFiles() == before)
    }

    // MARK: - The Design section

    /// Deck "d" from `writingID`, its one slide "s" holding the word study's
    /// design, drawn some time ago, its still `still`.
    static func deck(writingID: String?, still: String = "Assets/word-0123456789abcdef.jpg") -> LampPresentationDeck {
        var slide = LampPresentationSlide(id: "s", layout: .titleAndBody, blocks: [.init(kind: .title, text: "T")])
        slide.design = LampPresentationSlideDesign(page: page, settings: ["passage": .bool(true)], still: still, drawn: .init(with: "old"))
        var deck = LampPresentationDeck(title: "D", theme: .vespers, slides: [slide])
        deck.id = "d"
        deck.source = writingID.map { LampPresentationSource(kind: .writing, id: $0) }
        return deck
    }

    /// A deck whose writing's workspace isn't on this Mac, its design's still
    /// gone: Draw Again isn't offered, and asked anyway, asks nothing. Where
    /// the workspace is here, it is offered.
    @Test func aDesignWhoseWorkspaceIsAbsentIsDrawnAsStored() async throws {
        let library = try Library()
        defer { library.remove() }
        let (designer, session) = Self.designer(library, StudioDesignerTests.Landed())
        defer { session.close() }
        for absent in [Self.deck(writingID: "elsewhere"), Self.deck(writingID: nil)] {
            let slide = try #require(absent.slides.first)
            #expect(designer.stillIsMissing(slide) && !designer.offersDrawAgain(slide, in: absent))
            designer.drawAgain(slide, in: absent)
            #expect(!designer.isDrawing("s"))
            await designer.settled()
            #expect(designer.drawn == 0 && designer.failures.isEmpty)
        }
        #expect(LampStudioPage.Absence.noWorkspace.sentence.contains("isn’t on this Mac"))
        let here = Self.deck(writingID: Self.writingID)
        #expect(designer.offersDrawAgain(try #require(here.slides.first), in: here))
    }

    // MARK: - Redraw Designs and the old look

    /// Deck "d" from the writing: slide "k" holding the kit's cards, "w" the
    /// word study in the workspace, and "a" a page the workspace lacks, each
    /// drawn some time ago.
    static func mixedDeck() -> LampPresentationDeck {
        func slide(_ id: String, page: String, settings: [String: LampPresentationSlideDesign.Setting]) -> LampPresentationSlide {
            var slide = LampPresentationSlide(id: id, layout: .titleAndBody, blocks: [.init(kind: .title, text: id)])
            slide.design = LampPresentationSlideDesign(page: page, settings: settings, still: "Assets/old-\(id).jpg", drawn: .init(with: "old"))
            return slide
        }
        var deck = LampPresentationDeck(title: "D", theme: .vespers, slides: [
            slide("k", page: StudioDesignerTests.page, settings: ["columns": .number(3)]),
            slide("w", page: page, settings: ["passage": .bool(false)]),
            slide("a", page: "Assets/gone.html", settings: [:]),
        ])
        deck.id = "d"
        deck.source = LampPresentationSource(kind: .writing, id: writingID)
        return deck
    }

    /// Redraw Designs draws the kit design and the one here, and passes over
    /// the one whose page isn't, failing nothing, as one step of undo; and
    /// the old look counts the two it can draw.
    @Test func redrawDesignsTakesInTheWorkspaceDesignHere() async throws {
        let library = try Library()
        defer { library.remove() }
        let (designer, session) = Self.designer(library, StudioDesignerTests.Landed())
        defer { session.close() }
        let batches = StudioDesignerTests.Batches()
        designer.batchLanded = { batches.landed.append($0) }
        let deck = Self.mixedDeck()
        var themed = deck
        themed.theme.backgroundColor = "#202A44"
        let drawable = { (page: String) in designer.source(of: page, writingID: deck.writingID).isDrawable }
        #expect(LampStudioDesign.designsInOldLook(from: deck, to: themed, drawable: drawable) == ["k", "w"])
        #expect(LampStudioDesign.designsInOldLook(from: deck, to: themed) == ["k"])
        var looks = LampStudioLooks()
        looks.noteUnseen(in: deck)
        #expect(looks.oldLook(in: themed, drawable: drawable) == ["k", "w"])

        designer.redrawAll(themed)
        #expect(designer.batch == .init(drawn: 0, total: 2))
        await designer.settled()
        let batch = try #require(batches.landed.first)
        #expect(batch.failed.isEmpty && designer.failures.isEmpty, "\(designer.failures)")
        #expect(batch.drawings.map(\.drawing.slideID) == ["k", "w"])
        let redrawn = try #require(LampStudioDesign.applyingBatch(batch, to: themed, skipping: { _ in false }, altText: { _ in "A" }))
        #expect(redrawn.slides[1].design?.still?.hasPrefix("Assets/word-") == true)
        #expect(redrawn.slides[2] == themed.slides[2])
        let history = LampDeckEditHistory()
        history.noteInteraction(.choice)
        history.record(themed)
        #expect(history.undo(from: redrawn) == themed && !history.canUndo)
    }

    /// Drawn again with nothing changed, both designs are confirmed and no
    /// still is written; with the workspace's page rewritten on disk, its
    /// design comes back changed and the kit's is confirmed.
    @Test func aPageRewrittenOnDiskComesBackChanged() async throws {
        let library = try Library()
        defer { library.remove() }
        let (designer, session) = Self.designer(library, StudioDesignerTests.Landed())
        defer { session.close() }
        let batches = StudioDesignerTests.Batches()
        designer.batchLanded = { batches.landed.append($0) }
        designer.redrawAll(Self.mixedDeck())
        await designer.settled()
        let first = try #require(batches.landed.first)
        let redrawn = try #require(LampStudioDesign.applyingBatch(
            first, to: Self.mixedDeck(), skipping: { _ in false }, altText: { _ in "A" }
        ))
        let written = Self.stills(library)
        #expect(written.count == 2)

        designer.redrawAll(redrawn)
        await designer.settled()
        let again = try #require(batches.landed.last)
        #expect(batches.landed.count == 2 && again.drawings.isEmpty && Set(again.confirmed.keys) == ["k", "w"])
        #expect(Self.stills(library) == written)

        try Data((Self.wordStudy + "<!-- rewritten -->").utf8).write(to: library.assets.appendingPathComponent("word.html"))
        designer.redrawAll(redrawn)
        await designer.settled()
        let rewritten = try #require(batches.landed.last)
        #expect(batches.landed.count == 3 && rewritten.failed.isEmpty)
        #expect(rewritten.drawings.map(\.drawing.slideID) == ["w"] && Set(rewritten.confirmed.keys) == ["k"])
        #expect(rewritten.drawings.first?.drawing.with != redrawn.slides[1].design?.drawn?.with)
    }

    // MARK: - Stale

    /// A page rewritten on disk: the next read of the controls says the
    /// design is stale, lands nothing and writes no still; Draw Again draws
    /// it, and it is stale no longer.
    @Test func aPageRewrittenOutsideStudioIsSaidStale() async throws {
        let library = try Library()
        defer { library.remove() }
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        designer.ask(Self.request(["passage": .bool(false)]))
        await designer.settled()
        let (drawing, request) = try #require(landed.drawings.first)
        var blank = Self.deck(writingID: Self.writingID)
        blank.slides[0].design = nil
        let deck = try #require(designer.applying(drawing, for: request, to: blank, altText: "A"))
        let slide = try #require(deck.slides.first)
        func readControls(of slide: LampPresentationSlide, in deck: LampPresentationDeck) async {
            designer.ask(.init(
                deckID: deck.id, slideID: slide.id, page: Self.page, settings: slide.design?.settings ?? [:], theme: .vespers,
                size: .widescreen, design: slide.design, writes: false, writingID: deck.writingID
            ))
            await designer.settled()
        }
        await readControls(of: slide, in: deck)
        #expect(!designer.isStale(slide, in: deck))

        try Data((Self.wordStudy + "<!-- rewritten -->").utf8).write(to: library.assets.appendingPathComponent("word.html"))
        let stills = Self.stills(library)
        await readControls(of: slide, in: deck)
        #expect(designer.isStale(slide, in: deck))
        #expect(landed.drawings.count == 1 && Self.stills(library) == stills)

        designer.drawAgain(slide, in: deck)
        await designer.settled()
        let (again, asked) = try #require(landed.drawings.last)
        let redrawn = try #require(designer.applying(again, for: asked, to: deck, altText: "A"))
        #expect(!designer.isStale(try #require(redrawn.slides.first), in: redrawn))
    }

    // MARK: - Codex, round 1

    /// A writing whose ID starts with a combining mark: its workspace's
    /// first step is split from the folder before it on the slash, so a
    /// link at `Writing` is still seen.
    @Test func aWritingIDStartingWithAMarkIsWalkedStepByStep() throws {
        let mark = "\u{301}w"
        let library = try Library(writingID: mark)
        defer { library.remove() }
        #expect(library.find(writingID: mark).isDrawable)
        let writing = library.root.appendingPathComponent("AgentWorkspaces/Writing")
        let moved = library.root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: writing, to: moved)
        try FileManager.default.createSymbolicLink(at: writing, withDestinationURL: moved)
        #expect(library.find(writingID: mark) == .notHere(.link))
    }

    /// A count's value said whole, whatever finite number a page bounds it
    /// by.
    @Test func aCountOfAnySizeIsSaid() {
        #expect(LampStudioDesign.countText(3.4) == "3")
        #expect(LampStudioDesign.countText(-0.2) == "0")
        #expect(LampStudioDesign.countText(1e30).count == 31)
        // Half up, as the kit draws it.
        #expect(LampStudioDesign.countText(-1.5) == "-1" && LampStudioDesign.countText(2.5) == "3")
    }

    /// Two spellings of a setting Swift holds equal are two drawings to the
    /// fingerprint, and two readings.
    @Test func readingsAreKeptByTheSettingsBytes() {
        func key(_ text: String) -> Data {
            LampStudioDesigner.readingKey(
                page: Self.page, writingID: Self.writingID, settings: ["word": .text(text)], theme: .vespers, size: .widescreen
            )
        }
        #expect(key("\u{E9}") != key("e\u{301}"))
        #expect(key("\u{E9}") == key("\u{E9}"))
    }

    /// A deck relinked to another writing is another deck: a drawing in
    /// flight for the old writing, and a Redraw Designs under way, land
    /// nowhere and write no still; and the old look is read again.
    @Test func aDeckRelinkedToAnotherWritingTakesNothingDrawnForTheOld() async throws {
        let library = try Library()
        defer { library.remove() }
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        var blank = Self.deck(writingID: Self.writingID)
        blank.slides[0].design = nil
        var relinked = blank
        relinked.source = LampPresentationSource(kind: .writing, id: "another")
        #expect(LampStudioDesigner.isAnotherDeck(from: blank, to: relinked))
        #expect(!LampStudioDesigner.isAnotherDeck(from: blank, to: blank))
        designer.ask(Self.request(["passage": .bool(false)]))
        designer.deckChanged(from: blank, to: relinked)
        await designer.settled()
        #expect(landed.drawings.isEmpty && Self.stills(library).isEmpty)

        let batches = StudioDesignerTests.Batches()
        designer.batchLanded = { batches.landed.append($0) }
        var themed = Self.mixedDeck()
        themed.theme.backgroundColor = "#202A44"
        var moved = themed
        moved.source = LampPresentationSource(kind: .writing, id: "another")
        designer.redrawAll(themed)
        designer.deckChanged(from: themed, to: moved)
        await designer.settled()
        #expect(batches.landed.isEmpty && designer.batch == nil && Self.stills(library).isEmpty)
        #expect(LampStudioLooks.inputsChanged(from: themed, to: moved))
    }

    /// A setting's drawing on its way for the deck from one writing, the
    /// deck then relinked to another, and a second setting edited: the edit
    /// starts from the slide's own settings, not those asked of the old
    /// writing, and nothing asked of it lands.
    @Test func aPendingSettingDoesntCrossAWritingRelink() async throws {
        let library = try Library()
        defer { library.remove() }
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        let deck = Self.deck(writingID: Self.writingID)
        var relinked = deck
        relinked.source = LampPresentationSource(kind: .writing, id: "another")
        // The other writing's workspace holds the same page.
        try FileManager.default.copyItem(
            at: library.workspace, to: library.root.appendingPathComponent(LampWritingWorkspace.steps(writingID: "another"))
        )
        let slide = try #require(deck.slides.first)
        let design = try #require(slide.design)
        func edit(_ settings: [String: LampPresentationSlideDesign.Setting], in deck: LampPresentationDeck) {
            designer.ask(.init(
                deckID: deck.id, slideID: "s", page: Self.page, settings: settings, theme: .vespers, size: .widescreen,
                design: design, writingID: deck.writingID
            ))
        }
        edit(["passage": .bool(false)], in: deck)
        #expect(designer.pendingSettings(for: slide) == ["passage": .bool(false)])
        designer.deckChanged(from: deck, to: relinked)
        let relinkedSlide = try #require(relinked.slides.first)
        #expect(designer.pendingSettings(for: relinkedSlide) == nil)
        // The second edit, as Studio builds it: from what the slide holds.
        var second = designer.pendingSettings(for: relinkedSlide) ?? design.settings ?? [:]
        second["picture"] = .text("scroll.jpg")
        edit(second, in: relinked)
        await designer.settled()
        #expect(landed.drawings.count == 1)
        #expect(landed.drawings.allSatisfy { $0.0.settings == ["passage": .bool(true), "picture": .text("scroll.jpg")] })
        for (drawing, request) in landed.drawings where request.writingID == Self.writingID {
            #expect(designer.applying(drawing, for: request, to: relinked, altText: "A") == nil)
        }
    }

    /// A read of one slide's controls speaks for another slide drawing the
    /// same page alike: both are said stale once the page is rewritten.
    @Test func aReadForOneSlideSpeaksForAnotherDrawnAlike() async throws {
        let library = try Library()
        defer { library.remove() }
        let landed = StudioDesignerTests.Landed()
        let (designer, session) = Self.designer(library, landed)
        defer { session.close() }
        designer.ask(Self.request(["passage": .bool(false)]))
        await designer.settled()
        let (drawing, request) = try #require(landed.drawings.first)
        var blank = Self.deck(writingID: Self.writingID)
        blank.slides[0].design = nil
        var deck = try #require(designer.applying(drawing, for: request, to: blank, altText: "A"))
        var twin = deck.slides[0]
        twin.id = "t"
        deck.slides.append(twin)
        try Data((Self.wordStudy + "<!-- rewritten -->").utf8).write(to: library.assets.appendingPathComponent("word.html"))
        designer.ask(.init(
            deckID: deck.id, slideID: "s", page: Self.page, settings: deck.slides[0].design?.settings ?? [:], theme: .vespers,
            size: .widescreen, design: deck.slides[0].design, writes: false, writingID: deck.writingID
        ))
        await designer.settled()
        #expect(designer.isStale(deck.slides[0], in: deck) && designer.isStale(deck.slides[1], in: deck))
    }
}
